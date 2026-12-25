"""Recompute decisions, sensor replay, physics audit and grading for a robot_use session."""

import argparse
import hashlib
import json
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

import robot_agent as agent
import robot_decisions as trace
import robot_use_decisions as decisions
import robot_port
import robot_pose
import robot_path


LIMITS = {
    "job.json": decisions.MAX_JOB,
    "ports.json": trace.MAX_MODEL,
    "observations.jsonl": 256 << 20,
    "input.jsonl": 256 << 20,
    "actions.jsonl": trace.MAX_ACTIONS * (trace.MAX_COMMAND + 1),
    "policy.log": (trace.MAX_ACTIONS + 1) * (trace.MAX_COMMAND + 1),
    "policy.stderr": trace.MAX_LOG,
    "model.json": 262144,
    "summary.json": trace.MAX_FRAME,
}


def same(a, b, reason):
    if decisions.canonical(a) != decisions.canonical(b):
        raise trace.Mismatch(reason)


def depth_record(folder, session, saved):
    """Hash a fully verified depth round, without its host directory name."""
    files = {}
    # 'sensors' and 'audit' are the private reproductions compared byte for
    # byte with replay.jsonl and audit.jsonl. Never reopen the parent archive.
    for name in (
        *LIMITS,
        "original-model.json",
        "reference.json",
        "pose-source.json",
        "sensors",
        "audit",
    ):
        path = folder / name
        if name == "summary.json" or not path.exists():
            continue
        h = hashlib.sha256()
        with path.open("rb") as stream:
            for block in iter(lambda: stream.read(1 << 16), b""):
                h.update(block)
        files[name] = h.hexdigest()
    manifest = dict(v=1, session=session, round=saved, files=files)
    return hashlib.sha256(decisions.canonical(manifest).encode()).hexdigest()


def snapshot(root, work, summary):
    rounds = sorted(root.glob("round-*"))
    if not 1 <= len(rounds) <= 12 or any(
        d.is_symlink() or not d.is_dir() or d.name != f"round-{i:02d}" for i, d in enumerate(rounds, 1)
    ):
        raise trace.Invalid("invalid_round_sequence")
    if (
        type(summary.get("attempts")) is not int
        or summary["attempts"] != len(rounds)
        or not isinstance(summary.get("rounds"), list)
        or len(summary["rounds"]) != len(rounds)
    ):
        raise trace.Mismatch("round_count_mismatch")
    for folder in rounds:
        dest = work / folder.name
        dest.mkdir()
        # Only fixed names enter the private directory. Neither the KX process
        # nor the policy follows a directory or executable from the recording.
        job = agent.decode(trace.read(folder / "job.json", decisions.MAX_JOB), "job")
        task, intent_option = decisions.use_policy.intent(job["instruction"])
        path = task == "depthpath"
        limits = LIMITS.copy()
        if path:
            limits.update(
                {
                    "observations.jsonl": robot_path.MAX_STREAM,
                    "input.jsonl": robot_path.MAX_STREAM,
                    "actions.jsonl": robot_path.MAX_ACTIONS * (trace.MAX_COMMAND + 1),
                    "policy.log": (robot_path.MAX_ACTIONS + 1) * (trace.MAX_COMMAND + 1),
                }
            )
        if task == "guard" and intent_option == "restore":
            import robot_arrange

            limits["actions.jsonl"] = robot_arrange.RECOVERY_ACTIONS * (trace.MAX_COMMAND + 1)
            limits["policy.log"] = (robot_arrange.RECOVERY_ACTIONS + 1) * (trace.MAX_COMMAND + 1)
        for name, limit in limits.items():
            with trace.regular(folder / name, limit) as source, (dest / name).open("xb") as out:
                shutil.copyfileobj(source, out)
        for name in ("original-model.json", "reference.json", "pose-source.json"):
            limit = robot_path.MAX_REFERENCE if path and name == "reference.json" else trace.MAX_FRAME
            if task in ("arrange", "guard") and name == "reference.json":
                import robot_arrange

                limit = robot_arrange.MAX_LESSON
            data = trace.read(folder / name, limit, optional=True)
            if data is not None:
                (dest / name).write_bytes(data)
    return rounds


