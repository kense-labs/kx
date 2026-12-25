"""Unload a simulated printer using only noisy depth, drive feedback and cup touch."""
import argparse
import json
import math
from pathlib import Path
import random
from statistics import median
import subprocess
import tempfile


class Stop(Exception):
    """Abort without issuing another motion command."""


def require(ok, message):
    if not ok:
        raise Stop(message)


def points(scan, rows):
    """Convert radial ranges to optical-axis depth and pixel slope."""
    w, h = scan["width"], scan["height"]
    sy = math.tan(scan["fov_y"] / 2)
    for row in rows:
        dy = sy * (1 - 2 * (row + 0.5) / h)
        for col in range(w):
            distance = scan["distances"][row*w + col]
            if distance is not None:
                dx = sy * scan["aspect"] * (2 * (col + 0.5) / w - 1)
                yield col, row, dx, distance / math.hypot(1, dx, dy)


def profile(state):
    """Fit the circular wall from the central band of a calibrated +Z imager."""
    scan = state["scan"]
    mid = scan["height"] // 2
    columns = {}
    for _, _, slope, depth in points(scan, range(mid - 2, mid + 3)):
        if 0.20 < depth < 0.82:  # Keep the interior of the print bed.
            columns.setdefault(slope, []).append(depth)
    # Image right points along -X. Median over rows suppresses isolated outliers.
    samples = [(-s * median(ds), median(ds)) for s, ds in columns.items() if len(ds) >= 2]
    require(len(samples) >= 9, "profile has too few depth returns")
    mx, mz = (sum(column)/len(samples) for column in zip(*samples))
    xx = xz = zz = bx = bz = 0.0
    for x, z in samples:
        u, v = x - mx, z - mz
        xx += u*u
        xz += u*v
        zz += v*v
        bx += u*(x*x + z*z)/2
        bz += v*(x*x + z*z)/2
    det = xx*zz - xz*xz
    require(det > 1e-6, "profile is flat or occluded")
    cx, cz = (bx*zz - bz*xz)/det, (bz*xx - bx*xz)/det
    radii = [math.hypot(x-cx, z-cz) for x, z in samples]
    radius = median(radii)
    require(0.06 < radius < 0.22 and max(abs(r-radius) for r in radii) < 0.006,
            "profile inconsistent with a round part")
    # Probe carriage zero and lens offsets are machine calibration constants.
    return -1.48 + state["drives"]["inspect"]["position"] + cx, -0.747 + cz


