"""Inspect and correct in-hand rotation using a second arm in the KX print cell."""
import argparse
import json
import math
from pathlib import Path
import random
import subprocess
from statistics import median
import tempfile

import printer_cell
from sensor_session import evaluate


def machine(seed=None, impulse=None, tick=None):
    """Only the evaluator knows the layout and the torque impulse pair."""
    scene = printer_cell.machine(seed)
    # Use a different sequence for disturbances and fixture geometry.
    rng = random.Random(seed ^ 0x3817 if seed is not None else 0)
    if impulse is None:
        impulse = .5 if seed is None else rng.choice([-1, 1]) * rng.uniform(.44, .59)
    if tick is None:
        tick = 1410 if seed is None else rng.randint(1170, 1430)
    scene.update(name="dual_arm", eye=[1.25, 2.03, 4.6])
    scene["bodies"].extend([
        dict(id="stand", pos=[-1.76, .14, 1.1], rgb=[37, 83, 106], shapes=[
            dict(pos=[0, 0, 0], half=[.09, .14, .10]),
            dict(pos=[0, -.105, 0], half=[.19, .035, .18])]),
        dict(id="boom", pos=[-1.56, .27, 1.1], dynamic=True, density=120, rgb=[41, 193, 184],
             shapes=[dict(pos=[0, 0, 0], half=[.2, .048, .046]),
                     dict(pos=[-.2, 0, 0], half=[.065, .065, .06])]),
        dict(id="observer", pos=[-1.135, .27, 1.1], dynamic=True, density=90, rgb=[42, 141, 172],
             shapes=[dict(pos=[0, 0, 0], half=[.225, .042, .045]),
                     dict(pos=[-.225, 0, 0], half=[.057, .057, .06]),
                     dict(pos=[.225, 0, -.205], half=[.03, .032, .18]),
                     dict(pos=[.225, 0, -.418], half=[.073, .051, .046])]),
    ])
    scene["drives"].extend([
        dict(id="shoulder", type="hinge", a="stand", b="boom", anchor=[-1.76, .27, 1.1],
             axis=[0, 0, 1], low=-.12, high=1.89, rate=1.8, effort=70),
        dict(id="elbow", type="hinge", a="boom", b="observer", anchor=[-1.36, .27, 1.1],
             axis=[0, 0, 1], low=-2.15, high=.12, rate=2.2, effort=46),
    ])
    scene["rays"].extend([
        dict(id="side", link="observer", start=[.225, 0, -.467], axis=[0, .53, -1], range=1.55),
        dict(id="left_gap", link="palm", start=[-.04, -.06, 0], axis=[0, -1, 0], range=.12),
        dict(id="right_gap", link="palm", start=[.04, -.06, 0], axis=[0, -1, 0], range=.12),
    ])
    # Continuously monitor the load between lift and crossing, including
    # all ticks the policy never sees in the middle of a long command.
    raised = next(c for c in scene["checkpoints"] if c["id"] == "raised")
    raised.update(exclusive=True, contact_until="through")
    if impulse:
        # Opposite world X impulses at local ends. No net linear impulse.
        scene["impulses"] = [
            dict(link="piece", point=[0, sign*.2, 0], tick=tick, impulse=[-sign*impulse, 0, 0])
            for sign in (-1, 1)]
    return scene


def arm(x, y):
    """Planar elbow-down inverse kinematics for the independent camera boom."""
    dx, dy = x + 1.76, y - .27
    cosine = (dx*dx + dy*dy - .4**2 - .45**2) / (.8*.45)
    if abs(cosine) > 1:
        raise RuntimeError("View outside camera arm reach")
    elbow = -math.acos(cosine)
    shoulder = math.atan2(dy, dx) - math.atan2(.45*math.sin(elbow), .4 + .45*math.cos(elbow))
    if not (-.12 <= shoulder <= 1.89 and -2.15 <= elbow <= .12):
        raise RuntimeError("View violates camera arm travel")
    return dict(shoulder=round(shoulder, 6), elbow=round(elbow, 6))


PITCH = math.atan(.53)
EYE_Z = .633