def compare(actual, paths):
    """Compare bytes in bounded blocks, including missing or trailing data."""
    for path in paths:
        with actual.open("rb") as output, trace.regular(path, 1 << 30) as expected:
            while True:
                block = output.read(65536)
                if block != expected.read(65536):
                    raise trace.Mismatch("different_" + path.name)
                if not block:
                    break


def simulate(kx, work, source, settings):
    command = [kx, "robot", "run", "model.json", "--script", "actions.jsonl"]
    options = [
        "--sensors-only",
        "--seed",
        str(settings["seed"]),
        "--noise-mm",
        str(settings["noise_mm"]),
        "--dropout",
        str(settings["dropout"]),
    ]
    for name, flags in (("sensors", options), ("audit", ["--require-held"])):
        actual = work / name
        record = work / (name + ".actions")
        with actual.open("xb") as out:
            p = subprocess.run(
                [*command, *flags, "--record", record.name],
                cwd=work,
                timeout=180,
                stdin=subprocess.DEVNULL,
                stdout=out,
                stderr=subprocess.DEVNULL,
            )
        if p.returncode not in ((0,) if name == "sensors" else (0, 3)):
            raise trace.Mismatch(name + "_replay_failed")
        compare(record, [work / "actions.jsonl"])
        if name == "sensors":
            compare(actual, [work / "observations.jsonl", source / "replay.jsonl"])
        else:
            compare(actual, [source / "audit.jsonl"])
            with actual.open("rb") as stream:
                last = b""
                for last in stream:
                    pass
            return agent.decode(last, "audit"), p.returncode


def grade(index, job, scene, folder, result):
    # Rebuild the session row independently. The engine grades the physical
    # goal while the runner additionally requires the policy to finish its job.
    events = [
        agent.decode(line, "event") for line in (folder / "policy.stderr").read_bytes().splitlines()
    ]

    def event(name):
        return next((e for e in events if e["event"] == name), {})

    method = event("select").get("method")
    row = dict(
        round=index,
        success=False,
        ticks=result["tick"],
        replay_identical=True,
        actions=result["actions"],
        scans=result["scans"],
        error=result["error"],
        method=method,
        distance=result["goal"]["distance"],
        held=result["goal"]["held"],
        passed=result["passed"],
        stop=event("stop").get("reason"),
    )
    ended = bool(events and events[-1]["event"] == "end")
    if method == "visual":
        identified = event("identify")
        if identified:
            row.update({k: identified[k] for k in ("choice", "applied", "loss")})
        ended = ended and result["tick"] == 1560 and bool(event("finish"))
    if method in ("spatial", "geometry", "sequence"):
        robot_pose.add_grade(row, result["goal"], events)
    if "score" in result:
        row["score"] = result["score"]
    if method == "timed":
        row["measured"] = event("performance").get("score")
        if job["score"] == scene.get("score") and row["measured"] != result.get("score"):
            row["error"] = "timing_mismatch"
            return row
        ended = ended and bool(row["measured"] and row["measured"]["success"])
    row["success"] = ended and result["success"]
    if not ended and row["error"] is None:
        row["error"] = "policy_incomplete"
    return row


