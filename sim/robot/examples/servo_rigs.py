"""Two direct planar positioners with a common visible end effector."""

import math
import random

from motion_rigs import DARK, ORANGE, RED, STEEL, TEAL, box, drive, drum, part, target

KINDS = ("xy", "fivebar")
HEIGHT = 0.935
RADIUS = 0.11
BLUE = [44, 87, 133]
IVORY = [210, 220, 214]


def bed(add, rear, front):
    """Recessed work area, visible scale marks and machined corner plates."""
    centre = (rear + front) / 2
    half = (front - rear) / 2
    add(part("inset", [52, 77, 96], box(0, 0.152, centre, 0.978, 0.023, half)))
    add(
        part(
            "bezel",
            STEEL,
            *[box(s * 1.006, 0.156, centre, 0.028, 0.031, half) for s in (-1, 1)],
            *[box(0, 0.156, v, 0.978, 0.031, 0.025) for v in (rear - 0.025, front + 0.025)],
        )
    )
    add(
        part(
            "scale",
            IVORY,
            *[
                box(i * 0.136, 0.152, front - 0.057, 0.020, 0.029, 0.036 if i % 3 else 0.058)
                for i in range(-6, 7)
            ],
        )
    )
    add(
        part(
            "indices",
            ORANGE,
            *[
                box(s * 0.854, 0.154, centre + t * 0.28, 0.062, 0.028, 0.022)
                for s in (-1, 1)
                for t in (-2, -1, 0, 1, 2)
            ],
        )
    )
    add(
        part(
            "panels",
            BLUE,
            *[box(s * 0.877, 0.15, centre, 0.055, 0.028, half - 0.17) for s in (-1, 1)],
            *[box(s * 0.71, 0.148, centre, 0.022, 0.03, half - 0.17) for s in (-1, 1)],
        )
    )


def xy(scene, rng, x, z):
    """Crossed linear guides under the tool, with a moving two-rail bridge."""
    scene.update(eye=[1.28, 2.48, 2.97], look=[0, 0.48, 0])
    add = scene["bodies"].append
    add(
        part(
            "base",
            DARK,
            box(0, 0.066, 0, 1.405, 0.066, 1.247),
            *[box(i * 1.206, 0.213, 0, 0.108, 0.081, 1.177) for i in (-1, 1)],
        )
    )
    bed(add, -1.073, 1.073)
    add(
        part(
            "couplings",
            STEEL,
            *[drum(i * 1.206, 0.419, j * 1.159, 0.048, 0.074) for i in (-1, 1) for j in (-1, 1)],
            *[drum(i * 1.204, 0.266, j * 1.197, 0.078, 0.096, "z") for i in (-1, 1) for j in (-1, 1)],
        )
    )
    add(
        part(
            "belts",
            TEAL,
            *[box(i * 1.352, 0.165, 0, 0.025, 0.037, 1.128) for i in (-1, 1)],
            *[box(0, 0.161, j * 1.183, 0.84, 0.029, 0.035) for j in (-1, 1)],
        )
    )
    add(part("tracks", STEEL, *[box(i * 1.206, 0.328, 0, 0.054, 0.034, 1.177) for i in (-1, 1)]))
    add(
        part(
            "ends",
            TEAL,
            *[box(i * 1.206, 0.363, j * 1.157, 0.106, 0.069, 0.042) for i in (-1, 1) for j in (-1, 1)],
        )
    )
    add(
        part(
            "bridge",
            ORANGE,
            *[box(i * 1.206, -0.034, 0, 0.11, 0.07, 0.131) for i in (-1, 1)],
            *[box(0, 0.023, i * 0.076, 1.096, 0.049, 0.043) for i in (-1, 1)],
            pos=[0, 0.466, z],
            density=rng.uniform(115, 170),
            dynamic=True,
        )
    )
    add(
        part(
            "sled",
            TEAL,
            box(0, 0, 0, 0.158, 0.062, 0.149),
            drum(0, 0.096, 0, 0.112, 0.068),
            drum(0, 0.178, 0, 0.067, 0.096),
            pos=[x, 0.6, z],
            dynamic=True,
            density=rng.uniform(146, 245),
        )
    )
    scene["drives"] = [
        drive("slide", "bridge", "sled", [x, 0.538, z], [1, 0, 0], 0.72, rng.uniform(0.95, 1.45), 235),
        drive("slide", "tracks", "bridge", [0, 0.36, z], [0, 0, 1], 0.72, rng.uniform(0.95, 1.45), 520),
    ]
    return "sled"


def link(name, rgb, start, end, y, height, weight):
    """Forked link in the horizontal plane. Its origin is the first axle."""
    dx, dz = end[0] - start[0], end[1] - start[1]
    angle = math.atan2(dx, dz)
    length = math.hypot(dx, dz)
    shapes = [drum(0, 0, 0, 0.105, height), drum(dx, 0, dz, 0.105, height)]
    for side in (-1, 1):
        rail = box(
            dx / 2 + side * 0.046 * dz / length,
            0,
            dz / 2 - side * 0.046 * dx / length,
            0.026,
            0.038,
            length / 2 - 0.091,
        )
        rail["quat"] = [0, math.sin(angle / 2), 0, math.cos(angle / 2)]
        shapes.append(rail)
    return part(name, rgb, *shapes, pos=[start[0], y, start[1]], dynamic=True, density=weight)


