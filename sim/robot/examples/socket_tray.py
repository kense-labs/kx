"""A physical close-fitting socket and its depth-only fixture registration."""

import math
import random
from statistics import median

import weigh_policy

EYE = (1.12, 1.85, 0.32)
# Aim at (1,.25,.2). The small obliquity keeps both edges of the socket
# off the pixel grid even when the tray itself is exactly axis-aligned.
DIAG = math.sqrt(0.5)
TILT = math.atan2(math.hypot(0.12, 0.12), 1.6)
C, S = math.cos(TILT), math.sin(TILT)
AXIS = [-S * DIAG, -C, -S * DIAG]
PLATE = 0.25
HEIGHT = 0.045
CLEARANCE = 0.016
WALL = 0.04
DECK = (0.56, 0.48)


def install(scene, seed):
    """Replace the tray edging with a four-sided, centred socket."""
    if type(seed) is not int or not 0 <= seed < 2**31:
        raise ValueError("Invalid socket seed")
    rng = random.Random(seed)
    bodies = {b["id"]: b for b in scene["bodies"]}
    shapes = bodies["piece"]["shapes"]
    circular = all("radius" in s for s in shapes)
    if circular:
        a = b = max(s["radius"] for s in shapes) + CLEARANCE
    else:
        a, b = (max(s["half"][i] for s in shapes) + CLEARANCE for i in (0, 2))
    x = rng.uniform(0.86, 1.09)
    z = bodies["tray"]["pos"][2] + rng.uniform(-0.07, 0.07)
    yaw = rng.uniform(-0.65, 0.65)
    rotation = [0, math.sin(yaw / 2), 0, math.cos(yaw / 2)]
    for name in ("tray", "tray_base", "rim"):
        body = bodies[name]
        body.update(pos=[x, body["pos"][1], z], quat=rotation[:])
    bodies["rim"].update(
        pos=[x, PLATE + HEIGHT / 2, z],
        shapes=[
            *[
                {"pos": [sign * (a + WALL / 2), 0, 0], "half": [WALL / 2, HEIGHT / 2, b + WALL]}
                for sign in (-1, 1)
            ],
            *[
                {"pos": [0, 0, sign * (b + WALL / 2)], "half": [a, HEIGHT / 2, WALL / 2]}
                for sign in (-1, 1)
            ],
        ],
    )
    for gate in [*scene["checkpoints"], scene["goal"]]:
        if gate.get("id", "goal") not in ("dock", "land", "placed", "goal"):
            continue
        gate.update(point=[x, gate["point"][1], z], radius=0.014)
        if not circular:
            gate.pop("up", None)
            gate.update(quat=rotation[:], angle_tolerance=0.055)
    floor = bodies["floor"]["pos"]
    scene["rays"].append(
        {
            "id": "seat",
            "link": "floor",
            "start": [a - b for a, b in zip(EYE, floor)],
            "axis": AXIS[:],
            "range": 3.4,
        }
    )
    return scene


