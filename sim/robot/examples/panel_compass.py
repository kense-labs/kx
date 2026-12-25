"""A translating rotary bearing with a fixed-length swing arm over a KX panel."""
import math
import random

import panel


def machine(seed=0, order=panel.ORDER, rig=0):
    scene = panel.board(seed, order)
    rng = random.Random(rig)
    side = rng.choice((-1, 1))
    slide_sign = rng.choice((-1, 1))
    turn_sign = rng.choice((-1, 1))
    length = rng.uniform(2.08, 2.28)
    rail_z = rng.uniform(.965, .995)
    # A positive rotation about +Y carries +X towards -Z. Mirror only the
    # linkage, keeping the same tool home and overhead camera on either side.
    angle = math.asin((rail_z-panel.HOME)/length)
    yaw = angle if side == 1 else math.pi-angle
    pivot = -side * length * math.cos(angle)
    # Stay on one monotone branch of the swing, including the entire route
    # deck. The slide compensates for the horizontal component of the arc.
    arc = [math.asin((rail_z-z)/length)-angle for z in (1.04, -.84)]
    bearing = sorted(a*side*turn_sign for a in arc)
    stroke = sorted(d*side*slide_sign for d in (-1.34, 2.44))
    rail_x = pivot + side*.55

    def box(x, y, z, a, b, c):
        return dict(pos=[x, y, z], half=[a, b, c])

    def drum(x, y, radius, height):
        return dict(pos=[x, y, 0], radius=radius, height=height)

    # Two tracks sit below the lowest stylus position. The far end of the
    # beam cantilevers beyond the last support on the panel's floor.
    feet = [min(2.87, max(-2.87, rail_x+dx))-rail_x for dx in (-1.77, 0, 1.77)]
    scene["bodies"].extend([
        dict(id="rail", pos=[rail_x, 0, rail_z], rgb=[35, 61, 79], shapes=[
            box(0, .157, 0, 2.13, .044, .114),
            *[box(x, .0565, 0, .123, .0565, .14) for x in feet],
            *[box(x, .206, 0, .036, .053, .11) for x in (-2.094, 2.094)],
        ]),
        dict(id="guides", pos=[rail_x, 0, rail_z], rgb=[172, 193, 204], shapes=[
            *[box(0, .222, z, 2.058, .021, .023) for z in (-.065, .065)],
            box(0, .159, -.122, 2.01, .021, .020),
        ]),
        dict(id="carriage", pos=[pivot, 0, rail_z], dynamic=True, density=550,
             rgb=[222, 103, 41], shapes=[
                 box(0, .289, 0, .158, .045, .121),
                 drum(0, .376, .117, .084),
                 drum(0, .515, .086, .194),
                 drum(0, .642, .125, .060),
                 drum(0, .850, .084, .060),
             ]),
        # A single rigid twin-spar arm. Its origin is at the stylus bearing.
        dict(id="swing", pos=[0, .748, panel.HOME], dynamic=True, density=58,
             quat=[0, math.sin(yaw/2), 0, math.cos(yaw/2)], rgb=[60, 134, 151],
             shapes=[
                 drum(-length, 0, .125, .148),
                 drum(0, 0, .093, .130),
                 *[box(-length/2, 0, z, length/2-.076, .043, .023) for z in (-.050, .050)],
                 *[box(-length*f, 0, 0, .045, .042, .027) for f in (.15, .5, .85)],
             ]),
    ])
    drives = [
        dict(type="slide", a="rail", b="carriage", axis=[slide_sign, 0, 0],
             anchor=[pivot, .244, rail_z], low=stroke[0], high=stroke[1], rate=2.4, effort=620),
        dict(type="hinge", a="carriage", b="swing", axis=[0, turn_sign, 0],
             anchor=[pivot, .748, rail_z], low=bearing[0], high=bearing[1], rate=1.55, effort=300),
    ]
    rng.shuffle(drives)
    for i, drive in enumerate(drives):
        scene["drives"].append(dict(drive, id="m"+str(i)))
    panel.striker(scene, "swing")
    return scene
