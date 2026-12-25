"""Generate a three-colour sorting station with an immutable moving surface."""

import argparse
import json
import random

import panel


COLORS = ("red", "green", "blue")
POSITIONS = ("leftmost", "middle", "rightmost")
TARGETS = COLORS + POSITIONS


def machine(color="red", seed=0, speed=None, spacing=None):
    if color not in TARGETS:
        raise ValueError("Unknown article colour or position")
    rng = random.Random(seed)
    order = list(COLORS)
    rng.shuffle(order)
    # The first box in belt order is the rightmost in the overhead image.
    if color in POSITIONS:
        color = order[2 - POSITIONS.index(color)]
    velocity = rng.uniform(0.40, 0.78)
    pitch = rng.uniform(0.88, 1.08)
    first = rng.uniform(-1.30, -1.00)
    if speed is not None:
        velocity = speed
    if spacing is not None:
        pitch = spacing
    if not 0.40 <= velocity <= 0.78 or not 0.88 <= pitch <= 1.08:
        raise ValueError("Expected speed in [0.40, 0.78] and spacing in [0.88, 1.08]")

    steel = [94, 121, 145]
    amber = [242, 154, 26]

    def block(name, center, half, rgb, **attrs):
        return dict(id=name, pos=center, half=half, rgb=rgb, **attrs)

    def part(x, y, z, a, b, c):
        return dict(pos=[x, y, z], half=[a, b, c])

    # Keep all framing clear of the load path and the overhead imager.
    # The horizontal slide carries the rod and its wide shoe as one body.
    frame = [
        part(-0.865, 0.29, 0, 2.835, 0.07, 0.27),
        part(0, 0.25, 0.66, 0.46, 0.045, 0.36),
        part(0, 0.30, -0.81, 0.22, 0.035, 0.22),
        *[part(x, 0.11, 0, 0.075, 0.11, 0.235) for x in (-3.45, -1.82, 0, 1.77)],
        *[part(x, 0.103, 0.90, 0.05, 0.103, 0.05) for x in (-0.37, 0.37)],
        part(0, 0.133, -0.81, 0.135, 0.133, 0.155),
    ]
    edges = [
        part(x, 0.367, z, span, 0.032, 0.023)
        for x, span in ((-2.07, 1.63), (1.20, 0.76))
        for z in (-0.258, 0.258)
    ]
    bodies = [
        block("floor", [0, -0.05, 0], [5, 0.05, 3], [41, 54, 69]),
        dict(id="frame", pos=[0, 0, 0], rgb=[63, 86, 114], shapes=frame),
        dict(id="edges", pos=[0, 0, 0], rgb=[159, 185, 197], shapes=edges),
        block(
            "belt",
            [-0.865, 0.36, 0],
            [2.835, 0.04, 0.25],
            [51, 75, 82],
            surface_velocity=[velocity, 0, 0],
            friction=1,
        ),
        block("stop", [1.96, 0.47, 0], [0.04, 0.12, 0.235], amber),
        block("north", [1.2, 0.45, -0.183], [0.76, 0.06, 0.025], steel),
        block("south", [1.2, 0.45, 0.183], [0.76, 0.06, 0.025], steel),
        block("tray", [0, 0.345, 0.635], [0.46, 0.05, 0.385], [33, 162, 158], friction=1.15),
        block("back", [0, 0.47, 0.99], [0.46, 0.1, 0.03], [32, 137, 142]),
        block("left", [-0.435, 0.47, 0.61], [0.025, 0.09, 0.35], steel),
        block("right", [0.435, 0.47, 0.61], [0.025, 0.09, 0.35], steel),
        block("base", [0, 0.44, -0.81], [0.215, 0.105, 0.22], steel),
        dict(
            id="ram",
            pos=[0, 0.47, -0.5],
            rgb=amber,
            dynamic=True,
            density=92,
            friction=0.05,
            shapes=[part(0, 0, 0, 0.24, 0.055, 0.055), part(0, 0, -0.67, 0.038, 0.035, 0.615)],
        ),
    ]
    for i, name in enumerate(order):
        bodies.append(
            block(
                name,
                [first - i * pitch, 0.47, 0],
                [0.13, 0.07, 0.13],
                panel.PALETTE[name],
                dynamic=True,
                density=92,
                friction=0.85,
            )
        )
    bypass = [name for name in order if name != color]
    stages = [
        dict(
            id="strike",
            link="ram",
            point=[0, 0.47, -0.17],
            radius=0.29,
            max_speed=4,
            hold=1,
            contact=color,
        ),
        dict(
            id="sorted",
            link=color,
            point=[0, 0.465, 0.76],
            radius=0.295,
            max_speed=0.08,
            hold=18,
            contact="tray",
            up=[0, 1, 0],
            angle_tolerance=0.15,
            maintain=True,
        ),
    ]
    for i, name in enumerate(bypass):
        stages.append(
            dict(
                id=f"end{i}",
                link=name,
                point=[1.79 - 0.26 * i, 0.47, 0],
                radius=0.115,
                max_speed=0.1,
                hold=12,
                contact="belt",
                maintain=True,
            )
        )
    return dict(
        version=1,
        name="belt_cell",
        bodies=bodies,
        eye=[1.8, 4.5, 4.3],
        look=[-0.80, 0.36, 0.17],
        drives=[
            dict(
                id="push",
                type="slide",
                a="base",
                b="ram",
                anchor=[0, 0.47, -0.50],
                axis=[0, 0, 1],
                low=0,
                high=1.04,
                rate=2.4,
                effort=240,
            )
        ],
        rays=[dict(id="eye", link="floor", start=[-0.85, 4.05, 0.1], axis=[0, -1, 0], range=7)],
        avoid_pairs=[["ram", name] for name in bypass],
        touch_pairs=[["ram", name] for name in COLORS],
        checkpoints=stages,
        goal=dict(link="ram", point=[0, 0.47, -0.5], radius=0.018, max_speed=0.05, hold=24),
    )


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("color", choices=TARGETS)
    parser.add_argument("--seed", type=int, default=0)
    parser.add_argument("--speed", type=float)
    parser.add_argument("--spacing", type=float)
    args = parser.parse_args()
    print(json.dumps(machine(**vars(args)), indent=2))