def cap_depth(scan):
    """A small, level top face must be surrounded by a lower surface."""
    w, h = scan["width"], scan["height"]
    patch, outer = [], []
    for x, y, _, depth in points(scan, range(h)):
        if abs(x - w//2) <= 2 and abs(y - h//2) <= 2:
            patch.append(depth)
        if abs(x - w//2) > w//3:
            outer.append(depth)
    require(len(patch) >= 16 and len(outer) >= 40, "gap image missing")
    gap = median(patch)
    require(0.18 < gap < 0.74 and max(patch)-min(patch) < 0.008 and median(outer) > gap+0.09,
            "gap image has no distinct cap")
    return gap


def unload(request, *, use_touch=True):
    """Policy boundary. All state comes through the sensor-only request function."""
    carrying = False

    def step(ticks, **targets):
        state = request(op="step", ticks=ticks, set=targets)
        if carrying:
            require(state["drives"]["grip"]["attached"], "vacuum lost")
            if state["rays"]["gap"]["distance"] is None:
                # Check neighboring pixels, never re-query a missing center pixel.
                scan = request(op="scan", ray="gap", width=7, height=5)["scan"]
                require(sum(d is not None for d in scan["distances"]) >= 8, "lost cup view in transit")
        return state

    def move(**targets):
        state = step(24, **targets)
        for _ in range(14):
            drives = state["drives"]
            if all(abs(drives[d]["position"]-v) < 0.002 and abs(drives[d]["speed"]) < 0.01
                   for d, v in targets.items()):
                return step(12)
            state = step(24)
        raise Stop("axis failed to settle")

    def portal(state, expected):
        if expected is None:
            # A null reading alone cannot verify clearance. Require the full
            # encoder stroke and reject a measured obstacle on any sample.
            for i in range(4):
                if i:
                    state = step(2)
                require(state["drives"]["open"]["position"] > 1.945 and
                        state["rays"]["portal"]["distance"] is None, "door obstructed")
            return
        for _ in range(6):
            distance = state["rays"]["portal"]["distance"]
            if distance is not None:
                require(abs(distance - expected) < 0.015, "unexpected door obstruction")
                return
            state = step(2)  # The same pixel at the same tick cannot recover a dropout.
        raise Stop("portal range unavailable")

    portal(request(), 0.215)
    portal(move(open=1.95, inspect=0.4), None)
    first = profile(request(op="scan", ray="profile", width=63, height=31))
    move(inspect=0.56)
    second = profile(request(op="scan", ray="profile", width=63, height=31))
    require(math.dist(first, second) < 0.012, "profile views disagree")
    x, z = [(a+b)/2 for a, b in zip(first, second)]
    require(-1.3 < x < -0.7 and -0.43 < z < 0.05, "part outside pickup window")
    # The cup starts at X=1, Z=0. The tray and bed share a level datum.
    move(rail_x=round(x-1, 5), rail_z=round(z, 5))
    step(72)  # Let the suspended cup settle after horizontal travel.
    scan = request(op="scan", ray="gap", width=41, height=29)["scan"]
    gap = cap_depth(scan)
    move(lower=round(gap-0.012, 5))
    force = None
    if use_touch:
        for extra in (0.002, 0.004, 0.006):
            touched = step(42, lower=round(gap+extra, 5))["touch"]["cup"]
            if touched["contact"]:
                break
        require(touched["contact"] and touched["force"] > 0, "cup contact unconfirmed")
        force = touched["force"]
    else:
        # The stock cup has a vacuum switch but no tactile force sensor.
        # Do not lift until the simulator reports a physical attachment.
        for extra in (0.002, 0.004, 0.006):
            state = step(42, lower=round(gap+extra, 5), grip=1)
            if state["drives"]["grip"]["attached"]:
                break
        else:
            raise Stop("vacuum attachment unconfirmed")
    carrying = True
    step(18, grip=1)
    portal(move(lower=0), None)
    move(rail_x=-1)
    step(100)  # Encoder convergence can precede damping of the suspended load.
    move(rail_x=0, rail_z=0.35)
    step(100)
    move(lower=round(gap-0.02, 5))
    carrying = False
    placed = step(90, grip=0)
    require(not placed["drives"]["grip"]["attached"], "vacuum did not release")
    move(lower=0)
    after = cap_depth(request(op="scan", ray="gap", width=41, height=29)["scan"])
    require(abs(after-gap) < 0.009, "part absent over tray")
    portal(move(open=0, inspect=0), 0.215)
    step(96)
    return dict(measured_xz=[x, z], view_disagreement_m=math.dist(first, second),
                gap_m=gap, touch_force_n=force)


def run_policy(cli, directory):
    from sensor_session import run_policy as record

    def attempt(request):
        try:
            return unload(request)
        except Stop as exc:
            return dict(stopped=str(exc))

    return record(cli, directory, attempt, "sensors.jsonl", "sensor-replay.jsonl")


def episode(args, directory, seed):
    """Only the evaluator generates variants, scores ground truth and runs controls."""
    directory.mkdir()
    cli = [args.kx, "robot"]
    rng = random.Random(seed)
    dx = args.dx if args.dx is not None else rng.uniform(-0.14, 0.14)
    dz = args.dz if args.dz is not None else rng.uniform(-0.10, 0.10)
    spec = json.loads(subprocess.check_output([*cli, "describe", "printer"], timeout=10))
    part = next(b for b in spec["bodies"] if b["id"] == "workpiece")
    part["pos"][0] += dx
    part["pos"][2] += dz
    spec["tactile"] = ["cup"]
    if args.occlude:
        # Physical panels intersect the specified viewing frustum.
        if args.occlude == "profile":
            pos, half = [-1, 0.53, -0.675], [0.62, 0.13, 0.021]
        else:
            pos, half = [-1, 0.95, -0.2], [0.48, 0.025, 0.42]
        spec["bodies"].append(dict(id="screen", pos=pos, half=half))
    model = directory / "model.json"
    model.write_text(json.dumps(spec, indent=2) + "\n")
    run = [*cli, "run", model]
    sensor_cli = [*run, "--sensors-only", "--noise-mm", str(args.noise_mm),
                  "--dropout", str(args.dropout), "--seed", str(seed)]
    result = run_policy(sensor_cli, directory)

    # Full observations first become available after the live controller exits.
    score = [*run, "--script", directory / "actions.jsonl", "--require-held"]
    if args.capture:
        score.extend(["--capture", directory / "finish.png"])
    trial = subprocess.run(score, stdout=subprocess.PIPE, timeout=30)
    (directory / "evaluation.jsonl").write_bytes(trial.stdout)
    if trial.returncode not in (0, 3):
        raise RuntimeError("full evaluation failed")
    end = json.loads(trial.stdout.splitlines()[-1])
    goal = end["goal"]
    success = (trial.returncode == 0 and "stopped" not in result and end["passed"] == 5
               and goal["success"] and goal["held"] >= goal["hold"]
               and "tray" in end["bodies"]["workpiece"]["contacts"])
    if "measured_xz" in result:
        result["localization_error_m"] = math.dist(result["measured_xz"], part["pos"][::2])
    result.update(seed=seed, dx=dx, dz=dz, success=success, sensor_replay_identical=True,
                  tick=end["tick"], passed=end["passed"], held=goal["held"],
                  error_m=goal["distance"], completed_at=goal["completed_at"])
    if not args.occlude:
        baseline = Path(__file__).resolve().parents[1] / "tasks" / "printer.jsonl"
        fixed = subprocess.run([*run, "--script", baseline, "--require-held"],
                               stdout=subprocess.PIPE, timeout=30)
        (directory / "fixed.jsonl").write_bytes(fixed.stdout)
        if fixed.returncode not in (0, 3):
            raise RuntimeError("fixed-action control failed")
        result["fixed_success"] = fixed.returncode == 0
    return result


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--kx", default="./build/kx")
    parser.add_argument("--episodes", type=int, default=1, choices=range(1, 101), metavar="1..100")
    parser.add_argument("--seed", type=int, default=42)
    parser.add_argument("--noise-mm", type=float, default=2)
    parser.add_argument("--dropout", type=float, default=0.05)
    parser.add_argument("--dx", type=float, help="Set the lateral offset in metres")
    parser.add_argument("--dz", type=float, help="Set the longitudinal offset in metres")
    parser.add_argument("--occlude", choices=("profile", "gap"), help="Block one camera with a panel")
    parser.add_argument("--out", type=Path, help="New directory for this batch")
    parser.add_argument("--capture", action="store_true")
    args = parser.parse_args()
    if not (0 <= args.seed <= 2**31 - args.episodes and 0 <= args.noise_mm <= 1000
            and 0 <= args.dropout <= 1 and abs(args.dx or 0) <= 0.14 and abs(args.dz or 0) <= 0.1):
        parser.error("invalid seed, noise, dropout or offset")
    if args.out:
        args.out.mkdir(parents=True, exist_ok=False)
    else:
        Path("build").mkdir(exist_ok=True)
        args.out = Path(tempfile.mkdtemp(prefix="blind.", dir="build"))
    results = [episode(args, args.out / str(s), s) for s in range(args.seed, args.seed + args.episodes)]
    summary = dict(directory=str(args.out), noise_mm=args.noise_mm, dropout=args.dropout,
                   occlude=args.occlude, solved=sum(r["success"] for r in results),
                   fixed_solved=sum(r.get("fixed_success", False) for r in results) if not args.occlude else None,
                   trials=len(results), results=results)
    (args.out / "summary.json").write_text(json.dumps(summary, indent=2) + "\n")
    print(json.dumps(summary))
    return 0 if summary["solved"] == len(results) else 3


if __name__ == "__main__":
    raise SystemExit(main())
