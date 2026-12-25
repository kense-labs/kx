"""Mount ballast on the simulated rover, park by front range and verify an exact replay."""
import argparse
import json
import math
from pathlib import Path
import subprocess
import tempfile


def loaded_rover(model, mass, front_range):
    bodies = {b["id"]: b for b in model["bodies"]}
    sensor = next(r for r in model["rays"] if r["id"] == "front")
    if front_range is not None:
        sensor["range"] = front_range  # Optional fault injection, in metres.
    wall = bodies["wall"]
    ray_z = bodies[sensor["link"]]["pos"][2] + sensor["start"][2]
    target = (ray_z - bodies["base"]["pos"][2] + model["goal"]["point"][2]
              - wall["pos"][2] - wall["half"][2])
    half = [0.22, 0.10, 0.15]
    pos = bodies["base"]["pos"].copy()
    pos[1] += bodies["base"]["half"][1] + 0.02 + half[1]
    # Conservative sphere AABBs are sufficient for this axis-aligned initial pose.
    for b in bodies.values():
        extents = b.get("half") or [b["radius"]] * 3
        if all(abs(x - y) <= a + h for x, y, a, h in zip(pos, b["pos"], half, extents)):
            raise ValueError("ballast overlaps " + b["id"])
    model["bodies"].append(dict(id="ballast", dynamic=True, pos=pos, half=half,
                                density=mass / (8 * math.prod(half)), rgb=[84, 106, 234]))
    model["drives"].append(dict(id="ballast_mount", type="weld", a="base", b="ballast"))
    return target


def park(cli, model, out, target):
    speed = 0.0
    missed = longest = 0
    settling = False
    with subprocess.Popen([*cli, "run", model, "--record", out / "actions.jsonl", "--require-success"],
                          stdin=subprocess.PIPE, stdout=subprocess.PIPE) as proc, \
            (out / "observations.jsonl").open("wb") as log:
        try:
            for _ in range(400):
                line = proc.stdout.readline()
                if not line:
                    raise RuntimeError("missing simulator response")
                log.write(line)
                state = json.loads(line)
                if not state["ok"]:
                    raise RuntimeError(state["error"])
                front = state["rays"]["front"]
                if state["bodies"]["ballast"]["contacts"]:
                    raise RuntimeError("ballast made contact")
                if settling:
                    break
                ticks = 6
                if front["hit"] != "wall":
                    # A miss is not a large distance. Brake immediately and allow
                    # the pitch of the loaded chassis to settle for up to 0.5 s.
                    speed = 0.0
                    missed += ticks
                    longest = max(longest, missed)
                    if missed > state["hz"] / 2:
                        raise RuntimeError("front sensor lost the wall for 0.5 s")
                else:
                    missed = 0
                    error = front["distance"] - target
                    if error < 0.25:
                        ticks = 3
                    desired = 0.0 if abs(error) < 0.005 else max(-0.5, min(4.0, 5.0 * error))
                    change = 3.0 * ticks / state["hz"]
                    speed = max(speed - change, min(speed + change, desired))
                    if (speed == 0 and abs(error) < 0.005 and state["goal"]["success"]
                            and abs(state["bodies"]["base"]["v"][2]) < 0.001):
                        ticks, settling = state["hz"], True
                action = {"op": "step", "ticks": ticks, "set": {"left": speed, "right": speed}}
                proc.stdin.write((json.dumps(action) + "\n").encode())
                proc.stdin.flush()
            else:
                raise RuntimeError("feedback budget exhausted")
        finally:
            proc.stdin.close()
        if proc.wait(timeout=5):
            raise RuntimeError("goal not completed")
    return state, longest


def run(args, out):
    cli = [args.kx, "robot"]
    original = subprocess.check_output([*cli, "describe", "rover"])
    (out / "base.json").write_bytes(original)
    spec = json.loads(original)
    target = loaded_rover(spec, args.mass_kg, args.front_range)
    model = out / "heavy.json"
    model.write_text(json.dumps(spec, indent=2, allow_nan=False) + "\n")
    subprocess.run([*cli, "describe", model], stdout=subprocess.DEVNULL, check=True)
    baseline = out / "baseline-actions.jsonl"
    with (out / "baseline.jsonl").open("wb") as f:
        subprocess.run([*cli, "demo", "rover", "--record", baseline, "--require-success"], stdout=f, check=True)
    control = subprocess.run([*cli, "run", model, "--script", baseline], stdout=subprocess.PIPE, check=True)
    (out / "heavy-baseline.jsonl").write_bytes(control.stdout)
    initial_error = json.loads(control.stdout.splitlines()[-1])["goal"]["distance"]
    state, missed = park(cli, model, out, target)
    replay = [*cli, "run", model, "--script", out / "actions.jsonl", "--require-success"]
    if args.capture:
        replay.extend(["--capture", out / "end.png"])
    tape = subprocess.check_output(replay)
    (out / "replay.jsonl").write_bytes(tape)
    if tape != (out / "observations.jsonl").read_bytes():
        raise RuntimeError("replay observations differ")
    goal, front = state["goal"], state["rays"]["front"]
    speed = math.hypot(*state["bodies"]["base"]["v"])
    if not (goal["success"] and goal["held"] >= goal["hold"] and speed <= 0.002
            and front["hit"] == "wall" and abs(front["distance"] - target) <= 0.01
            and goal["distance"] <= min(goal["radius"], args.max_error)):
        raise RuntimeError("final hold, range, speed or position outside tolerance")
    return dict(directory=str(out), mass_kg=state["bodies"]["ballast"]["mass"],
                baseline_error_m=initial_error, position_error_m=goal["distance"], speed_mps=speed,
                front_m=front["distance"], target_m=target, longest_loss_ticks=missed,
                completed_at=goal["completed_at"], held=goal["held"], tick=state["tick"], exact_replay=True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--kx", default="./build/kx")
    parser.add_argument("--out", type=Path, help="New directory, defaults to build/park.*")
    parser.add_argument("--mass-kg", type=float, default=17.16)
    parser.add_argument("--front-range", type=float, help="Override range in metres to test sensor loss")
    parser.add_argument("--max-error", type=float, default=0.02, help="Final position tolerance in metres")
    parser.add_argument("--capture", action="store_true", help="Save the replay's final GPU frame")
    args = parser.parse_args()
    for name in ("mass_kg", "front_range", "max_error"):
        value = getattr(args, name)
        if value is not None and (not math.isfinite(value) or value <= 0):
            parser.error(f"--{name.replace('_', '-')} must be a finite positive number")
    try:
        if args.out:
            args.out.mkdir(parents=True, exist_ok=False)
        else:
            Path("build").mkdir(exist_ok=True)
            args.out = Path(tempfile.mkdtemp(prefix="park.", dir="build"))
        summary = run(args, args.out)
        (args.out / "summary.json").write_text(json.dumps(summary, indent=2) + "\n")
    except (OSError, ValueError, RuntimeError, subprocess.SubprocessError) as exc:
        parser.exit(1, f"park failed ({args.out}): {exc}\n")
    print(json.dumps(summary))
