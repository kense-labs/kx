"""Physical mechanisms for two-axis control via an indirectly actuated payload."""

import math
import random

KINDS = ("plate", "crane")
DARK = [28, 45, 63]
TEAL = [26, 116, 125]
STEEL = [161, 185, 199]
ORANGE = [230, 137, 32]
RED = [220, 59, 33]
FLAG = [59, 229, 182]


def box(x, y, z, a, b, c):
    return {"pos": [x, y, z], "half": [a, b, c]}


def drum(x, y, z, r, h, axis="y"):
    part = {"pos": [x, y, z], "radius": r, "height": h}
    if axis == "x":
        part["quat"] = [0, 0, 2**-0.5, 2**-0.5]
    if axis == "z":
        part["quat"] = [2**-0.5, 0, 0, 2**-0.5]
    return part


def part(name, rgb, *shapes, **kwargs):
    return {"id": name, "pos": [0, 0, 0], "rgb": rgb, "shapes": list(shapes), **kwargs}


def drive(kind, a, b, anchor, axis, limit, rate, effort):
    return {
        "type": kind,
        "a": a,
        "b": b,
        "anchor": anchor,
        "axis": axis,
        "low": -limit,
        "high": limit,
        "rate": rate,
        "effort": effort,
        "constraint_hz": 120,
    }


def target(add, gx, y, gz, r):
    # A visual guide around the payload stays clear of the contact solver.
    ticks = []
    for j in range(12):
        a = j * math.tau / 12
        shape = box(gx + r * math.sin(a), y, gz + r * math.cos(a), 0.031, 0.02, 0.023)
        shape["quat"] = [0, math.sin(a / 2), 0, math.cos(a / 2)]
        ticks.append(shape)
    add(part("landing", FLAG, *ticks, visual_only=True))


def plate(scene, rng, x, z, gx, gz):
    scene.update(eye=[0.93, 3.17, 2.65], look=[0, 0.54, 0])
    add = scene["bodies"].append
    radius = rng.uniform(0.082, 0.115)
    add(
        part(
            "base",
            DARK,
            box(0, 0.065, 0, 1.334, 0.065, 1.274),
            *[box(0, 0.392, s * 1.154, 0.20, 0.262, 0.086) for s in (-1, 1)],
        )
    )
    add(
        part(
            "stand",
            TEAL,
            *[box(0, 0.727, s * 1.154, 0.20, 0.073, 0.086) for s in (-1, 1)],
            *[drum(0, 0.75, s * 1.154, 0.134, 0.18, "z") for s in (-1, 1)],
        )
    )
    add(
        part(
            "hubs",
            STEEL,
            *[drum(0, 0.75, s * 1.267, 0.099, 0.049, "z") for s in (-1, 1)],
            *[drum(i * 1.193, 0.156, j * 1.146, 0.074, 0.052) for i in (-1, 1) for j in (-1, 1)],
        )
    )
    add(
        part(
            "controls",
            ORANGE,
            *[drum(0, 0.75, s * 1.307, 0.046, 0.041, "z") for s in (-1, 1)],
            *[box(i * 0.62, 0.159, s * 1.184, 0.332, 0.029, 0.036) for i in (-1, 1) for s in (-1, 1)],
        )
    )
    add(
        part(
            "braces",
            STEEL,
            *[box(s * 1.292, 0.149, 0, 0.026, 0.021, 0.924) for s in (-1, 1)],
            *[box(i * 0.18, 0.278, s * 1.146, 0.05, 0.148, 0.112) for i in (-1, 1) for s in (-1, 1)],
        )
    )
    add(
        part(
            "gimbal",
            ORANGE,
            *[drum(0, 0, s * 1.054, 0.079, 0.04, "z") for s in (-1, 1)],
            *[box(s * 1.105, 0, 0, 0.055, 0.072, 0.92) for s in (-1, 1)],
            *[box(0, 0, s * 0.977, 1.16, 0.072, 0.057) for s in (-1, 1)],
            *[drum(s * 1.032, 0, 0, 0.085, 0.052, "x") for s in (-1, 1)],
            pos=[0, 0.75, 0],
            dynamic=True,
            density=122,
        )
    )
    add(
        part(
            "table",
            TEAL,
            *[box(s * 0.97, 0.081, 0, 0.03, 0.081, 0.86) for s in (-1, 1)],
            *[box(0, 0.081, s * 0.83, 0.94, 0.081, 0.03) for s in (-1, 1)],
            box(0, -0.05, 0, 1, 0.05, 0.86),
            pos=[0, 0.8, 0],
            dynamic=True,
            density=rng.uniform(42, 68),
            friction=rng.uniform(0.5, 0.95),
        )
    )
    add(
        {
            "id": "payload",
            "rgb": RED,
            "pos": [x, 0.8 + radius, z],
            "dynamic": True,
            "radius": radius,
            "contact_recycling": False,
            "density": rng.uniform(104, 174),
            "friction": rng.uniform(0.46, 0.87),
        }
    )
    scene["drives"] = [
        drive("hinge", "stand", "gimbal", [0, 0.75, 0], [0, 0, -1], 0.18, rng.uniform(1.05, 1.65), 250),
        drive("hinge", "gimbal", "table", [0, 0.75, 0], [1, 0, 0], 0.18, rng.uniform(1.05, 1.65), 250),
    ]
    target(add, gx, 0.8 + radius * 0.70, gz, radius + 0.058)
    return 0.8 + radius


