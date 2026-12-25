"""Six-servo cylindrical handling arm and a three-pose teaching tape."""

import math
import random


def _box(x, y, z, a, b, c):
    return dict(pos=[x, y, z], half=[a, b, c])


def _hub(x, y, z, radius, length, axis="y"):
    shape = dict(pos=[x, y, z], radius=radius, height=length)
    if axis != "y":
        s = math.sqrt(.5)
        shape["quat"] = [0, 0, s, s] if axis == "x" else [s, 0, 0, s]
    return shape


def _roller(rng):
    # A rigid tandem roller shoe. Both wheels and the upper transverse
    # housing move with the spindle. Nothing on the head is a fiducial.
    large = rng.uniform(.083, .098)
    small = rng.uniform(.048, .064)
    left = rng.uniform(.104, .135)
    right = rng.uniform(.118, .147)
    bottom = -.224
    side = rng.choice((-1, 1))
    parts = [
        _hub(-.113, 0, 0, .068, .089, "x"),
        _hub(-.047, 0, 0, .086, .05, "x"),
        _box(.005, -.017, 0, .034, .136, .056),
        _box(.005, -.100, side*(right-left)/2, .034, .047, (left+right)/2+.034),
        _box(.006, .1, -side*.052, .042, .046, .101),
        _hub(.053, .145, -side*.044, .067, .232, "z"),
        _hub(.053, .145, -side*.179, .045, .05, "z"),
        _box(.065, .048, -side*.088, .026, .07, .043),
    ]
    for radius, z in [(large, -side*left), (small, side*right)]:
        y = bottom + radius
        parts.extend([
            _hub(.004, y, z, radius*.82, .071, "x"),
            _hub(.081, y, z, radius, .081, "x"),
            _hub(.139, y, z, radius*.46, .043, "x"),
        ])
    return parts


