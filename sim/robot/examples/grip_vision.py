"""Recover the pickup camera and a parallel-jaw grasp from a single KX range image."""

import math
import random
from functools import lru_cache
from statistics import median

import weigh_policy

TABLE = 0.25
# Fixed table coordinates and radii. Different sphere sizes resolve the two
# possible orientations of a rectangular fixture without a colour channel.
MARKERS = ((-1.48, -0.413, 0.055), (-0.52, -0.413, 0.065), (-0.52, 0.413, 0.075), (-1.48, 0.413, 0.085))


def set_camera(scene, view):
    if type(view) is not int or not 0 <= view < 2**31:
        raise ValueError("Invalid view seed")
    rng = random.Random(view)
    eye = [-1 + rng.uniform(-0.2, 0.2), 1.96 + rng.uniform(-0.14, 0.14), rng.uniform(-0.18, 0.18)]
    aim = [-1 + rng.uniform(-0.09, 0.09), 0.32, rng.uniform(-0.08, 0.08)]
    bodies = {b["id"]: b for b in scene["bodies"]}
    # Remove the old wrist camera and its bracket. They occlude the plate.
    bodies["spindle"]["shapes"] = bodies["spindle"]["shapes"][:1]
    floor = bodies["floor"]["pos"]
    ray = next(r for r in scene["rays"] if r["id"] == "top")
    ray.update(
        link="floor",
        start=[e - o for e, o in zip(eye, floor)],
        axis=[(a - e) / math.dist(eye, aim) for a, e in zip(aim, eye)],
        range=3.4,
    )
    for i, (x, z, r) in enumerate(MARKERS):
        name = f"reference{i}"
        if name not in bodies:
            scene["bodies"].append(
                {"id": name, "pos": [x, TABLE + r, z], "radius": r, "rgb": [45, 176, 176]}
            )


@lru_cache(maxsize=1)
def rays(fov, aspect):
    # Camera coordinates are right, down and forward.
    scale = math.tan(fov / 2)
    result = []
    for y in range(96):
        for x in range(128):
            u = (x - 63.5) * scale * aspect / 64
            v = (y - 47.5) * scale / 48
            result.append((u, v, math.hypot(u, v, 1)))
    return result


def points(scan):
    if (
        not isinstance(scan, dict)
        or set(scan) - {"width", "height", "distances", "fov_y", "aspect", "ray"}
        or (scan.get("width"), scan.get("height")) != (128, 96)
        or scan.get("aspect") != 1.6
        or scan.get("fov_y") != 0.96
    ):
        raise RuntimeError("Expected a full 128x96 depth image")
    distances = scan.get("distances")
    if not isinstance(distances, list) or len(distances) != 128 * 96:
        raise RuntimeError("Incomplete range image")
    raw = {}
    for i, ((u, v, n), d) in enumerate(zip(rays(scan["fov_y"], scan["aspect"]), distances)):
        if d is None:
            continue
        if type(d) not in (int, float) or not 0 <= d <= 3.41:
            raise RuntimeError("Invalid range")
        depth = d / n
        if 1.06 < depth < 2.28:
            raw[i] = (u * depth, v * depth, depth)
    return raw


def fit(xyz):
    """Fit z = a*x + b*y + c using centred normal equations."""
    n = len(xyz)
    if n < 3:
        return None
    x0, y0, z0 = (sum(col) / n for col in zip(*xyz))
    xx = xy = yy = xz = yz = 0
    for x, y, z in xyz:
        x, y, z = x - x0, y - y0, z - z0
        xx += x * x
        yy += y * y
        xy += x * y
        xz += x * z
        yz += y * z
    det = xx * yy - xy * xy
    if det <= 1e-12:
        return None
    a = (yy * xz - xy * yz) / det
    b = (xx * yz - xy * xz) / det
    return a, b, z0 - a * x0 - b * y0


def plane(raw):
    """Find the central plate with deterministic RANSAC, then refine the plane."""
    centre = [xyz for xyz in raw.values() if xyz[0] ** 2 + xyz[1] ** 2 < 0.54**2]
    if len(centre) < 650:
        raise RuntimeError("Missing plate samples")
    rng = random.Random(0)
    sparse = centre[::7]
    best = len(sparse) // 3
    model = None
    for _ in range(50):
        guess = fit(rng.sample(centre, 3))
        if not guess:
            continue
        a, b, c = guess
        if math.hypot(a, b) > 0.28 or not 1.54 < c < 1.94:
            continue
        support = sum(abs(x * a + y * b + c - z) < 0.005 for x, y, z in sparse)
        if support > best:
            best, model = support, guess
    for _ in range(2):
        if not model:
            raise RuntimeError("No reliable pickup plane")
        a, b, c = model
        patch = [(x, y, z) for x, y, z in centre if abs(x * a + y * b + c - z) < 0.005]
        model = fit(patch)
    if not model:
        raise RuntimeError("Degenerate pickup plane")
    a, b, c = model
    n, k = math.hypot(a, b, 1), math.hypot(a, 1)
    # Unit vectors along two horizontal directions and the plate normal.
    u = (1 / k, 0, a / k)
    v = (-a * b / (n * k), k / n, b / (n * k))
    up = (a / n, b / n, -1 / n)
    return u, v, up, c / n


