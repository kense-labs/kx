"""A linear gantry whose second slide runs obliquely through the carriage."""

import math
import random

import panel


def machine(seed=0, order=panel.ORDER, rig=0):
    if type(rig) is not int or not 0 <= rig < 2**31:
        raise ValueError("Expected a mechanism seed in [0, 2147483647]")
    scene = panel.board(seed, order)
    # Neighbouring rigs form matched pairs. Keep the buttons, travel and
    # visible tool identical while mirroring the out-of-view linear bearing.
    angle = math.radians(random.Random(rig >> 4).uniform(10, 18))
    if rig & 1:
        angle = -angle
    cross = -1 if rig & 2 else 1
    feed = -1 if rig & 8 else 1
    sx, sz = math.sin(angle), math.cos(angle)
    yaw = [0, math.sin(angle / 2), 0, math.cos(angle / 2)]
    bridge = 1.84
    reach = bridge - panel.HOME

    def bearing(x, y, half):
        return dict(pos=[x * sz, y, -x * sx], quat=yaw, half=half)

    scene["bodies"].extend(
        [
            dict(
                id="frame",
                pos=[0, 1.005, bridge],
                rgb=[44, 68, 91],
                shapes=[
                    dict(half=[2.02, 0.075, 0.067]),
                    *[
                        dict(pos=[x, -0.54, 0], half=[0.066, 0.465, 0.105])
                        for x in (-1.94, 1.94)
                    ],
                ],
            ),
            dict(
                id="slider",
                pos=[0, 0.735, bridge],
                dynamic=True,
                # A substantial bearing block reduces gravity-induced
                # joint drift under the fully extended cantilever.
                density=320,
                rgb=[226, 113, 36],
                shapes=[
                    dict(pos=[0, 0.27, 0], half=[0.153, 0.091, 0.096]),
                    dict(pos=[0, 0.139, 0], half=[0.095, 0.04, 0.085]),
                    bearing(0, 0.073, [0.103, 0.026, 0.091]),
                    bearing(0, -0.069, [0.103, 0.022, 0.091]),
                    *[bearing(x, 0, [0.025, 0.047, 0.091]) for x in (-0.078, 0.078)],
                ],
            ),
            dict(
                id="boom",
                pos=[0, 0.735, panel.HOME],
                dynamic=True,
                density=36,
                rgb=[241, 180, 63],
                shapes=[
                    dict(radius=0.097, height=0.117),
                    dict(pos=[0, 0, 0.395], half=[0.039, 0.037, 0.305]),
                    dict(pos=[0, 0, 0.732], half=[0.124, 0.04, 0.032]),
                    # In bearing coordinates the rail spans -0.22 to +1.92 m.
                    # The bearing remains engaged even at both travel stops.
                    dict(
                        pos=[0.85 * sx, 0, reach + 0.85 * sz],
                        quat=yaw,
                        half=[0.042, 0.037, 1.07],
                    ),
                ],
            ),
        ]
    )
    drives = [
        dict(
            type="slide",
            a="frame",
            b="slider",
            anchor=[0, 1.005, bridge],
            axis=[cross, 0, 0],
            low=-1.6,
            high=1.6,
            effort=490,
            rate=2.4,
        ),
        dict(
            type="slide",
            a="slider",
            b="boom",
            anchor=[0, 0.735, bridge],
            axis=[feed * sx, 0, feed * sz],
            low=-1.67 if feed > 0 else -0.10,
            high=0.10 if feed > 0 else 1.67,
            effort=410,
            rate=2.4,
        ),
    ]
    if rig & 4:
        drives.reverse()
    scene["drives"] = [dict(d, id=f"m{i}") for i, d in enumerate(drives)]
    panel.striker(scene, "boom")
    return scene
