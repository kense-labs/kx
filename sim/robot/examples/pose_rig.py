"""Six-axis inspection gantry with a three-bead tool and three static cameras."""

import math
import random

from motion_rigs import DARK, STEEL, TEAL, ORANGE, box, drive, drum, part


HEIGHT = 1.32
NOSE = .25
AXES = [(1, 0, 0), (0, 0, 1), (0, 1, 0), (0, 1, 0), (1, 0, 0), (0, 0, 1)]
SIDES = (-1, 1)
WHITE = [222, 232, 228]
BLUE = [50, 81, 112]


def _layout(seed):
    if type(seed) is not int or not 0 <= seed < 2**31:
        raise ValueError("Expected seed in 0..2147483647")
    r = random.Random(seed)
    ports = r.sample(range(1000, 9999), 6)
    order = r.sample(range(6), 6)
    signs = [r.choice(SIDES) for i in range(6)]
    coords = [r.choice(SIDES)*r.uniform(.1, .213) for i in range(3)]
    coords += [r.choice(SIDES)*r.uniform(.16, .39) for i in range(3)]
    return r, [f"m{n}" for n in ports], order, signs, coords


def angles(seed=0):
    """Known-joint baseline for testing reachability, independent of the policy."""
    _, names, order, signs, coords = _layout(seed)
    return {names[i]: signs[i]*coords[i] for i in order}


def _goal(coords):
    # The intersecting axes rotate in intrinsic Y-X-Z order. The tool frame
    # lies NOSE metres forward of their intersection, on the roll axis.
    x, z, y, yaw, pitch, roll = coords
    a, b, c = [t/2 for t in (yaw, pitch, roll)]
    ca, cb, cc = math.cos(a), math.cos(b), math.cos(c)
    sa, sb, sc = math.sin(a), math.sin(b), math.sin(c)
    q = [ca*sb*cc+sa*cb*sc, sa*cb*cc-ca*sb*sc,
         ca*cb*sc-sa*sb*cc, ca*cb*cc+sa*sb*sc]
    p = [x+NOSE*math.sin(yaw)*math.cos(pitch), HEIGHT+y-NOSE*math.sin(pitch),
         z+NOSE*math.cos(yaw)*math.cos(pitch)]
    return dict(link="tool", point=p, quat=q, radius=.032, angle_tolerance=.08,
                max_speed=.05, max_angular_speed=.1, hold=60)


def machine(seed=0):
    rng, names, order, signs, coords = _layout(seed)
    bodies = []
    add = bodies.append
    base = [0, HEIGHT, 0]
    add(part("plinth", DARK, box(0, .095, .64, 1.32, .095, 1.67)))
    add(part("bed", BLUE, box(0, .214, .64, 1.27, .024, 1.62)))
    add(part("frame", DARK,
             *[box(s*1.075, 1.43, -.65, .084, 1.20, .092) for s in SIDES],
             *[box(s*1.075, 2.64, 0, .084, .076, .735) for s in SIDES],
             *[box(0, 2.66, s*.58, 1, .07, .068) for s in SIDES]))
    add(part("tracks", STEEL, *[drum(0, 2.54, s*.58, .042, 1.996, "x") for s in SIDES]))
    add(part("bridge", TEAL, *[box(0, 0, s*.58, .268, .063, .077) for s in SIDES],
             *[box(s*.195, 0, 0, .044, .062, .51) for s in SIDES],
             pos=[0, 2.46, 0], dynamic=True, density=116))
    add(part("carriage", ORANGE, box(0, 0, 0, .245, .08, .136),
             drum(0, -.1, 0, .126, .061), pos=[0, 2.303, 0], dynamic=True, density=120))
    add(part("ram", STEEL, drum(0, .94, 0, .068, 1.06),
             drum(0, .416, 0, .116, .078), pos=base[:], dynamic=True, density=142))
    add(part("fork", TEAL, drum(0, .332, 0, .09, .09),
             box(0, .297, 0, .209, .035, .046),
             *[box(s*.175, .141, 0, .034, .141, .046) for s in SIDES],
             *[drum(s*.18, 0, 0, .068, .083, "x") for s in SIDES],
             pos=base[:], dynamic=True, density=174))
    add(part("trunnion", ORANGE, drum(0, 0, 0, .051, .282, "x"),
             drum(0, 0, .04, .085, .155, "z"), pos=base[:], dynamic=True, density=213))
    arms = []
    colors = [[rng.randrange(224, 256), rng.randrange(30, 62), rng.randrange(70, 100)],
              [rng.randrange(42, 78), rng.randrange(220, 253), rng.randrange(94, 128)],
              [rng.randrange(66, 101), rng.randrange(100, 140), rng.randrange(223, 256)]]
    rng.shuffle(colors)
    for i, color in enumerate(colors):
        theta = math.tau*i/3
        x, y = -math.sin(theta), math.cos(theta)
        arm = box(.125*x, .125*y, .02, .026, .125, .028)
        arm["quat"] = [0, 0, math.sin(theta/2), math.cos(theta/2)]
        arms += [arm, drum(.25*x, .25*y, .045, .04, .067, "z")]
        add(dict(id=f"bead{i}", rgb=color, radius=.092, density=74, dynamic=True,
                 pos=[.25*x, HEIGHT+.25*y, .37]))
    add(part("tool", STEEL, drum(0, 0, -.067, .052, .141, "z"),
             drum(0, 0, .02, .078, .083, "z"), *arms,
             pos=[0, HEIGHT, NOSE], dynamic=True, density=172))

    chain = ["tracks", "bridge", "carriage", "ram", "fork", "trunnion", "tool"]
    anchors = [[0, 2.49, 0], [0, 2.4, 0], [0, 2.23, 0], [0, HEIGHT+.37, 0], base, base]
    motors = []
    for i in order:
        axis = [signs[i]*e for e in AXES[i]]
        spec = ("slide", .28, 1.05, 640) if i < 3 else ("hinge", .53, 1.9, 65)
        d = drive(spec[0], chain[i], chain[i+1], list(anchors[i]), axis, *spec[1:])
        motors.append(dict(d, id=names[i], constraint_hz=300))
    for i in range(3):
        motors.append(dict(id=f"bind{i}", type="weld", a="tool", b=f"bead{i}", constraint_hz=300))

    _fixture(add)
    _baffles(add, (7, 1, 0, 3, 7, 5, 0, 7)[seed % 8])
    rays = []
    for i, eye in enumerate([[0, HEIGHT, 2.02], [-.91, 1.598, 1.77], [.91, 1.042, 1.77]]):
        x, y, z = eye
        name = f"lens{i}"
        _camera(add, name, eye)
        rays.append(dict(id=f"v{i}", link=name, start=[0, 0, 0],
                         axis=[-x, HEIGHT-y, .37-z], range=4))
    return dict(version=1, name="pose", substeps=12, eye=[3.46, 2.77, 4.62], look=[0, 1.36, .38],
                bodies=bodies, drives=motors, rays=rays, goal=_goal(coords))