def verify(root, kx, *, collect=False, parent=None, demonstration=None):
    if parent is not None and Path(root).samefile(parent):
        raise trace.Mismatch("self_experience")
    summary = agent.decode(trace.read(root / "summary.json", trace.MAX_FRAME), "summary")
    rows = []
    baseline = None
    origin = None
    parent_sha256 = None
    with tempfile.TemporaryDirectory() as temp:
        work = Path(temp)
        rounds = snapshot(root, work, summary)
        replay = decisions.verify(work)
        for index, (source, proof) in enumerate(zip(rounds, replay["rounds"]), 1):
            folder = work / source.name
            saved = agent.decode((folder / "summary.json").read_bytes(), "round")
            settings = {k: saved[k] for k in ("seed", "noise_mm", "dropout")}
            if (
                type(settings["seed"]) is not int
                or not 0 <= settings["seed"] < 2**31
                or any(
                    not trace.number(settings[k]) or not 0 <= settings[k] <= limit
                    for k, limit in (("noise_mm", 1000), ("dropout", 1))
                )
            ):
                raise trace.Invalid("invalid_sensor_settings")
            model = (folder / "model.json").read_bytes()
            scene = agent.decode(model, "model")
            if scene.get("name") != "episode":
                raise trace.Invalid("invalid_scene_name")
            if baseline is None:
                baseline = model, decisions.canonical(settings)
            elif baseline != (model, decisions.canonical(settings)):
                raise trace.Mismatch("changed_model_or_sensors")
            if (folder / "original-model.json").exists():
                original = agent.decode((folder / "original-model.json").read_bytes(), "original_model")
                original["name"] = "episode"
                same(original, scene, "original_model_mismatch")
            job, pairs = decisions.configuration(folder)
            task, _ = decisions.use_policy.intent(job["instruction"])
            if demonstration is not None:
                if task not in ("arrange", "guard"):
                    raise trace.Invalid("unexpected_demonstration")
                import robot_teach_arrange

                verified = robot_teach_arrange.verified_reference(kx, demonstration)
                same(verified, job["reference"], "demonstration_mismatch")
            if job.get("fit_motion") and "experience" in job:
                parent_sha256 = summary.get("parent_sha256")
                if (
                    not isinstance(parent_sha256, str)
                    or len(parent_sha256) != 64
                    or any(c not in "0123456789abcdef" for c in parent_sha256)
                ):
                    raise trace.Invalid("invalid_parent_sha256")
            if parent is not None:
                if "experience" not in job or task not in ("reach", "depthpath", "depthpose"):
                    raise trace.Invalid("unexpected_parent")
                if parent_sha256 is not None:
                    origin, digest = verify(parent, kx, collect="depth_record")
                    if digest != parent_sha256:
                        raise trace.Mismatch("parent_record_mismatch")
                else:
                    origin = verify(parent, kx, collect=True if task == "reach" else "depth")
                same(origin, job["experience"], "experience_mismatch")
            if task in ("reach", "deliver"):
                installed = dict(scene, ranges=list(scene.get("ranges", [])))
                decisions.use_policy.extension(task).instrument(installed, task)
                same(installed, scene, "missing_range_anchor")
            if task in robot_pose.TASKS:
                depth_only = task == "depthpose"
                same(pairs, robot_pose.ports(scene, depth_only=depth_only), "pose_ports_mismatch")
                source_data = agent.decode(
                    trace.read(folder / "pose-source.json", trace.MAX_FRAME), "source"
                )
                regenerated = robot_pose.reference(
                    kx, scene, folder, source_data, job["reference"], depth_only=depth_only
                )
                same(regenerated, job["reference"], "pose_reference_mismatch")
                if not (folder / "reference.json").is_file():
                    raise trace.Invalid("missing_reference")
            elif task == "depthpath":
                same(pairs, robot_pose.ports(scene, depth_only=True), "path_ports_mismatch")
                robot_path.validate(job.get("reference"), scene)
                if not (folder / "reference.json").is_file() or (folder / "pose-source.json").exists():
                    raise trace.Invalid("invalid_path_source")
            elif task in ("arrange", "guard"):
                import robot_arrange

                robot_arrange.validate_scene(scene, task)
                if not (folder / "reference.json").is_file() or (folder / "pose-source.json").exists():
                    raise trace.Invalid("invalid_arrange_source")
            elif task == "guide":
                same(pairs, robot_port.fixture_ports(scene), "fixture_ports_mismatch")
            elif pairs is not None:
                same(pairs, robot_port.ports(scene), "ports_mismatch")
            if (folder / "reference.json").exists():
                ref = agent.decode((folder / "reference.json").read_bytes(), "reference")
                same(ref, job.get("reference"), "reference_mismatch")

            final, code = simulate(kx, folder, source, settings)
            if final.get("ok") is not True or final.get("tick") != proof["tick"]:
                raise trace.Mismatch("invalid_audit")
            goal = final["goal"]
            success = code == 0 and goal["success"] is True and goal["held"] >= goal["hold"]
            actual = dict(
                v=1,
                success=success,
                phase="complete" if success else "verify",
                error=None if success else "goal_not_held",
                hide_scene_name=True,
                **settings,
                replay_identical=True,
                goal=goal,
                passed=final.get("passed", 0),
                checkpoints=final.get("checkpoints", []),
            )
            for k in (
                "actions",
                "scans",
                "tick",
                "actions_sha256",
                "observations_sha256",
                "input_sha256",
            ):
                actual[k] = proof[k]
            for k in ("safety", "touch_pairs", "contact_impulses", "loads", "score"):
                if k in final:
                    actual[k] = final[k]
            saved.pop("directory", None)
            same(saved, actual, "round_summary_mismatch")
            row = grade(index, job, scene, folder, actual)
            if task in robot_pose.TASKS:
                robot_pose.check_source(
                    row, source_data, folder, kx, folder, scene, job["reference"], depth_only=depth_only
                )
            if task == "depthpath":
                events = [
                    agent.decode(line, "event")
                    for line in (folder / "policy.stderr").read_bytes().splitlines()
                ]
                robot_path.audit(row, folder, kx, scene, job, events)
            if task in ("arrange", "guard"):
                import robot_arrange

                events = [agent.decode(raw, "event") for raw in (folder / "policy.stderr").read_bytes().splitlines()]
                robot_arrange.grade(row, kx, folder, events)
            if task == "guide":
                import fixture_audit

                fixture_audit.grade(row, kx, folder)
            if task == "seat":
                import landing_audit

                landing_audit.grade(row, kx, folder)
            if index < len(rounds) and (
                row["success"] or row["stop"] or row["error"] == "timing_mismatch"
            ):
                raise trace.Mismatch("round_after_stop")
            rows.append(row)
        expected = dict(v=1, success=rows[-1]["success"], attempts=len(rows), rounds=rows)
        if parent_sha256 is not None:
            expected["parent_sha256"] = parent_sha256
        same(expected, summary, "session_summary_mismatch")
        if collect in ("depth", "depth_record"):
            if (
                not rows[-1]["success"]
                or rows[-1]["method"] not in ("geometry", "sequence")
                or job.get("view") in robot_pose.VIEWS
            ):
                raise trace.Invalid("expected_successful_depth_session")
            if rows[-1].get("motion_fit", {}).get("historical"):
                raise trace.Invalid("missing_motion_samples")
            import depth_memory

            events = [
                agent.decode(line, "event")
                for line in (folder / "policy.stderr").read_bytes().splitlines()
            ]
            with (folder / "input.jsonl").open("rb") as stream:
                experience = depth_memory.collect(job, events, stream)
            if collect == "depth_record":
                if len(rows) != 1:
                    raise trace.Invalid("expected_single_depth_round")
                return experience, depth_record(folder, summary, saved)
        elif collect:
            if not rows[-1]["success"] or rows[-1]["method"] != "learn_reach":
                raise trace.Invalid("expected_successful_reach")
            # Extract samples only from the verified private copy.
            events = [
                agent.decode(line, "event")
                for line in (folder / "policy.stderr").read_bytes().splitlines()
            ]
            experience = next(e["samples"] for e in events if e["event"] == "experience")
    if collect:
        return experience
    return dict(
        ok=True,
        success=expected["success"],
        attempts=len(rows),
        actions=sum(r["actions"] for r in rows),
        decisions_identical=True,
        replay_identical=True,
        audit_identical=True,
        **({"demonstration_identical": True} if demonstration is not None else {}),
        **({"experience_identical": True} if origin is not None else {}),
        **({"parent_identical": True} if origin is not None and parent_sha256 is not None else {}),
    )


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("session", type=Path)
    parser.add_argument("--demonstration", type=Path, help="Recreate both images of each arrangement example")
    parser.add_argument("--kx", type=Path, default=Path("./build/kx"))
    parser.add_argument(
        "--learn-from", type=Path, help="Also verify and re-extract the experience from its source"
    )
    args = parser.parse_args()
    try:
        proof = verify(
            args.session, args.kx.resolve(strict=True),
            parent=args.learn_from, demonstration=args.demonstration,
        )
        print(json.dumps(proof))
        return 0
    except trace.Mismatch as exc:
        print(json.dumps(dict(ok=False, error=str(exc))))
        return 3
    except (trace.Invalid, agent.Failure) as exc:
        print(json.dumps(dict(ok=False, error=str(exc))))
    except (
        OSError,
        TypeError,
        ValueError,
        KeyError,
        IndexError,
        AttributeError,
        ArithmeticError,
        RecursionError,
        subprocess.SubprocessError,
        RuntimeError,
    ):
        print(json.dumps(dict(ok=False, error="invalid_recording_or_runtime")))
    return 2


if __name__ == "__main__":
    sys.exit(main())
