"""Run a sensor-only instruction on a KX sorting table or conveyor."""

import argparse
import hashlib
import json
from pathlib import Path
import random
import subprocess
import sys
import tempfile

ROBOT = Path(__file__).resolve().parents[1] / "sim" / "robot"
sys.path.insert(0, str(ROBOT / "examples"))
import belt_cell
import identify
import instructions
import panel_policy
import route

TABLE_MODES = ("watch", "full", "plan", "direct", "hover")
BELT_MODES = ("intercept", "late")


def episode(
    kind,
    task,
    out,
    *,
    kx="./build/kx",
    seed=0,
    rig=0,
    post="fixed",
    mode=None,
    load=None,
    speed=None,
    spacing=None,
    noise_mm=5,
    dropout=0.1,
    discover=False,
    wiring=0,
    depth=False,
    variant=0,
    paint=0,
    lesson=None,
    expect=None,
):
    raw_lesson = None
    if lesson is not None:
        import lesson as teaching

        raw_lesson, content = teaching.load(lesson, task)
        program = teaching.program(content)
        depth = True
    else:
        if expect is not None:
            raise ValueError("An independent teaching objective needs --lesson")
        program = instructions.compile_task(task)
    # Only the evaluator builds checkpoints. The policy sees its own inferred plan.
    desired = program if expect is None else instructions.spatial(instructions.compile_task(expect))
    if not (0 <= variant <= 2147483647 and 0 <= paint <= 2147483647):
        raise ValueError("Invalid workshop variant or paint")
    if variant or paint:
        depth = True
    if depth:
        if kind not in route.TABLES:
            raise ValueError("Depth tasks need a table")
        instructions.spatial(program)
        discover = True
    if (
        not 0 <= seed <= 2147483647
        or not 0 <= rig <= 2147483647
        or not 0 <= noise_mm <= 1000
        or not 0 <= dropout <= 1
    ):
        raise ValueError("Check the seed, rig, noise and dropout bounds")
    loaded = None
    if load is not None and kind in route.TABLES:
        loaded = panel_policy.load_calibration(load)
        if "types" in loaded[1]:
            discover = True
    if kind in route.TABLES and kind not in route.KINDS and load is None:
        discover = True
    if discover and mode not in (None, "watch" if kind != "belt_cell" else "intercept"):
        raise ValueError("Use discovery with the default control mode")
    if not 0 <= wiring <= 7 or wiring and (not discover or kind == "belt_cell"):
        raise ValueError("Wiring masks 1 to 7 apply to tables using --discover")
    prior = None
    learned = None
    if kind == "belt_cell":
        mode = mode or "intercept"
        if program[0]["op"] != "sort":
            raise ValueError("Use one sort instruction on belt_cell")
        if load is not None or rig or post != "fixed" or mode not in BELT_MODES:
            raise ValueError("Use intercept or late without a table rig, calibration or post")
        part = program[0]["part"]
        scene = belt_cell.machine(part, seed, speed, spacing)
        record = dict(
            machine=kind, task=task, program=program, mode=mode, speed=speed, spacing=spacing
        )
        data = None
    else:
        mode = mode or "watch"
        if (
            kind not in route.TABLES
            or mode not in TABLE_MODES
            or speed is not None
            or spacing is not None
        ):
            raise ValueError("Check table type and mode. Speed and spacing only apply to belt_cell")
        if depth:
            import workshop

            scene = workshop.machine(kind, seed, desired, rig, post, variant)
            if paint:
                palette = random.Random(paint)
                for body in scene["bodies"]:
                    body["rgb"] = [palette.randrange(32, 245) for _ in range(3)]
        else:
            scene = route.machine(kind, seed, program, rig, post)
        if discover:
            data = None
            record = dict(machine=kind, rig=rig, post=post, task=task, program=program, mode=mode)
            if load is not None:
                prior, memory = loaded
                identify.check_experience(memory)
                record["prior_sha256"] = hashlib.sha256(prior).hexdigest()
            if depth:
                record.update(depth=True, variant=variant, paint=paint)
                if raw_lesson is not None:
                    record["lesson_sha256"] = hashlib.sha256(raw_lesson).hexdigest()
                    if expect is not None:
                        record.update(expect=expect, scoring_program=desired)
            if wiring:
                record["wiring"] = wiring
                for i, d in enumerate(scene["drives"]):
                    if wiring & (1 << i):
                        d["axis"] = [-x for x in d["axis"]]
                        d["low"], d["high"] = -d["high"], -d["low"]
        else:
            if load is None:
                if rig:
                    raise ValueError("Use --load with calibration from the selected rig")
                load = ROBOT / "calibrations" / (kind + ".json")
            data, memory = loaded or panel_policy.load_calibration(load)
            axes = {
                d["id"]: dict(type=d["type"], min=d["low"], max=d["high"])
                for d in sorted(scene["drives"], key=lambda d: d["id"])
                if d["id"] != "tap"
            }
            panel_policy.Calibration(axes, memory)
            if memory["samples"] < 6:
                raise ValueError("Need a trained two-axis model")
            record = dict(
                machine=kind,
                rig=rig,
                post=post,
                task=task,
                program=program,
                mode=mode,
                calibration_sha256=hashlib.sha256(data).hexdigest(),
            )
    if discover:
        record["discover"] = True
        # The scene generator alone knows the mechanism and motor wiring.
        # Keep the same shuffle for paired trials with a different rig.
        rng = random.Random(seed ^ 0x35ACC)
        labels = [f"j{i}" for i in range(len(scene["drives"]))]
        rng.shuffle(labels)
        for drive, label in zip(scene["drives"], labels):
            drive["id"] = label
        scene["drives"].sort(key=lambda d: d["id"])
        scene["rays"][0]["id"] = "cam"
    with tempfile.TemporaryDirectory() as tmp:
        model = Path(tmp) / "scene.json"
        model.write_text(json.dumps(scene, indent=2))
        calibration = Path(tmp) / "calibration.json"
        if discover:
            policy = [ROBOT / "examples/work_policy.py", json.dumps(program, separators=(",", ":"))]
            if depth:
                policy.append("--depth")
            if kind != "belt_cell":
                dest = Path(tmp) / "experience.json"
                policy.extend(["--save", dest])
                if prior is not None:
                    source = Path(tmp) / "prior.json"
                    source.write_bytes(prior)
                    policy.extend(["--load", source])
        elif data is None:
            policy = [ROBOT / "examples/belt_policy.py", part]
            if mode == "late":
                policy.append("--no-velocity")
        else:
            calibration.write_bytes(data)
            policy = [
                ROBOT / "examples/route_policy.py",
                json.dumps(program, separators=(",", ":")),
                "--load",
                calibration,
                "--mode",
                mode,
            ]
        command = [
            sys.executable,
            Path(__file__).with_name("robot_agent.py"),
            model,
            "--kx",
            kx,
            "--out",
            out,
            "--hide-scene-name",
            "--seed",
            str(seed),
            "--noise-mm",
            str(noise_mm),
            "--dropout",
            str(dropout),
            "--",
            sys.executable,
            *policy,
        ]
        run = subprocess.run(command, stdout=subprocess.PIPE, timeout=90)
        report = json.loads(run.stdout)
        if run.returncode not in (0, 3):
            raise ValueError(report["error"])
        if discover and kind != "belt_cell" and report["success"]:
            if dest.is_file():
                learned, _ = identify.read_experience(dest)
            if prior is not None and source.read_bytes() != prior:
                raise ValueError("Prior was modified")
        if data is not None and calibration.read_bytes() != data:
            raise ValueError("Frozen calibration changed")
    if raw_lesson is not None:
        (out / "lesson.json").write_bytes(raw_lesson)
    if data is not None:
        (out / "calibration.json").write_bytes(data)
    # A successful physical replay can coincide with a failed visual
    # confirmation. Preserve the independent score and expose both outcomes.
    stop = None
    events = []
    if report["replay_identical"]:
        for line in (out / "policy.stderr").read_bytes().splitlines():
            event = json.loads(line)
            events.append(event)
            if event.get("event") == "stop":
                stop = event["reason"]
            elif "stop" in event:
                stop = event["stop"]
    report["policy_stop"] = stop
    if discover and kind != "belt_cell":
        if prior is not None:
            (out / "prior.json").write_bytes(prior)
        if report["success"] and not stop:
            if learned is None:
                raise ValueError("Missing experience after successful identification")
            (out / "experience.json").write_bytes(learned)
            report["experience_sha256"] = hashlib.sha256(learned).hexdigest()
        ready = next((e["tick"] for e in events if e["event"] == "ready"), None)
        report["identification"] = dict(
            ready_at=ready,
            reused=ready is not None and any(e["event"] == "reuse" for e in events),
            discarded=any(e["event"] == "discard" for e in events),
            validation_m=[e["error"] for e in events if e["event"] == "validate"],
        )
    (out / "summary.json").write_text(json.dumps(report, separators=(",", ":")) + "\n")
    (out / "task.json").write_text(json.dumps(record, indent=2, ensure_ascii=False) + "\n")
    return dict(report, **record)


