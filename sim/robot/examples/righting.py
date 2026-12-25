"""Right a leaning KX workpiece in mid-air with a friction gripper."""
import argparse
import json
import math
from pathlib import Path
import random
from statistics import median
import tempfile

SCENE = Path(__file__).resolve().parents[1] / "scenes" / "righting.json"
FINGERS = ("finger1", "finger2")


def locate(scan):
    """Estimate the tilted top plane and the centre of the lower face."""
    width, height = scan["width"], scan["height"]
    scale = math.tan(scan["fov_y"] / 2)
    # Home calibration of the cantilever camera after settling under gravity.
    eye_x, eye_y, pitch = -0.8984, 1.324, 0.0025
    points = []
    for i, distance in enumerate(scan["distances"]):
        if distance is None:
            continue
        dx = scale * scan["aspect"] * (2 * (i % width + 0.5) / width - 1)
        dz = scale * (2 * (i // width + 0.5) / height - 1)
        depth = distance / math.hypot(1, dx, dz)
        x = eye_x + depth * (dx + pitch)
        y = eye_y - depth * (1 - pitch * dx)
        z = depth * dz
        if y > 0.525 and -1.33 < x < -0.77 and abs(z) < 0.28:
            points.append((x, y, z))
    if not points:
        raise RuntimeError("No workpiece in the pickup region")

    # The uphill rim is the highest visible edge. Fit y = m*x + c on its
    # downhill side, trimming points further than 5 mm from the plane.
    _, rim = max((y, x) for x, y, z in points)
    points = [p for p in points if rim - 0.195 <= p[0] <= rim + 0.003]
    # A side wall may be visible too. Use a median slope over separated
    # points to reject it before least squares (short baselines magnify noise).
    slopes = [(b[1] - a[1]) / (b[0] - a[0]) for a in points for b in points
              if b[0] > a[0] + 0.06]
    if not slopes:
        raise RuntimeError("Missing span across the top face")
    slope = median(slopes)
    intercept = median(y - slope*x for x, y, z in points)
    points = [p for p in points if abs(p[1] - slope*p[0] - intercept) < 0.005]
    for _ in range(3):
        if len(points) < 35:
            raise RuntimeError("Too few depth samples on the top face")
        x0, y0, _ = (sum(axis) / len(points) for axis in zip(*points))
        xy = sum((x - x0)*(y - y0) for x, y, z in points)
        xx = sum((x - x0)**2 for x, y, z in points)
        tilt = math.atan2(xy, xx)
        c, s = math.cos(tilt), math.sin(tilt)
        points = [p for p in points if abs((p[1] - y0)*c - (p[0] - x0)*s) < 0.005]
    if len(points) < 35 or not 0.32 < tilt < 0.8:
        raise RuntimeError("Incomplete or unreachable top face")
    # Add about half a pixel at working distance to estimate the outer rim.
    top_x = rim + 0.006 - 0.10*c
    base_x = top_x + 0.42*s
    zs = [p[2] for p in points]
    centre_z = (min(zs) + max(zs)) / 2
    if not (0.13 < max(zs) - min(zs) < 0.21 and abs(base_x + 0.85) <= 0.06):
        raise RuntimeError("Unexpected workpiece dimensions or position")
    return tuple(round(p, 5) for p in (tilt, centre_z, base_x))


def right(request, inspect=None, place=None):
    """Use only range images, gap measurements and finger contacts."""
    def step(ticks, **targets):
        return request(op="step", ticks=ticks, set=targets)

    def carry(ticks, **targets):
        state = step(ticks, **targets)
        for finger in FINGERS:
            touch = state["touch"][finger]
            if not touch["contact"] or touch["force"] < 2:
                raise RuntimeError(f"Lost contact at {finger} on tick {state['tick']}")
        distance = state["rays"]["gap"]["distance"]
        if distance is not None and not 0.005 < distance < 0.08:
            raise RuntimeError("Workpiece slipped away from the palm")
        return state

    request()
    home = step(96)
    tilt, z, x = locate(request(op="scan", ray="top", width=64, height=48)["scan"])
    # The pivot is 0.60 m along the workpiece axis from the lower face.
    # Home pivot = (-0.40, 1.43, 0). The lower face starts at y = 0.38 m.
    step(246, x=round(x - 0.60*math.sin(tilt) + 0.4, 5), z=z, tilt=tilt)
    lowered = step(224, lower=round(1.43 - 0.38 - 0.60*math.cos(tilt), 5))
    for _ in range(4):
        if lowered["rays"]["gap"]["distance"] is not None:
            break
        lowered = step(1)
    gap = lowered["rays"]["gap"]["distance"]
    if gap is None or not 0.005 < gap < 0.06:
        raise RuntimeError("Missing top face between open fingers")
    pinched = carry(132, jaw1=0.105, jaw2=0.105)
    carry(240, lower=0)
    carry(240, tilt=0)
    # A second, independently actuated camera may recheck the grasp before
    # crossing the threshold. Keep the same limits and contact checks.
    offset = 0 if inspect is None else inspect(request, carry)
    carry(272, x=round(0.4 + offset, 5), z=0.2)
    carry(218, x=round(1.4 + offset, 5))
    if place is None:
        carry(210, lower=0.55)
        opened = step(130, jaw1=0, jaw2=0)
    else:
        opened = place(request, carry, home)
    if any(opened["touch"][finger]["contact"] for finger in FINGERS):
        raise RuntimeError("Failed to release")
    step(210, lower=0)
    return (tilt, z, x), [pinched["touch"][finger]["force"] for finger in FINGERS]


def randomize(scene, seed):
    """Move the complete fixture and its load together before the episode."""
    rng = random.Random(seed)
    tilt = rng.uniform(0.4, 0.74)
    z = rng.uniform(-0.13, 0.13)
    x = rng.uniform(-0.88, -0.82)
    c, s = math.cos(tilt), math.sin(tilt)
    quat = [0, 0, math.sin(tilt / 2), math.cos(tilt / 2)]
    parts = {part["id"]: part for part in scene["bodies"]}
    parts["plate_base"]["pos"][0] = x
    for name, u, v in (("plate", 0, -0.04), ("stop", -0.13, 0.079), ("piece", 0.001, 0.212)):
        parts[name].update(pos=[x + c*u - s*v, 0.38 + s*u + c*v, z if name == "piece" else 0], quat=quat)
    # These checkpoints verify that the original lean survives the lift.
    for checkpoint in scene["checkpoints"][:2]:
        checkpoint["quat"] = quat


def experiment(kx, out, seed=None, noise_mm=0.0, dropout=0.0, capture=False):
    from sensor_session import evaluate
    scene = json.loads(SCENE.read_text())
    if seed is not None:
        randomize(scene, seed)
    (estimate, forces), rows = evaluate(kx, out, scene, right, seed, noise_mm, dropout, capture)
    first, final = rows[0], rows[-1]
    goal = final["goal"]
    if (final["passed"] != 4 or final["bodies"]["piece"]["contacts"] != ["tray"]
            or not goal["success"] or goal["held"] < goal["hold"]):
        raise RuntimeError("Placement did not hold")
    pose = first["bodies"]["piece"]
    tilt = 2 * math.atan2(pose["q"][2], pose["q"][3])
    initial_x = first["bodies"]["plate_base"]["p"][0]
    lifted, upright = rows[-7], rows[-6]
    result = dict(directory=str(out), seed=seed, noise_mm=noise_mm, dropout=dropout,
                  estimated_tilt_rad=estimate[0], estimated_base_xz=[estimate[2], estimate[1]],
                  grip_newtons=forces, scan_error_rad=abs(estimate[0] - tilt),
                  scan_error_m=math.hypot(estimate[2] - initial_x, estimate[1] - pose["p"][2]),
                  initial_error_m=first["goal"]["distance"], initial_tilt_rad=tilt,
                  lifted_angle_rad=lifted["goal"]["angle_error"],
                  upright_angle_rad=upright["goal"]["angle_error"],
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
        args.out = Path(tempfile.mkdtemp(prefix="righting.", dir="build"))
    print(json.dumps(experiment(args.kx, args.out, args.seed, args.noise_mm, args.dropout, args.capture)))


if __name__ == "__main__":
    main()
