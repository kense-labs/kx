"""Carry and square a block in KX with a depth scan and two friction fingers."""
import argparse
import json
import math
from pathlib import Path
import random
import tempfile

SCENE = Path(__file__).resolve().parents[1] / "scenes" / "gripper.json"
FINGERS = ("finger1", "finger2")


def locate(scan):
    """Fit the footprint of the workpiece from an unlabelled range image."""
    width, height = scan["width"], scan["height"]
    scale = math.tan(scan["fov_y"] / 2)
    # Home calibration at tick 96. Image right is +X, down is +Z. Account for
    # the small static deflection of the cantilever under gravity.
    eye_x, eye_y, pitch = -0.998, 1.324, 0.003
    points = []
    for i, distance in enumerate(scan["distances"]):
        if distance is None:
            continue
        dx = scale * scan["aspect"] * (2 * (i % width + 0.5) / width - 1)
        dz = scale * (2 * (i // width + 0.5) / height - 1)
        depth = distance / math.hypot(1, dx, dz)
        y = eye_y - depth * (1 - pitch * dx)
        if abs(y - 0.45) <= 0.006:
            points.append((eye_x + depth * (dx + pitch), depth * dz))
    if len(points) < 45:
        raise RuntimeError("Too few samples of the top face")

    # Principal axis in XZ, then refine the yaw by fitting a minimum-area box.
    mx, mz = (sum(axis) / len(points) for axis in zip(*points))
    xz = sum((x - mx) * (z - mz) for x, z in points)
    diff = sum((x - mx)**2 - (z - mz)**2 for x, z in points)
    angle = -0.5 * math.atan2(2 * xz, diff)

    def fit(theta):
        c, s = math.cos(theta), math.sin(theta)
        along = [c*x - s*z for x, z in points]
        across = [s*x + c*z for x, z in points]
        u0, u1, v0, v1 = min(along), max(along), min(across), max(across)
        u, v = (u0 + u1) / 2, (v0 + v1) / 2
        return (u1-u0)*(v1-v0), u*c + v*s, v*c - u*s, theta, u1-u0, v1-v0

    _, x, z, yaw, long, short = min(fit(angle + i * 0.002) for i in range(-32, 33))
    if not (0.36 < long < 0.45 and 0.13 < short < 0.21 and abs(yaw) < 1.3
            and abs(x + 1) < 0.25 and abs(z) < 0.19):
        raise RuntimeError("No reachable rectangular workpiece in scan")
    return tuple(round(p, 5) for p in (x, z, yaw))


def grasp(request, place=None):
    """Policy receives only the restricted observation stream."""
    def step(ticks, **targets):
        return request(op="step", ticks=ticks, set=targets)

    def carry(ticks, **targets):
        state = step(ticks, **targets)
        for finger in FINGERS:
            reading = state["touch"][finger]
            if not reading["contact"] or reading["force"] < 2:
                raise RuntimeError(f"Insufficient contact at {finger} on tick {state['tick']}")
        gap = state["rays"]["gap"]["distance"]
        if gap is not None and not 0.08 < gap < 0.15:
            raise RuntimeError("Workpiece slipped away from the palm")
        return state

    request()  # Initial observation before the first command.
    home = step(96)
    x, z, yaw = locate(request(op="scan", ray="top", width=64, height=48)["scan"])
    above = step(224, x=round(x + 0.4, 5), z=z, yaw=yaw)
    for _ in range(4):
        if above["rays"]["gap"]["distance"] is not None:
            break
        above = step(1)  # Dropout is deterministic for each beam and tick.
    gap = above["rays"]["gap"]["distance"]
    if gap is None or abs(gap - 0.829) > 0.025:
        raise RuntimeError("No top face under the open fingers")
    step(210, lower=0.73)
    pinched = carry(132, jaw1=0.105, jaw2=0.105)
    if place is not None:
        # Break contact with the source bed before accelerating the payload.
        carry(12, lower=0.7285)
        carry(18, lower=0.718)
    carry(240, lower=0)
    if place is None:
        carry(210, yaw=0)
    else:
        place.turn(carry, yaw)
    carry(240, x=0.4, z=0.2)
    carry(216, x=1.4)
    if place is None:
        carry(210, lower=0.7)
        opened = step(130, jaw1=0, jaw2=0)
    else:
        opened = place(request, carry, home)
    if any(opened["touch"][finger]["contact"] for finger in FINGERS):
        raise RuntimeError("Fingers failed to release")
    step(210, lower=0)
    return (x, z, yaw), [pinched["touch"][finger]["force"] for finger in FINGERS]


def experiment(kx, out, seed=None, noise_mm=0.0, dropout=0.0, capture=False):
    from sensor_session import evaluate
    scene = json.loads(SCENE.read_text())
    if seed is not None:
        rng = random.Random(seed)
        item = next(b for b in scene["bodies"] if b["id"] == "piece")
        item["pos"][0] = rng.uniform(-1.22, -0.78)
        item["pos"][2] = rng.uniform(-0.16, 0.16)
        yaw = rng.uniform(-1.10, 1.10)
        item["quat"] = [0, math.sin(yaw / 2), 0, math.cos(yaw / 2)]
    (estimate, forces), rows = evaluate(kx, out, scene, grasp, seed, noise_mm, dropout, capture)
    first, final = rows[0], rows[-1]
    goal = final["goal"]
    if (final["passed"] != 4 or final["bodies"]["piece"]["contacts"] != ["tray"]
            or not goal["success"] or goal["held"] < goal["hold"]):
        raise RuntimeError("Placement did not hold")
    pose = first["bodies"]["piece"]
    yaw = 2 * math.atan2(pose["q"][1], pose["q"][3])
    result = dict(directory=str(out), seed=seed, noise_mm=noise_mm, dropout=dropout,
                  estimated_xzyaw=estimate, grip_newtons=forces,
                  scan_error_m=math.dist(estimate[:2], pose["p"][::2]),
                  scan_error_rad=abs(estimate[2] - yaw), initial_error_m=first["goal"]["distance"],
                  tick=final["tick"], success=True, replay_identical=True,
                  error_m=goal["distance"], angle_error_rad=goal["angle_error"],
                  held=goal["held"], completed_at=goal["completed_at"],
                  checkpoints={c["id"]: c["completed_at"] for c in final["checkpoints"]})
    (out / "summary.json").write_text(json.dumps(result, indent=2) + "\n")
    return result


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--kx", default="./build/kx")
    parser.add_argument("--seed", type=int, help="Randomize initial pose and seed range noise")
    parser.add_argument("--noise-mm", type=float, default=0, help="Uniform range error amplitude")
    parser.add_argument("--dropout", type=float, default=0, help="Probability of a missing return")
    parser.add_argument("--out", type=Path, help="New directory for the episode")
    parser.add_argument("--capture", action="store_true", help="Render the final frame on the GPU")
    args = parser.parse_args()
    if args.seed is not None and not 0 <= args.seed <= 2147483647:
        parser.error("Seed must be in [0, 2147483647]")
    if not (0 <= args.noise_mm <= 1000 and 0 <= args.dropout <= 1):
        parser.error("Use noise in [0, 1000] mm and dropout in [0, 1]")
    if args.out:
        args.out.mkdir(parents=True, exist_ok=False)
    else:
        Path("build").mkdir(exist_ok=True)
        args.out = Path(tempfile.mkdtemp(prefix="grasp.", dir="build"))
    print(json.dumps(experiment(args.kx, args.out, args.seed, args.noise_mm, args.dropout, args.capture)))


if __name__ == "__main__":
    main()