def locate(scan):
    """Return socket X, Z and yaw. A square socket needs no payload yaw."""
    if (
        not isinstance(scan, dict)
        or set(scan) - {"ray", "fov_y", "aspect", "width", "height", "distances"}
        or scan.get("width") != 128
        or scan.get("height") != 96
        or scan.get("fov_y") != 0.96
        or scan.get("aspect") != 1.6
        or not isinstance(scan.get("distances"), list)
        or len(scan["distances"]) != 128 * 96
    ):
        raise RuntimeError("Expected a full depth scan of the seat")
    # Intersect each ray with the deck and wall-top planes. Classify the
    # samples by measured height. Missing ranges constrain neither side.
    inside, outside, rim = [], [], []
    k = math.tan(0.48)
    for i, d in enumerate(scan["distances"]):
        if d is None:
            continue
        if type(d) not in (int, float) or not 0 <= d <= 3.41:
            raise RuntimeError("Invalid range")
        u, v = (i % 128 - 63.5) * k * 1.6 / 64, (i // 128 - 47.5) * k / 48
        dy = C + v * S
        dx = (u + v * C - S) * DIAG / dy
        dz = (-u + v * C - S) * DIAG / dy
        y = EYE[1] - dy * d / math.hypot(u, v, 1)
        if y > 0.300:
            continue
        x, z = EYE[0] + dx * (EYE[1] - PLATE), EYE[2] + dz * (EYE[1] - PLATE)
        # Exclude the divider at x=0 and the outer gantry uprights.
        if not 0.105 < x < 1.845:
            continue
        (inside if y > PLATE - 0.004 else outside).append((x, z))
        if abs(y - PLATE - HEIGHT) < 0.004:
            rim.append(
                (EYE[0] + dx * (EYE[1] - PLATE - HEIGHT), EYE[2] + dz * (EYE[1] - PLATE - HEIGHT))
            )
    if len(inside) < 1200 or len(outside) < 400 or len(rim) < 50:
        raise RuntimeError("Missing tray or socket returns")
    # The tray has a known rectangular footprint. Each detected ray must
    # lie inside the edges, while floor returns must remain outside.
    hull = weigh_policy.outline([(x, z, 0) for x, z in inside])
    a, b = DECK

    def bounds(angle):
        c, s = math.cos(angle), math.sin(angle)
        u = [x * c - z * s for x, z in hull]
        v = [x * s + z * c for x, z in hull]
        return max(u) - a, min(u) + a, max(v) - b, min(v) + b

    def loss(angle):
        l, r, lo, hi = bounds(angle)
        return max(l - r, lo - hi)

    # Search only the permitted branch, then refine with observed misses.
    coarse = min((i * 0.005 for i in range(-130, 131)), key=loss)
    l, r, lo, hi = bounds(coarse)
    c, s = math.cos(coarse), math.sin(coarse)

    def near_edge(x, z):
        u = abs(x * c - z * s - (l + r) / 2) - a
        v = abs(x * s + z * c - (lo + hi) / 2) - b
        return abs(max(u, v)) < 0.045

    outside = [p for p in outside if near_edge(*p)]
    if len(outside) < 100:
        raise RuntimeError("Missing outer edge returns")

    def fit(angle):
        l, r, lo, hi = bounds(angle)
        u, v = (l + r) / 2, (lo + hi) / 2
        c, s = math.cos(angle), math.sin(angle)
        for x, z in outside:
            p, q = x * c - z * s, x * s + z * c
            if abs(p - u) < a - 0.035:
                if q < v:
                    lo = max(lo, q + b)
                else:
                    hi = min(hi, q - b)
            elif abs(q - v) < b - 0.035:
                if p < u:
                    l = max(l, p + a)
                else:
                    r = min(r, p - a)
        u, v = (l + r) / 2, (lo + hi) / 2
        return max(0, l - r, lo - hi), u * c + v * s, v * c - u * s, angle

    candidates = [fit(coarse + i * 0.001) for i in range(-26, 27)]
    minimum = min(q[0] for q in candidates)
    if minimum > 0.002:
        raise RuntimeError("Inconsistent tray boundary")
    x, z, yaw = (median(col) for col in zip(*(q[1:] for q in candidates if q[0] <= minimum + 0.0005)))
    c, s = math.cos(yaw), math.sin(yaw)
    us = [(p - x) * c - (q - z) * s for p, q in rim]
    vs = [(p - x) * s + (q - z) * c for p, q in rim]
    half = max(map(abs, us))
    thin = max(map(abs, vs))
    if not (0.104 < thin < 0.18 and min(us) < -0.097 and min(vs) < -0.097):
        raise RuntimeError("Missing cross edge")
    # Each of the four walls must have visible samples away from corners.
    for along, across, length, width in ((us, vs, half, thin), (vs, us, thin, half)):
        for sign in (-1, 1):
            if (
                sum(
                    sign * u > length - WALL - 0.005 and abs(v) < width - WALL - 0.006
                    for u, v in zip(along, across)
                )
                < 4
            ):
                raise RuntimeError("Incomplete socket walls")
    if any(abs(u) < half - WALL - 0.005 and abs(v) < thin - WALL - 0.005 for u, v in zip(us, vs)):
        raise RuntimeError("Expected four socket walls")
    if not (abs(yaw) < 0.67 and 0.11 < half < 0.28 and 0.82 < x < 1.13 and -0.08 < z < 0.47):
        raise RuntimeError("Unreliable socket registration")
    # Physical outer half lengths are 128–172 mm for round stock and
    # 206–262 mm for bars and boxes. Allow for the unsampled last pixel.
    return x, z, yaw if half > 0.184 else None
