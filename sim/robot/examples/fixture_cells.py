"""Under-table positioning stages and passive ring handles in KX."""

import argparse
import json
import math
from pathlib import Path
import random

from motion_rigs import box, drum, part


RIGS = ("cart", "skew")
GUIDES = ("slide", "left", "right")
TOOL = [245, 95, 25]
HANDLE = [38, 124, 235]
TARGET = [35, 211, 118]
PIN_RADIUS, PIN_HEIGHT = .056, .40
BORE = .12
DECK = .64


def _guide(guide, seed):
    if guide not in GUIDES or type(seed) is not int or not 0 <= seed < 2**31:
        raise ValueError("expected slide, left or right and a nonnegative 31-bit seed")
    rng = random.Random(seed ^ 0x63CA1129)
    x, z = rng.uniform(-.04, .04), rng.uniform(-.05, .05)
    angle = rng.uniform(-.43, .43)
    ux, uz = math.cos(angle), math.sin(angle)
    a, bow = rng.uniform(.385, .475), rng.uniform(.13, .19)
    start = [x - a * ux, .9, z - a * uz]
    end = [x + a * ux, .9, z + a * uz]
    if guide == "slide":
        return start, end, start, [ux, 0, uz], 2 * a
    # Looking down the camera, image up is -Z. "left" bends towards
    # the left side of a traveller going from start to end.
    sign = -1 if guide == "left" else 1
    d = (a*a - bow*bow) / (2*bow)
    pivot = [x + sign*d*uz, .9, z - sign*d*ux]
    return start, end, pivot, [0, sign, 0], 4 * math.atan2(bow, a)


def path(guide, seed, t):
    """Known-geometry witness for fixture tests, in metres at fractional stroke t."""
    start, end, pivot, axis, travel = _guide(guide, seed)
    if not axis[1]:
        return tuple(start[i] + (end[i]-start[i]) * t for i in (0, 2))
    theta = axis[1] * travel * t
    c, s = math.cos(theta), math.sin(theta)
    x, z = start[0] - pivot[0], start[2] - pivot[2]
    return pivot[0] + c*x + s*z, pivot[2] + c*z - s*x


def pin(x, z):
    return dict(id="tool", dynamic=True, pos=[x, .55, z], radius=PIN_RADIUS, height=PIN_HEIGHT,
                density=260, friction=.2, contact_recycling=False, rgb=TOOL)


def _fascia():
    """Recessed colour-neutral trim, assembly bolts and reference ticks."""
    signs = (-1, 1)
    return [
        part("inset", [133, 139, 143],
             box(0, .611, 0, 1.09, .030, .746), visual_only=True),
        part("trim", [48, 54, 60],
             *[box(0, .615, s*.811, 1.205, .034, .065) for s in signs],
             *[box(s*1.148, .615, 0, .058, .034, .746) for s in signs],
             visual_only=True),
        part("fasteners", [187, 191, 193],
             *[drum(s*x, .639, j*.811, .034, .042) for x in (.68, 1.15)
               for s in signs for j in signs],
             *[drum(s*1.148, .639, j*z, .034, .042) for z in (.28, .61)
               for s in signs for j in signs], visual_only=True),
        part("scales", [186, 192, 196],
             *[box(.15*i, .635, j*.811, .021, .020, .039 if i%2 else .028)
               for i in range(-3, 4) for j in signs], visual_only=True),
        part("strips", [72, 77, 82],
             *[box(0, .614, s*1.068, 1.9, .034, .035) for s in signs],
             *[box(s*x, .614, 0, .046, .034, 1.03) for s in signs for x in (1.42, 1.62)],
             visual_only=True),
    ]


