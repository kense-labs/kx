"""Recover a simulated drone from impacts using only IMU and range observations."""
import argparse
import json
import math
from pathlib import Path
import subprocess
import tempfile

from recover import END, IMPULSES, axes, dot, tilt
from sensor_session import evaluate

DRONE = Path(__file__).resolve().parents[1] / "scenes" / "drone.json"
MOTORS = {"fl": (-1, -1), "fr": (1, -1), "rl": (-1, 1), "rr": (1, 1)}
DT = 1 / 120
G = 9.81
TARGET_Y = 1.6
WALL = 3.0


def instrument(reverse):
    """Add an IMU, four downward beams and two horizontal reference planes."""
    scene = json.loads(DRONE.read_text())
    scene.update(eye=[-2.2, 2.3, -2.7], look=[0, 1.15, 0])
    scene["imus"] = [dict(id="nav", link="frame")]
    for i, axis in ((0, "x"), (2, "z")):
        pos, half = [0, 2.5, 0], [WALL, 2.5, WALL]
        pos[i], half[i] = WALL + 0.05, 0.05
        scene["bodies"].append(dict(id=axis + "wall", pos=pos, half=half,
                                    rgb=[66, 109, 134] if i == 0 else [42, 72, 97]))
        for suffix, sign in (("p", 1), ("m", -1)):
            origin = [0, -0.05, 0]
            origin[i] = 0.22 * sign
            scene["rays"].append(dict(id=axis + suffix, link="frame", axis=[0, -1, 0],
                                      start=origin, range=8))
        direction = [0, 0, 0]
        direction[i] = 1
        scene["rays"].append(dict(id=axis, link="frame", axis=direction, range=8,
                                  start=[v * 0.25 for v in direction]))
    scene["impulses"] = [dict(event) for event in IMPULSES]
    if reverse:
        for event in scene["impulses"]:
            for key in ("impulse", "point"):
                if key in event:
                    x, y, z = event[key]
                    event[key] = [-x, y, -z]
    return scene


def turn(q, angular_rate, duration):
    """Integrate a body-frame angular rate over a short interval."""
    x, y, z, w = q
    a, b, c = (rate * duration / 2 for rate in angular_rate)
    result = [x + w*a + y*c - z*b, y + w*b + z*a - x*c,
              z + w*c + x*b - y*a, w - x*a - y*b - z*c]
    length = math.hypot(*result)
    return [v / length for v in result]


def estimate(q, pos, vel, imu, rays):
    """Propagate the inertial estimate and fuse the available range readings."""
    q = turn(q, imu["gyro"], DT)
    x, up, z = axes(q)
    distances = [rays[key]["distance"] for key in ("xp", "xm", "zp", "zm")]
    if None not in distances:
        # Floor normal in body coordinates is proportional to (rx, 1, rz).
        # A small rotation towards this normal removes accumulated tilt drift.
        rx = (distances[0] - distances[1]) / 0.44
        rz = (distances[2] - distances[3]) / 0.44
        correction = (z[1] - rz*up[1], rz*x[1] - rx*z[1], rx*up[1] - x[1])
        q = turn(q, correction, 0.018)
        x, up, z = axes(q)
    for i, key in enumerate(("x", "altimeter", "z")):
        accel = dot((x[i], up[i], z[i]), imu["specific_force"]) - (G if i == 1 else 0)
        vel[i] += accel * DT
        pos[i] += vel[i] * DT
        distance = rays[key]["distance"]
        if distance is None:
            continue
        if i == 1:
            measured = (distance + 0.05) * up[1]
        else:
            measured = WALL - (distance + 0.25) * (x[i] if i == 0 else z[i])
        error = measured - pos[i]
        pos[i] += 0.075 * error
        vel[i] += 0.0028 * error / DT
    return q


def mix(q, pos, vel, gyro, limit):
    """Control X/Z tilt and collective thrust for the calibrated 1 kg frame."""
    x, up, z = axes(q)
    command = (-5*pos[0] - 3.6*vel[0], G + 9*(TARGET_Y - pos[1]) - 5*vel[1],
               -5*pos[2] - 3.6*vel[2])
    norm = max(1e-8, math.hypot(*command))
    demand = [v / norm for v in command]
    inertia = (0.5**2 + 0.1**2) / 12
    tx = inertia * (155 * dot(z, demand) - 21 * gyro[0])
    tz = inertia * (-155 * dot(x, demand) - 21 * gyro[2])
    collective = max(0, min(limit, command[1] / (4 * max(0.6, up[1]))))
    diff = {key: (tz*sx - tx*sz) / (4 * 0.22) for key, (sx, sz) in MOTORS.items()}
    peak = max(1e-8, max(map(abs, diff.values())))
    scale = min(1, min(collective, limit - collective) / peak)
    return {key: round(collective + scale*df, 6) for key, df in diff.items()}


def launch(tick):
    # Two seconds of symmetric acceleration and braking from the level pad.
    accel = 1.5 if tick < 120 else -1.5 if tick < 240 else 0
    return dict.fromkeys(MOTORS, round((G + accel) / 4, 6))


