"""Physically mounted, unmarked tools for the inspection gantry and articulated arm."""

import math
import random

from motion_rigs import box, drum
import pose_rig
import unseen_pose


def _fork(rng):
    """Side-entry wrench with a long reaction handle and two unequal flats."""
    reach = rng.uniform(.214, .262)
    tail = rng.uniform(.208, .246)
    gap = rng.uniform(.088, .124)
    offset = rng.uniform(.013, .031)
    thick = rng.uniform(.035, .045)
    top = rng.uniform(.065, .085)
    bottom = rng.uniform(.051, .063)
    stop = rng.uniform(.08, .105)
    short = reach - rng.uniform(.046, .07)
    front = .086
    return [
        box(-tail/2, 0, front, tail/2, .047, thick),
        box(-tail+.046, 0, front, .046, .061, thick+.014),
        box(.037, offset/2, front, .047, .082, thick+.014),
        box(stop-.021, offset, front, .036, gap/2+.044, thick),
        box((stop+reach)/2, offset+(gap+top)/2, front,
            (reach-stop)/2, top/2, thick+.006),
        box((stop+short)/2, offset-(gap+bottom)/2, front,
            (short-stop)/2, bottom/2, thick+.006),
    ]


def _driver(rng):
    """Offset driver with a motor case, transverse spindle, stepped chuck and grip."""
    rear = rng.uniform(.159, .186)
    tip = rng.uniform(.271, .302)
    nose = rng.uniform(.125, .15)
    bore = rng.uniform(.046, .074)
    radius = rng.uniform(.069, .084)
    grip = rng.uniform(.181, .209)
    offset = rng.uniform(.046, .077)
    front = .095
    return [
        box(0, .016, front, .088, .085, .066),
        drum(-rear/2, bore, front, radius, rear, "x"),
        drum(-rear+.021, bore, front, radius+.009, .042, "x"),
        box(.061, bore, front, .064, .075, .078),
        drum((.11+nose)/2, bore, front, .061, nose-.11+.034, "x"),
        drum(nose+.035, bore, front, .047, .072, "x"),
        drum((tip+nose+.07)/2, bore, front, .022, tip-nose-.07, "x"),
        box(-offset, -grip/2, front, .043, grip/2, .045),
        box(-offset, -grip, front, .092, .038, .066),
    ]


def _orient(parts):
    """Point the same axial coupling along local X on the articulated wrist."""
    t = math.sqrt(.5)
    for p in parts:
        x, y, z = p["pos"]
        p["pos"] = [z, y, -x]
        a, b, c, d = p.get("quat", (0, 0, 0, 1))
        p["quat"] = [(a+c)*t, (b+d)*t, (c-a)*t, (d-b)*t]


def _fit(scene, seed, articulated):
    rng = random.Random(seed ^ 0x58AE217D)
    depth = .164 if articulated else .133
    shapes = [drum(0, 0, -depth/2, .052, depth, "z"),
              drum(0, 0, .015, .076, .059, "z")]
    shapes.extend(_driver(rng) if seed % 2 else _fork(rng))
    if articulated:
        _orient(shapes)

    # Remove all optical targets and the former target plate. The whole tool
    # is a single link including its coupling, with one set of mass properties.
    scene["drives"] = [d for d in scene["drives"] if d["type"] != "weld"]
    scene["bodies"] = [
        b for b in scene["bodies"]
        if "radius" not in b and b["id"] not in ("marks", "bedscrews", "indices")
        and not b["id"].startswith(("blade", "shutter"))
    ]
    for body in scene["bodies"]:
        body["rgb"] = [158, 158, 158]
        if body["id"] == "tool":
            body.update(shapes=shapes, density=86)
    scene["name"] = "station"
    return scene


def machine(seed=0):
    return _fit(pose_rig.machine(seed), seed, False)


def angles(seed=0):
    """Known-joint mechanical test only."""
    return pose_rig.angles(seed)


def elbow(seed=0):
    return _fit(unseen_pose.machine(seed), seed, True)


def elbow_angles(seed=0):
    """Known-joint mechanical test only."""
    return unseen_pose.angles(seed)
