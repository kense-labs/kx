"""Eight independently actuated physical notes or stamping stations."""

import math
import random

KINDS = ("keys", "press")
DOWN = 0.18
PITCH = 0.235
NAMES = ("C4", "D4", "E4", "F4", "G4", "A4", "B4", "C5")
INK = [27, 40, 53]
TEAL = [38, 101, 120]
GOLD = [231, 159, 53]
BRASS = [198, 122, 52]
STEEL = [158, 181, 186]
RED = [189, 64, 42]
IVORY = [242, 235, 208]


def box(x, y, z, a, b, c):
    return {"pos": [x, y, z], "half": [a, b, c]}


def cylinder(x, y, z, r, h, side=False):
    part = {"pos": [x, y, z], "radius": r, "height": h}
    if side:
        part["quat"] = [0, 0, math.sqrt(0.5), math.sqrt(0.5)]
    return part


def fixed(name, rgb, *shapes):
    return {"id": name, "pos": [0, 0, 0], "shapes": list(shapes), "rgb": rgb}


def cabinet(body, keys):
    """Static enclosure, spaced action bearings and trim, all in metres."""
    body({"id": "frame", "pos": [0, 0.066, 0], "half": [1.09, 0.066, 0.625], "rgb": INK})
    body(
        fixed(
            "brackets",
            TEAL if keys else INK,
            *[box(x, 0.188, 0, 0.076, 0.056, 0.577) for x in (-1.008, 1.008)],
            box(0, 0.166, 0.527, 0.925, 0.034, 0.047),
            box(0, 0.155, -0.527, 0.925, 0.023, 0.047),
        )
    )
    body(
        fixed(
            "trim",
            BRASS if keys else GOLD,
            box(0, 0.073, 0.638, 1.036, 0.021, 0.020),
            *[box(x, 0.262, 0, 0.068, 0.02, 0.535) for x in (-1.008, 1.008)],
        )
    )
    body(
        fixed(
            "bolts",
            STEEL,
            *[cylinder(x, 0.29, z, 0.033, 0.04) for x in (-1.008, 1.008) for z in (-0.469, 0.469)],
        )
    )
    if keys:
        body(
            fixed(
                "walnut",
                [125, 61, 39],
                *[box(x, 0.324, 0, 0.073, 0.04, 0.38) for x in (-1.008, 1.008)],
                box(0, 0.284, -0.518, 0.933, 0.105, 0.05),
            )
        )
        # Five fixed raised accidentals visually mark the octave. Only the
        # independently hinged ivory keys are wired to switches.
        body(
            fixed(
                "accidentals",
                [23, 29, 39],
                *[box((i - 3) * PITCH, 0.368, -0.201, 0.070, 0.041, 0.189) for i in (0, 1, 3, 4, 5)],
            )
        )
        body(
            fixed(
                "gantry",
                TEAL,
                *[box(x, 0.603, 0.15, 0.061, 0.236, 0.072) for x in (-1.008, 1.008)],
                box(0, 0.840, 0.15, 1.075, 0.057, 0.09),
            )
        )
        body(
            fixed(
                "bus",
                INK,
                box(0, 0.91, 0.15, 1.068, 0.023, 0.103),
                box(0, 0.831, 0.253, 0.919, 0.022, 0.02),
            )
        )
        body(
            fixed(
                "screws",
                BRASS,
                *[cylinder((i - 3.5) * PITCH, 0.949, 0.15, 0.037, 0.043) for i in range(8)],
            )
        )
    else:
        body(
            fixed(
                "anvil",
                STEEL,
                box(0, 0.158, 0.18, 0.929, 0.026, 0.153),
                box(0, 0.178, -0.412, 0.921, 0.045, 0.10),
            )
        )
        body(
            fixed(
                "pedestals",
                TEAL,
                *[box((i - 3.5) * PITCH, 0.253, -0.42, 0.078, 0.030, 0.068) for i in range(8)],
            )
        )
        body(
            fixed(
                "guard",
                RED,
                *[box(x, 0.324, -0.36, 0.071, 0.041, 0.186) for x in (-1.008, 1.008)],
                box(0, 0.227, 0.55, 0.92, 0.028, 0.027),
            )
        )
        body(
            fixed(
                "studs",
                BRASS,
                *[cylinder((i - 3.5) * PITCH, 0.263, 0.55, 0.032, 0.040) for i in range(8)],
            )
        )


