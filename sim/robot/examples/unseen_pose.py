"""Independent six-revolute-axis inspection arm. No controller dependencies."""

import math
import random


def _add(a, b):
    return [x + y for x, y in zip(a, b)]


def _sub(a, b):
    return [x - y for x, y in zip(a, b)]


def _rotation(axis, angle):
    return [v * math.sin(angle / 2) for v in axis] + [math.cos(angle / 2)]


def _mul(p, q):
    a, b, c, d = p
    x, y, z, w = q
    return [d*x + a*w + b*z - c*y, d*y + b*w + c*x - a*z,
            d*z + c*w + a*y - b*x, d*w - a*x - b*y - c*z]


def _pose(point, chain, setting):
    # Each spatial hinge is defined in the home frame. Compose from tool to base.
    quat = [0, 0, 0, 1]
    for drive in reversed(chain):
        p = drive["anchor"]
        q = _rotation(drive["axis"], setting[drive["id"]])
        inverse = [-q[0], -q[1], -q[2], q[3]]
        point = _add(p, _mul(_mul(q, _sub(point, p) + [0]), inverse)[:3])
        quat = _mul(q, quat)
    return point, quat


def _box(x, y, z, a, b, c, roll=0):
    shape = dict(pos=[x, y, z], half=[a, b, c])
    if roll:
        shape["quat"] = _rotation([0, 0, 1], roll)
    return shape


def _hub(x, y, z, radius, length, axis="y"):
    shape = dict(pos=[x, y, z], radius=radius, height=length)
    if axis != "y":
        spin = [0, 0, 1] if axis == "x" else [1, 0, 0]
        shape["quat"] = _rotation(spin, math.pi / 2)
    return shape


