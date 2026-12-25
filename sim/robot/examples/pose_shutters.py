"""Three fixed optical masks for the six-axis inspection rig."""

import math

from motion_rigs import DARK, ORANGE, STEEL, TEAL, box, drum, part
import pose_rig


def _commands(seed):
    _, names, order, signs, original = pose_rig._layout(seed)
    x, z, y, yaw, pitch, roll = original
    # Rotate about the inspection disk, with a small independent displacement
    # in all three directions. Undo the .37 m lever at the joint intersection.
    arm = .37
    forward = arm * math.cos(pitch)
    coords = [
        .14*x - forward*math.sin(yaw),
        .42*z + arm - forward*math.cos(yaw),
        .09*y + arm*math.sin(pitch),
        yaw, pitch, roll,
    ]
    return coords, {names[i]: signs[i]*coords[i] for i in order}


def angles(seed=0):
    """A known-input baseline for mechanical reach tests only."""
    return _commands(seed)[1]


def _shutters():
    # The dimensions, mounts and apertures are identical for every seed.
    yield part("upperShade", DARK, box(0, 1.452, 1.40, .206, .11, .021))
    yield part("shadeSupport", TEAL,
               box(-.195, 1.724, 1.4, .025, .17, .027),
               box(-.676, 1.894, 1.4, .506, .027, .027),
               box(-1.16, 1.068, 1.4, .027, .832, .027))
    yield part("shadeFoot", ORANGE, drum(-1.16, .282, 1.4, .086, .09))
    for i, sign, top in ((1, -1, 1.54), (2, 1, 1.191)):
        yield part(f"sideShade{i}", DARK,
                   box(.682*sign, top-.171, 1.26, .167, .171, .021))
        yield part(f"pedestal{i}", STEEL,
                   drum(.78*sign, (top-.1)/2, 1.26, .033, top-.579),
                   box(.682*sign, top-.355, 1.26, .169, .024, .03))
        yield part(f"shoe{i}", ORANGE, drum(.78*sign, .28, 1.26, .088, .091))


def machine(seed=0):
    """Use the original camera poses, drive wiring, marker colors and tolerances."""
    scene = pose_rig.machine(seed)
    scene["name"] = "shutters"
    scene["bodies"] = [b for b in scene["bodies"]
                       if not b["id"].startswith(("blade", "shutter"))]
    scene["bodies"].extend(_shutters())
    scene["goal"] = pose_rig._goal(_commands(seed)[0])
    return scene
