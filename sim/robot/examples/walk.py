"""Emit the Walker demonstration's eight hinge targets as KX JSON Lines."""
import json
from math import acos, atan2, cos, hypot, pi, sin


# Lengths between joint anchors in scenes/walker.json, in metres.
THIGH, SHIN = 0.315, 0.335
LEGS = ("fl", "fr", "rl", "rr")
PERIOD = 108  # simulation ticks per stride at 120 Hz
INTERVAL = 6  # update the servos at 20 Hz
CYCLES = 6
STANCE = 0.625


def angles(leg, forward, down):
    """Planar two-link IK, mirrored for the rear legs.

    At zero angle the thigh points away from the trunk, the shin down.
    The hip and knee both rotate about world +Z in the initial pose.
    """
    side = 1 if leg.startswith("f") else -1
    distance = hypot(forward, down)
    hip_offset = acos((THIGH**2 + distance**2 - SHIN**2) / (2 * THIGH * distance))
    hip = atan2(down, side * forward) - hip_offset
    knee = pi / 2 - acos((distance**2 - THIGH**2 - SHIN**2) / (2 * THIGH * SHIN))
    return {leg + "_hip": round(-side * hip, 5), leg + "_knee": round(side * knee, 5)}


def targets(cycle):
    # Ease the stride in and out over half a period. The diagonal pairs
    # overlap in stance so the next pair can land before the last one lifts.
    scale = min(1, 2 * cycle, 2 * (CYCLES - cycle))
    pose = {}
    for leg in LEGS:
        phase = (cycle + (0 if leg in ("fl", "rr") else 0.5)) % 1
        if phase < STANCE:
            travel = 1 - 2 * phase / STANCE
            lift = 0
        else:
            swing = pi * (phase - STANCE) / (1 - STANCE)
            travel = -cos(swing)
            lift = sin(swing)**2
        offset = 0.06 if leg.startswith("f") else -0.06
        pose.update(angles(leg, offset + 0.095 * scale * travel, 0.55 - 0.09 * scale * lift))
    return pose


def actions():
    yield {"op": "step", "ticks": 30}
    # Rise from the folded pose, then settle before transferring weight.
    stand = targets(0)
    for i in range(1, 17):
        yield {"op": "step", "ticks": INTERVAL,
               "set": {k: round(v * i / 16, 5) for k, v in stand.items()}}
    yield {"op": "step", "ticks": 60}
    for tick in range(0, PERIOD * CYCLES + 1, INTERVAL):
        yield {"op": "step", "ticks": INTERVAL, "set": targets(tick / PERIOD)}
    # The last target is the standing pose. Keep sampling through the stop.
    for _ in range(10):
        yield {"op": "step", "ticks": 30}


if __name__ == "__main__":
    for action in actions():
        print(json.dumps(action, separators=(",", ":")))
