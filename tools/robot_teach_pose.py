"""Teach a six-axis depth task from a physical KX step tape, or verify a saved task."""

import hashlib
import math
import subprocess
import sys
from pathlib import Path
from tempfile import TemporaryDirectory

sys.dont_write_bytecode = True
import robot_agent as agent
import robot_decisions as trace
import robot_pose as pose
from motion_policy import encode

MODEL_LIMIT = 262144
HOLD = 60
TASK = {
    "radius": 0.03,
    "angle_tolerance": 0.08,
    "max_speed": 0.05,
    "max_angular_speed": 0.10,
    "hold": HOLD,
}


def sha(raw):
    return hashlib.sha256(raw).hexdigest()


def line(item):
    return (encode(item) + "\n").encode()


def run(kx, model, tape, steps, *, held=False):
    command = [kx, "robot", "run", model, "--script", tape]
    if held:
        command.append("--require-held")
    result = subprocess.run(command, check=False, capture_output=True, timeout=30)
    if result.returncode not in ((0, 3) if held else (0,)):
        raise ValueError("rejected_demonstration")
    rows = result.stdout.splitlines()
    if len(rows) != 1 + len(steps):
        raise ValueError("incomplete_simulation")
    tick = 0
    for i, raw in enumerate(rows):
        if i:
            tick += steps[i - 1]["ticks"]
        frame = agent.decode(raw, "simulation")
        if frame.get("ok") is not True or frame["tick"] != tick or frame["hz"] != 120:
            raise ValueError("invalid_simulation")
        if i == 0:
            initial = frame["bodies"]
    if held:
        grade = frame["goal"]
        if result.returncode or grade["success"] is not True or grade["held"] < HOLD:
            raise ValueError("final_hold_not_met")
    return initial, frame, sha(result.stdout)


def capture(kx, task, tape, commands, tick, temp):
    """Append scans to the exact input tape without advancing the clock."""
    script = temp / "expose.jsonl"
    scans = b"".join(line(pose.scan(view, depth_only=True)) for view in pose.VIEWS)
    script.write_bytes(tape + b"\n" + scans)
    p = subprocess.run(
        [kx, "robot", "run", task, "--script", script, "--sensors-only"],
        check=False,
        capture_output=True,
        timeout=30,
    )
    frames = p.stdout.splitlines()
    if p.returncode or len(frames) != commands + 4:
        raise ValueError("capture_failed")
    views = {}
    for view, raw in zip(pose.VIEWS, frames[-3:]):
        frame = agent.decode(raw, "scan")
        if frame["tick"] != tick or frame["ok"] is not True:
            raise ValueError("invalid_exposure")
        views[view] = frame["scan"]
    return pose.validate(views, depth_only=True)


