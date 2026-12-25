"""Depth-only measurements of the stylus and tabletop in a downward KX camera."""

from functools import lru_cache
import math
from statistics import median


CAMERA_Y = 3.45


def offsets(radius):
    side = range(-radius, radius + 1)
    return [(x, z) for x in side for z in side if 0 < x * x + z * z <= radius * radius]


NEIGHBOURS = offsets(2)
RIM_NEIGHBOURS = offsets(4)


@lru_cache(maxsize=4)
def rays(width, height, fov, aspect):
    sy = math.tan(fov / 2)
    u = [((x + 0.5) * 2 / width - 1) * sy * aspect for x in range(width)]
    v = [((z + 0.5) * 2 / height - 1) * sy for z in range(height)]
    return [[(x, z, 1 / math.hypot(1, x, z)) for x in u] for z in v]


def points(scan):
    """Yield full-frame pixel coordinates, camera X/Z, axial depth and local index."""
    w, h = scan["width"], scan["height"]
    left, top, width, height = scan.get("crop", (0, 0, w, h))
    data = scan["distances"]
    if not (
        0 <= left < left + width <= w <= 128
        and 0 <= top < top + height <= h <= 96
        and len(data) == width * height
    ):
        raise RuntimeError("Invalid depth image")
    grid = rays(w, h, scan["fov_y"], scan["aspect"])
    for j in range(height):
        row = grid[top + j]
        for i in range(width):
            k = j * width + i
            distance = data[k]
            if distance is None:
                continue
            u, v, scale = row[left + i]
            depth = distance * scale
            yield left + i, top + j, u * depth, v * depth, depth, k


def groups(samples, minimum, neighbours=NEIGHBOURS):
    """Collect nearby support pixels, including gaps caused by missing readings."""
    remaining = {(p[0], p[1]): p for p in samples}
    while remaining:
        patch = [remaining.popitem()[1]]
        for p in patch:
            for x, z in neighbours:
                neighbour = remaining.pop((p[0] + x, p[1] + z), None)
                if neighbour is not None:
                    patch.append(neighbour)
        if len(patch) >= minimum:
            yield patch


def span(patch, i):
    values = [p[i] for p in patch]
    return max(values) - min(values)


def compact(patch, lo, hi):
    return all(lo <= span(patch, i) <= hi for i in (2, 3))


def center(patch):
    return [sum(p[i] for p in patch) / len(patch) for i in (2, 3)]


def marker(scan):
    """Locate the raised marker or the shorter 85 mm identification stroke."""
    high = [p for p in points(scan) if 1.01 < CAMERA_Y - p[4] < 1.14]
    for lo, hi in ((1.07, 1.14), (1.01, 1.05)):
        candidates = []
        for patch in groups((p for p in high if lo < CAMERA_Y - p[4] < hi), 10):
            near = min(p[4] for p in patch)
            face = [p for p in patch if p[4] < near + 0.020]
            if len(face) < 10 or not compact(face, 0.10, 0.20):
                continue
            if any(p[0] in (0, scan["width"] - 1) or p[1] in (0, scan["height"] - 1) for p in face):
                continue
            depth = median(p[4] for p in face)
            # A rotary bearing can present another disc slightly below
            # the short-stroke marker. Compare their measured top planes.
            if CAMERA_Y - depth >= 1.026:
                candidates.append([*center(face), depth])
        if len(candidates) == 1:
            return candidates[0]
        if candidates:
            break
    raise RuntimeError("Missing or ambiguous stylus marker")


def layer(cloud, height):
    return (p for p in cloud if abs(CAMERA_Y - p[4] - height) <= 0.006)


def planar(cloud, label, height, count, minimum, lo, hi):
    patches = []
    for patch in groups(layer(cloud, height), minimum):
        # A thin L-shaped contour on a carriage side can cross the same
        # height as a key. A filled face must occupy a substantial part
        # of its pixel rectangle even after missing returns.
        area = (span(patch, 0) + 1) * (span(patch, 1) + 1)
        if compact(patch, lo, hi) and len(patch) >= 0.40 * area:
            patches.append(patch)
    if len(patches) != count:
        raise RuntimeError("Missing or ambiguous " + label)
    return sorted(center(g) for g in patches)


def ring(patch):
    # Fit the annular lip about the sample mean to avoid a large translation
    # term in the normal equations. Ignore side walls below the lip.
    x, z = center(patch)
    xx = zz = xz = xr = zr = 0.0
    for p in patch:
        u, v = p[2] - x, p[3] - z
        r2 = u * u + v * v
        xx += u * u
        zz += v * v
        xz += u * v
        xr += u * r2
        zr += v * r2
    det = xx * zz - xz * xz
    if det <= 1e-5:
        return None
    point = [x + (xr * zz - zr * xz) / (2 * det), z + (zr * xx - xr * xz) / (2 * det)]
    radii = [math.dist(p[2:4], point) for p in patch]
    if not 0.10 < median(radii) < 0.152 or max(radii) > 0.18 or min(radii) < 0.07:
        return None
    return point


def rings(cloud):
    found = []
    for patch in groups(layer(cloud, 0.396), 10, RIM_NEIGHBOURS):
        if compact(patch, 0.16, 0.33):
            point = ring(patch)
            if point is not None:
                found.append(point)
    if len(found) != 2:
        raise RuntimeError("Missing or ambiguous puck rims")
    return sorted(found)


def pucks(scan):
    """Return two fresh rim fits. Their order does not persist between frames."""
    return rings(points(scan))


def survey(scan):
    """Assign initial identifiers in order of increasing horizontal position."""
    cloud = list(points(scan))
    keys = planar(cloud, "keys", 0.300, 2, 10, 0.10, 0.26)
    targets = planar(cloud, "targets", 0.247, 2, 38, 0.22, 0.65)
    (post,) = planar(cloud, "post", 0.428, 1, 10, 0.13, 0.29)
    if not post_face(cloud):
        raise RuntimeError("Missing or ambiguous post surface")

    def named(label, positions):
        return {label + str(i): p for i, p in enumerate(positions)}

    return named("key", keys), named("puck", rings(cloud)), named("target", targets), post


def post_face(cloud):
    # A nearer boom can divide one cap into two narrow arcs. Reunite
    # fragments within its diameter and ignore distant side-wall samples.
    patches = sorted(groups(layer(cloud, 0.428), 1), key=len, reverse=True)
    face = []
    if patches and len(patches[0]) >= 4:
        anchor = center(patches[0])
        for patch in patches:
            if math.dist(center(patch), anchor) <= 0.265:
                face.extend(patch)
            elif len(patch) >= 10:
                return []
    return face if len(face) >= 10 and compact(face, 0, 0.27) else []


def post_scan(scan):
    """Adapt a geometric 0/1 mask to Watch. Empty support requests reacquisition."""
    mask = [0] * len(scan["distances"])
    for p in post_face(points(scan)):
        mask[p[5]] = 1
    return dict(scan, rgb=mask)
