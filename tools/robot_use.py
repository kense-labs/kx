"""Run an instruction against a KX preset or JSON world with one local policy."""

from contextlib import redirect_stdout
import io
import argparse
import json
from pathlib import Path
import subprocess
import sys
from tempfile import TemporaryDirectory

import robot_agent as agent
import robot_decisions as trace
import robot_motion as motion
import robot_port
import robot_pose
import robot_path
import motion_vision
from motion_policy import encode
import use_policy as policy


def write(path, item):
    with path.open("x") as f:
        f.write(encode(item) + "\n")


def prepare(args, tmp):
    request = dict(instruction=args.instruction)
    task, _ = policy.intent(args.instruction)
    p = subprocess.run([args.kx, "robot", "describe", args.model], capture_output=True, timeout=20)
    if p.returncode:
        raise ValueError("invalid_model")
    scene = agent.decode(p.stdout, "model")
    if not isinstance(scene.get("goal"), dict):
        raise ValueError("missing_goal")
    pairs = source = parent_sha256 = None
    if (
        (args.reference and task not in ("match", "depthpath", "arrange", "guard", *robot_pose.TASKS))
        or (args.no_reuse and task != "depthpath")
        or (args.override and task != "match")
        or (args.score and task != "timing")
        or (args.view and task not in robot_pose.TASKS)
        or (args.demonstration and (task not in (*robot_pose.TASKS, "arrange", "guard") or args.reference))
    ):
        raise ValueError("unexpected_reference")
    if task == "depthpath":
        if not args.reference:
            raise ValueError("path_reference_required")
        pairs = robot_pose.ports(scene, depth_only=True)
        ref = agent.decode(trace.read(args.reference, robot_path.MAX_REFERENCE), "path")
        request["reference"] = robot_path.validate(ref, scene)
        if args.no_reuse:
            request["no_reuse"] = True
    if task == "walk":
        policy.extension(task).instrument(scene)
    if task in ("reach", "deliver"):
        policy.extension(task).instrument(scene, task)
    if args.fit_motion:
        if task not in ("depthpose", "depthpath") or args.no_reuse or args.view:
            raise ValueError("unexpected_motion_fit")
        request["fit_motion"] = True
    if args.learn_from:
        if task not in ("reach", "depthpath", "depthpose") or args.view or args.no_reuse:
            raise ValueError("unexpected_experience")
        import robot_use_verify

        kx = Path(args.kx).resolve(strict=True)
        if args.fit_motion:
            request["experience"], parent_sha256 = robot_use_verify.verify(
                args.learn_from, kx, collect="depth_record"
            )
        else:
            request["experience"] = robot_use_verify.verify(
                args.learn_from, kx, collect=True if task == "reach" else "depth"
            )
    if task in robot_pose.TASKS:
        depth_only = task == "depthpose"
        if depth_only and not (args.reference or args.demonstration):
            raise ValueError("depth_reference_required")
        pairs = robot_pose.ports(scene, depth_only=depth_only)
        source = dict(mode="goal")
        external = None
        if args.reference:
            source = dict(mode="external")
            external = agent.decode(trace.read(args.reference, trace.MAX_FRAME), "pose")
        elif args.demonstration:
            moves = robot_pose.demo(trace.read(args.demonstration, trace.MAX_MODEL))
            source = dict(mode="demonstration", steps=moves)
        request["reference"] = robot_pose.reference(
            args.kx, scene, tmp, source, external, depth_only=depth_only
        )
        if args.view:
            request["view"] = args.view
    if task in ("arrange", "guard"):
        import robot_arrange

        robot_arrange.validate_scene(scene, task)
        if args.demonstration:
            import robot_teach_arrange

            request["reference"] = robot_teach_arrange.verified_reference(args.kx, args.demonstration)
        elif args.reference:
            raw = trace.read(args.reference, robot_arrange.MAX_LESSON)
            request["reference"] = robot_arrange.validate(agent.decode(raw, "reference"))
        else:
            raise ValueError("arrange_examples_required")
    if task == "guide":
        pairs = robot_port.fixture_ports(scene)
    if task == "match":
        if not any(r["id"] == "cam" for r in scene.get("rays", [])):
            raise ValueError("missing_reference_camera")
        if not args.reference and scene["goal"]["link"] != "payload":
            raise ValueError("missing_reference_payload")
        pairs = robot_port.ports(scene)
        if args.reference:
            ref = agent.decode(trace.read(args.reference, trace.MAX_FRAME), "reference")
        else:
            ref = motion.capture(args.kx, scene, "vision", tmp)
        if ref.keys() != {"scan"} or not agent.valid_scan(ref, motion.policy.SCAN):
            raise ValueError("invalid_reference")
        motion_vision.observe(ref["scan"])
        request["reference"] = ref
        if args.override:
            request["override"] = args.override
    if task == "timing":
        score = (
            agent.decode(trace.read(args.score, trace.MAX_MODEL), "score")
            if args.score
            else scene.get("score")
        )
        request["score"] = policy.rhythm_policy.check_score(score)
    # Make sure normalized data can be reread by both offline checks.
    max_reference = robot_path.MAX_REFERENCE if task == "depthpath" else trace.MAX_FRAME
    if task in ("arrange", "guard"):
        max_reference = robot_arrange.MAX_LESSON
    if "reference" in request and len(encode(request["reference"]).encode()) + 1 > max_reference:
        raise ValueError("normalized_reference_too_large")
    if (
        args.learn_from
        and task != "reach"
        and len(encode(request["experience"]).encode()) > robot_path.MAX_EXPERIENCE
    ):
        raise ValueError("experience_too_large")
    if len(encode(scene).encode()) + 1 > 262144:
        raise ValueError("instrumented_model_too_large")
    return scene, request, pairs, source, parent_sha256