def beams(scan):
    """Pinhole directions in local coordinates, including beams with no echo."""
    w, h = scan["width"], scan["height"]
    sy = math.tan(scan["fov_y"]/2)
    cp, sp = math.cos(PITCH), math.sin(PITCH)
    for k, distance in enumerate(scan["distances"]):
        u = sy*scan["aspect"]*((2*(k % w)+1)/w - 1)
        v = sy*(1 - (2*(k // w)+1)/h)
        yield u, sp + v*cp, cp - sp*v, math.hypot(1, u, v), distance


def cloud(state):
    """Unproject an upward-looking scan from the two measured joint angles."""
    drives = state["drives"]
    shoulder = drives["shoulder"]["angle"]
    roll = shoulder + drives["elbow"]["angle"]
    cr, sr = math.cos(roll), math.sin(roll)
    cx = -1.76 + .40*math.cos(shoulder) + .45*cr
    cy = .27 + .40*math.sin(shoulder) + .45*sr
    for u, v, forward, length, distance in beams(state["scan"]):
        if distance is None:
            continue
        depth = distance/length
        a, b = depth*u, depth*v
        yield cx + a*cr - b*sr, cy + a*sr + b*cr, EYE_Z - depth*forward


def underside(state):
    """Reconstruct the lower face from a calibrated, upward-looking range image."""
    drives = state["drives"]
    x, z = drives["x"]["position"] - .4, drives["z"]["position"]
    for px, py, pz in cloud(state):
        # Stay away from the near and far vertical edges of the 18 cm part.
        if abs(pz-z) < .068 and .74 < py < .91 and abs(px-x) < .205:
            yield px, py, pz


class MissingFace(RuntimeError):
    """The camera cannot see enough of the underside to fit a plane."""


def measure(state):
    """Robustly fit the bottom edge and measure its centre along the rail."""
    points = list(underside(state))
    # Bound the admitted face area at either sensor resolution.
    pixels = state["scan"]["width"] * state["scan"]["height"]
    if not 16 <= len(points) <= 210 * pixels / (64 * 48):
        raise MissingFace("Missing or obstructed side view")
    slopes = [(v-y)/(u-x) for x, y, _ in points for u, v, _ in points if u > x + .07]
    if not slopes:
        raise MissingFace("Bottom edge too narrow")
    m = median(slopes)
    c = median(y - m*x for x, y, _ in points)
    face = [(x, y, z) for x, y, z in points if abs(y - (m*x+c)) < .006]
    if len(face) < max(14, .65*len(points)):
        raise MissingFace("Inconsistent side view")
    xs, ys, zs = zip(*face)
    if not (.15 < max(xs) - min(xs) < .217 and max(zs) - min(zs) > .046):
        raise MissingFace("Incomplete workpiece underside")
    x0, y0 = sum(xs)/len(xs), sum(ys)/len(ys)
    angle = math.atan2(sum((x-x0)*(y-y0) for x, y, _ in face), sum((x-x0)**2 for x in xs))
    if abs(angle) > .31:
        raise RuntimeError("Tilt outside correction range")
    return angle, (min(xs)+max(xs))/2, len(face)


def palm(carry):
    # A symmetric gap can be checked without deploying the second arm. A
    # lone central beam changes very little when the load rolls in the fingers.
    readings = []
    for _ in range(32):
        state = carry(2)
        a, b = (state["rays"][key]["distance"] for key in ("left_gap", "right_gap"))
        if a is not None and b is not None:
            readings.append(a - b)
        # A large displacement triggers immediately. Average more samples
        # close to the decision boundary to avoid missing small rotations.
        if len(readings) >= 20 or (len(readings) >= 9 and abs(median(readings)) > .008):
            break
    if len(readings) < 9:
        raise RuntimeError("Palm range pair missing")
    return state, sum(readings)/len(readings)


def inspect(request, carry):
    state, difference = palm(carry)
    if abs(difference) < .0038:
        return 0

    x = state["drives"]["x"]["position"] - .4

    def aim(height):
        target = arm(x, height)
        raised = carry(186, **target)
        for joint, value in target.items():
            if abs(raised["drives"][joint]["angle"] - value) > .01:
                raise RuntimeError("Camera arm stalled")

    def view():
        return measure(request(op="scan", ray="side", width=64, height=48))

    aim(.585)
    try:
        angle, _, _ = view()
    except MissingFace:
        # Try one lower vantage point. Do not change the grasp until an
        # image supports a correction. A second failure stops the transfer.
        aim(.47)
        angle, _, _ = view()
    return correct(carry, x, difference, angle, view)


def correct(carry, x, difference, angle, view, before_park=None):
    # Detect a contradictory image before attempting any turn.
    if abs(angle) > .035 and angle*difference <= 0:
        raise RuntimeError("Camera disagrees with palm sensors")
    carry(156, tilt=round(-angle, 6))
    error, centre, _ = view()
    offset = x - centre
    if abs(error) > .035 or abs(offset) > .115:
        raise RuntimeError("Unable to verify upright pose")
    if before_park is not None:
        before_park()
    parked = carry(174, shoulder=0, elbow=0)
    if any(abs(parked["drives"][j]["angle"]) > .01 for j in ("shoulder", "elbow")):
        raise RuntimeError("Inspection arm failed to park")
    return round(offset, 5)


def policy(request):
    return printer_cell.operate(request, inspect)


def counterfactual(kx, out, actions, rotate):
    """Keep the pickup and timing, selectively disable the transfer corrections."""
    moved = False
    n = 0
    tape = []
    for cmd in actions:
        targets = dict(cmd.get("set", {}))
        if cmd.get("ray") == "side":
            moved = True
        if moved and "tilt" in targets and not rotate:
            targets["tilt"] = 0
        if moved and "x" in targets:
            targets["x"] = (.4, 1.4)[n]
            n += 1
        tape.append(dict(cmd, set=targets) if "set" in cmd else cmd)
    data = "".join(json.dumps(c) + "\n" for c in tape)
    trial = subprocess.run([kx, "robot", "run", out/"model.json", "--require-held"],
                           input=data, capture_output=True, text=True, timeout=30)
    if trial.returncode not in (0, 3):
        trial.check_returncode()
    name = "turn_only" if rotate else "unchanged"
    (out/(name + ".jsonl")).write_text(data)
    last = json.loads(trial.stdout.splitlines()[-1])
    return dict(success=trial.returncode == 0, passed=last["passed"], error_m=last["goal"]["distance"])


def experiment(kx, out, seed, noise_mm, dropout, capture=False, impulse=None):
    scene = machine(seed, impulse)
    _, rows = evaluate(kx, out, scene, policy, seed, noise_mm, dropout, capture)
    end = rows[-1]
    goal = end["goal"]
    if (end["passed"] != 7 or end["bodies"]["piece"]["contacts"] != ["tray"]
            or not goal["success"] or goal["held"] < goal["hold"]):
        raise RuntimeError("Unverified transfer")
    # Look up ground truth exclusively in the independent score replay.
    sensors = list(map(json.loads, (out/"observations.jsonl").read_text().splitlines()))
    actions = list(map(json.loads, (out/"actions.jsonl").read_text().splitlines()))
    views = [k for k, s in enumerate(sensors) if s.get("scan", {}).get("ray") == "side"]
    result = dict(directory=str(out), success=True, replay_identical=True, seed=seed,
                  noise_mm=noise_mm, dropout=dropout, views=len(views),
                  error_m=goal["distance"], angle_error_rad=goal["angle_error"],
                  held=goal["held"], tick=end["tick"], completed_at=goal["completed_at"],
                  checkpoints={c["id"]: c["completed_at"] for c in end["checkpoints"]})
    if scene.get("impulses"):
        event = scene["impulses"][0]
        result.update(disturbance_tick=event["tick"], impulse_ns=event["impulse"][0])
    if views:
        before, after = views[-2:]
        for index in (before, after):
            if set(rows[index]["bodies"]["piece"]["contacts"]) != {"finger1", "finger2"}:
                raise RuntimeError("Unexpected support during inspection")
        theta, _, count = measure(sensors[before])
        _, centre, _ = measure(sensors[after])
        q = rows[before]["bodies"]["piece"]["q"]
        actual = 2*math.atan2(q[2], q[3])
        result.update(before_tick=rows[before]["tick"], after_tick=rows[after]["tick"],
                      before_rad=actual, measured_rad=theta, scan_error_rad=abs(actual-theta),
                      face_points=count, after_rad=rows[after]["goal"]["angle_error"],
                      offset_m=sensors[after]["drives"]["x"]["position"]-.4-centre,
                      uncorrected=counterfactual(kx, out, actions, False),
                      turn_only=counterfactual(kx, out, actions, True))
    (out/"summary.json").write_text(json.dumps(result, indent=2) + "\n")
    return result


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--kx", default="./build/kx")
    parser.add_argument("--seed", type=int, help="Randomize workpiece, impulse and depth error")
    parser.add_argument("--impulse", type=float, help="Signed impulse per end in N s, zero disables the disturbance")
    parser.add_argument("--noise-mm", type=float, default=2)
    parser.add_argument("--dropout", type=float, default=.05)
    parser.add_argument("--out", type=Path)
    parser.add_argument("--capture", action="store_true")
    args = parser.parse_args()
    if args.seed is not None and not 0 <= args.seed <= 2147483647:
        parser.error("Seed must be in [0, 2147483647]")
    if not (0 <= args.noise_mm <= 1000 and 0 <= args.dropout <= 1):
        parser.error("Use noise in [0, 1000] mm and dropout in [0, 1]")
    if args.impulse is not None and not -1 <= args.impulse <= 1:
        parser.error("Use an impulse in [-1, 1] N s")
    if args.out:
        args.out.mkdir(parents=True)
    else:
        Path("build").mkdir(exist_ok=True)
        args.out = Path(tempfile.mkdtemp(prefix="dual.", dir="build"))
    print(json.dumps(experiment(args.kx, args.out, args.seed, args.noise_mm, args.dropout,
                                args.capture, args.impulse)))


if __name__ == "__main__":
    main()
