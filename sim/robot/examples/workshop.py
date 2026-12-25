"""Relative-only KX workstation variants with colour-independent task scoring."""
import colorsys
import math
import random

import instructions
import route


DEFAULT = "先按最左边的键，再把最远的圆片推到最远的目标区，最后按最右边的键"
GREY = (148, 148, 148)
KEYS = ("red", "gold")
PUCKS = ("blue", "violet")
TARGETS = ("target_green", "target_gold")


def rim(body, rng):
    # Keep the base and wall heights, the open centre, and a sub-diameter
    # gap between successive wall segments. The largest rim uses 16 shapes.
    count = rng.choice((10, 11, 13, 14, 15))
    radius = rng.uniform(.147, .153)
    inside = rng.uniform(.098, .103)
    middle = (radius + inside) / 2
    phase = rng.uniform(0, math.tau/count)
    base = dict(body["shapes"][0], radius=radius)
    body["shapes"] = [base]
    for i in range(count):
        a = phase + i*math.tau/count
        body["shapes"].append(dict(
            pos=[middle*math.cos(a), 0, -middle*math.sin(a)],
            quat=[0, math.sin(a/2), 0, math.cos(a/2)],
            half=[(radius-inside)/2, .070, inside*math.tan(math.pi/count)-.0002],
        ))


def cap(body, rng, target):
    if rng.getrandbits(1):
        body["radius"] = rng.uniform(.190, .223) if target else rng.uniform(.110, .124)
    else:
        del body["radius"]
        half = rng.uniform(.145, .160) if target else rng.uniform(.082, .090)
        body["half"] = [half, body.pop("height")/2, half]


def machine(kind, seed, program=None, rig=0, post="fixed", variant=0):
    if type(variant) is not int or not 0 <= variant < 2**31:
        raise ValueError("Expected a variant seed in [0, 2147483647]")
    actions = instructions.spatial(instructions.compile_task(DEFAULT) if program is None else program)
    rng = random.Random(variant)
    flip = variant != 0 and rng.getrandbits(1)
    # The keys may exchange depth order. Resolve the corresponding original
    # key before route creates the scoring windows, contact guards and counts.
    if flip:
        reverse = {"nearest": "farthest", "farthest": "nearest"}
        for action in actions:
            if action["op"] == "press":
                action["key"] = reverse.get(action["key"], action["key"])
    scene = route.machine(kind, seed, actions, rig, post)
    bodies = {b["id"]: b for b in scene["bodies"]}
    for name in TARGETS:
        bodies[name]["pos"][1] = .227

    if variant:
        moves = {}
        for name in (*KEYS, *PUCKS, *TARGETS):
            body = bodies[name]
            x, _, z = body["pos"]
            if name in KEYS:
                dx = rng.uniform(1.030, 1.074)
                dz = rng.uniform(.525, .558)
                cap(body, rng, False)
            else:
                # The two X bands are disjoint. Both X and Z order are
                # preserved, including which puck triggers a moving post.
                dx = rng.uniform(.678, .716) if abs(x) > .6 else rng.uniform(.490, .538)
                dz = rng.uniform(.257, .297)
                if name in PUCKS:
                    rim(body, rng)
                else:
                    cap(body, rng, True)
            x2 = math.copysign(dx, x)
            z2 = math.copysign(dz, -z if name in KEYS and flip else z)
            moves[x, z] = x2, z2
            body["pos"][0], body["pos"][2] = x2, z2
        # Also relocate later engagements of an already delivered puck.
        for gate in scene["checkpoints"]:
            point = gate["point"]
            point[0], point[2] = moves[point[0], point[2]]

    paint = random.Random(variant)
    for body in scene["bodies"]:
        if variant:
            color = colorsys.hsv_to_rgb(paint.random(), paint.uniform(.38, .76), paint.uniform(.52, .98))
            body["rgb"] = [round(255*c) for c in color]
        else:
            body["rgb"] = list(GREY)
    return scene
