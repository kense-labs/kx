"""Interchangeable physical two-axis positioners for the KX transfer gripper."""

import math
import random

KINDS = ("cart", "skew", "polar", "scara")
HOME = (-0.4, 0.0)
FRAME = [55, 86, 110]
BOOM = [232, 145, 37]
WRIST = [63, 129, 149]


def box(x, y, z, a, b, c, yaw=0):
    return dict(pos=[x, y, z], half=[a, b, c], quat=[0, math.sin(yaw / 2), 0, math.cos(yaw / 2)])


def drum(x, y, z, r, h):
    return dict(pos=[x, y, z], radius=r, height=h)


def drive(joint, axis, anchor, low, high):
    hinge = joint == "hinge"
    return dict(
        type=joint,
        axis=axis,
        anchor=anchor,
        low=low,
        high=high,
        rate=1.4 if hinge else 1.3,
        effort=1400 if hinge else 720,
    )


def linear(rng, skew):
    side = rng.choice((-1, 1))
    angle = side * rng.uniform(0.075, 0.14) if skew else 0.0
    cross = -side * rng.uniform(0.17, 0.27) if skew else 0.0
    c, s = math.cos(angle), math.sin(angle)
    dx, dz = math.sin(cross), math.cos(cross)
    span = rng.uniform(2.075, 2.22)
    depth = rng.uniform(1.10, 1.18)
    rail = dict(
        id="rail",
        pos=[0, 2.56, 0],
        rgb=FRAME,
        shapes=[
            box(0, 0, 0, span, 0.080, 0.135, angle),
            *[
                box(d * c, -1.32, -d * s, 0.079, 1.24, 0.108, angle)
                for d in (-span + 0.085, span - 0.085)
            ],
            *[
                box(d * c, -2.51, -d * s, 0.156, 0.05, 0.28, angle)
                for d in (-span + 0.085, span - 0.085)
            ],
        ],
    )
    # The home bearing sits at X=-.4. Offset the gantry axis so that the
    # bearing stays centred on its track over the full stroke.
    rail["pos"][2] = -0.4 * math.tan(angle)
    bridge = dict(
        id="bridge",
        pos=[-0.4, 2.385, 0],
        dynamic=True,
        density=172,
        rgb=BOOM,
        shapes=[
            box(0, 0.062, 0, 0.162, 0.032, 0.142, angle),
            box(0, -0.03, 0, 0.089, 0.060, depth, cross),
        ],
    )
    sled = dict(
        id="sled",
        pos=[-0.4, 2.19, 0],
        dynamic=True,
        density=305,
        rgb=WRIST,
        shapes=[
            box(0, 0.027, 0, 0.146, 0.075, 0.156, cross),
            drum(0, -0.08, 0, 0.100, 0.064),
        ],
    )
    return [rail, bridge, sled], [
        drive("slide", [c, 0, -s], [-0.4, 2.47, 0], -1.25, 1.95),
        drive("slide", [dx, 0, dz], [-0.4, 2.29, 0], -0.90, 1.0),
    ]


