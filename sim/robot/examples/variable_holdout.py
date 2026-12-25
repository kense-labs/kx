"""A five-axis trunnion positioner carrying an unmarked valve casting."""

import math
import random

KIND = "indexer"


def _box(x, y, z, a, b, c):
    return dict(pos=[x, y, z], half=[a, b, c])


def _hub(x, y, z, radius, length, axis="y"):
    item = dict(pos=[x, y, z], radius=radius, height=length)
    if axis != "y":
        s = math.sqrt(.5)
        item["quat"] = [0, 0, s, s] if axis == "x" else [s, 0, 0, s]
    return item


def _casting(rng, rise):
    # The clamping plate, foot and casting are one rigid payload. Its local
    # origin lies on the table spindle, above the transverse tilt axis.
    sign = rng.choice((-1, 1))
    x = -sign*rng.uniform(.053, .084)
    z = rng.uniform(-.064, -.042)
    r = rng.uniform(.078, .096)
    height = rng.uniform(.159, .203)
    outlet = rng.uniform(.14, .182)
    port = rng.uniform(.082, .129)
    parts = [
        _hub(0, .102-rise, 0, .226, .054),
        _hub(0, .143-rise, 0, .189, .042),
        _box(0, .178-rise, 0, .151, .025, .108),
        _hub(x, .203-rise+height/2, z, r, height),
        _hub(x, .209-rise+height, z, r+.027, .041),
        _hub(x, .248-rise+height, z, r-.021, .041),
        _hub((x+sign*outlet)/2, .281-rise, z, .061, outlet+abs(x), "x"),
        _hub(sign*outlet, .281-rise, z, .086, .048, "x"),
        _hub(sign*(outlet+.034), .281-rise, z, .049, .042, "x"),
        _hub(x, .323-rise, (port+z)/2, .05, port-z, "z"),
        _hub(x, .323-rise, port, .072, .048, "z"),
    ]
    if rng.choice((True, False)):
        parts.append(_box(sign*.068, .235-rise, .041, .046, .042, .055))
    else:
        parts.append(_hub(sign*.078, .24-rise, .053, .051, .096))
    return parts


