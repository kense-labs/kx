"""A spherical five-bar pointing machine. The output carries a marker on a rigid stem."""

import math
import random


def _box(x, y, z, a, b, c):
    return dict(pos=[x, y, z], half=[a, b, c])


def _hub(x, y, z, radius, length, axis):
    disc = dict(pos=[x, y, z], radius=radius, height=length)
    if axis != "y":
        s = math.sqrt(.5)
        disc["quat"] = [0, 0, s, s] if axis == "x" else [s, 0, 0, s]
    return disc


def machine(rig=0, wiring=0, task=0):
    """Return a KX scene with two active axes and three unpowered bearings."""
    if any(type(n) is not int or not 0 <= n < 2**31 for n in (rig, wiring, task)):
        raise ValueError("Expected rig, wiring and task in 0..2147483647")
    layout = random.Random(task)
    rng = random.Random(rig)
    sx, sz = layout.choice((-1, 1)), layout.choice((-1, 1))
    x, z = sx*layout.uniform(.13, .18), sz*layout.uniform(.13, .18)
    gx, gz = -sx*layout.uniform(.18, .26), -sz*layout.uniform(.18, .26)
    y = rng.uniform(.62, .67)
    length = rng.uniform(.82, .99)
    pivot = [x, y, z]
    radius = rng.uniform(.105, .128)
    # Target points lie on the upper spherical workspace, never inside it.
    gy = y + math.sqrt(length**2 - (gx-x)**2 - (gz-z)**2)
    bodies = []

    def add(name, color, pieces, density=None, decor=False):
        b = dict(id=name, rgb=color, pos=pivot[:], shapes=pieces)
        if density is not None:
            b.update(dynamic=True, density=density)
        if decor:
            b["visual_only"] = True
        bodies.append(b)

    navy, steel = [30, 49, 72], [160, 183, 198]
    gold, teal = [244, 157, 38], [28, 137, 148]
    # Two motors are fixed to the same bed. Their bearing axes intersect
    # at the wrist centre even though the links lie on opposite sides.
    add("bed", navy, [
        _box(0, .045-y, -.035, .73, .045, .68),
        *[_box(u, (.09-y)/2, 0, .062, (y-.09)/2, .074) for u in (-.56, .56)],
        _box(0, (.09-y)/2, -.57, .074, (y-.09)/2, .062),
        *[_hub(u, 0, 0, .103, .13, "x") for u in (-.56, .56)],
        _hub(0, 0, -.57, .103, .13, "z"),
    ])
    add("caps", steel, [
        *[_hub(u, 0, 0, .067, .042, "x") for u in (-.638, .638)],
        _hub(0, 0, -.648, .067, .042, "z"),
        *[_hub(u, .097-y, w, .043, .042, "y") for u in (-.656, .656) for w in (-.62, .55)],
    ], decor=True)
    add("trim", teal, [
        *[_box(u, .096-y, 0, .105, .021, .13) for u in (-.56, .56)],
        _box(0, .096-y, -.57, .13, .021, .105),
        *[_box(u, .093-y, -.035, .021, .021, .44) for u in (-.38, .38)],
    ], decor=True)

    # Rear fork occupies z >= 0. The other input runs down the front and
    # turns inward on the left. Their radial bearings carry the two hubs.
    add("fork", teal, [
        *[_hub(u, 0, 0, .052, .106, "x") for u in (-.447, .447)],
        *[_box(u, 0, .187, .03, .036, .223) for u in (-.389, .389)],
        _box(0, 0, .378, .359, .036, .032),
        _hub(0, 0, .378, .067, .068, "z"),
    ], rng.uniform(160, 245))
    add("elbow", gold, [
        _hub(0, 0, -.473, .052, .07, "z"),
        _box(-.137, 0, -.416, .176, .035, .029),
        _box(-.283, 0, -.176, .03, .035, .211),
        _hub(-.283, 0, 0, .061, .067, "x"),
    ], rng.uniform(180, 260))
    add("spindle", steel, [
        _hub(0, 0, .205, .022, .306, "z"),
        _hub(0, 0, 0, .063, .13, "y"),
        _hub(0, (length-radius+.065)/2, 0, .024, length-radius-.065, "y"),
        _hub(0, length-radius-.02, 0, .048, .043, "y"),
    ], rng.uniform(190, 270))
    add("sleeve", navy, [
        _hub(-.163, 0, 0, .022, .2, "x"),
        _hub(0, -.093, 0, .075, .055, "y"),
        _box(-.072, -.05, 0, .021, .053, .022),
    ], rng.uniform(260, 380))
    bodies.append(dict(id="payload", pos=[x, y+length, z], radius=radius,
                       rgb=[232, 77, 42], dynamic=True, density=rng.uniform(88, 134)))

    def hinge(a, b, axis, anchor, name=None):
        motor = dict(type="hinge", a=a, b=b, axis=axis, anchor=anchor,
                     low=-1, high=1, rate=rng.uniform(1.45, 2.1), effort=95, constraint_hz=120)
        if name is not None:
            motor.update(id=name, passive=True, effort=0, low=-2.7, high=2.7)
        return motor

    # Both links follow the same stem axis. A free axial bearing closes the
    # chain while allowing their transverse frames to rotate relative to it.
    active = [hinge("bed", "fork", [1, 0, 0], [x+.5, y, z]),
              hinge("bed", "elbow", [0, 0, 1], [x, y, z-.5])]
    if wiring & 4:
        active.reverse()
    for i, drive in enumerate(active):
        drive["id"] = f"m{i}"
        if wiring & (1 << i):
            drive["axis"] = [-a for a in drive["axis"]]
    drives = [
        *active,
        hinge("fork", "spindle", [0, 0, 1], [x, y, z+.346], "rear"),
        hinge("elbow", "sleeve", [1, 0, 0], [x-.25, y, z], "side"),
        hinge("spindle", "sleeve", [0, 1, 0], [x, y-.065, z], "bearing"),
        dict(id="retainer", type="weld", a="payload", b="spindle", constraint_hz=120),
    ]
    return dict(version=1, name="novel", substeps=8, gravity=-9.81,
                bodies=bodies, drives=drives, eye=[1.95, 2.24, 2.8], look=[0, .8, 0],
                goal=dict(link="payload", point=[gx, gy, gz], radius=.05, max_speed=.06, hold=60))
