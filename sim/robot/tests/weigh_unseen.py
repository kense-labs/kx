"""Deterministic held-out payloads for the KX two-lane weighing fixture."""
import math
from pathlib import Path
import random
import sys

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "examples"))
import weigh


FAMILIES = ("cross", "roller_pair", "waist", "rack")


def box(length, height, width, x=0, y=0, z=0):
    return dict(pos=[x, y, z], half=[length/2, height/2, width/2])


def profile(rng, family):
    """Build mirror-symmetric compounds without overlapping solid volumes."""
    length = rng.uniform(.295, .375)
    width = rng.uniform(.155, .216)
    if family == "cross":
        # Full-height opposing grip flats, with two narrower arms.
        height = rng.uniform(.162, .234)
        span = rng.uniform(.43, .56)*length
        depth = rng.uniform(.45, .66)*width
        arm = (length-span)/2
        parts = [box(span, height, width)]
        for side in (-1, 1):
            parts.append(box(arm, height, depth, x=side*(span+arm)/2))
    elif family == "roller_pair":
        # Two parallel round rails along X with a flat sole and cover.
        radius = width/4
        plate = rng.uniform(.043, .062)
        height = 2*(plate + radius)
        q = math.sqrt(.5)
        parts = []
        for side in (-1, 1):
            parts.append(dict(pos=[0, 0, side*radius], radius=radius,
                              height=length, quat=[0, 0, q, q]))
            parts.append(box(.90*length, plate, .83*width, y=side*(radius+plate/2)))
    elif family == "waist":
        # Five flat laminations form a broad base and stepped neck.
        height = rng.uniform(.209, .244)
        waist = rng.uniform(.46, .65)
        parts = []
        for i in range(-2, 3):
            scale = waist + (1-waist)*abs(i)/2
            parts.append(box(length*(.65+.35*scale), height/5, width*scale, y=i*height/5))
    elif family == "rack":
        # Open side bays between three upright posts and two shelves.
        height = rng.uniform(.180, .240)
        shelf = rng.uniform(.042, .052)
        radius = rng.uniform(.15, .21)*width
        parts = [box(length, shelf, width, y=side*(height-shelf)/2) for side in (-1, 1)]
        for x in (radius-length/2, 0, length/2-radius):
            parts.append(dict(pos=[x, 0, 0], radius=radius, height=height-2*shelf))
    else:
        raise ValueError(family)
    return parts, height


def machine(seed):
    """Preserve fixture randomization, payload masses and all scoring gates."""
    scene = weigh.machine(seed)
    rng = random.Random(seed ^ 0x2151D)
    families = rng.sample(FAMILIES, 2)
    bodies = {b["id"]: b for b in scene["bodies"]}
    stages = {c["id"]: c for c in scene["checkpoints"]}
    for i, family in enumerate(families):
        name = str(i)
        body = bodies["part" + name]
        mass = body["density"] * sum(map(weigh.solid_volume, body["shapes"]))
        shapes, height = profile(rng, family)
        body["shapes"] = shapes
        body["density"] = mass / sum(map(weigh.solid_volume, shapes))
        body["pos"][1] = .254 + height/2
        stages["pinch" + name]["point"] = body["pos"].copy()
        tray = ("light" if mass < 1 else "heavy") + name
        x, y, z = bodies[tray]["pos"]
        target = y + bodies[tray]["half"][1] + height/2
        stages["dock" + name]["point"] = [x, target+.03, z]
        stages["placed" + name].update(point=[x, target, z], contact=tray)
    scene["goal"]["point"] = stages["placed1"]["point"].copy()
    return scene, families
