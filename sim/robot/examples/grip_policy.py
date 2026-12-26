"""Identify slip on a short lift, then transfer with a measured grip."""

import json
from statistics import median
import sys

from grip_vision import locate

TRAYS = {"near": 0.36, "far": 0.04}
MODES = ("adapt", "light", "firm")


def transfer(
    request, destination, mode="adapt", max_effort=40.0, report=lambda event: None, *, motion=None
):
    max_effort = float(max_effort)
    if not 4 <= max_effort <= 40 or destination not in TRAYS or mode not in MODES:
        raise ValueError("Invalid instruction")

    def step(ticks, effort=None, **targets):
        cmd = dict(op="step", ticks=ticks, set=targets)
        if effort is not None:
            cmd["effort"] = dict(jaw1=effort, jaw2=effort)
        return request(**cmd)

    def wrist(state):
        sensor = state["wrench"]["wrist"]
        if not sensor["valid"] or abs(state["drives"]["lower"]["speed"]) > 0.005:
            raise RuntimeError("Wrist not at rest")
        return sensor["force"][1]

    def normal(state):
        values = [state["touch"][key]["force"] for key in ("finger1", "finger2")]
        if min(values) < 1.0:
            raise RuntimeError("Contact lost")
        return sum(values)

    def sample(holding=True):
        gaps, loads, forces = [], [], []
        for _ in range(14):
            state = step(2)
            gap = state["rays"]["gap"]["distance"]
            if gap is not None:
                gaps.append(gap)
            if holding:
                forces.append(normal(state))
                loads.append(wrist(state) - tare)
            if len(gaps) >= 7:
                break
        if len(gaps) < 4 or max(gaps) - min(gaps) > 0.014:
            raise RuntimeError("Unstable palm range")
        if not holding:
            return median(gaps)
        return state, median(gaps), median(loads), median(forces)

    def move(state, ticks, **targets):
        start = {k: state["drives"][k]["target"] for k in targets}
        inc = 1 if delicate else 2 if "lower" in targets else 6
        for i in range(inc, ticks + 1, inc):
            t = i / ticks
            u = t**3 * (10 - 15 * t + 6 * t * t)
            state = step(inc, **{k: round(start[k] + u * (v - start[k]), 6) for k, v in targets.items()})
            normal(state)
        state = step(64)
        normal(state)
        return state

    request()
    step(96)
    tare = median(wrist(step(3)) for _ in range(5))
    image = request(op="scan", ray="top", width=128, height=96)
    calibration = {}
    x, z, yaw, width, top, _ = locate(image["scan"], calibration)
    report(
        dict(
            event="locate",
            tick=image["tick"],
            camera=calibration,
            xz=[x, z],
            yaw=yaw,
            width_m=width,
            top_m=top,
            tare_n=tare,
        )
    )
    if motion is not None and "seat" in image["rays"]:
        seat = request(op="scan", ray="seat", width=128, height=96)
        motion.inspect(seat)
    if motion is None:
        step(236, x=round(x + 0.4, 5), z=round(z, 5), yaw=round(yaw, 5))
    else:
        motion.approach(step, x, z, yaw)
    origin = 1.28 if motion is None else motion.height - 0.06
    if abs(origin - sample(False) - top) > 0.022:
        raise RuntimeError("Wrist did not confirm the top face")
    depth = round(min(0.733, 1.28 - top - 0.044) + (origin - 1.28), 5)
    if motion is not None and motion.seat:
        depth = round(depth - 0.054, 5)
    step(220, lower=depth)
    closure = round(min(0.15, 0.188 - width / 2 + 0.022), 5)
    effort = min(max_effort, 32.0) if mode == "firm" else 4.0
    state = step(180, effort, jaw1=closure, jaw2=closure)
    normal(state)
    closed = sum(state["drives"][j]["position"] for j in ("jaw1", "jaw2")) / 2
    grip = round(min(0.15, closed + 0.005), 6)
    step(60, jaw1=grip, jaw2=grip)
    for attempt in range(2):
        _, base, _, _ = sample()
        for i in range(1, 11):
            normal(step(6, lower=round(depth - 0.003 * i, 6)))
        step(60)
        state, gap, weight, total = sample()
        slip = gap - base
        report(
            dict(
                event="probe",
                tick=state["tick"],
                effort_n=effort,
                slip_m=slip,
                normal_n=total,
                wrist_delta_n=weight,
            )
        )
        if -0.007 < slip < 0.010 and weight > 0.5:
            break
        step(96, lower=depth)
        if mode != "adapt" or attempt or slip < 0.019 or weight <= 0:
            step(160, jaw1=0, jaw2=0)
            raise RuntimeError("Unstable trial lift")
        # During gross slip on the stand, the residual vertical load is
        # friction-limited. Size each actuator for a 1.6 kg working load.
        # A split contact may report less force at the last solver
        # substep. Use the larger denominator to avoid under-sizing.
        mu = weight / max(total, 2 * effort)
        requested = round(max(6.0, 1.6 * 9.81 * 1.25 / (2 * mu)), 3)
        # Try a gentler squeeze when it can still support the rated
        # load with a 6% margin, then verify on the same short lift.
        if 2 * mu * 8.55 >= 1.6 * 9.81 * 1.06:
            requested = min(requested, 8.55)
        if requested > max_effort:
            step(160, jaw1=0, jaw2=0)
            raise RuntimeError("Required effort exceeds the operator limit")
        effort = requested
        state = step(56, effort)
        report(dict(event="adjust", tick=state["tick"], mu_est=mu, effort_n=effort))

    # A light vertical test need not exercise the side torque of a
    # turn. Leave some force margin before rotating a rectangular part.
    if (
        mode == "adapt"
        and motion is not None
        and motion.seat
        and motion.seat[2] is not None
        and effort < min(7.6, max_effort)
    ):
        effort = min(7.6, max_effort)
        reserve = round(min(0.15, closed + 0.009), 6)
        state = step(40, effort, jaw1=reserve, jaw2=reserve)
        normal(state)
        report(dict(event="turn", tick=state["tick"], effort_n=effort))
    delicate = weight > 12 and effort < 10
    high = move(state, 480 if delicate else 324, lower=0)
    if motion is None:
        across = move(high, 720 if delicate else 480, x=1.4, z=TRAYS[destination])
    else:
        across = motion.carry(step, normal, high, 1.0, TRAYS[destination], delicate)
    _, gap, _, _ = sample()
    drift = gap - base
    if not -0.012 < drift < 0.070:
        raise RuntimeError("Excessive in-hand displacement")
    drop_depth = depth if motion is None else depth + (motion.height - 0.06 - origin)
    dock = move(across, 480 if delicate else 312, lower=round(drop_depth - 0.03 - max(0, drift), 5))
    report(dict(event="dock", tick=dock["tick"], drift_m=drift, tray=destination))
    # Lower the last few centimetres until the tray takes the load.
    level = dock["drives"]["lower"]["target"]
    for n in range(1, 121):
        state = step(4, lower=round(level + n * 0.0005, 6))
        normal(state)
        # A falling reaction at nearly constant descent speed signals
        # that the tray is supporting the part. Arrest the downstroke.
        sensor = state["wrench"]["wrist"]
        if sensor["valid"] and sensor["force"][1] - tare < weight * 0.65:
            stop = state["drives"]["lower"]["position"]
            step(26, lower=round(stop + 0.00015, 6))
            state, _, remaining, _ = sample()
            if remaining < weight * 0.75:
                report(dict(event="land", tick=state["tick"], wrist_delta_n=remaining))
                break
    else:
        raise RuntimeError("No support under payload")
    released = step(160, jaw1=0, jaw2=0)
    if any(t["contact"] for t in released["touch"].values()):
        raise RuntimeError("Release incomplete")
    step(220, lower=0)


def main():
    sys.stdout.reconfigure(newline="\n")
    sys.stderr.reconfigure(newline="\n")
    def request(**cmd):
        if cmd:
            print(json.dumps(cmd, separators=(",", ":")), flush=True)
        state = json.loads(input())
        if not state["ok"]:
            raise RuntimeError("Invalid response")
        return state

    def report(event):
        print(json.dumps(event), file=sys.stderr, flush=True)

    try:
        transfer(request, *sys.argv[1:], report=report)
    except RuntimeError as err:
        report(dict(event="stop", reason=str(err)))
    print('{"op":"done"}', flush=True)


if __name__ == "__main__":
    main()