def evaluate(args, tmp, scene, job, pairs, pose_source):
    task, intent_option = policy.intent(job["instruction"])
    depth_only = task in ("depthpose", "depthpath")
    limits = (
        [
            "--timeout",
            "300",
            "--max-actions",
            str(robot_path.MAX_ACTIONS if task == "depthpath" else robot_path.POSE_ACTIONS),
            "--max-ticks",
            str(robot_path.MAX_TICKS if task == "depthpath" else robot_path.POSE_TICKS),
        ]
        if depth_only
        else []
    )
    if task == "guard" and intent_option == "restore":
        import robot_arrange

        limits = ["--max-actions", str(robot_arrange.RECOVERY_ACTIONS),
                  "--max-ticks", str(robot_arrange.RECOVERY_TICKS)]
    model = tmp / "model.json"
    write(model, scene)
    rows = []
    for number in range(1, args.rounds + 1):
        folder = args.out / f"round-{number:02d}"
        source = tmp / f"request-{number}.json"
        write(source, job)
        with redirect_stdout(io.StringIO()) as buffer:
            code = agent.main(
                [
                    str(model),
                    "--kx",
                    args.kx,
                    "--out",
                    str(folder),
                    "--hide-scene-name",
                    *limits,
                    "--seed",
                    str(args.seed),
                    "--noise-mm",
                    str(args.noise_mm),
                    "--dropout",
                    str(args.dropout),
                    "--",
                    sys.executable,
                    str(motion.EXAMPLES / "use_policy.py"),
                    str(source),
                ],
                port=robot_port.Port(
                    pairs, depth_only=depth_only, view=job.get("view"), fixture=task == "guide"
                ),
            )
        r = json.loads(buffer.getvalue())
        if not folder.is_dir():
            raise ValueError("failed_to_create_round")
        write(folder / "job.json", job)
        write(folder / "ports.json", dict(pairs=pairs))
        if pose_source:
            write(folder / "pose-source.json", pose_source)
        if job.get("reference"):
            write(folder / "reference.json", job["reference"])
        summary = dict(
            round=number,
            success=False,
            ticks=r["tick"],
            replay_identical=r["replay_identical"],
            actions=r["actions"],
            scans=r["scans"],
            error=r["error"],
        )
        rows.append(summary)
        if code not in (0, 3) or r["error"] not in (None, "goal_not_held") or not r["replay_identical"]:
            break
        events = [
            agent.decode(raw, "event")
            for raw in trace.read(folder / "policy.stderr", trace.MAX_LOG).splitlines()
        ]

        def event(name):
            return next((e for e in events if e["event"] == name), {})

        grade = r["goal"]
        summary.update(
            method=event("select").get("method"),
            distance=grade["distance"],
            held=grade["held"],
            passed=r["passed"],
            stop=event("stop").get("reason"),
        )
        if summary["method"] == "visual" and event("identify"):
            info = event("identify")
            summary.update(choice=info["choice"], applied=info["applied"], loss=info["loss"])
        if summary["method"] in ("spatial", "geometry", "sequence"):
            robot_pose.add_grade(summary, grade, events)
        if r.get("score"):
            summary["score"] = r["score"]
        ended = bool(events and events[-1]["event"] == "end")
        if summary["method"] == "visual":
            ended = ended and r["tick"] == 1560 and bool(event("finish"))
        if summary["method"] == "timed":
            actual = event("performance").get("score")
            summary["measured"] = actual
            if job["score"] == scene.get("score") and actual != r.get("score"):
                summary["error"] = "timing_mismatch"
                break
            ended = ended and bool(actual and actual["success"])
        summary["success"] = bool(ended and r["success"])
        if not ended and not summary["error"]:
            summary["error"] = "policy_incomplete"
        if pose_source:
            robot_pose.check_source(
                summary,
                pose_source,
                folder,
                args.kx,
                tmp,
                scene,
                job["reference"],
                depth_only=depth_only,
            )
        if task == "depthpath":
            robot_path.audit(summary, folder, args.kx, scene, job, events)
        if task in ("arrange", "guard"):
            import robot_arrange

            robot_arrange.grade(summary, args.kx, folder, events)
        if task == "guide":
            import fixture_audit

            fixture_audit.grade(summary, args.kx, folder)
        if task == "seat":
            import landing_audit

            landing_audit.grade(summary, args.kx, folder)
        if summary["success"] or summary["stop"] or not event("memory"):
            break
        job = dict(job, prior=event("memory")["memory"])
    return dict(v=1, success=rows[-1]["success"], attempts=len(rows), rounds=rows)