def fly(request):
    """The policy has a calibrated launch pad and no access to the scene."""
    state = request()
    limit = min(d["max"] for d in state["drives"].values())
    q, pos, vel = [0, 0, 0, 1], [0, 0.1, 0], [0, 0, 0]
    estimates = []
    for tick in range(END + 1):
        imu = state["imu"]["nav"]
        if state["tick"] != tick or imu["valid"] != (tick > 0):
            raise RuntimeError("Missing inertial sample")
        if tick:
            q = estimate(q, pos, vel, imu, state["rays"])
        estimates.append(dict(tick=tick, q=q, p=pos.copy(), v=vel.copy()))
        if tick == END:
            break
        thrust = launch(tick) if tick < 240 else mix(q, pos, vel, imu["gyro"], limit)
        state = request(op="step", ticks=1, set=thrust)
    return estimates


def fixed_thrust(kx, out, scene):
    """Check the same feedforward thrust in calm and disturbed conditions."""
    tape = out / "fixed.jsonl"
    commands = [dict(op="step", ticks=n, set=launch(t)) for t, n in ((0, 120), (120, 120), (240, END - 240))]
    tape.write_text("".join(json.dumps(c) + "\n" for c in commands))
    calm = out / "calm.json"
    calm.write_text(json.dumps(dict(scene, impulses=[])) + "\n")
    final = []
    for model, label in ((calm, "calm"), (out / "model.json", "fixed")):
        data = subprocess.check_output([kx, "robot", "run", model, "--script", tape], timeout=15)
        (out / (label + "-observations.jsonl")).write_bytes(data)
        final.append(json.loads(data.splitlines()[-1])["goal"])
    return final


def experiment(args):
    scene = instrument(args.reverse)
    estimates, rows = evaluate(args.kx, args.out, scene, fly, args.seed, args.noise_mm,
                               args.dropout, args.capture)
    (args.out / "estimates.jsonl").write_text("".join(json.dumps(e) + "\n" for e in estimates))
    calm, fixed = fixed_thrust(args.kx, args.out, scene)
    # Score the physical trajectory only after closing the controller pipe.
    responses = []
    ticks = [event["tick"] for event in scene["impulses"]] + [END]
    for start, end in zip(ticks, ticks[1:]):
        window = rows[start+1:end+1]
        bodies = [state["bodies"]["frame"] for state in window]
        goal = window[-1]["goal"]
        stable = (window[0]["goal"]["held"] == 0 and goal["held"] >= goal["hold"]
                  and not any(b["contacts"] for b in bodies)
                  and all(tilt(b) < 1 and math.hypot(*b["omega"]) < 0.05 for b in bodies[-120:]))
        responses.append(dict(tick=start, recovered=stable, held=goal["held"],
                              recovery_ticks=end - start - goal["held"] + goal["hold"] if stable else None,
                              peak_distance_m=max(r["goal"]["distance"] for r in window),
                              peak_height_error_m=max(abs(b["p"][1] - TARGET_Y) for b in bodies),
                              peak_tilt_deg=max(map(tilt, bodies))))
    goal = rows[-1]["goal"]
    passed = (calm["held"] >= calm["hold"] and not fixed["success"] and goal["success"]
              and all(r["recovered"] for r in responses))
    return dict(directory=str(args.out), seed=args.seed, noise_mm=args.noise_mm, dropout=args.dropout,
                reverse=args.reverse, replay_identical=True, tick=END, passed=passed,
                calm_success=calm["success"], fixed_success=fixed["success"], fixed_error_m=fixed["distance"],
                initial_error_m=rows[0]["goal"]["distance"], final_error_m=goal["distance"],
                held=goal["held"], completed_at=goal["completed_at"], responses=responses)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--kx", default="./build/kx")
    parser.add_argument("--seed", type=int, default=40, help="Range-sensor seed")
    parser.add_argument("--noise-mm", type=float, default=2, help="Uniform range error amplitude")
    parser.add_argument("--dropout", type=float, default=0.05, help="Probability of missing range data")
    parser.add_argument("--reverse", action="store_true", help="Reverse horizontal impulse components")
    parser.add_argument("--out", type=Path, help="New directory for this experiment")
    parser.add_argument("--capture", action="store_true", help="Render a final frame using the GPU")
    args = parser.parse_args()
    if not 0 <= args.seed <= 2147483647 or not 0 <= args.noise_mm <= 1000 or not 0 <= args.dropout <= 1:
        parser.error("Out-of-range sensor option")
    if args.out:
        args.out.mkdir(parents=True, exist_ok=False)
    else:
        Path("build").mkdir(exist_ok=True)
        args.out = Path(tempfile.mkdtemp(prefix="inertial.", dir="build"))
    report = experiment(args)
    (args.out / "summary.json").write_text(json.dumps(report, indent=2) + "\n")
    print(json.dumps(report))
    return int(not report["passed"])


if __name__ == "__main__":
    raise SystemExit(main())