def clusters(cloud):
    unseen = set(cloud)
    while unseen:
        queue = [unseen.pop()]
        for i in queue:
            for offset in (-129, -128, -127, -1, 1, 127, 128, 129):
                j = i + offset
                if j in unseen and math.dist(cloud[i], cloud[j]) < 0.075:
                    unseen.remove(j)
                    queue.append(j)
        if 12 <= len(queue) <= 150:
            yield [cloud[i] for i in queue]


def register(cloud):
    """Identify spheres by size and fit the in-plane rigid transformation."""
    observed = {}
    for group in clusters(cloud):
        maximum = max(h for _, _, h in group)
        for key in MARKERS:
            r = key[2]
            if abs(maximum - 2 * r) > 0.009:
                continue
            # A sphere tangent to the plate satisfies
            # x²+z²+h²-2rh = 2cx*x + 2cz*z - cx² - cz².
            sphere = fit([(x, z, x * x + z * z + h * (h - 2 * r)) for x, z, h in group])
            if not sphere:
                continue
            u, v = sphere[0] / 2, sphere[1] / 2
            error = sum(abs(math.hypot(x - u, z - v, h - r) - r) for x, z, h in group) / len(group)
            if error < 0.002 and (key not in observed or observed[key][0] > error):
                observed[key] = error, u, v
    n = len(observed)
    if n < 3:
        raise RuntimeError("Need three reference spheres")
    samples = [(x, z, u, v) for (x, z, _), (_, u, v) in observed.items()]
    x0, z0, u0, v0 = (sum(col) / n for col in zip(*samples))
    a = b = 0
    for x, z, u, v in samples:
        a += (x - x0) * (u - u0) + (z - z0) * (v - v0)
        b += (z - z0) * (u - u0) - (x - x0) * (v - v0)
    length = math.hypot(a, b)
    if length < 0.1:
        raise RuntimeError("Degenerate references")
    c, s = a / length, b / length
    ex, ez = x0 - c * u0 + s * v0, z0 - s * u0 - c * v0
    if any(math.hypot(ex + c * u - s * v - x, ez + s * u + c * v - z) > 0.004 for x, z, u, v in samples):
        raise RuntimeError("Inconsistent camera registration")
    return ex, ez, c, s, n


def rectangle(surface, y0, top, inside, outside):
    """Bound each face between the last positive ray and the first missed ray."""
    hull = weigh_policy.outline(surface + [(x, z, y0) for x, z in inside])
    yaw = weigh_policy.locate(surface)[2]
    walls = [(x, z) for x, z, y in surface if y < y0 - 0.006]

    def fit_angle(angle):
        c, s = math.cos(angle), math.sin(angle)
        us = [x * c - z * s for x, z in hull]
        vs = [x * s + z * c for x, z in hull]
        left, r, b, t = min(us), max(us), min(vs), max(vs)
        # How far could this edge move before capturing an empty pixel?
        dl = dr = db = dt = 0.03
        for x, z in outside:
            u, v = x * c - z * s, x * s + z * c
            gap = max(left - u, u - r, b - v, v - t)
            if gap == left - u:
                dl = min(dl, gap)
            elif gap == u - r:
                dr = min(dr, gap)
            elif gap == b - v:
                db = min(db, gap)
            else:
                dt = min(dt, gap)
        loss = max(0.0, -min(dl, dr, db, dt))
        # The visible vertical faces further constrain edge location and yaw.
        for x, z in walls:
            u, v = x * c - z * s, x * s + z * c
            q = min(u - left, r - u, v - b, t - v)
            loss = max(loss, q - 0.001)
            if q == u - left:
                dl = 0
            elif q == r - u:
                dr = 0
            elif q == v - b:
                db = 0
            else:
                dt = 0
        left, r, b, t = left - dl / 2, r + dr / 2, b - db / 2, t + dt / 2
        u, v = (left + r) / 2, (b + t) / 2
        return loss, u * c + v * s, v * c - u * s, angle, t - b

    trials = [fit_angle(yaw + i * 0.004) for i in range(-27, 28)]
    minimum = min(row[0] for row in trials)
    if minimum > 0.006:
        raise RuntimeError("Inconsistent straight edges")
    kept = [row[1:] for row in trials if row[0] < minimum + 0.00055]
    x, z, yaw, width = (median(col) for col in zip(*kept))
    return x, z, yaw, width, top, False