def main():
    cli = argparse.ArgumentParser(description=__doc__)
    cli.add_argument("kind", choices=(*route.TABLES, "belt_cell"))
    cli.add_argument("task", help="Chinese, English or a JSON action array")
    cli.add_argument("--out", required=True, type=Path)
    cli.add_argument("--kx", default="./build/kx")
    cli.add_argument(
        "--discover",
        action="store_true",
        help="Probe an unnamed machine using only sensors and the instruction",
    )
    cli.add_argument("--seed", type=int, default=0)
    cli.add_argument(
        "--wiring",
        type=int,
        default=0,
        help="Reverse selected motor polarities before shuffling, bit mask 0 to 7",
    )
    cli.add_argument(
        "--depth",
        action="store_true",
        help="Discover a colourless table from ranges only. Use spatial instructions",
    )
    cli.add_argument(
        "--variant",
        type=int,
        default=0,
        help="Workshop geometry seed. Positive values enable --depth",
    )
    cli.add_argument(
        "--paint",
        type=int,
        default=0,
        help="Repaint all bodies independently of geometry. Positive values enable --depth",
    )
    cli.add_argument("--lesson", type=Path, help="Execute a named skill inferred by robot_teach.py")
    cli.add_argument("--expect", help="Independent scoring instruction. Only the evaluator sees it")
    cli.add_argument("--rig", type=int, default=0)
    cli.add_argument("--post", choices=route.POSTS, default="fixed")
    cli.add_argument(
        "--mode",
        choices=TABLE_MODES + BELT_MODES,
        help="Tables default to watch. Conveyors default to intercept. "
        "Use plan for a single pre-push check or late to omit speed prediction.",
    )
    cli.add_argument("--speed", type=float, help="Conveyor simulation speed in m/s, 0.40 to 0.78")
    cli.add_argument("--spacing", type=float, help="Initial centre spacing in m, 0.88 to 1.08")
    cli.add_argument(
        "--load",
        type=Path,
        help="Experience from discovery (auto-detected) or a frozen table calibration",
    )
    cli.add_argument("--noise-mm", type=float, default=5)
    cli.add_argument("--dropout", type=float, default=0.1)
    try:
        report = episode(**vars(cli.parse_args()))
    except (OSError, ValueError, subprocess.TimeoutExpired) as exc:
        print(json.dumps(dict(success=False, error=str(exc))))
        return 2
    print(json.dumps(report, ensure_ascii=False))
    return 0 if report["success"] else 3


if __name__ == "__main__":
    sys.exit(main())
