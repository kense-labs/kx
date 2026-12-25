"""Held-out rearrangements. The scorer receives a world, the policy only demonstrations."""

import colorsys
from pathlib import Path
import random
import sys

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "examples"))
import arrange_cells as _cells


# Order the four occupied sources. Assign destination ranks in a separate
# ordering over all five pads. Neither ordering is embedded in the world.
_CASES = {
    "M1": ("pad_hue", "z", (1, 4, 0, 2)),
    "M2": ("length", "pad_hue", (4, 3, 0, 2)),
    "M3": ("x", "z", (2, 0, 4, 1)),
    "M4": ("hue", "x", (3, 1, 4, 0)),
    "M5": ("z", "x", (1, 3, 0, 2)),
}


def tasks():
    return list(_CASES)


def _workshop(seed):
    world = _cells.machine(seed)
    rng = random.Random(seed ^ 0x8E22FE)
    # Keep the hue wrap away from quantization boundaries in both intensities.
    phase = rng.uniform(.012, .188)
    angles = rng.sample([phase + i/5 for i in range(5)], 5)
    palette = {}
    for i, (key, tile) in enumerate(_cells.PADS.items()):
        for old, brightness in ((tile, .48), (_cells.COLORS.get(key), .94)):
            if old:
                rgb = colorsys.hsv_to_rgb(angles[i], .78, brightness)
                palette[tuple(old)] = [round(channel * 255) for channel in rgb]
    for body in world["bodies"]:
        if body["id"].startswith(("pad", "part")):
            body["rgb"] = palette[tuple(body["rgb"])]
        if body["id"].startswith("part"):
            body["density"] = rng.uniform(34, 44)
            body["friction"] = rng.uniform(1.06, 1.23)
    return world


def _hue(body):
    return colorsys.rgb_to_hsv(*(v/255 for v in body["rgb"]))[0]


def scene(task, seed, *, demo=False):
    """Use the same colour, material and geometry distribution for both splits."""
    if task not in _CASES:
        raise ValueError("unknown arrangement task")
    source, destination, order = _CASES[task]
    world = _workshop(seed)
    bodies = {b["id"]: b for b in world["bodies"]}
    pads = [bodies[f"pad{i}"] for i in range(5)]
    parts = [bodies[f"part{i}"] for i in range(4)]
    keys = {
        "x": lambda i: pads[i]["pos"][0],
        "z": lambda i: pads[i]["pos"][2],
        "pad_hue": lambda i: _hue(pads[i]),
        "hue": lambda i: _hue(parts[i]),
        "length": lambda i: parts[i]["half"][0],
    }
    ranked_pads = sorted(range(5), key=keys[destination])
    targets = [None]*4
    for i, rank in zip(sorted(range(4), key=keys[source]), order):
        targets[i] = ranked_pads[rank]
    scored = _cells.machine(seed, targets)
    world["checkpoints"] = scored["checkpoints"]
    world["goal"] = scored["goal"]
    return world