def crane(scene, rng, x, z, gx, gz):
    scene.update(eye=[1.32, 2.31, 4.61], look=[0, 1.04, 0])
    add = scene["bodies"].append
    h = 0.73
    length = rng.uniform(0.72, 1.05)
    pivot = h + length
    rail = pivot + 0.412
    add(
        part(
            "base",
            DARK,
            *[box(i * 1.342, 0.059, 0, 0.143, 0.059, 1.325) for i in (-1, 1)],
            *[box(0, 0.059, i * 1.164, 1.199, 0.059, 0.161) for i in (-1, 1)],
            *[
                box(i * 1.342, (rail + 0.118) / 2, j * 1.164, 0.069, (rail - 0.118) / 2, 0.069)
                for i in (-1, 1)
                for j in (-1, 1)
            ],
        )
    )
    corners = [(i * 1.342, j * 1.164) for i in (-1, 1) for j in (-1, 1)]
    add(
        part(
            "pedestals",
            TEAL,
            *[box(u, 0.207, v, 0.126, 0.089, 0.128) for u, v in corners],
            *[box(u, rail - 0.08, v, 0.113, 0.08, 0.11) for u, v in corners],
        )
    )
    add(
        part(
            "caps",
            STEEL,
            *[drum(u, rail + 0.142, v, 0.087, 0.06) for u, v in corners],
            *[box(u, 0.319, v, 0.101, 0.023, 0.109) for u, v in corners],
        )
    )
    add(
        part(
            "guards",
            ORANGE,
            *[box(u, 0.364, v, 0.094, 0.022, 0.096) for u, v in corners],
            *[box(u, rail - 0.195, v, 0.094, 0.035, 0.096) for u, v in corners],
            *[box(0, 0.121, i * 1.253, 1.17, 0.023, 0.042) for i in (-1, 1)],
        )
    )
    add(
        part(
            "guides",
            STEEL,
            *[box(i * 1.342, 0.137, 0, 0.034, 0.021, 1.01) for i in (-1, 1)],
            *[box(i * 1.342, rail + 0.136, 0, 0.034, 0.024, 1.01) for i in (-1, 1)],
        )
    )
    add(
        part(
            "rails",
            TEAL,
            *[box(0, rail + 0.056, i * 1.164, 1.411, 0.056, 0.081) for i in (-1, 1)],
            *[box(i * 1.342, rail + 0.056, 0, 0.069, 0.056, 1.083) for i in (-1, 1)],
        )
    )
    add(
        part(
            "bridge",
            ORANGE,
            *[box(i * 0.085, 0, 0, 0.046, 0.055, 1.084) for i in (-1, 1)],
            *[box(0, 0.018, i * 1.163, 0.163, 0.073, 0.079) for i in (-1, 1)],
            *[box(0, 0.124, i * 1.163, 0.163, 0.033, 0.116) for i in (-1, 1)],
            pos=[x, rail - 0.091, 0],
            dynamic=True,
            density=94,
        )
    )
    add(
        part(
            "car",
            TEAL,
            box(0, 0.067, 0, 0.155, 0.049, 0.124),
            drum(0, -0.007, 0, 0.106, 0.05),
            *[box(0, -0.061, i * 0.109, 0.078, 0.079, 0.028) for i in (-1, 1)],
            pos=[x, pivot + 0.14, z],
            dynamic=True,
            density=255,
        )
    )
    add(
        part(
            "universal",
            ORANGE,
            box(0, 0, 0, 0.081, 0.071, 0.073),
            pos=[x, pivot, z],
            dynamic=True,
            density=550,
        )
    )
    add(
        part(
            "shaft",
            STEEL,
            drum(0, -(length - 0.06) / 2, 0, 0.025, length - 0.18),
            drum(0, 0, 0, 0.062, 0.18, "x"),
            drum(0, -length + 0.147, 0, 0.071, 0.051),
            pos=[x, pivot, z],
            dynamic=True,
            density=190,
        )
    )
    add(
        {
            "id": "payload",
            "rgb": RED,
            "pos": [x, h, z],
            "dynamic": True,
            "radius": 0.121,
            "density": rng.uniform(152, 298),
        }
    )
    joint = [x, pivot, z]
    scene["drives"] = [
        drive("slide", "rails", "bridge", [x, rail, 0], [1, 0, 0], 0.72, rng.uniform(0.8, 1.31), 310),
        drive(
            "slide", "bridge", "car", [x, pivot + 0.26, z], [0, 0, 1], 0.72, rng.uniform(0.8, 1.31), 178
        ),
        dict(drive("hinge", "car", "universal", joint, [0, 0, 1], 0.94, 1, 0), id="pitch", passive=True),
        dict(
            drive("hinge", "universal", "shaft", joint, [1, 0, 0], 0.94, 1, 0), id="roll", passive=True
        ),
        {"id": "clamp", "type": "weld", "a": "shaft", "b": "payload", "constraint_hz": 120},
    ]
    target(add, gx, h + 0.021, gz, 0.195)
    return h


def machine(kind="plate", rig=0, wiring=0, task=0):
    if kind not in KINDS or any(type(i) is not int or not 0 <= i < 2**31 for i in (rig, wiring, task)):
        raise ValueError("Expected a known machine and nonnegative 31-bit seeds")
    rng = random.Random(task)
    sx, sz = rng.choice((-1, 1)), rng.choice((-1, 1))
    x, z = sx * rng.uniform(0.17, 0.25), sz * rng.uniform(0.14, 0.22)
    gx, gz = -sx * rng.uniform(0.18, 0.26), -sz * rng.uniform(0.15, 0.23)
    scene = {"version": 1, "name": kind, "bodies": [], "drives": []}
    builder = plate if kind == "plate" else crane
    h = builder(scene, random.Random(rig), x, z, gx, gz)
    active = scene["drives"][:2]
    if wiring & 4:
        active.reverse()
    for i, motor in enumerate(active):
        motor["id"] = f"m{i}"
        if wiring & (1 << i):
            motor["axis"] = [-v for v in motor["axis"]]
    scene["drives"][:2] = active
    scene["goal"] = {
        "link": "payload",
        "point": [gx, h, gz],
        "hold": 60,
        "radius": 0.05,
        "max_speed": 0.06,
    }
    return scene
