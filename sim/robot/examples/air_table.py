"""A free-flying orange test article in a zero-gravity, planar thrust chamber."""

import math
import random


HEIGHT = 0.26
TRAVEL = 1.0
RADIUS = 0.045
ORANGE = [245, 105, 25]
CYAN = [30, 214, 185]


def _box(x, y, z, a, b, c, angle=0):
    part = dict(pos=[x, y, z], half=[a, b, c])
    if angle:
        part["quat"] = [0, math.sin(angle / 2), 0, math.cos(angle / 2)]
    return part


def _disc(x, y, z, radius, height):
    return dict(pos=[x, y, z], radius=radius, height=height)


def _chamber(wall, target):
    bodies = []

    def add(name, rgb, parts, decor=True):
        body = dict(id=name, pos=[0, 0, 0], rgb=rgb[:], shapes=parts)
        if decor:
            body["visual_only"] = True
        else:
            body["friction"] = 0
        bodies.append(body)

    steel, dark = [129, 165, 184], [21, 39, 60]
    side = wall + 0.077
    add("floor", [67, 100, 126], [_box(0, -0.08, 0, wall + .156, .08, wall + .156)], False)
    add("walls", dark, [
        _box(s * side, .23, 0, .077, .23, wall + .154) for s in (-1, 1)
    ] + [
        _box(0, .23, s * side, wall, .23, .077) for s in (-1, 1)
    ], False)
    add("coping", [49, 105, 137], [
        _box(s * side, .483, 0, .078, .023, wall - .065) for s in (-1, 1)
    ] + [
        _box(0, .483, s * side, wall - .065, .023, .078) for s in (-1, 1)
    ])
    corners = [(sx * side, sz * side) for sx in (-1, 1) for sz in (-1, 1)]
    add("caps", dark, [_box(x, .494, z, .14, .034, .14) for x, z in corners])
    add("rings", steel, [_disc(x, .536, z, .086, .046) for x, z in corners])
    add("bolts", [37, 64, 85], [_disc(x, .559, z, .052, .044) for x, z in corners])
    add("beacons", [192, 229, 236], [_disc(x, .58, z, .024, .042) for x, z in corners])
    add("skids", [36, 69, 91], [_disc(x, -.19, z, .114, .13) for x, z in corners])
    for side_id, s in enumerate((-1, 1)):
        add(f"vents{side_id}", dark, [
            _box(s * side, .506, z, .047, .021, .192) for z in (-.71, .71)
        ] + [_box(x, .506, s * side, .192, .021, .047) for x in (-.71, .71)])
        slots = [mid + delta for mid in (-.71, .71) for delta in (-.12, -.04, .04, .12)]
        add(f"fins{side_id}", steel,
            [_box(s * side, .515, u, .035, .021, .02) for u in slots]
            + [_box(u, .515, s * side, .02, .021, .035) for u in slots])
        add(f"strips{side_id}", [169, 211, 227], [
            _box(s * side, .512, 0, .026, .02, .31),
            _box(0, .512, s * side, .31, .02, .026),
        ])

    # The dotted acquisition ring stays visible around a parked craft.
    # Only the radius of its central spot gives the acceptance tolerance.
    x, _, z = target
    add("target", CYAN, [_disc(x, -.014, z, RADIUS, .046)])
    ring = []
    for j in range(16):
        theta = math.tau * j / 16
        ring.append(_box(x + .286 * math.sin(theta), -.017, z + .286 * math.cos(theta),
                         .043, .022, .02, theta))
    add("target_ring", CYAN, ring)
    return bodies


def _payload(start, radius, mass):
    # The buffer sphere is the outermost shape in X/Z. A normal wall reaction
    # therefore passes through the centre, even between arbitrary bearings.
    # Overlapping shells share one equivalent cylinder inertia tensor.
    h = .33
    transverse = mass * (radius * radius / 4 + h * h / 12)
    polar = mass * radius * radius / 2
    shapes = [dict(radius=radius), _disc(0, -.112, 0, radius - .018, .081),
              _disc(0, -.154, 0, radius - .057, .048)]
    return dict(id="payload", dynamic=True, pos=start, shapes=shapes, rgb=ORANGE[:],
                friction=0, inertial=dict(mass=mass, diagonal=[transverse, polar, transverse]))


def machine(rig=0, wiring=0, task=0):
    """Make one independent KX v1 model, with distances in metres and thrust in N."""
    if any(type(v) is not int or not 0 <= v < 2**31 for v in (rig, wiring, task)):
        raise ValueError("rig, wiring and task must be integers in 0..2147483647")
    rng = random.Random(rig)
    radius = rng.uniform(.174, .192)
    mass = rng.uniform(1.05, 1.16)
    # Keep both basis vectors separated from all task diagonals. Each task
    # therefore needs both axes, independently of rig and cable permutation.
    bearing = rng.uniform(-.32, .32)
    cross = rng.uniform(-.32, .32)
    while abs(cross - bearing) > .44:
        cross = rng.uniform(-.32, .32)
    axes = []
    for phi in (bearing, math.pi / 2 + cross):
        x, z = math.cos(phi), math.sin(phi)
        axes.extend(([x, 0, z], [-x, 0, -z]))
    if wiring:
        random.Random(wiring).shuffle(axes)
    drives = [dict(id=f"m{i}", type="thrust", a="payload", anchor=[0, 0, 0],
                   axis=axis, high=1.8) for i, axis in enumerate(axes)]

    rng = random.Random(task)
    sx, sz = rng.choice((-1, 1)), rng.choice((-1, 1))
    start = [sx * rng.uniform(.39, .68), HEIGHT, sz * rng.uniform(.39, .68)]
    goal = [-sx * rng.uniform(.39, .65), HEIGHT, -sz * rng.uniform(.39, .65)]
    bodies = _chamber(TRAVEL + radius, goal)
    bodies.append(_payload(start, radius, mass))
    return dict(version=1, name="air", gravity=0, substeps=4,
                eye=[.53, 3.29, 1.96], look=[0, .16, .01], bodies=bodies, drives=drives,
                goal=dict(link="payload", point=goal, radius=RADIUS, max_speed=.06, hold=60))
