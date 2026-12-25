"""An independent four-voice pendulum chime for the JSON rhythm interface."""

import argparse
import json
import math
import random

VOICES = ("bass", "tenor", "alto", "treble")
MOTORS = ("iris", "lumen", "ochre", "cobalt")
NIGHT = [29, 42, 56]
BLUE = [23, 99, 106]
BRASS = [220, 147, 54]
METAL = [178, 195, 197]
RED = [180, 55, 40]


def peal():
    """Absolute switch times at 120 Hz, shared by all mechanical variants."""
    events = []
    for t, length, chord in (
        (76, 38, (0,)),
        (136, 37, (2,)),
        (196, 38, (1,)),
        (256, 36, (3,)),
        (328, 62, (0, 1, 2, 3)),
        (460, 40, (1, 3)),
        (520, 39, (0, 2)),
        (580, 40, (1, 2)),
        (656, 64, (0, 1, 2, 3)),
    ):
        events.extend({"key": VOICES[i], "start": t, "stop": t + length} for i in chord)
    return {"events": events, "tolerance": 2, "end": 840}


def box(x, y, z, a, b, c):
    return {"pos": [x, y, z], "half": [a, b, c]}


def rod(x, y, z, radius, height, sideways=False):
    shape = {"pos": [x, y, z], "radius": radius, "height": height}
    if sideways:
        shape["quat"] = [0, 0, math.sqrt(0.5), math.sqrt(0.5)]
    return shape


def machine(rig=0, wiring=0):
    """Generate a complete JSON model, including the contact timing contract."""
    if any(type(i) is not int or not 0 <= i < 2**31 for i in (rig, wiring)):
        raise ValueError("Expected a nonnegative 31-bit rig and wiring seed")
    rng = random.Random(rig)
    motors = list(MOTORS)
    if wiring:
        random.Random(wiring).shuffle(motors)
    scene = {
        "version": 1,
        "name": "chimes",
        "eye": [-1.26, 1.32, 3.12],
        "look": [0, 0.89, 0],
        "bodies": [],
        "drives": [],
        "switches": [],
        "touch_pairs": [],
        "score": peal(),
    }

    def fixed(name, rgb, *shapes):
        scene["bodies"].append({"id": name, "pos": [0, 0, 0], "rgb": rgb, "shapes": list(shapes)})

    fixed(
        "frame",
        NIGHT,
        box(0, 0.069, 0, 1.265, 0.069, 0.512),
        box(0, 1.679, 0, 1.25, 0.061, 0.425),
        *[box(x, 0.878, 0, 0.061, 0.74, 0.16) for x in (-1.15, 1.15)],
    )
    fixed(
        "rim",
        BRASS,
        box(0, 0.088, 0.534, 1.248, 0.022, 0.022),
        box(0, 1.686, 0.447, 1.25, 0.022, 0.022),
        *[box(x, y, 0, 0.093, 0.049, 0.205) for x in (-1.15, 1.15) for y in (0.187, 1.569)],
    )
    fixed(
        "columns",
        BLUE,
        *[rod(x, 0.878, 0.164, 0.063, 1.28) for x in (-1.15, 1.15)],
        box(0, 1.768, 0, 1.208, 0.028, 0.398),
    )
    supports, rings, bearings = [], [], []
    for i, voice in enumerate(VOICES):
        x = (i - 1.5) * 0.56
        z = -0.126 if i in (0, 3) else -0.275
        y = 1.464
        # Cylinders of decreasing length, struck by real spherical bobs.
        length = 1.04 - 0.112 * i + rng.uniform(-0.025, 0.025)
        radius = 0.106 - 0.008 * i
        bottom = y - length - 0.159
        pivot = z + rng.uniform(0.342, 0.409)
        bob = 0.074
        bell = "tube_" + voice
        arm = "pendulum_" + voice
        fixed(
            bell,
            BRASS if i % 2 == 0 else [200, 113, 54],
            rod(x, (1.498 + bottom) / 2, z, radius, 1.498 - bottom),
        )
        supports.extend([rod(x, 1.558, z, 0.041, 0.12), rod(x, 1.467, z, 0.117, 0.044)])
        rings.extend(
            [
                rod(x, bottom + 0.02, z, radius + 0.012, 0.04),
                rod(x, bottom + 0.083, z, radius + 0.006, 0.04),
            ]
        )
        bearings.extend(
            [
                *[rod(x + a, y, pivot, 0.055, 0.056, True) for a in (-0.155, 0.155)],
                *[box(x + a, 1.517, pivot, 0.028, 0.101, 0.063) for a in (-0.107, 0.107)],
            ]
        )
        # A single hinge carries the axle, shaft and bob. No passive return
        # linkage or intermediate moving switch plate is needed here.
        scene["bodies"].append(
            {
                "id": arm,
                "pos": [x, y - length, pivot],
                "dynamic": True,
                "rgb": RED,
                "density": rng.uniform(82, 134),
                "shapes": [
                    {"radius": bob},
                    rod(0, (length + bob - 0.059) / 2, 0, 0.021, length - bob - 0.059),
                    rod(0, length, 0, 0.059, 0.15, True),
                ],
            }
        )
        scene["drives"].append(
            {
                "id": motors[i],
                "type": "hinge",
                "a": "bearings",
                "b": arm,
                "axis": [1, 0, 0],
                "anchor": [x, y, pivot],
                "low": 0,
                "high": rng.uniform(0.46, 0.59),
                "rate": rng.uniform(1.56, 2.88),
                "effort": rng.uniform(9, 17),
            }
        )
        pair = [arm, bell]
        scene["touch_pairs"].append(pair[:])
        scene["switches"].append({"id": voice, "pair": pair, "debounce": 2})
    fixed("suspension", NIGHT, *supports)
    fixed("bands", METAL, *rings)
    fixed("bearings", BLUE, *bearings)
    scene["drives"].sort(key=lambda d: d["id"])
    scene["goal"] = {
        "link": "pendulum_bass",
        "point": next(b["pos"][:] for b in scene["bodies"] if b["id"] == "pendulum_bass"),
        "radius": 0.006,
        "max_speed": 0.016,
        "max_angular_speed": 0.03,
        "hold": 12,
    }
    return scene


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--rig", type=int, default=0)
    parser.add_argument("--wiring", type=int, default=0)
    args = parser.parse_args()
    try:
        scene = machine(args.rig, args.wiring)
    except ValueError as exc:
        parser.error(str(exc))
    print(json.dumps(scene, separators=(",", ":")))


if __name__ == "__main__":
    main()