def _build(seed):
    if type(seed) is not int or not 0 <= seed < 2**31:
        raise ValueError("seed must be an integer in 0..2147483647")
    rng = random.Random(seed)
    h = rng.uniform(.65, .72)
    reach = rng.uniform(.59, .66)
    offset = rng.uniform(.10, .16)
    x = -.58
    shoulder = [x, .50, 0]
    elbow = _add(shoulder, [-offset, h, 0])
    yaw = _add(elbow, [reach, 0, 0])
    pitch = _add(yaw, [.171, 0, 0])
    roll = _add(pitch, [.166, 0, 0])
    tool = _add(roll, [.164, 0, 0])
    navy, steel, ivory = [37, 50, 69], [139, 161, 182], [224, 228, 231]
    gold, rubber = [246, 164, 37], [44, 53, 60]
    bodies = []

    def body(name, pos, color, pieces, density=0):
        b = dict(id=name, pos=pos, rgb=color, shapes=pieces)
        if density:
            b.update(dynamic=True, density=density)
        bodies.append(b)

    body("base", [0, 0, 0], navy, [
        _box(x, .052, 0, .41, .052, .36),
        _hub(x, .148, 0, .306, .088), _hub(x, .212, 0, .240, .04)])
    body("sill", [0, 0, 0], steel, [
        *[_hub(x + u, .118, v, .031, .042)
          for u in (-.339, .339) for v in (-.288, .288)],
        _hub(x, .249, 0, .206, .044)])
    body("detent", [0, 0, 0], gold, [_box(x, .049, .357, .235, .021, .021)])
    body("turret", shoulder, rubber, [
        _hub(0, -.183, 0, .194, .086),
        _hub(0, -.126, 0, .164, .04),
        *[_box(0, -.064, s*.139, .118, .078, .04) for s in (-1, 1)],
        *[_hub(0, 0, s*.139, .118, .08, "z") for s in (-1, 1)]], 89)
    body("upper", shoulder, gold, [
        _hub(0, 0, 0, .115, .198, "z"),
        *[_hub(0, 0, s*.187, .075, .048, "z") for s in (-1, 1)],
        _box(-offset/2, h/2, 0, .093, math.hypot(offset, h)/2,
             .082, math.atan2(offset, h)),
        _hub(-offset, h, 0, .11, .177, "z")], 90)
    body("forearm", elbow, ivory, [
        *[_hub(0, 0, s*.12, .107, .06, "z") for s in (-1, 1)],
        *[_box(.094, 0, s*.12, .094, .069, .03) for s in (-1, 1)],
        _box(reach/2, 0, 0, reach/2-.136, .078, .084),
        *[_box(reach-.085, s*.077, 0, .085, .024, .068) for s in (-1, 1)],
        *[_hub(reach, s*.077, 0, .068, .048) for s in (-1, 1)]], 108)
    body("yoke", yaw, navy, [
        _hub(0, 0, 0, .067, .105),
        *[_hub(0, s*.109, 0, .049, .04) for s in (-1, 1)],
        _box(.081, 0, 0, .051, .046, .058),
        *[_box(.126, 0, s*.064, .045, .046, .022) for s in (-1, 1)],
        *[_hub(.171, 0, s*.064, .058, .044, "z") for s in (-1, 1)]], 163)
    body("wrist", pitch, gold, [
        _hub(0, 0, 0, .056, .083, "z"), _box(.057, 0, 0, .057, .041, .04),
        _hub(.117, 0, 0, .074, .096, "x")], 173)
    plate = [_hub(-.122, 0, 0, .082, .084, "x"), _hub(-.065, 0, 0, .095, .05, "x")]
    for i in range(3):
        a = i * math.tau / 3
        arm = _hub(-.041, .116*math.cos(a), .116*math.sin(a), .028, .179)
        arm["quat"] = _rotation([1, 0, 0], a)
        plate.append(arm)
    body("tool", tool, navy, plate, 97)
    spheres = [("red", [255, 0, 0]), ("green", [0, 255, 0]), ("blue", [0, 0, 255])]
    for i, (name, color) in enumerate(spheres):
        a = i * math.tau / 3
        p = _add(tool, [0, .224*math.cos(a), .224*math.sin(a)])
        bodies.append(dict(id=name, pos=p, rgb=color, dynamic=True, radius=.094, density=24))

    chain = []
    links = ["base", "turret", "upper", "forearm", "yoke", "wrist", "tool"]
    axes = [(1, [x, .271, 0], .72), (2, shoulder, .65), (2, elbow, .76),
            (1, yaw, .94), (2, pitch, 1.05), (0, roll, 1.23)]
    order = list(range(6))
    rng.shuffle(order)
    for i, (axis, anchor, limit) in enumerate(axes):
        v = [0, 0, 0]
        v[axis] = rng.choice((-1, 1))
        chain.append(dict(id=f"m{order[i]}", type="hinge", a=links[i], b=links[i+1],
                          axis=v, anchor=anchor, low=-limit, high=limit,
                          rate=2.3, effort=[130, 170, 90, 30, 26, 15][i], constraint_hz=180))

    def signed(low, high):
        return rng.choice((-1, 1)) * rng.uniform(low, high)

    lift = signed(.12, .185)
    bends = [signed(.105, .165), lift, -lift * rng.uniform(.65, 1.4),
             signed(.14, .245), signed(.16, .275), signed(.265, .45)]
    setting = {d["id"]: t*sum(d["axis"]) for d, t in zip(chain, bends)}
    point, quat = _pose(tool, chain, setting)
    welds = [dict(id="mount_" + name, type="weld", a="tool", b=name, constraint_hz=180)
             for name, _ in spheres]
    views = [[1.615, .563, .388], [.17, .395, 1.706], [.18, 1.57, -.825]]
    rng.shuffle(views)
    rays = [dict(id=f"v{i}", link="base", start=_add(tool, v), axis=[-d for d in v],
                 range=4) for i, v in enumerate(views)]
    scene = dict(version=1, name="inspector", gravity=-9.81, substeps=8,
                 bodies=bodies, drives=sorted(chain, key=lambda d: d["id"]) + welds,
                 rays=rays, eye=[1.23, 1.33, 1.83], look=[-.18, .74, 0],
                 goal=dict(link="tool", point=point, quat=quat, radius=.035,
                           angle_tolerance=.09, max_speed=.05, max_angular_speed=.12, hold=60))
    return scene, setting


def machine(seed=0):
    """Return a new KX v1 scene with an analytic terminal tool pose."""
    return _build(seed)[0]


def angles(seed=0):
    """Physical motor angles in radians, for independent reachability checks."""
    return _build(seed)[1]