def build(kx, original, tape, tool, temp):
    model, script = temp / "original-model.json", temp / "show.jsonl"
    model.write_bytes(original)
    script.write_bytes(tape)
    described = subprocess.run(
        [kx, "robot", "describe", model], check=False, capture_output=True, timeout=20
    )
    if described.returncode:
        raise ValueError("invalid_model")
    scene = agent.decode(described.stdout, "model")
    if "checkpoints" in scene or "score" in scene:
        raise ValueError("conflicting_task")
    steps = pose.demo(tape)
    if sum(s["ticks"] for s in steps) < HOLD:
        raise ValueError("demonstration_too_short")
    start, end, simulation_hash = run(kx, model, script, steps)
    if "v" not in end["bodies"].get(tool, {}):
        raise ValueError("need_dynamic_tool")
    body = end["bodies"][tool]
    if (
        math.hypot(*body["v"]) > TASK["max_speed"]
        or math.hypot(*body["omega"]) > TASK["max_angular_speed"]
    ):
        raise ValueError("tool_still_moving")
    scene["goal"] = dict(link=tool, point=body["p"], quat=body["q"], **TASK)
    pose.ports(scene, depth_only=True)
    task = temp / "model.json"
    model_data = line(scene)
    if len(model_data) > MODEL_LIMIT:
        raise ValueError("task_too_large")
    task.write_bytes(model_data)

    # Reuse the unmodified tape, starting at tick zero. The final condition must
    # hold over the actual last 60 ticks. Do not append settling time.
    initial, replay, replay_hash = run(kx, task, script, steps, held=True)
    if initial != start or replay["bodies"] != end["bodies"]:
        raise ValueError("demonstration_diverged")
    idle = [{"op": "step", "ticks": s["ticks"]} for s in steps]
    rest = temp / "idle.jsonl"
    rest.write_bytes(b"".join(map(line, idle)))
    _, control, _ = run(kx, task, rest, idle)
    views = capture(kx, task, tape, len(steps), end["tick"], temp)
    if any(sum(d is not None for d in view["distances"]) < 24 for view in views.values()):
        raise ValueError("empty_depth_reference")
    files = {
        "original-model.json": original,
        "show.jsonl": tape,
        "model.json": model_data,
        "reference.json": line(views),
    }
    source = {
        "v": 1,
        "tool": tool,
        "tick": end["tick"],
        "commands": len(steps),
        "held": replay["goal"]["held"],
        "speed": math.hypot(*body["v"]),
        "angular_speed": math.hypot(*body["omega"]),
        "idle_success": control["goal"]["held"] >= HOLD,
        "simulation_sha256": simulation_hash,
        "audit_sha256": replay_hash,
        "sha256": {name: sha(data) for name, data in files.items()},
    }
    files["source.json"] = line(source)
    return files, source


def main():
    parser = agent.Parser(description=__doc__)
    parser.add_argument(
        "model", nargs="?", type=Path, help="Custom KX model JSON, with or without a goal"
    )
    parser.add_argument("--script", type=Path, help="JSONL step demonstration")
    parser.add_argument("--tool", help="Dynamic end-effector body ID")
    parser.add_argument("--out", type=Path, help="New directory for the task and provenance")
    parser.add_argument("--verify", type=Path, help="Rebuild a previously taught task and compare bytes")
    parser.add_argument("--kx", type=Path, default=Path("./build/kx"))
    args = parser.parse_args()
    create = args.model, args.script, args.tool, args.out
    if (args.verify and any(create)) or (not args.verify and not all(create)):
        parser.error("supply MODEL --script TAPE --tool BODY --out NEW_DIR or --verify DIR")
    try:
        if args.verify:
            folder = args.verify
            if folder.is_symlink() or not folder.is_dir():
                raise ValueError("invalid_task_directory")
            data = trace.read(folder / "source.json", trace.MAX_MODEL)
            tool = agent.decode(data, "source")["tool"]
            model, script = folder / "original-model.json", folder / "show.jsonl"
        else:
            if args.out.exists() or args.out.is_symlink():
                raise ValueError("output_exists")
            model, script, tool, _ = create
        with TemporaryDirectory() as temp:
            files, source = build(
                args.kx.resolve(strict=True),
                trace.read(model, MODEL_LIMIT),
                trace.read(script, trace.MAX_MODEL),
                tool,
                Path(temp),
            )
        if args.verify:
            for name, expected in files.items():
                if trace.read(folder / name, trace.MAX_FRAME) != expected:
                    raise trace.Mismatch("different_" + name)
        else:
            args.out.mkdir(mode=0o700)
            for name, content in files.items():
                with (args.out / name).open("xb") as stream:
                    stream.write(content)
        print(encode(dict(ok=True, verified=bool(args.verify), **source)))
        return 0
    except trace.Mismatch as exc:
        print(encode({"ok": False, "error": str(exc)}))
        return 3
    except (
        agent.Failure,
        trace.Invalid,
        OSError,
        subprocess.TimeoutExpired,
        ValueError,
        TypeError,
        KeyError,
        AttributeError,
        IndexError,
        ArithmeticError,
        RecursionError,
    ) as exc:
        print(encode({"ok": False, "error": str(exc)}))
        return 2


if __name__ == "__main__":
    sys.exit(main())