def manifold(body):
    # A fixed supply rail behind the individual rocker-arm bearings.
    centers = [(i - 3.5) * PITCH for i in range(8)]
    body(
        fixed(
            "housing",
            TEAL,
            box(0, 0.392, -0.566, 1.046, 0.255, 0.050),
            *[box(x, 0.363, -0.483, 0.061, 0.206, 0.039) for x in (-0.985, 0.985)],
        )
    )
    body(
        fixed(
            "feed",
            STEEL,
            *[cylinder(x, 0.536, -0.486, 0.024, 0.112) for x in centers],
            *[cylinder(x, 0.645, -0.550, 0.094, 0.074, True) for x in (-1.025, 1.025)],
        )
    )
    body(fixed("header", INK, cylinder(0, 0.645, -0.55, 0.098, 1.98, True)))
    body(fixed("sockets", BRASS, *[cylinder(x, 0.645, -0.55, 0.111, 0.056, True) for x in centers]))
    body(fixed("valves", RED, *[cylinder(x, 0.782, -0.55, 0.048, 0.062) for x in centers]))

    def dial(x, y, z, r, h):
        part = cylinder(x, y, z, r, h)
        part["quat"] = [math.sqrt(0.5), 0, 0, math.sqrt(0.5)]
        return part

    body(fixed("scales", IVORY, *[dial(x, 0.647, -0.442, 0.067, 0.043) for x in centers]))
    body(fixed("pins", INK, *[dial(x, 0.647, -0.415, 0.024, 0.04) for x in centers]))