def rotary(rng, scara):
    x, z = rng.uniform(-0.12, 0.12), -rng.uniform(1.2, 1.4)
    rail = dict(
        id="rail",
        pos=[x, 0, z],
        rgb=FRAME,
        shapes=[
            drum(0, 0.064, 0, 0.247, 0.128),
            drum(0, 1.188, 0, 0.113, 2.12),
            drum(0, 2.293, 0, 0.158, 0.09),
        ],
    )
    dx, dz = HOME[0] - x, HOME[1] - z
    bearing = math.atan2(dx, dz)
    radius = math.hypot(dx, dz)
    main = drive("hinge", [0, 1, 0], [x, 2.45, z], -1.40, 1.48)
    if scara:
        first = rng.uniform(1.36, 1.48)
        second = rng.uniform(1.25, 1.34)
        elbow = rng.choice((-1, 1)) * math.acos(
            (radius**2 - first**2 - second**2) / (2 * first * second)
        )
        bearing -= math.atan2(second * math.sin(elbow), first + second * math.cos(elbow))
        tx, tz = first * math.sin(bearing), first * math.cos(bearing)
        end_angle = bearing + elbow
        tool = dict(
            id="sled",
            pos=[-0.4, 2.19, 0],
            dynamic=True,
            density=205,
            rgb=WRIST,
            shapes=[
                drum(0, 0, 0, 0.135, 0.182),
                drum(x + tx + 0.4, 0.031, z + tz, 0.122, 0.208),
                box(
                    -second * math.sin(end_angle) / 2,
                    0,
                    -second * math.cos(end_angle) / 2,
                    0.076,
                    0.063,
                    second / 2 - 0.094,
                    end_angle,
                ),
            ],
        )
        # Keep the wrist outside the pedestal even at the folded hard stop.
        limits = sorted((math.copysign(a, elbow) - elbow for a in (0.65, 2.70)))
        fore = drive("hinge", [0, 1, 0], [x + tx, 2.325, z + tz], *limits)
    else:
        first = rng.uniform(2.49, 2.58)
        tx, tz = first * math.sin(bearing), first * math.cos(bearing)
        tool = dict(
            id="sled",
            pos=[-0.4, 2.222, 0],
            dynamic=True,
            density=285,
            rgb=WRIST,
            shapes=[
                box(0, 0.040, 0, 0.135, 0.087, 0.148, bearing),
                drum(0, -0.087, 0, 0.099, 0.080),
            ],
        )
        fore = drive("slide", [dx / radius, 0, dz / radius], [-0.4, 2.35, 0], -0.60, 0.88)
    boom = dict(
        id="bridge",
        pos=[x, 2.45, z],
        dynamic=True,
        density=155,
        rgb=BOOM,
        shapes=[
            drum(0, 0, 0, 0.152, 0.218),
            box(tx / 2, 0, tz / 2, 0.10, 0.083, first / 2 - 0.101, bearing),
            drum(tx, 0, tz, 0.123, 0.218),
        ],
    )
    if scara:
        # A pair of widely spaced spars gives the shoulder enough axial
        # inertia to support the off-axis forearm, tool and suspended load.
        c, s = math.cos(bearing), math.sin(bearing)
        boom.update(
            density=690,
            shapes=[
                drum(0, 0, 0, 0.190, 0.218),
                drum(tx, 0, tz, 0.190, 0.218),
                *[box(s * d, 0, c * d, 0.242, 0.090, 0.042, bearing) for d in (0.232, first - 0.232)],
                *[
                    box(tx / 2 + c * d, 0, tz / 2 - s * d, 0.049, 0.084, first / 2 - 0.274, bearing)
                    for d in (-0.193, 0.193)
                ],
                box(tx / 2, 0, tz / 2, 0.144, 0.068, 0.038, bearing),
            ],
        )
    return [rail, boom, tool], [main, fore]


def configure(scene, kind, rig=0, wiring=0):
    """Replace the two horizontal drives in a fresh grip.machine scene."""
    if kind not in KINDS or type(rig) is not int or not 0 <= rig < 2**31:
        raise ValueError("Invalid transfer positioner or rig seed")
    if type(wiring) is not int or not 0 <= wiring < 8:
        raise ValueError("Invalid transfer wiring")
    rng = random.Random(rig)
    if kind in ("cart", "skew"):
        bodies, motors = linear(rng, kind == "skew")
    else:
        bodies, motors = rotary(rng, kind == "scara")
    for motor, (parent, child) in zip(motors, [("rail", "bridge"), ("bridge", "sled")]):
        motor.update(a=parent, b=child)
    if wiring & 4:
        motors.reverse()
    for i, motor in enumerate(motors):
        motor["id"] = f"m{i}"
        if wiring & (1 << i):
            motor["axis"] = [-v for v in motor["axis"]]
            motor["low"], motor["high"] = -motor["high"], -motor["low"]
    parts = {b["id"]: b for b in bodies}
    scene["bodies"] = [parts.get(b["id"], b) for b in scene["bodies"]]
    others = [d for d in scene["drives"] if d["id"] not in ("x", "z")]
    next(d for d in others if d["id"] == "yaw").update(low=-3.0, high=3.0)
    scene["drives"] = motors + others
    return scene
