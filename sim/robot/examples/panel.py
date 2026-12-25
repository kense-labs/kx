"""Build a colour-key task and interchangeable mechanisms for the KX simulator."""

import argparse
import json
import math
import random

PALETTE = dict(
    red=[230, 51, 62],
    blue=[54, 95, 246],
    green=[69, 206, 97],
    gold=[255, 183, 24],
    violet=[176, 68, 232],
)
MARKER = [12, 226, 233]
ORDER = ("red", "blue", "gold", "green")
HOME = 0.875


def board(seed=0, order=ORDER):
    """Make an independent panel and express a score as physical touch/release gates."""
    rng = random.Random(seed)
    if not 1 <= len(order) <= 8 or not all(c in PALETTE for c in order):
        raise ValueError("Choose one to eight key colours")
    bodies = [
        dict(id="case", pos=[0, 0.08, 0], half=[1.27, 0.08, 0.82], rgb=[29, 47, 68]),
        dict(id="deck", pos=[0, 0.16, 0], half=[1.23, 0.022, 0.78], rgb=[81, 103, 123]),
        dict(id="floor", pos=[0, -0.06, 0], half=[3.1, 0.06, 2.6], rgb=[48, 61, 78]),
    ]
    points = {}
    palette = list(PALETTE)
    rng.shuffle(palette)
    for i, name in enumerate(palette):
        for _ in range(1000):
            pt = rng.uniform(-0.93, 0.93), rng.uniform(-0.53, 0.53)
            if all(math.dist(p, pt) > 0.43 for p in points.values()):
                break
        else:
            raise ValueError("Could not space keys")
        points[name] = pt
        x, z = pt
        bodies.extend(
            [
                dict(
                    id="seat" + str(i), pos=[x, 0.202, z], radius=0.181, height=0.040, rgb=[23, 37, 51]
                ),
                dict(id=name, pos=[x, 0.261, z], radius=0.15, height=0.078, rgb=PALETTE[name]),
            ]
        )
    checks = []
    for i, name in enumerate(order):
        x, z = points[name]
        checks.append(
            dict(
                id="press" + str(i),
                link="tip",
                point=[x, 0.355, z],
                radius=0.067,
                hold=6,
                max_speed=0.05,
                contact=name,
                exclusive=True,
            )
        )
        checks.append(
            dict(
                id="lift" + str(i), link="tip", point=[x, 0.56, z], radius=0.067, hold=6, max_speed=0.05
            )
        )
        # A wrong key invalidates the attempt even between observations.
        for gate in checks[-2:]:
            gate["avoid_contact"] = [key for key in PALETTE if key != name]
    return dict(
        version=1,
        name="panel",
        eye=[2.45, 3.76, 2.55],
        look=[0, 0.39, 0.27],
        bodies=bodies,
        drives=[],
        tactile=["tip"],
        rays=[dict(id="eye", link="floor", start=[0, 3.51, 0], axis=[0, -1, 0], range=5)],
        checkpoints=checks,
        goal=dict(link="tip", point=checks[-1]["point"], radius=0.067, max_speed=0.05, hold=24),
    )


def striker(scene, parent):
    """A single rigid stylus with a round foot and a bright tracking disc."""
    scene["bodies"].append(
        dict(
            id="tip",
            pos=[0, 0.56, HOME],
            dynamic=True,
            density=95,
            rgb=MARKER,
            shapes=[
                dict(radius=0.055),
                dict(pos=[0, 0.287, 0], radius=0.032, height=0.47),
                dict(pos=[0, 0.54, 0], radius=0.094, height=0.04),
            ],
        )
    )
    scene["drives"].append(
        dict(
            id="tap",
            type="slide",
            a=parent,
            b="tip",
            axis=[0, -1, 0],
            anchor=[0, 0.56, HOME],
            low=0,
            high=0.23,
            effort=32,
            rate=0.88,
        )
    )