def _layout(seed):
    if type(seed) is not int or not 0 <= seed < 2**31:
        raise ValueError("seed must be an integer in 0..2147483647")
    rng = random.Random(seed)
    center = -.755
    y = rng.uniform(1.10, 1.215)
    extension = rng.uniform(.688, .755)
    arm = center + extension
    tool = [arm+.477, y, 0]
    bodies = []

    def body(name, x, h, shapes, density=0):
        item = dict(id=name, pos=[x, h, 0], shapes=shapes, rgb=[184]*3)
        if density:
            item.update(dynamic=True, density=density)
        bodies.append(item)

    # Two separated uprights leave a clear path for the retracting beam.
    body("base", 0, 0, [
        _box(center, .048, 0, .403, .048, .343),
        _hub(center, .146, 0, .324, .102),
        _hub(center, .215, 0, .261, .046),
        *[_hub(center+x, .106, z, .032, .045)
          for x in (-.34, .34) for z in (-.28, .28)],
    ])
    body("tower", center, 0, [
        _hub(0, .276, 0, .229, .077),
        _box(0, .341, 0, .167, .028, .237),
        _box(0, 1.918, 0, .167, .048, .237),
        *[_box(-.075, 1.12, s*.180, .086, .755, .055) for s in (-1, 1)],
        *[_hub(.075, 1.12, s*.163, .03, 1.508) for s in (-1, 1)],
        *[_hub(.075, 1.969, s*.163, .055, .055) for s in (-1, 1)],
    ], 93)
    body("lift", center, y, [
        *[_hub(.075, 0, s*.163, .065, .332) for s in (-1, 1)],
        *[_box(.075, 0, s*.112, .131, .13, .028) for s in (-1, 1)],
        *[_box(.036, s*.105, 0, .17, .035, .111) for s in (-1, 1)],
        *[_box(.219, s*.093, 0, .028, .026, .107) for s in (-1, 1)],
    ], 99)
    body("beam", center, y, [
        _box((extension-.529)/2, 0, 0, (extension+.304)/2, .065, .077),
        _box(-.427, 0, 0, .028, .081, .089),
        *[_box(extension-.079, s*.082, 0, .086, .024, .068) for s in (-1, 1)],
        *[_hub(extension, s*.082, 0, .069, .048) for s in (-1, 1)],
    ], 84)
    body("yoke", arm, y, [
        _hub(0, 0, 0, .067, .115),
        *[_hub(0, s*.117, 0, .047, .04) for s in (-1, 1)],
        _box(.073, 0, 0, .052, .048, .056),
        *[_box(.115, 0, s*.067, .053, .046, .022) for s in (-1, 1)],
        *[_hub(.168, 0, s*.067, .059, .044, "z") for s in (-1, 1)],
    ], 176)
    body("saddle", arm+.168, y, [
        _hub(0, 0, 0, .055, .086, "z"),
        _box(.061, 0, 0, .061, .041, .04),
        _hub(.113, 0, 0, .071, .092, "x"),
    ], 164)
    body("tool", tool[0], y, _roller(rng), 54)

    # Drive axes and anchors are expressed in the zero-pose world frame.
    chain = [
        ("hinge", "base", "tower", 1, [center, .238, 0], .63, 1.8, 320),
        ("slide", "tower", "lift", 1, [center, y, 0], .37, .82, 920),
        ("slide", "lift", "beam", 0, [center, y, 0], .31, .74, 420),
        ("hinge", "beam", "yoke", 1, [arm, y, 0], .93, 2.3, 56),
        ("hinge", "yoke", "saddle", 2, [arm+.168, y, 0], 1.04, 2.2, 39),
        ("hinge", "saddle", "tool", 0, [arm+.318, y, 0], 1.19, 2.4, 24),
    ]
    order = list(range(6))
    rng.shuffle(order)
    drives = []
    for number, (kind, a, b, dim, anchor, limit, rate, effort) in zip(order, chain):
        axis = [0, 0, 0]
        axis[dim] = rng.choice((-1, 1))
        travel = limit*rng.uniform(.94, 1.04)
        drives.append(dict(id=f"m{number}", type=kind, a=a, b=b, axis=axis,
                           anchor=anchor, low=-travel, high=travel,
                           rate=rate*rng.uniform(.93, 1.09), effort=effort,
                           constraint_hz=180))
    viewpoints = [[1.57, .535, .409], [.281, .438, 1.652], [.413, 1.496, -.809]]
    rng.shuffle(viewpoints)
    rays = [dict(id=f"v{i}", link="base", start=[a+b for a, b in zip(tool, v)],
                 axis=[-x for x in v], range=4) for i, v in enumerate(viewpoints)]
    model = dict(version=1, name="cell", gravity=-9.81, substeps=8, bodies=bodies,
                 drives=sorted(drives, key=lambda d: d["id"]), rays=rays,
                 eye=[1.96, 1.67, 1.946], look=[-.198, 1.012, 0])
    return model, drives


def machine(seed=0):
    """An unscored scene. The downstream teaching host builds the task."""
    return _layout(seed)[0]


def steps(seed=0):
    """Physical demonstration in radians and metres, including a true return."""
    _, chain = _layout(seed)
    rng = random.Random(seed ^ 0x81CC71A5)
    signs = [rng.choice((-1, 1)) for _ in chain]

    def command(values):
        setting = {d["id"]: value*sign*sum(d["axis"])
                   for d, value, sign in zip(chain, values, signs)}
        return dict(op="step", ticks=300, set=setting)

    # The pedestal sweeps through zero and the shoe reverses its roll.
    # Use smaller wrist offsets on the second leg of the transfer.
    first = [rng.uniform(.091, .133), rng.uniform(.084, .12), rng.uniform(.086, .126),
             rng.uniform(.126, .189), rng.uniform(.13, .211), rng.uniform(.223, .324)]
    second = [-rng.uniform(.073, .106), -rng.uniform(.044, .078), rng.uniform(.016, .05),
              rng.uniform(.035, .088), -rng.uniform(.083, .15), -rng.uniform(.156, .23)]
    return [command(first), command(second), command(first)]