def fivebar(scene, rng, x, z):
    """Two powered shoulders close a five-bar chain via three free bearings."""
    scene.update(eye=[1.27, 3.08, 2.41], look=[0, 0.36, -0.56])
    add = scene["bodies"].append
    spacing = rng.uniform(0.33, 0.37)
    rear = -rng.uniform(1.515, 1.585)
    add(
        part(
            "base",
            DARK,
            box(0, 0.06, -0.55, 1.444, 0.06, 1.316),
            box(0, 0.169, rear, 0.647, 0.049, 0.177),
        )
    )
    bed(add, -0.99, 0.624)
    add(
        part(
            "pillars",
            STEEL,
            *[drum(i * 1.269, 0.157, j, 0.076, 0.074) for i in (-1, 1) for j in (-1.689, 0.547)],
            *[drum(i * spacing, 0.233, rear, 0.191, 0.061) for i in (-1, 1)],
        )
    )
    add(
        part(
            "conduit",
            TEAL,
            *[box(i * 1.272, 0.153, -0.583, 0.079, 0.033, 0.899) for i in (-1, 1)],
            *[box(i * 0.834, 0.152, rear, 0.238, 0.032, 0.071) for i in (-1, 1)],
        )
    )
    for i, side in enumerate((-1, 1)):
        add(
            part(
                "vents" + str(i),
                DARK,
                *[
                    box(side * 1.272, 0.169, -0.587 + 0.122 * j, 0.059, 0.023, 0.025)
                    for j in range(-6, 7)
                ],
            )
        )
    add(
        part(
            "trim",
            ORANGE,
            *[box(i * 0.841, 0.184, rear, 0.197, 0.022, 0.026) for i in (-1, 1)],
            *[box(i * 1.122, 0.153, -0.583, 0.023, 0.033, 0.735) for i in (-1, 1)],
        )
    )
    add(part("motors", TEAL, *[drum(s * spacing, 0.284, rear, 0.157, 0.132) for s in (-1, 1)]))
    shoulder, passive = [], []
    for i, side in enumerate((-1, 1)):
        a = side * spacing
        proximal, distal = rng.uniform(0.87, 0.93), rng.uniform(1.15, 1.21)
        # Start on the uncrossed branch with both elbows facing outward.
        distance = math.hypot(x - a, z - rear)
        beta = math.acos((proximal**2 + distance**2 - distal**2) / (2 * proximal * distance))
        theta = math.atan2(x - a, z - rear) + side * beta
        elbow = (a + proximal * math.sin(theta), rear + proximal * math.cos(theta))
        first, second = f"arm{i}", f"rod{i}"
        upper = link(first, ORANGE, (a, rear), elbow, 0.414, 0.128, rng.uniform(178, 242))
        lower = link(
            second,
            BLUE if i == 0 else TEAL,
            (x, z),
            elbow,
            0.552 + 0.155 * i,
            0.126,
            rng.uniform(97, 136),
        )
        if i == 1:
            lower["shapes"].extend(
                [
                    drum(0, 0.091, 0, 0.074, 0.056),
                    drum(0, -0.076, 0, 0.069, 0.052),
                    drum(elbow[0] - x, -0.143, elbow[1] - z, 0.079, 0.16),
                ]
            )
        add(upper)
        add(lower)
        shoulder.append(
            drive(
                "hinge", "motors", first, [a, 0.414, rear], [0, 1, 0], 1.0, rng.uniform(1.21, 1.86), 180
            )
        )
        pivot = drive("hinge", first, second, [elbow[0], 0.485, elbow[1]], [0, 1, 0], math.pi, 1, 0)
        passive.append(dict(pivot, id=f"elbow{i}", passive=True))
    wrist = drive("hinge", "rod0", "rod1", [x, 0.63, z], [0, 1, 0], math.pi, 1, 0)
    scene["drives"] = shoulder + passive + [dict(wrist, id="pin", passive=True)]
    return "rod1"


def machine(kind, rig=0, wiring=0, task=0):
    if kind not in KINDS or any(type(i) is not int or not 0 <= i < 2**31 for i in (rig, wiring, task)):
        raise ValueError("Expected xy or fivebar and nonnegative 31-bit seeds")
    rng = random.Random(task)
    sx, sz = rng.choice((-1, 1)), rng.choice((-1, 1))
    x, z = sx * rng.uniform(0.23, 0.29), sz * rng.uniform(0.09, 0.123)
    gx, gz = -sx * rng.uniform(0.23, 0.29), -sz * rng.uniform(0.09, 0.123)
    scene = {
        "version": 1,
        "name": kind,
        "bodies": [],
        "drives": [],
        "substeps": 12 if kind == "fivebar" else 8,
    }
    builder = xy if kind == "xy" else fivebar
    tool = builder(scene, random.Random(rig), x, z)
    scene["bodies"].append(
        {
            "id": "payload",
            "dynamic": True,
            "pos": [x, HEIGHT, z],
            "radius": RADIUS,
            "rgb": RED,
            "density": 68,
        }
    )
    scene["drives"].append({"type": "weld", "id": "fix", "a": tool, "b": "payload"})
    for d in scene["drives"]:
        d["constraint_hz"] = 30 * scene["substeps"]
    active = scene["drives"][:2]
    if wiring & 4:
        active.reverse()
    for i, motor in enumerate(active):
        motor["id"] = f"m{i}"
        if wiring & (1 << i):
            motor["axis"] = [-v for v in motor["axis"]]
    scene["drives"][:2] = active
    target(scene["bodies"].append, gx, HEIGHT - 0.045, gz, RADIUS + 0.058)
    scene["goal"] = {
        "link": "payload",
        "point": [gx, HEIGHT, gz],
        "hold": 60,
        "radius": 0.05,
        "max_speed": 0.06,
    }
    return scene
