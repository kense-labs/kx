"""Three-axis polar inspection boom. Geometry and teaching tapes only."""

import math
import random

KIND = "swivel"


def _box(x, y, z, a, b, c):
    return dict(pos=[x, y, z], half=[a, b, c])


def _drum(x, y, z, radius, height, axis="y"):
    shape = dict(pos=[x, y, z], radius=radius, height=height)
    if axis != "y":
        s = math.sqrt(.5)
        shape["quat"] = [0, 0, s, s] if axis == "x" else [s, 0, 0, s]
    return shape


def _layout(seed):
    if type(seed) is not int or not 0 <= seed < 2**31:
        raise ValueError("Expected integer seed in 0..2147483647")
    rng = random.Random(0x13E290C7 ^ seed)
    height = rng.uniform(1.155, 1.275)
    reach = rng.uniform(.788, .852)
    z = -.64
    pivot = [0, height, z]
    head = [0, height, z + reach]
    bodies = []

    def body(name, pos, shapes, density=None):
        b = dict(id=name, pos=pos, shapes=shapes, rgb=[164, 164, 164])
        if density is not None:
            b.update(dynamic=True, density=density)
        bodies.append(b)

    # Fixed plinth, bearing race and a sample bed under the optical head.
    body("base", [0, 0, 0], [
        _box(0, .06, -.19, .664, .06, .921),
        _drum(0, .176, z, .289, .112),
        _drum(0, .5*height-.074, z, .137, height-.612),
        _drum(0, height-.353, z, .193, .076),
        *[_drum(x, .253, z+w, .022, .042) for x in (-.158, .158) for w in (-.158, .158)],
        *[_box(x, .255, .22, .046, .135, .338) for x in (-.416, .416)],
        _box(0, .429, .22, .508, .039, .373),
        *[_box(x, .49, .22, .028, .022, .358) for x in (-.462, .462)],
    ])
    body("fork", pivot, [
        _drum(0, -.284, 0, .194, .062),
        _box(0, -.22, 0, .196, .033, .104),
        *[_box(x, -.094, 0, .032, .101, .089) for x in (-.164, .164)],
        *[_drum(x, 0, 0, .104, .064, "x") for x in (-.164, .164)],
        *[_drum(x, 0, 0, .072, .046, "x") for x in (-.219, .219)],
    ], 105)
    # A transverse trunnion carries a counterweight and a four-sided guide.
    # Even at full extension the sliding section remains inside the guide.
    end = reach - .299
    body("barrel", pivot, [
        _drum(0, 0, 0, .096, .261, "x"),
        _box(0, 0, -.122, .073, .048, .066),
        _box(0, 0, -.208, .121, .075, .048),
        *[_box(0, y, (end+.05)/2, .09, .021, (end-.05)/2) for y in (-.069, .069)],
        *[_box(x, 0, (end+.05)/2, .021, .048, (end-.05)/2) for x in (-.069, .069)],
        *[_box(x, .111, end*.54, .021, .021, end*.32) for x in (-.05, .05)],
    ], 112)
    # The ram and the asymmetric pair of lens barrels form one rigid body.
    side = rng.choice((-1, 1))
    span = rng.uniform(.143, .168)
    focal = rng.uniform(.123, .171)
    body("tool", head, [
        _box(0, 0, (.145-reach)/2, .044, .044, (reach-.275)/2),
        _box(0, 0, -.058, .091, .087, .02),
        _box(0, 0, .015, span, .099, .056),
        _drum(side*.068, .008, .069+focal/2, .069, focal, "z"),
        _drum(side*.068, .008, .09+focal, .082, .042, "z"),
        _drum(-side*.087, .036, .104, .044, .071, "z"),
        _box(-side*.081, -.046, .093, .056, .029, .024),
        *[_box(-side*.048, .121, w, .085, .022, .021) for w in (-.026, .036)],
        _box(side*(span+.022), -.029, .013, .022, .056, .052),
    ], 85)

    # Pan rotates the pitch axis, and both rotations steer the prismatic axis.
    axes = [
        ("hinge", "base", "fork", pivot, 1, .408, 1.8, 135),
        ("hinge", "fork", "barrel", pivot, 0, .349, 1.6, 106),
        ("slide", "barrel", "tool", head, 2, .182, .78, 248),
    ]
    drives = []
    order = rng.sample(range(3), 3)
    for i, (kind, a, b, anchor, axis, travel, rate, effort) in zip(order, axes):
        direction = [0, 0, 0]
        direction[axis] = rng.choice((-1, 1))
        limit = travel * rng.uniform(.956, 1.025)
        drives.append(dict(type=kind, id=f"m{i}", a=a, b=b, anchor=anchor, axis=direction,
                           low=-limit, high=limit, rate=rate, effort=effort, constraint_hz=240))
    offsets = [[.128, .328, 1.61], [1.26, .601, .714], [-1.371, -.184, .652]]
    rng.shuffle(offsets)
    rays = []
    for i, offset in enumerate(offsets):
        direction = [c+rng.uniform(-.058, .058) for c in offset]
        rays.append(dict(id=f"v{i}", link="base", start=[a+b for a, b in zip(head, direction)],
                         axis=[-d for d in direction], range=4))
    scene = dict(version=1, name="station", gravity=-9.81, substeps=10, bodies=bodies,
                 drives=sorted(drives, key=lambda d: d["id"]), rays=rays,
                 eye=[2.12, 1.983, 2.46], look=[0, .918, -.18])
    return scene, drives


def machine(seed=0):
    """Return the unscored mechanism, independent of the selected route."""
    return _layout(seed)[0]


def steps(seed=0, variant=0):
    """Demonstrate A-B-A, C-D-A or E-F-G on the same three joints."""
    if type(variant) is not int or variant not in (0, 1, 2):
        raise ValueError("Expected variant 0, 1 or 2")
    _, chain = _layout(seed)
    rng = random.Random(0x2AF30BED ^ seed)
    phase = rng.uniform(-math.pi, math.pi)
    flip = rng.choice((-1, 1))
    # Sample distinct bearings on the viewing cone and vary optical standoff.
    settings = []
    for sector, side in ((0, 1), (4, -1), (2, -1), (6, 1), (1, -1), (5, 1), (3, 1)):
        theta = phase + sector*math.pi/4 + rng.uniform(-.024, .024)
        swing = rng.uniform(.183, .213)
        values = (swing*math.cos(theta), swing*math.sin(theta), side*flip*rng.uniform(.068, .102))
        settings.append({d["id"]: x*sum(d["axis"]) for d, x in zip(chain, values)})
    route = ((0, 1, 0), (2, 3, 0), (4, 5, 6))[variant]
    return [dict(op="step", ticks=360, set=settings[i].copy()) for i in route]