def machine(kind="plotter", seed=0, order=ORDER, rig=0):
    if kind == "skew":
        from panel_skew import machine as skew

        return skew(seed, order, rig)
    if kind == "compass":
        from panel_compass import machine as compass

        return compass(seed, order, rig)
    if kind == "scara":
        from panel_scara import machine as scara

        return scara(seed, order, rig)
    scene = board(seed, order)
    rng = random.Random(rig)
    sign = rng.choice([-1, 1])
    direction = rng.choice([-1, 1])
    home = HOME
    bodies = scene["bodies"]
    axes = scene["drives"]
    if kind == "plotter":
        bodies += [
            dict(
                id="frame",
                pos=[0, 0.965, 1.235],
                rgb=[39, 62, 83],
                shapes=[
                    dict(half=[1.50, 0.072, 0.08]),
                    *[dict(pos=[s * 1.434, -0.515, 0], half=[0.066, 0.45, 0.080]) for s in (-1, 1)],
                ],
            ),
            dict(
                id="slider",
                pos=[0, 0.923, 1.235],
                dynamic=True,
                density=80,
                shapes=[
                    dict(half=[0.154, 0.08, 0.145]),
                    dict(pos=[0, -0.113, 0], half=[0.094, 0.033, 0.094]),
                    *[dict(pos=[x, -0.186, 0], half=[0.025, 0.04, 0.094]) for x in (-0.074, 0.074)],
                ],
                rgb=[247, 125, 36],
            ),
            dict(
                id="boom",
                pos=[0, 0.735, home],
                dynamic=True,
                density=38,
                rgb=[237, 182, 73],
                shapes=[
                    dict(pos=[0, 0, 0.998], half=[0.047, 0.04, 0.899]),
                    dict(radius=0.106, height=0.116),
                ],
            ),
        ]
        axes.extend(
            [
                dict(
                    type="slide",
                    a="frame",
                    b="slider",
                    axis=[sign, 0, 0],
                    anchor=[0, 0.965, 1.235],
                    low=-1.15,
                    high=1.15,
                    effort=460,
                    rate=2.4,
                ),
                dict(
                    type="slide",
                    a="slider",
                    b="boom",
                    axis=[0, 0, direction],
                    anchor=[0, 0.885, 1.235],
                    low=-1.55 if direction == 1 else -0.10,
                    high=0.10 if direction == 1 else 1.55,
                    effort=390,
                    rate=2.4,
                ),
            ]
        )
    elif kind == "polar":
        pivot = rng.uniform(1.43, 1.72)
        bodies += [
            dict(id="column", pos=[0, 0.31, pivot], radius=0.16, height=0.62, rgb=[56, 85, 109]),
            dict(
                id="turret",
                pos=[0, 0.956, pivot],
                dynamic=True,
                density=108,
                rgb=[224, 115, 34],
                shapes=[
                    dict(radius=0.175, height=0.094),
                    dict(pos=[0, -0.298, 0], radius=0.159, height=0.076),
                    *[dict(pos=[x, -0.1535, 0], half=[0.032, 0.1065, 0.095]) for x in (-0.097, 0.097)],
                    dict(pos=[0, 0, -0.286], half=[0.106, 0.046, 0.13]),
                ],
            ),
            dict(
                id="boom",
                pos=[0, 0.785, home],
                dynamic=True,
                density=38,
                rgb=[245, 181, 55],
                shapes=[
                    dict(pos=[0, 0, 1.25], half=[0.041, 0.042, 1.15]),
                    dict(radius=0.104, height=0.135),
                ],
            ),
        ]
        # The telescoping guide passes through a hollow upright.
        axes.extend(
            [
                dict(
                    type="hinge",
                    a="column",
                    b="turret",
                    axis=[0, sign, 0],
                    anchor=[0, 0.92, pivot],
                    low=-1.04,
                    high=1.04,
                    effort=520,
                    rate=2.25,
                ),
                dict(
                    type="slide",
                    a="turret",
                    b="boom",
                    axis=[0, 0, direction],
                    anchor=[0, 0.79, home],
                    low=-1.8 if direction == 1 else -0.10,
                    high=0.10 if direction == 1 else 1.8,
                    effort=430,
                    rate=2.4,
                ),
            ]
        )
    else:
        raise ValueError(kind)
    if rng.getrandbits(1):
        axes.reverse()
    for i, a in enumerate(axes):
        a["id"] = "m" + str(i)
    striker(scene, "boom")
    return scene


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("kind", choices=["plotter", "polar", "scara", "skew", "compass"])
    parser.add_argument("--seed", type=int, default=0)
    parser.add_argument("--rig", type=int, default=0)
    parser.add_argument("--order", nargs="+", choices=PALETTE, default=ORDER)
    args = parser.parse_args()
    print(json.dumps(machine(args.kind, args.seed, args.order, args.rig), indent=2))