def shape_fit(surface, raw, cam, axes):
    """Use the visible shoulder or cap and rays falling just outside its rim."""
    ex, ey, ez = cam
    xax, zax, up = axes
    hull = weigh_policy.outline(surface)
    if len(hull) < 3:
        raise RuntimeError("Degenerate footprint")
    diameter = max(math.dist(a, b) for a in hull for b in hull)
    # The rectangular parts span at least 30 cm. Circular stock is at most 23.2 cm.
    long = diameter > 0.266
    if not 0.12 < diameter < 0.49:
        raise RuntimeError("No reliable footprint in the pickup area")
    # Select the uppermost broad horizontal rim, skipping any narrow neck.
    highest = max(y for _, _, y in surface)
    top = median(y for _, _, y in surface if y > highest - 0.0045)
    levels = sorted(surface, key=lambda p: p[2], reverse=True)
    while levels:
        hi = levels[0][2]
        flat = [(x, z, y) for x, z, y in levels if y > hi - 0.005]
        if len(flat) >= 9 and any(
            math.hypot(x - a, z - b) > diameter * 0.84 for x, z, y in flat for a, b, h in flat
        ):
            break
        levels = levels[len(flat) :]
    else:
        raise RuntimeError("No visible rim")
    y0 = median(y for _, _, y in flat)
    x0 = (max(x for x, z in hull) + min(x for x, z in hull)) / 2
    z0 = (max(z for x, z in hull) + min(z for x, z in hull)) / 2
    # Intersect rays with this plane. A lower return constrains the outside
    # of the footprint even when no vertical wall is visible.
    inside, outside = [], []
    for x, y, z in raw.values():
        depth = -x * up[0] - y * up[1] - z * up[2]
        factor = (ey - y0) / depth
        a = ex + factor * (x * xax[0] + y * xax[1] + z * xax[2])
        b = ez + factor * (x * zax[0] + y * zax[1] + z * zax[2])
        d = math.hypot(a - x0, b - z0)
        if 0.04 < d < (0.27 if long else 0.155):
            (inside if ey - depth >= y0 - 0.004 else outside).append((a, b))
    if not inside or not outside:
        raise RuntimeError("Missing rim samples")
    if long:
        return rectangle(surface, y0, top, inside, outside)

    # Maximise the gap between the furthest hit and the nearest miss.
    def score(x, z):
        lo = max((a - x) * (a - x) + (b - z) * (b - z) for a, b in inside) ** 0.5
        hi = min((a - x) * (a - x) + (b - z) * (b - z) for a, b in outside) ** 0.5
        return hi - lo, x, z, lo + hi

    for step in (0.012, 0.006, 0.003, 0.0015, 0.00075, 0.000375, 0.0001875):
        margin, x0, z0, width = max(
            score(x0 + i * step, z0 + j * step) for i in (-1, 0, 1) for j in (-1, 0, 1)
        )
    if margin < -0.003 or not 0.126 < width < 0.25:
        raise RuntimeError("Inconsistent circular rim")
    return x0, z0, 0.0, width, top, True


def locate(scan, details=None):
    """Return world X, Z, grasp yaw, jaw width, top height and compactness."""
    raw = points(scan)
    u, v, up, height = plane(raw)
    cloud = {}
    for i, (x, y, z) in raw.items():
        h = height + x * up[0] + y * up[1] + z * up[2]
        if 0.018 < h < 0.27:
            cloud[i] = (x * u[0] + z * u[2], x * v[0] + y * v[1] + z * v[2], h)
    ex, ez, c, s, count = register(cloud)
    surface = []
    for a, b, h in cloud.values():
        x, z = ex + c * a - s * b, ez + s * a + c * b
        if (
            abs(x + 1) < 0.423
            and abs(z) < 0.38
            and all(math.hypot(x - mx, z - mz) > r + 0.008 for mx, mz, r in MARKERS)
        ):
            surface.append((x, z, h + TABLE))
    if len(surface) < 23:
        raise RuntimeError("Missing workpiece")
    xax = [c * a - s * b for a, b in zip(u, v)]
    zax = [s * a + c * b for a, b in zip(u, v)]
    eye = [ex, TABLE + height, ez]
    result = shape_fit(surface, raw, eye, (xax, zax, up))
    x, z, yaw, width, top, _ = result
    if (
        abs(x + 1) > 0.19
        or abs(z) > 0.16
        or abs(yaw) > 1.2
        or not 0.12 < width < 0.27
        or not 0.38 < top < 0.52
    ):
        raise RuntimeError("Unreachable grasp or inconsistent silhouette")
    if details is not None:
        details.update(eye=eye, axis=[xax[2], up[2], zax[2]], markers=count)
    return result
