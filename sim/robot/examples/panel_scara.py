"""SCARA panel fixture. The two revolute joints drive a vertical stylus."""

import math
import random

import panel


def yaw(angle):
    return [0, math.sin(angle / 2), 0, math.cos(angle / 2)]


def boss(x, y, radius, height, z=0):
    return dict(pos=[x, y, z], radius=radius, height=height)


def pedestal(x, z):
    # Stacked base, exposed mounting bolts and a fixed bearing race.
    studs = [
        boss(0.208 * math.cos(i * math.pi / 4), 0.093, 0.022, 0.042, 0.208 * math.sin(i * math.pi / 4))
        for i in range(8)
    ]
    return [
        dict(
            id="pedestal",
            pos=[x, 0, z],
            rgb=[30, 47, 63],
            shapes=[
                boss(0, 0.037, 0.266, 0.074),
                boss(0, 0.147, 0.164, 0.146),
                boss(0, 0.474, 0.119, 0.508),
                boss(0, 0.775, 0.153, 0.094),
                boss(0, 1.054, 0.088, 0.044),
            ],
        ),
        dict(
            id="trim",
            pos=[x, 0, z],
            rgb=[161, 178, 195],
            shapes=[
                *studs,
                boss(0, 0.848, 0.113, 0.052),
                dict(pos=[0, 0.47, -0.122], half=[0.051, 0.18, 0.02]),
            ],
        ),
    ]


def link_mass(length, mass, center, gyration):
    # Hollow links carry most of their mass at the two bearing housings.
    # Approximate axial inertia by the bearings' radius of gyration and
    # transverse inertia by 80% end masses and 20% uniform spar.
    transverse = mass * (
        length**2 * (0.8 * 0.25 + 0.2 / 12 - (abs(center) - 0.5) ** 2) + 0.5 * gyration**2
    )
    return dict(
        mass=mass, center=[center * length, 0, 0], diagonal=[mass * gyration**2, transverse, transverse]
    )


def machine(seed, order=panel.ORDER, rig=None):
    scene = panel.board(seed, order)
    rng = random.Random((seed if rig is None else rig) ^ 0x720EAC)
    x, z = rng.uniform(-0.042, 0.042), rng.uniform(1.535, 1.595)
    a = rng.uniform(1.325, 1.390)
    b = a - rng.uniform(0.104, 0.152)
    side = rng.choice((-1, 1))

    # In XZ, positive rotation about +Y takes +X toward -Z. Solve only
    # for the prescribed home pose. The key placement is independent.
    dx, dz = -x, z - panel.HOME
    beta = side * math.acos((dx * dx + dz * dz - a * a - b * b) / (2 * a * b))
    alpha = math.atan2(dz, dx) - math.atan2(b * math.sin(beta), a + b * math.cos(beta))
    ex, ez = x + a * math.cos(alpha), z - a * math.sin(alpha)

    scene["bodies"].extend(pedestal(x, z))
    scene["bodies"].extend(
        [
            dict(
                id="first",
                pos=[x, 0.953, z],
                quat=yaw(alpha),
                dynamic=True,
                inertial=link_mass(a, 4.8, 0.45, 0.092),
                rgb=[189, 200, 210],
                shapes=[
                    dict(pos=[a / 2, 0, 0], half=[a / 2 - 0.079, 0.046, 0.056]),
                    boss(0, 0, 0.135, 0.146),
                    boss(a, -0.014, 0.115, 0.156),
                    dict(pos=[a / 2, 0.052, 0], half=[a / 2 - 0.172, 0.021, 0.031]),
                ],
            ),
            # Put the second body's origin on the slider axis so the spindle
            # and the physical guide remain coaxial over the full tap stroke.
            dict(
                id="second",
                pos=[0, 0.748, panel.HOME],
                quat=yaw(alpha + beta),
                dynamic=True,
                inertial=link_mass(b, 2.2, -0.58, 0.074),
                rgb=[47, 78, 102],
                shapes=[
                    dict(pos=[-b / 2, 0, 0], half=[b / 2 - 0.064, 0.042, 0.048]),
                    boss(-b, 0.025, 0.106, 0.165),
                    boss(0, 0, 0.082, 0.119),
                    dict(pos=[-b / 2, 0.045, 0], half=[b / 2 - 0.152, 0.022, 0.025]),
                ],
            ),
        ]
    )
    # Joints measure displacement from the initial assembly, not the
    # absolute link bearings. Keep the elbow on one side of both singularities.
    first, second = rng.choice((-1, 1)), rng.choice((-1, 1))
    limits = sorted((-2.32 * side * second, 0.225 * side * second))
    drives = [
        dict(
            type="hinge",
            a="pedestal",
            b="first",
            anchor=[x, 0.877, z],
            axis=[0, first, 0],
            low=-1.7,
            high=1.7,
            rate=2.4,
            effort=310,
        ),
        dict(
            type="hinge",
            a="first",
            b="second",
            anchor=[ex, 0.858, ez],
            axis=[0, second, 0],
            low=limits[0],
            high=limits[1],
            rate=2.4,
            effort=170,
        ),
    ]
    rng.shuffle(drives)
    for i, drive in enumerate(drives):
        scene["drives"].append(dict(drive, id="m" + str(i)))
    panel.striker(scene, "second")
    return scene