def main(argv=None):
    p = agent.Parser(description=__doc__)

    class Catalog(argparse.Action):
        def __call__(self, parser, namespace, values, option_string=None):
            import robot_catalog

            print(json.dumps(robot_catalog.listing(), ensure_ascii=False))
            parser.exit()

    p.add_argument(
        "--list", action=Catalog, nargs=0, help="List bilingual example tasks and optional metre ranges"
    )
    p.add_argument("model")
    p.add_argument("instruction")
    p.add_argument("--kx", default="./build/kx")
    p.add_argument("--out", required=True, type=Path)
    p.add_argument("--seed", type=int, default=0)
    p.add_argument("--noise-mm", type=float, default=2)
    p.add_argument("--dropout", type=float, default=0.05)
    p.add_argument("--rounds", type=int, default=6, help="Maximum practice rounds for timing tasks")
    p.add_argument(
        "--demonstration", type=Path, help="Use a pose tape or a directory of verified physical arrangement demonstrations"
    )
    p.add_argument(
        "--view",
        choices=(*robot_pose.VIEWS, "all"),
        help="Use a single view or always take all three for a pose comparison",
    )
    p.add_argument(
        "--fit-motion",
        action="store_true",
        help="Fit a visual motion model before approaching depth targets",
    )
    p.add_argument("--no-reuse", action="store_true", help="Relearn each depth waypoint independently")
    p.add_argument(
        "--learn-from", type=Path, help="Reuse a verified reach session or depth alignment session"
    )
    p.add_argument("--reference", type=Path, help="RGB-D examples or target views for visual tasks")
    p.add_argument(
        "--score", type=Path, help="Requested timing program, independent of physical grading"
    )
    p.add_argument(
        "--override",
        choices=("position", "velocity", "acceleration"),
        help="Diagnostic forced control law",
    )
    a = p.parse_args(argv)
    if not (
        1 <= a.rounds <= 12 and 0 <= a.seed < 2**31 and 0 <= a.noise_mm <= 1000 and 0 <= a.dropout <= 1
    ):
        p.error("invalid_limits")
    try:
        with TemporaryDirectory() as d:
            tmp = Path(d)
            scene, job, pairs, source, parent_sha256 = prepare(a, tmp)
            a.out.mkdir(parents=True, exist_ok=False)
            result = evaluate(a, tmp, scene, job, pairs, source)
            if parent_sha256 is not None:
                # Host provenance stays outside the policy job and input stream.
                result["parent_sha256"] = parent_sha256
            write(a.out / "summary.json", result)
    except (
        agent.Failure,
        trace.Invalid,
        trace.Mismatch,
        AttributeError,
        ArithmeticError,
        RecursionError,
        subprocess.SubprocessError,
        RuntimeError,
        OSError,
        ValueError,
        KeyError,
        TypeError,
        IndexError,
    ) as exc:
        print(encode(dict(v=1, success=False, error="invalid_input", detail=str(exc))))
        return 2
    print(encode(result))
    return 0 if result["success"] else 3


if __name__ == "__main__":
    sys.exit(main())
