"""A randomized, unmarked C-frame inspection gauge for the six-revolute arm."""

import math
import random

if __package__:
    from . import unseen_pose as elbow
else:
    import unseen_pose as elbow


def _gauge(seed):
    # Independent stream. Gauge dimensions never depend on the servo targets.
    rng = random.Random(seed ^ 0x3A615E78)
    roll = rng.randrange(4) * math.pi / 2 + rng.uniform(-.55, .55)
    thickness = rng.uniform(.052, .067)
    x = thickness - .04  # Back face of the casting meets the spindle flange.
    back = rng.uniform(.108, .142)
    front = rng.uniform(.112, .147)
    top = rng.uniform(.118, .146)
    bottom = rng.uniform(.144, .164)
    rim = rng.uniform(.036, .045)
    bore = rng.uniform(.057, .072)
    offset = x + rng.uniform(.012, .034)
    pieces = []

    def block(cx, cy, cz, dx, dy, dz):
        pieces.append(dict(pos=[cx, cy, cz], half=[dx, dy, dz]))

    def shaft(cx, cy, cz, radius, length, transverse=False):
        s = dict(pos=[cx, cy, cz], radius=radius, height=length)
        if transverse:
            s["quat"] = [0, 0, math.sqrt(.5), math.sqrt(.5)]
        pieces.append(s)

    # Spine and two arms. A transverse boss joins the back of the casting
    # to the wrist. The front of the gauge has a real open measuring gap.
    block(x, (top-bottom)/2, -back, thickness, (top+bottom)/2, .051)
    block(x, top, (front-back)/2, thickness, rim, (front+back)/2+.031)
    block(x, -bottom, (front-back)/2, thickness-.008, .036, (front+back)/2+.024)
    shaft(x, 0, -.058, .081, 2*thickness, True)
    shaft(x+thickness+.017, 0, -.058, .047, .048, True)
    # Plunger and stepped guide above, fixed flat anvil below.
    shaft(offset, top, front, bore, .161)
    shaft(offset, top+.084, front, bore-.014, .045)
    shaft(offset, top-.093, front, .033, .06)
    shaft(offset, -bottom, front, .058, .087)
    shaft(offset, .061-bottom, front, .044, .043)

    # The rear housing is a transverse barrel or a rectangular casting.
    if rng.choice((False, True)):
        shaft(x, top, -back, .067, 2*thickness+.048, True)
    else:
        block(x+.016, top, -back, thickness+.019, .072, .058)
    # The lower reinforcement runs diagonally from spine to anvil arm.
    brace = rng.uniform(.078, .11)
    block(x, -bottom+brace/2, -back+brace/2, thickness-.009, .034, brace/math.sqrt(2))
    pieces[-1]["quat"] = [math.sin(math.pi/8), 0, 0, math.cos(math.pi/8)]
    return [math.sin(roll/2), 0, 0, math.cos(roll/2)], pieces


def machine(seed=0):
    """Return a KX v1 machine with a physically welded, monochrome gauge."""
    scene = elbow.machine(seed)
    rotation, pieces = _gauge(seed)
    drives = scene["drives"]
    old = {d["b"] for d in drives if d["type"] == "weld"}
    scene["bodies"] = [b for b in scene["bodies"] if b["id"] not in old]
    tool = next(b for b in scene["bodies"] if b["id"] == scene["goal"]["link"])
    # Keep the two coaxial spindle cylinders, stripping the marker carrier.
    tool["shapes"] = tool["shapes"][:2]
    scene["bodies"].append(dict(id="head", dynamic=True, pos=tool["pos"][:],
                                quat=rotation, shapes=pieces, density=52))
    for body in scene["bodies"]:
        body["rgb"] = [186, 186, 186]
        if body["id"] in ("sill", "detent"):
            body["visual_only"] = True
    scene["drives"] = [d for d in drives if d["type"] == "hinge"]
    scene["drives"].append(dict(id="mount", type="weld", a=tool["id"], b="head",
                                constraint_hz=180))
    scene.update(eye=[1.61, 1.44, 1.07], look=[-.115, .809, 0])
    return scene


def angles(seed=0):
    """Physical reachability oracle for bench checks, in radians."""
    return elbow.angles(seed)
