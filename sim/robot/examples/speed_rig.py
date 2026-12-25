"""Velocity-controlled orthogonal traction stage with gravity-loaded rollers."""

import random

from motion_rigs import DARK, ORANGE, RED, STEEL, TEAL, box, drive, drum, part, target

BLUE = [43, 79, 119]
IVORY = [202, 215, 207]


def housing(add):
    """Two finned service covers below the travel envelope."""
    add(
        part(
            "stops",
            TEAL,
            *[box(i * 1.174, 0.239, j * 1.242, 0.129, 0.099, 0.043) for i in (-1, 1) for j in (-1, 1)],
            *[box(0, 0.205, j * 1.244, 0.153, 0.065, 0.038) for j in (-1, 1)],
        )
    )
    add(
        part(
            "fasteners",
            STEEL,
            *[drum(i * 1.174, 0.34, j * 1.242, 0.049, 0.041) for i in (-1, 1) for j in (-1, 1)],
            *[drum(i * 0.075, 0.218, j * 1.278, 0.036, 0.046, "z") for i in (-1, 1) for j in (-1, 1)],
        )
    )
    add(
        part(
            "guards",
            BLUE,
            *[box(i * 1.336, 0.167, 0, 0.039, 0.027, 1.135) for i in (-1, 1)],
            *[box(i * 0.581, 0.15, 0, 0.391, 0.026, 1.161) for i in (-1, 1)],
        )
    )
    add(
        part(
            "cases",
            TEAL,
            *[box(i * 0.578, 0.17, j * 0.847, 0.312, 0.031, 0.251) for i in (-1, 1) for j in (-1, 1)],
            *[box(i * 0.583, 0.167, 0, 0.307, 0.026, 0.439) for i in (-1, 1)],
        )
    )
    add(
        part(
            "labels",
            IVORY,
            *[box(i * 0.578, 0.184, j * 0.536, 0.224, 0.02, 0.026) for i in (-1, 1) for j in (-1, 1)],
            *[box(i * 0.308, 0.188, 0, 0.023, 0.021, 0.392) for i in (-1, 1)],
        )
    )
    add(
        part(
            "bumpers",
            ORANGE,
            *[box(i * 0.595, 0.188, j * 1.152, 0.329, 0.027, 0.028) for i in (-1, 1) for j in (-1, 1)],
            *[box(i * 0.853, 0.181, 0, 0.023, 0.027, 0.392) for i in (-1, 1)],
        )
    )
    for i in (-1, 1):
        add(
            part(
                "vents_left" if i < 0 else "vents_right",
                DARK,
                *[
                    box(i * 0.578, 0.189, j * 0.847 + 0.071 * t, 0.247, 0.021, 0.020)
                    for j in (-1, 1)
                    for t in range(-2, 3)
                ],
            )
        )


def guide(name, parent, child, point, axis, bound):
    return dict(drive("slide", parent, child, point, axis, bound, 1, 0), id=name, passive=True)


