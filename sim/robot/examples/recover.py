"""Compare constant thrust and attitude feedback in the local KX drone simulation."""
import argparse
import json
import math
from pathlib import Path
import subprocess
import tempfile


# World impulses in N s. The optional application point is in frame-local metres.
IMPULSES = [
    dict(tick=300, link="frame", impulse=[0.40, 0, -0.24]),
    dict(tick=780, link="frame", impulse=[-0.40, -0.42, 0.20], point=[-0.12, 0, 0.06]),
    dict(tick=1260, link="frame", impulse=[0.25, 0.45, 0.43], point=[0, -0.045, 0]),
]
INTERVAL = 4  # 30 Hz observations in the 120 Hz world
END = 1740


def axes(q):
    """Columns of the body-to-world rotation, with the local thrust along +Y."""
    x, y, z, w = q
    return ((1 - 2*(y*y + z*z), 2*(x*y + z*w), 2*(x*z - y*w)),
            (2*(x*y - z*w), 1 - 2*(x*x + z*z), 2*(y*z + x*w)),
            (2*(x*z + y*w), 2*(y*z - x*w), 1 - 2*(x*x + y*y)))


def dot(a, b):
    return sum(x * y for x, y in zip(a, b))


def tilt(body):
    return math.degrees(math.acos(max(-1, min(1, axes(body["q"])[1][1]))))


def feedback(body, goal, anchors, gravity, limit):
    """Compute the four thrusts from the current observation and model geometry."""
    x, up, z = axes(body["q"])
    dx, dy, dz = (target - current for target, current in zip(goal, body["p"]))
    vx, vy, vz = body["v"]
    # Desired world acceleration, including weight compensation.
    demand = (5*dx - 3.6*vx, gravity + 9*dy - 5*vy, 5*dz - 3.6*vz)
    magnitude = max(1e-8, math.hypot(*demand))
    direction = [a / magnitude for a in demand]
    # In the body frame, +Y cross the requested direction gives [z, 0, -x].
    # The four parallel forces can correct tilt around X and Z only.
    ix, _, iz = body["inertia"]["diagonal"]
    tx = ix * (155 * dot(z, direction) - 21 * dot(x, body["omega"]))
    tz = iz * (-155 * dot(x, direction) - 21 * dot(z, body["omega"]))
    average = body["mass"] * demand[1] / (4 * max(0.6, up[1]))
    average = min(limit, max(0, average))
    # Each offset contributes (-z * F, 0, x * F). The symmetric layout
    # makes the two torque distributions orthogonal and their sums zero.
    xx = sum(a[0]**2 for a in anchors.values())
    zz = sum(a[2]**2 for a in anchors.values())
    deviations = {key: tz * a[0] / xx - tx * a[2] / zz for key, a in anchors.items()}
    peak = max(abs(f) for f in deviations.values())
    # Scale both torques together to preserve collective thrust at a motor limit.
    scale = min(1, min(average, limit - average) / max(1e-8, peak))
    return {key: round(average + scale * df, 6) for key, df in deviations.items()}


def fly(cli, model, spec, out, controlled):
    label = "feedback" if controlled else "fixed"
    tape = out / (label + ".jsonl")
    anchors = {d["id"]: d["anchor"] for d in spec["drives"]}
    gravity = -spec.get("gravity", -9.81)
    samples = []
    with (out / (label + "-observations.jsonl")).open("wb") as log, subprocess.Popen(
            [*cli, "run", model, "--record", tape, "--require-success"],
            stdin=subprocess.PIPE, stdout=subprocess.PIPE) as proc:
        try:
            # Both runs use the same two one-second takeoff commands. From
            # tick 240 the fixed run holds mg/4, the other uses feedback.
            for tick in (0, 120, *range(240, END + 1, INTERVAL)):
                line = proc.stdout.readline()
                log.write(line)
                state = json.loads(line)
                if not state["ok"]:
                    raise RuntimeError(state["error"])
                if state["tick"] != tick:
                    raise RuntimeError(f"Expected tick {tick}, received {state['tick']}")
                samples.append(state)
                if tick == END:
                    break
                body = state["bodies"]["frame"]
                target = state["goal"]["point"]
                if tick == 0:
                    rise = target[1] - body["p"][1]
                    limit = min(d["max"] for d in state["drives"].values())
                if tick < 240 or not controlled:
                    accel = {0: rise, 120: -rise}.get(tick, 0)
                    motors = dict.fromkeys(anchors, round(body["mass"] * (gravity + accel) / 4, 6))
                else:
                    motors = feedback(body, target, anchors, gravity, limit)
                action = dict(op="step", ticks=120 if tick < 240 else INTERVAL, set=motors)
                proc.stdin.write(json.dumps(action).encode() + b"\n")
                proc.stdin.flush()
        finally:
            proc.stdin.close()
        status = proc.wait(timeout=5)
    if status not in (0, 3):
        raise RuntimeError(f"{label} simulation exited with {status}")
    return samples


