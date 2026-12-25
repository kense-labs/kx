"""A below-deck rotary positioning arm for the shared KX fixture tasks."""

import math
import random

import fixture_cells
from motion_rigs import box, drum, part


def machine(guide, seed=0, *, locked=False):
    """Keep the handle, task, camera and contact pin identical to the linear cells."""
    scene = fixture_cells.base(guide, seed, locked=locked)
    rng = random.Random(seed ^ 0x35FE4B23)
    px = rng.choice((-1, 1)) * rng.uniform(1.12, 1.17)
    pz = rng.uniform(.015, .055)
    x, z = rng.uniform(-.025, .025), rng.uniform(.36, .415)
    theta = math.atan2(pz - z, x - px)
    heading = [0, math.sin(theta / 2), 0, math.cos(theta / 2)]
    # The long rails are fixed to a turntable. The overlapping extension
    # carries the vertical guide, with an open square bore around the pin.
    scene["bodies"].extend([
        part("plinth", [73, 79, 92],
             drum(0, -.565, 0, .192, .07), drum(0, -.431, 0, .106, .198),
             drum(0, -.304, 0, .146, .056), pos=[px, 0, pz]),
        part("turret", [128, 136, 143],
             drum(0, 0, 0, .138, .09),
             *[box(.737, .085, h, .742, .04, .028) for h in (-.066, .066)],
             box(1.424, .01, 0, .055, .035, .094),
             pos=[px, -.226, pz], quat=heading, dynamic=True, density=86),
        part("carrier", [67, 75, 85],
             box(-.37, 0, 0, .423, .05, .082), drum(0, .088, 0, .115, .076),
             *[box(h, .38, 0, .022, .254, .108) for h in (-.086, .086)],
             *[box(0, .38, h, .064, .254, .022) for h in (-.086, .086)],
             pos=[x, -.04, z], quat=heading, dynamic=True, density=46),
        fixture_cells.pin(x, z),
    ])

    # Initial-world axes. The radial slide turns with its parent in KX.
    stations = [
        ("hinge", "plinth", "turret", [px, -.274, pz], [0, 1, 0], 1.24, 1.14, 400),
        ("slide", "turret", "carrier", [x, -.096, z],
         [math.cos(theta), 0, -math.sin(theta)], .85, 1., 190),
        ("slide", "carrier", "tool", [x, .47, z], [0, 1, 0], .22, .65, 94),
    ]
    motors = []
    for kind, a, b, anchor, direction, stroke, rate, effort in stations:
        sign = rng.choice((-1, 1))
        motors.append(dict(type=kind, a=a, b=b, axis=[sign * u for u in direction],
                           anchor=anchor, low=-stroke, high=stroke, rate=rate, effort=effort,
                           constraint_hz=180, delay_ticks=rng.randrange(5)))
    rng.shuffle(motors)
    scene["drives"] = [dict(d, id=f"m{i}") for i, d in enumerate(motors)] + scene["drives"]
    return scene
