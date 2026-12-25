"""Locate an orange pin, blue annulus and green mark in camera-plane metres."""

import math
from statistics import median

SCAN = dict(op="scan", ray="cam", width=128, height=96, rgb=True)


def crop(centre, depth, width=34):
    """Project the last measured location into the field of the fixed camera."""
    f = math.tan(0.96 / 2)
    x = 64 + centre.real * 64 / (1.6 * f * depth)
    y = 48 + centre.imag * 48 / (f * depth)
    return dict(
        SCAN,
        crop=[
            max(0, min(128 - width, round(x - width / 2))),
            max(0, min(96 - width, round(y - width / 2))),
            width,
            width,
        ],
    )


def channel(c):
    r, g, b = c >> 16, (c >> 8) & 255, c & 255
    if r >= 210 and g < 140 and b < 70:
        return "pin"
    if b >= 190 and r < 80 and 80 <= g <= 160:
        return "ring"
    if g >= 175 and r < 85 and b <= 155:
        return "mark"
    return None


def pixels(scan):
    left, top, width, height = scan.get("crop", (0, 0, 128, 96))
    scale = math.tan(scan["fov_y"] / 2)
    points = []
    for i, (color, dist) in enumerate(zip(scan["rgb"], scan["distances"])):
        if color is None or dist is None:
            continue
        u = (left + i % width - 63.5) * scale * scan["aspect"] / 64
        v = (top + i // width - 47.5) * scale / 48
        points.append((complex(u, v), dist / math.hypot(1, u, v), channel(color)))
    return points


def locate(points, name):
    samples = [(uv, z) for uv, z, c in points if c == name]
    if not samples:
        raise RuntimeError("missing_" + name)
    # Discard vertical walls. Use the measured depth of the flat upper face
    # when projecting even the pixels just beyond its edges.
    near = min(z for uv, z in samples)
    depths = [z for uv, z in samples if z < near + 0.006]
    if len(depths) < {"ring": 42, "pin": 6, "mark": 16}[name]:
        raise RuntimeError("sparse_" + name)
    depth = median(depths)
    centre = sum(uv for uv, z in samples if z < near + 0.006) * depth / len(depths)
    inner, outer = {"ring": (0.121, 0.1815), "pin": (0, 0.056), "mark": (0, 0.095)}[
        name
    ]
    local = [
        (uv * depth, c == name and z < near + 0.006)
        for uv, z, c in points
        if z >= near - 0.005 and abs(uv * depth - centre) < outer + 0.055
    ]
    # A return outside the outline constrains the silhouette too. Unknown
    # pixels and nearer occluders give no evidence about the boundary.
    for _ in range(14):
        adjust = 0j
        count = 0
        for p, inside in local:
            delta = p - centre
            d = abs(delta)
            if d < 1.0e-8 or (inner <= d <= outer) == inside:
                continue
            radius = inner if inner and d < (inner + outer) / 2 else outer
            adjust += delta * max(-0.012, min(0.012, d - radius)) / d
            count += 1
        if not count or abs(adjust) < 0.00001:
            break
        centre += adjust / count
    if (
        sum(
            abs(abs(uv * depth - centre) - (inner + outer) / 2)
            > (outer - inner) / 2 + 0.01
            for uv, z in samples
            if z < near + 0.006
        )
        > len(depths) * 0.10
    ):
        raise RuntimeError("ambiguous_" + name)
    return centre, depth


def frame(scan, *parts):
    pts = pixels(scan)
    return tuple(locate(pts, name) for name in parts)