def response(samples, event, end):
    window = [s for s in samples if event["tick"] < s["tick"] <= end]
    bodies = [s["bodies"]["frame"] for s in window]
    goal = window[-1]["goal"]
    # The goal latch survives a subsequent departure. Measure the uninterrupted
    # hold leading into this window's end, including its full required duration.
    held = goal["held"]
    tail = math.ceil(goal["hold"] / INTERVAL)
    stable = (window[0]["goal"]["held"] == 0 and held >= goal["hold"]
              and not any(b["contacts"] for b in bodies)
              and all(tilt(b) < 1 and math.hypot(*b["omega"]) < 0.03
                      for b in bodies[-tail:]))
    return dict(tick=event["tick"], peak_distance_m=max(s["goal"]["distance"] for s in window),
                peak_height_error_m=max(abs(b["p"][1] - goal["point"][1]) for b in bodies),
                peak_tilt_deg=max(tilt(b) for b in bodies), held=held, recovered=stable,
                recovery_ticks=end - held + goal["hold"] - event["tick"] if stable else None)


def experiment(cli, out, capture, reverse):
    base = subprocess.check_output([*cli, "describe", "drone"], timeout=10)
    (out / "calm.json").write_bytes(base)
    spec = json.loads(base)
    spec["impulses"] = [dict(event) for event in IMPULSES]
    if reverse:
        for event in spec["impulses"]:
            for field in ("impulse", "point"):
                if field in event:
                    x, y, z = event[field]
                    event[field] = [-x, y, -z]
    model = out / "model.json"
    model.write_text(json.dumps(spec, indent=2) + "\n")
    fixed = fly(cli, model, spec, out, False)
    active = fly(cli, model, spec, out, True)
    # Verify that the same fixed commands hover successfully without impulses.
    calm = subprocess.check_output([*cli, "run", out / "calm.json", "--script", out / "fixed.jsonl",
                                    "--require-success"], timeout=10)
    (out / "calm-observations.jsonl").write_bytes(calm)
    calm_goal = json.loads(calm.splitlines()[-1])["goal"]
    replay_args = [*cli, "run", model, "--script", out / "feedback.jsonl"]
    if capture:
        replay_args.extend(["--capture", out / "finish.png"])
    replay = subprocess.check_output(replay_args, timeout=30)
    (out / "replay.jsonl").write_bytes(replay)
    same = replay == (out / "feedback-observations.jsonl").read_bytes()
    events = spec["impulses"]
    ends = [e["tick"] for e in events[1:]] + [END]
    responses = [response(active, event, end) for event, end in zip(events, ends)]
    fixed_goal, final = fixed[-1]["goal"], active[-1]["goal"]
    passed = (calm_goal["held"] >= calm_goal["hold"] and not fixed_goal["success"]
              and active[-1]["impulses_applied"] == fixed[-1]["impulses_applied"] == len(events)
              and final["success"] and all(r["recovered"] for r in responses) and same)
    return dict(directory=str(out), passed=passed, reverse=reverse, replay_identical=same, ticks=END,
                calm_success=calm_goal["success"], fixed_success=fixed_goal["success"],
                fixed_error_m=fixed_goal["distance"], final_error_m=final["distance"],
                first_completed_at=final["completed_at"], responses=responses)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--kx", default="./build/kx")
    parser.add_argument("--out", type=Path, help="New directory for model, actions and observations")
    parser.add_argument("--capture", action="store_true", help="Save the final replay frame using the GPU")
    parser.add_argument("--reverse", action="store_true", help="Rotate disturbances 180 degrees around +Y")
    args = parser.parse_args()
    if args.out:
        args.out.mkdir(parents=True, exist_ok=False)
    else:
        Path("build").mkdir(exist_ok=True)
        args.out = Path(tempfile.mkdtemp(prefix="recover.", dir="build"))
    result = experiment([args.kx, "robot"], args.out, args.capture, args.reverse)
    (args.out / "summary.json").write_text(json.dumps(result, indent=2) + "\n")
    print(json.dumps(result))
    return int(not result["passed"])


if __name__ == "__main__":
    raise SystemExit(main())