def _layout(seed):
    if type(seed) is not int or not 0 <= seed < 2**31:
        raise ValueError("seed must be an integer in 0..2147483647")
    rng = random.Random(seed)
    h = rng.uniform(1.272, 1.295)
    rise = rng.uniform(.243, .267)
    gap = rng.uniform(.369, .408)
    bodies = []

    def add(name, y, shapes, density=0):
        b = dict(id=name, pos=[0, y, 0], rgb=[181]*3, shapes=shapes)
        if density:
            b.update(dynamic=True, density=density)
        bodies.append(b)

    add("bed", 0, [
        _box(0, .043, 0, .655, .043, .739),
        *[_hub(x, .122, 0, .037, 1.365, "z") for x in (-.362, .362)],
        *[_box(x, .12, z, .068, .049, .048)
          for x in (-.362, .362) for z in (-.665, .665)],
        *[_hub(x, .093, z, .033, .043) for x in (-.57, .57) for z in (-.65, .65)],
    ])
    add("saddle", .192, [
        _box(0, 0, 0, .477, .034, .255),
        *[_box(x, -.051, 0, .067, .047, .183) for x in (-.362, .362)],
        *[_hub(0, .063, z, .03, 1.239, "x") for z in (-.177, .177)],
        *[_box(x, .054, 0, .042, .048, .226) for x in (-.598, .598)],
        *[_box(x, 0, 0, .074, .034, .215) for x in (-.544, .544)],
    ], 89)
    add("carrier", .326, [
        _box(0, 0, 0, .229, .036, .224),
        *[_box(0, -.046, z, .186, .043, .043) for z in (-.177, .177)],
        _hub(0, .083, 0, .207, .096),
        _hub(0, .288, 0, .151, .323),
        _hub(0, .45, 0, .17, .062),
    ], 95)
    # The telescoping column fits into the sleeve at both travel limits.
    add("fork", h, [
        _hub(0, -.5, 0, .112, .468),
        _box(0, -.228, 0, gap+.051, .041, .127),
        *[_box(s*gap, -.117, 0, .05, .128, .11) for s in (-1, 1)],
        *[_hub(s*gap, 0, 0, .118, .101, "x") for s in (-1, 1)],
    ], 114)
    add("trunnion", h, [
        _hub(0, 0, 0, .059, 2*gap+.125, "x"),
        *[_hub(s*(gap+.063), 0, 0, .079, .043, "x") for s in (-1, 1)],
        *[_box(s*.179, 0, 0, .094, .045, .075) for s in (-1, 1)],
        _hub(0, .008, 0, .166, .124),
    ], 142)
    add("tool", h+rise, _casting(rng, rise), 79)

    # The table turns around its own normal after the cradle tilts.
    chain = [
        ("slide", "bed", "saddle", 2, .192, .325, .75, 1020),
        ("slide", "saddle", "carrier", 0, .326, .293, .77, 900),
        ("slide", "carrier", "fork", 1, .752, .187, .61, 980),
        ("hinge", "fork", "trunnion", 0, h, .691, 1.82, 132),
        ("hinge", "trunnion", "tool", 1, h+.073, 1.078, 2.31, 80),
    ]
    wiring = list(range(5))
    rng.shuffle(wiring)
    drives = []
    for n, (kind, a, b, axis, y, limit, rate, effort) in zip(wiring, chain):
        vector = [0, 0, 0]
        vector[axis] = rng.choice((-1, 1))
        travel = limit*rng.uniform(.939, 1.025)
        drives.append(dict(id=f"m{n}", type=kind, a=a, b=b, anchor=[0, y, 0],
                           axis=vector, low=-travel, high=travel,
                           rate=rate*rng.uniform(.93, 1.08), effort=effort, constraint_hz=180))
    views = [[.563, .787, 1.465], [-1.413, .804, -.473], [.703, 1.523, -.636]]
    rng.shuffle(views)
    rays = [dict(id=f"v{i}", link="bed", start=[x, h+rise+y, z],
                 axis=[-x, -y, -z], range=4) for i, (x, y, z) in enumerate(views)]
    scene = dict(version=1, name=KIND, gravity=-9.81, substeps=8,
                 bodies=bodies, drives=sorted(drives, key=lambda d: d["id"]),
                 rays=rays, eye=[1.86, 1.79, 2.21], look=[0, .87, 0])
    return scene, drives


def machine(seed=0):
    """Build an unscored KX v1 scene."""
    return _layout(seed)[0]


def steps(seed=0, variant=0):
    """Return physical step commands for A-B-A or C-D-A on one machine."""
    if type(variant) is not int or variant not in (0, 1):
        raise ValueError("variant must be 0 or 1")
    _, chain = _layout(seed)
    rng = random.Random(seed ^ 0x9DEE51B7)
    mirror = [rng.choice((-1, 1)) for _ in range(4)]

    def station(x_sign, z_sign):
        # Alternating tilt and turn put the four stations in distinct poses.
        z = z_sign*mirror[0]
        x = x_sign*mirror[1]
        values = [z*rng.uniform(.054, .086), x*rng.uniform(.081, .124),
                  z_sign*mirror[2]*rng.uniform(.047, .077),
                  z*rng.uniform(.145, .204), x_sign*mirror[3]*rng.uniform(.215, .307)]
        return {d["id"]: value*sum(d["axis"]) for d, value in zip(chain, values)}

    a, b = station(1, 1), station(-1, -1)
    c, d = station(1, -1), station(-1, 1)
    path = (a, b, a) if variant == 0 else (c, d, a)
    return [dict(op="step", ticks=300, set=pose.copy()) for pose in path]