def machine(kind="keys", rig=0, wiring=0):
    """Build an unscored mechanism. Zero is released and 0.18 is depressed."""
    if kind not in KINDS or any(type(i) is not int or not 0 <= i < 2**31 for i in (rig, wiring)):
        raise ValueError("Invalid machine or wiring")
    rng = random.Random(rig)
    keys = kind == "keys"
    scene = {
        "version": 1,
        "name": kind,
        "eye": [1.04, 1.64, 2.35] if keys else [1.22, 1.63, 2.24],
        "look": [0, 0.43 if keys else 0.313, 0],
        "bodies": [],
        "drives": [],
        "switches": [],
        "touch_pairs": [],
    }
    body = scene["bodies"].append
    cabinet(body, keys)
    active = []
    passive = []
    for i in range(8):
        x = (i - 3.5) * PITCH
        key, stop, tip = f"key{i}", f"stop{i}", f"hammer{i}"
        bearing = f"guide{i}"
        gap = rng.uniform(0.014, 0.054) if keys else rng.uniform(0.011, 0.035)
        travel = rng.uniform(0.042, 0.072) if keys else rng.uniform(0.024, 0.045)
        y = 0.285
        if keys:
            rho = rng.uniform(30, 50)
            body(
                {
                    "id": key,
                    "pos": [x, y, 0],
                    "half": [0.108, 0.031, 0.45],
                    "rgb": IVORY,
                    "dynamic": True,
                    "density": rho,
                }
            )
            body(
                {
                    "id": bearing,
                    "pos": [x, 0.708, 0.15],
                    "rgb": STEEL,
                    "shapes": [cylinder(0, 0, 0, 0.066, 0.142), cylinder(0, 0.05, 0, 0.09, 0.048)],
                }
            )
            body(
                {
                    "id": tip,
                    "pos": [x, y + 0.031 + gap + 0.126, 0.15],
                    "rgb": GOLD,
                    "shapes": [
                        cylinder(0, -0.103, 0, 0.068, 0.046),
                        cylinder(0, -0.034, 0, 0.033, 0.092),
                        cylinder(0, 0.069, 0, 0.053, 0.114),
                    ],
                    "dynamic": True,
                    "density": rng.uniform(110, 205),
                }
            )
            drive = {
                "type": "slide",
                "axis": [0, -1, 0],
                "anchor": [x, 0.515, 0.15],
                "effort": rng.uniform(17, 24),
                "rate": rng.uniform(0.68, 1.95),
            }
            # A return torque slightly above the gravitational moment gives
            # an independently adjustable lift-off delay.
            gravity = rho * 0.216 * 0.062 * 0.9 * 9.81 * 0.4
            spring = {
                "type": "hinge",
                "axis": [1, 0, 0],
                "anchor": [x, y, -0.4],
                "effort": gravity * (1 + math.exp(rng.uniform(-2.5, 0.69))),
                "rate": 1.2,
            }
            where = 0.32
        else:
            rho = rng.uniform(92, 162)
            body(
                {
                    "id": key,
                    "pos": [x, y, 0.18],
                    "half": [0.093, 0.031, 0.116],
                    "rgb": [58, 157, 162],
                    "dynamic": True,
                    "density": rho,
                }
            )
            h = y + 0.031 + gap + 0.04
            body({"id": bearing, "pos": [x, 0.158, 0.18], "rgb": INK, "radius": 0.071, "height": 0.055})
            body(
                {
                    "id": tip,
                    "pos": [x, h, -0.42],
                    "rgb": GOLD if i % 2 == 0 else [224, 98, 49],
                    "dynamic": True,
                    "density": rng.uniform(74, 124),
                    "shapes": [
                        cylinder(0, 0, 0, 0.076, 0.167, True),
                        *[box(a, 0.037, 0.302, 0.027, 0.035, 0.244) for a in (-0.045, 0.045)],
                        box(0, 0.031, 0.598, 0.075, 0.029, 0.055),
                        box(0, -0.019, 0.60, 0.058, 0.021, 0.047),
                    ],
                }
            )
            drive = {
                "type": "hinge",
                "axis": [1, 0, 0],
                "anchor": [x, h, -0.42],
                "effort": rng.uniform(8, 13),
                "rate": rng.uniform(0.80, 1.92),
            }
            gravity = rho * 0.186 * 0.062 * 0.232 * 9.81
            spring = {
                "type": "slide",
                "axis": [0, -1, 0],
                "anchor": [x, y, 0.18],
                "effort": gravity * (1 + math.exp(rng.uniform(-2.5, 0.69))),
                "rate": 0.74,
            }
            where = 0.18
        body(
            {
                "id": stop,
                "pos": [x, y - 0.031 - travel - 0.025, where],
                "half": [0.077, 0.025, 0.047],
                "rgb": RED if keys else INK,
            }
        )
        active.append(dict(drive, a=bearing if keys else "frame", b=tip, low=0, high=DOWN))
        passive.append(
            dict(
                spring,
                id=f"spring{i}",
                passive=True,
                a="frame" if keys else bearing,
                b=key,
                low=0,
                high=0.148,
            )
        )
        scene["touch_pairs"].append([key, stop])
        scene["switches"].append({"id": f"k{i}", "pair": [key, stop], "debounce": 2})
    if not keys:
        manifold(body)
    if wiring:
        random.Random(wiring).shuffle(active)
    for i, drive in enumerate(active):
        scene["drives"].append(dict(drive, id=f"m{i}"))
    scene["drives"].extend(passive)
    home = next(b for b in scene["bodies"] if b["id"] == "key0")
    scene["goal"] = {
        "link": "key0",
        "point": home["pos"][:],
        "radius": 0.005,
        "max_speed": 0.014,
        "up": [0, 1, 0],
        "angle_tolerance": 0.008,
        "max_angular_speed": 0.035,
        "hold": 12,
    }
    return scene