def base(guide, seed=0, *, locked=False):
    start, end, pivot, axis, travel = _guide(guide, seed)
    rim = []
    for i in range(16):
        angle = i * math.tau / 16
        panel = box(.15*math.sin(angle), 0, .15*math.cos(angle), .03, .07, .03)
        panel["quat"] = [0, math.sin(angle/2), 0, math.cos(angle/2)]
        rim.append(panel)
    frame = part("frame", [50, 56, 66],
                 box(0, -.66, 0, 1.91, .06, 1.91),
                 *[box(x, .01, z, .08, .61, .08) for x in (-1.8, 1.8) for z in (-1.8, 1.8)])
    deck = dict(id="deck", visual_only=True, pos=[0, DECK-.035, 0], half=[1.9, .035, 1.9],
                rgb=[101, 111, 116])
    marker = dict(id="target", visual_only=True, pos=[end[0], .625, end[2]],
                  radius=.095, height=.04, rgb=TARGET)
    handle = dict(id="handle", dynamic=True, pos=start, shapes=rim, density=128,
                  friction=.18, contact_recycling=False, rgb=HANDLE,
                  linear_damping=10, angular_damping=10)
    # A prismatic bearing or an ideal revolute bearing on a remote axle.
    # Both stops are outside the scored region. The joint has no motor.
    drive = dict(id="guide", type="slide" if not axis[1] else "hinge", a="frame", b="handle",
                 anchor=pivot, axis=axis, low=-.12, high=travel+.16, passive=True,
                 rate=1, effort=0, constraint_hz=180)
    if locked:
        # Fault injection: constrain arc length as well as straight travel to ±4 mm.
        limit = .004 / math.dist(start, pivot) if axis[1] else .004
        drive.update(low=-limit, high=limit)
    return dict(version=1, name="fixture", substeps=6, tolerance_scale=.25, bodies=[frame, deck, marker, handle, *_fascia()],
                drives=[drive], eye=[.96, 2.64, 2.23], look=[0, .71, 0],
                rays=[dict(id="cam", link="frame", start=[0, 3, 0], axis=[0, -1, 0], range=4)],
                tactile=["tool"],
                checkpoints=[dict(id="engaged", link="handle", point=start, radius=.25,
                                  max_speed=4, hold=1, contact="tool")],
                goal=dict(link="handle", point=end, radius=.035, max_speed=.055, hold=60))


def machine(rig, guide, seed=0, *, locked=False):
    if rig == "arm":
        from fixture_arm import machine as rotary
        return rotary(guide, seed, locked=locked)
    if rig not in RIGS:
        raise ValueError("unknown positioning stage")
    scene = base(guide, seed, locked=locked)
    rng = random.Random(seed ^ 0x1482F735)
    x, z = rng.uniform(-.10, .10), rng.uniform(.35, .43)
    theta = 0 if rig == "cart" else rng.choice((-1, 1)) * rng.uniform(.18, .31)
    c, s = math.cos(theta), math.sin(theta)
    frame = next(body for body in scene["bodies"] if body["id"] == "frame")
    for offset in (-.70, .70):
        # The two bedways run along (c, s). The cross-head runs along (s, c).
        rail = box(x+offset*s, -.4625, z+offset*c, 1.35, .1375, .055)
        rail["quat"] = [0, -math.sin(theta/2), 0, math.cos(theta/2)]
        frame["shapes"].append(rail)
    # Hollow lift guide. A 70 mm half-bore leaves the 56 mm pin clear even
    # at the upper stroke, where the lower 25 mm is still within the sleeve.
    sleeve = [
        box(side*.09, .415, 0, .02, .35, .11) for side in (-1, 1)
    ] + [
        box(0, .415, side*.09, .07, .35, .02) for side in (-1, 1)
    ]
    carriage = [box(0, 0, 0, .14, .065, .11), *sleeve]
    volume = sum(8 * math.prod(shape["half"]) for shape in carriage)
    scene["bodies"].extend([
        part("bridge", [130, 132, 136], box(0, 0, 0, .05, .045, 1.36),
             pos=[x, -.28, z], quat=[0, math.sin(theta/2), 0, math.cos(theta/2)],
             dynamic=True, density=108),
        part("sled", [68, 75, 84], *carriage,
             pos=[x, -.17, z], dynamic=True, density=1.089 / volume),
        pin(x, z),
    ])
    motors = []
    for a, b, axis, y, limit, rate, effort in (
        ("frame", "bridge", [c, 0, s], -.28, 1.25, 1.0, 275),
        ("bridge", "sled", [s, 0, c], -.17, 1.25, 1.0, 180),
        ("sled", "tool", [0, 1, 0], .13, .22, .65, 94),
    ):
        sign = rng.choice((-1, 1))
        motors.append(dict(type="slide", a=a, b=b, axis=[sign*v for v in axis], anchor=[x, y, z],
                           low=-limit, high=limit, rate=rate, effort=effort,
                           constraint_hz=60, delay_ticks=rng.randrange(5)))
    rng.shuffle(motors)
    scene["drives"] = [dict(d, id=f"m{i}") for i, d in enumerate(motors)] + scene["drives"]
    return scene


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("rig", choices=(*RIGS, "arm"))
    p.add_argument("guide", choices=GUIDES)
    p.add_argument("--seed", type=int, default=0)
    p.add_argument("--locked", action="store_true", help="Restrict the passive guide to ±4 mm")
    p.add_argument("--out", type=Path, required=True)
    args = p.parse_args()
    try:
        scene = machine(args.rig, args.guide, args.seed, locked=args.locked)
        args.out.parent.mkdir(parents=True, exist_ok=True)
        with args.out.open("x") as f:
            print(json.dumps(scene, indent=2, allow_nan=False), file=f)
    except (ValueError, OSError) as exc:
        p.error(str(exc))


if __name__ == "__main__":
    main()