def _fixture(add):
    """Anodised supports, an optical breadboard, and a recessed service panel."""
    add(part("rear", BLUE, box(0, 1.398, -.825, 1.143, 1.157, .046)))
    add(part("liner", STEEL, box(0, 1.396, -.758, .94, 1.046, .022)))
    add(part("louvers", BLUE,
             *[box(0, .475+i*.069, -.73, .829, .021, .02) for i in range(5)],
             *[box(x, 2.261, -.73, .326, .052, .02) for x in (-.496, .496)]))
    add(part("uprights", TEAL, *[box(s*1.078, 1.48, -.559, .037, 1.063, .025) for s in SIDES],
             *[box(s*1.075, .306, -.65, .14, .07, .156) for s in SIDES]))
    add(part("endcaps", ORANGE,
             *[box(s*1.075, 2.58, t*.58, .105, .086, .103) for s in SIDES for t in SIDES],
             *[box(s*1.076, 1.987, -.548, .059, .074, .036) for s in SIDES]))
    add(part("bearings", STEEL,
             *[drum(s*1.192, 2.578, t*.58, .051, .048, "x") for s in SIDES for t in SIDES]))
    add(part("stage", DARK, box(0, .261, .141, .729, .023, .713)))
    add(part("inlay", TEAL, *[box(s*.769, .26, .141, .022, .022, .724) for s in SIDES],
             *[box(0, .26, .141+s*.749, .792, .022, .025) for s in SIDES]))
    add(part("marks", WHITE, *[box(i*.094, .27, .752, .021, .021, .048 if i%3 else .073)
                               for i in range(-6, 7)]))
    add(part("bedscrews", STEEL,
             *[drum(s*.637, .269, .2+i*.214, .03, .044) for i in range(-3, 3) for s in SIDES]))
    add(part("fascia", TEAL, box(0, .1, 2.311, .728, .052, .021),
             *[box(s*1.321, .102, .412, .022, .045, 1.157) for s in SIDES]))


def _camera(add, name, eye):
    x, y, z = eye
    # Angle the camera housing without rotating the ray's coordinate frame.
    yaw = math.atan2(x, z-.37)
    q = [0, math.sin(yaw/2), 0, math.cos(yaw/2)]
    dx, dz = math.sin(yaw), math.cos(yaw)
    cx, cz = x+.17*dx, z+.17*dz
    case = box(.17*dx, 0, .17*dz, .104, .087, .096)
    case["quat"] = q
    add(part(name, BLUE, case, pos=eye))
    add(part(name+"Stand", STEEL, drum(cx, (y+.16)/2, cz, .038, y-.32),
             drum(cx, .3, cz, .108, .066), drum(cx, y-.127, cz, .068, .11)))
    add(part(name+"Foot", TEAL, box(cx, .26, cz, .139, .022, .131),
             drum(cx, .379, cz, .065, .117)))
    bezel = drum(x+.052*dx, y, z+.052*dz, .069, .067)
    t = 2**-.5
    bezel["quat"] = [q[3]*t, q[1]*t, -q[1]*t, q[3]*t]
    add(part(name+"Optic", DARK, bezel))
    light = box(x+.25*dx, y+.032, z+.25*dz, .063, .02, .023)
    light["quat"] = q
    add(part(name+"Led", ORANGE, light))


def _baffles(add, mask):
    # Each enabled baffle masks a different bead in the rest pose. No
    # component of the mask depends on the target or chosen motor signs.
    if mask & 1:
        add(part("shutter", DARK, box(0, 1.536, 1.38, .052, .158, .021),
                 box(0, 1.805, 1.38, .025, .121, .021),
                 box(-.585, 1.898, 1.38, .585, .03, .022),
                 box(-1.17, 1.081, 1.38, .028, .845, .028)))
        add(part("shutterFoot", ORANGE, drum(-1.17, .28, 1.38, .081, .091)))
    for i, side in enumerate(SIDES, 1):
        if mask & (1 << i):
            x = side*.66
            h = 1.508 if side < 0 else 1.16
            add(part(f"blade{i}", DARK, box(x, (h+.24)/2, 1.266, .032, (h-.24)/2, .021)))
            add(part(f"bladeFoot{i}", ORANGE, drum(x, .28, 1.266, .077, .087)))