def machine(rig=0, wiring=0, task=0):
    if any(type(i) is not int or not 0 <= i < 2**31 for i in (rig, wiring, task)):
        raise ValueError("Expected nonnegative 31-bit seeds")
    task_rng = random.Random(task)
    sx, sz = task_rng.choice((-1, 1)), task_rng.choice((-1, 1))
    x, z = sx * task_rng.uniform(0.17, 0.25), sz * task_rng.uniform(0.14, 0.22)
    gx, gz = -sx * task_rng.uniform(0.18, 0.26), -sz * task_rng.uniform(0.15, 0.23)
    rng = random.Random(rig)
    rz, rx = rng.uniform(0.087, 0.105), rng.uniform(0.087, 0.105)
    y0 = 0.24
    yz = y0 + rz
    top = yz + 0.193
    yx = top + rx
    h = yx + 0.30
    scene = {
        "version": 1,
        "name": "traction",
        "substeps": 8,
        "eye": [1.80, 1.90, 3.40],
        "look": [0, 0.43, 0],
        "bodies": [],
    }
    add = scene["bodies"].append
    add(part("base", DARK, box(0, 0.07, 0, 1.413, 0.07, 1.302)))
    housing(add)
    add(
        part(
            "rail",
            STEEL,
            box(0, 0.19, 0, 0.119, 0.05, 1.205),
            *[box(i * 1.174, 0.19, 0, 0.081, 0.05, 1.205) for i in (-1, 1)],
            friction=rng.uniform(1.12, 1.55),
        )
    )
    # Each axis has one passive carriage and one free vertical slide.
    # Gravity transmits the normal load through the spherical drive wheel.
    add(
        part(
            "runner",
            BLUE,
            *[box(i * 1.174, 0, 0, 0.102, 0.071, 0.145) for i in (-1, 1)],
            pos=[0, 0.311, z],
            dynamic=True,
            density=175,
        )
    )
    add(
        part(
            "bridge",
            ORANGE,
            box(0, 0.142, 0, 1.246, 0.051, 0.135),
            *[box(i * 0.116, 0.041, 0, 0.026, 0.079, 0.061) for i in (-1, 1)],
            *[box(i * 1.174, 0.048, 0, 0.077, 0.043, 0.099) for i in (-1, 1)],
            pos=[0, yz, z],
            dynamic=True,
            density=rng.uniform(77, 103),
            friction=rng.uniform(1.12, 1.55),
        )
    )
    add(
        part(
            "cross",
            BLUE,
            *[box(0, 0, i * 0.172, 0.135, 0.045, 0.032) for i in (-1, 1)],
            pos=[x, top + 0.025, z],
            dynamic=True,
            density=148,
        )
    )
    add(
        part(
            "sled",
            TEAL,
            box(0, 0.133, 0, 0.142, 0.042, 0.175),
            *[box(0, 0.048, i * 0.116, 0.067, 0.08, 0.026) for i in (-1, 1)],
            drum(0, 0.186, 0, 0.086, 0.044),
            pos=[x, yx, z],
            dynamic=True,
            density=rng.uniform(93, 128),
        )
    )
    motors = []
    for name, parent, pos, axis, radius in (
        ("wheel_x", "sled", [x, yx, z], [0, 0, -1], rx),
        ("wheel_z", "bridge", [0, yz, z], [1, 0, 0], rz),
    ):
        add(
            {
                "id": name,
                "dynamic": True,
                "pos": pos,
                "radius": radius,
                "density": 185,
                "rgb": DARK,
                "friction": 1.31,
                "contact_recycling": False,
            }
        )
        motors.append(
            {
                "type": "spin",
                "a": parent,
                "b": name,
                "anchor": pos[:],
                "axis": axis,
                "rate": rng.uniform(0.94, 1.14) / radius,
                "effort": 16,
            }
        )
    add({"id": "payload", "pos": [x, h, z], "radius": 0.11, "density": 66, "dynamic": True, "rgb": RED})
    if wiring & 4:
        motors.reverse()
    for i, motor in enumerate(motors):
        motor["id"] = f"m{i}"
        if wiring & (1 << i):
            motor["axis"] = [-v for v in motor["axis"]]
    scene["drives"] = motors + [
        guide("guide_z", "rail", "runner", [0, 0.28, z], [0, 0, 1], 0.81),
        guide("preload_z", "runner", "bridge", [0, yz, z], [0, 1, 0], 0.038),
        guide("guide_x", "bridge", "cross", [x, top, z], [1, 0, 0], 0.81),
        guide("preload_x", "cross", "sled", [x, yx, z], [0, 1, 0], 0.038),
        {"id": "fix", "type": "weld", "a": "sled", "b": "payload"},
    ]
    for d in scene["drives"]:
        d["constraint_hz"] = 240
    target(add, gx, h - 0.04, gz, 0.17)
    scene["goal"] = {
        "link": "payload",
        "point": [gx, h, gz],
        "radius": 0.05,
        "max_speed": 0.06,
        "hold": 60,
    }
    return scene
