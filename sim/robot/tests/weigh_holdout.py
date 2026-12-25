"""A separate, reproducible set of workpieces for the KX weighing cell."""
import math
import random

if __package__:
    from .weigh_unseen import box, weigh
else:
    from weigh_unseen import box, weigh


FAMILIES = ("double_window", "axle", "crown", "coupling")


def profile(rng, family):
    """Return a symmetric assembly of solids with disjoint interiors."""
    if family == "double_window":
        # Three transverse webs between the jaws leave two through openings.
        length = rng.uniform(.302, .386)
        width = rng.uniform(.172, .226)
        height = rng.uniform(.157, .232)
        rail = rng.uniform(.041, .054)
        web = rng.uniform(.049, .067)
        parts = [box(length, height, rail, z=s*(width-rail)/2) for s in (-1, 1)]
        for x in ((web-length)/2, 0, (length-web)/2):
            parts.append(box(web, height, width-2*rail, x=x))
    elif family == "axle":
        # Drums share flat end faces with a taller central support. Only
        # the flat support reaches the table, so the assembly cannot roll.
        length = rng.uniform(.267, .329)
        width = rng.uniform(.159, .196)
        height = rng.uniform(.211, .242)
        span = rng.uniform(.116, .156)
        drum = (length-span)/2
        q = math.sqrt(.5)
        parts = [box(span, height, width*rng.uniform(.69, .80))]
        for side in (-1, 1):
            parts.append(dict(pos=[side*(span+drum)/2, 0, 0], radius=width/2,
                              height=drum, quat=[0, 0, q, q]))
    elif family == "crown":
        # Six equally spaced pins and a centre pin on a common circular
        # base. Adjacent pin centres are 2.2 radii apart.
        radius = rng.uniform(.027, .034)
        height = rng.uniform(.162, .235)
        base = rng.uniform(.046, .072)
        parts = [dict(pos=[0, (base-height)/2, 0], radius=3.05*radius, height=base)]
        parts.append(dict(pos=[0, base/2, 0], radius=radius, height=height-base))
        for i in range(6):
            angle = i*math.pi/3
            x = 2.2*radius*math.cos(angle)
            z = 2.2*radius*math.sin(angle)
            parts.append(dict(pos=[x, base/2, z], radius=radius, height=height-base))
    elif family == "coupling":
        # Square end plates clocked 45 degrees from a square central key.
        # The eight alternating corners project beyond the adjacent layer.
        diagonal = rng.uniform(.192, .231)
        side = diagonal*rng.uniform(.79, .88)
        height = rng.uniform(.181, .242)
        plate = rng.uniform(.044, .060)
        key = diagonal/math.sqrt(2)
        parts = [box(side, plate, side, y=s*(height-plate)/2) for s in (-1, 1)]
        parts.append(dict(box(key, height-2*plate, key),
                          quat=[0, math.sin(math.pi/8), 0, math.cos(math.pi/8)]))
    else:
        raise ValueError(family)
    return parts, height


def machine(seed):
    """Change the two solids while keeping the original mass classes and gates."""
    scene = weigh.machine(seed)
    rng = random.Random(seed ^ 0x7402D1)
    families = rng.sample(FAMILIES, 2)
    bodies = {b["id"]: b for b in scene["bodies"]}
    checks = {c["id"]: c for c in scene["checkpoints"]}
    for index, family in enumerate(families):
        suffix = str(index)
        body = bodies["part" + suffix]
        mass = body["density"] * sum(map(weigh.solid_volume, body["shapes"]))
        shapes, height = profile(rng, family)
        body["shapes"] = shapes
        body["density"] = mass / sum(map(weigh.solid_volume, shapes))
        # The load starts 4 mm above the plate. Adjust only heights. The
        # seed still determines pose, friction, tray assignment and limits.
        body["pos"][1] = .254 + height/2
        checks["pinch" + suffix]["point"] = body["pos"].copy()
        placed = checks["placed" + suffix]
        tray = bodies[placed["contact"]]
        target = tray["pos"][1] + tray["half"][1] + height/2
        placed["point"][1] = target
        checks["dock" + suffix]["point"][1] = target + .03
    scene["goal"]["point"] = checks["placed1"]["point"].copy()
    return scene, families
