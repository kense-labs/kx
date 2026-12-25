"""Metric planar motion from one restricted RGB-D image, in camera coordinates."""

import math
import random


def mount(scene, view=0):
    """Install one static cam ray. This setup step stays outside the controller."""
    if type(view) is not int or not 0 <= view < 2**31:
        raise ValueError("Invalid view seed")
    if any(r["id"] == "cam" for r in scene.get("rays", [])) or any(
        b["id"] == "cam_mount" for b in scene["bodies"]
    ):
        raise ValueError("Camera already installed")
    rng = random.Random(view)
    below = any(b["id"] == "shaft" for b in scene["bodies"])
    sign = 1 if below else -1
    y = -2.04 if below else 3.34
    eye = [rng.uniform(-0.18, 0.18), y + rng.uniform(-0.09, 0.09), rng.uniform(-0.085, 0.085)]
    yaw = rng.uniform(-0.28, 0.28)
    scene["bodies"].append(
        {
            "id": "cam_mount",
            "pos": eye,
            "rgb": [35, 51, 65],
            "visual_only": True,
            "quat": [0, math.sin(yaw / 2), 0, math.cos(yaw / 2)],
            "shapes": [{"pos": [0, -sign * 0.072, 0], "half": [0.063, 0.043, 0.055]}],
        }
    )
    scene.setdefault("rays", []).append(
        {"id": "cam", "link": "cam_mount", "start": [0, 0, 0], "axis": [0, sign, 0], "range": 5}
    )


def sphere(points):
    # Subtract the mean sphere equation to eliminate the unknown radius,
    # then solve for the centre with pivoted 3x3 elimination.
    n = len(points)
    origin = [sum(values) / n for values in zip(*points)]
    rows = [[0.0] * 4 for _ in range(3)]
    for point in points:
        x, y, z = (a - b for a, b in zip(point, origin))
        q = 0.5 * (x * x + y * y + z * z)
        for row, c in zip(rows, (x, y, z)):
            row[0] += c * x
            row[1] += c * y
            row[2] += c * z
            row[3] += c * q
    for i in range(3):
        j = max(range(i, 3), key=lambda j: abs(rows[j][i]))
        rows[i], rows[j] = rows[j], rows[i]
        if abs(rows[i][i]) < 1e-7:
            raise ValueError("Insufficient curvature")
        rows[i] = [v / rows[i][i] for v in rows[i]]
        for j in range(3):
            if i != j:
                rows[j] = [a - rows[j][i] * b for a, b in zip(rows[j], rows[i])]
    return tuple(a + r[3] for a, r in zip(origin, rows))


def estimate(scan):
    """Fit selected returns in the full camera frame, even for a moving crop."""
    if not isinstance(scan, dict) or (
        scan.get("width"),
        scan.get("height"),
        scan.get("fov_y"),
        scan.get("aspect"),
    ) != (128, 96, 0.96, 1.6):
        raise ValueError("Expected full 128x96 RGB-D frame")
    rect = scan.get("crop", [0, 0, 128, 96])
    if not isinstance(rect, list) or len(rect) != 4 or any(type(i) is not int for i in rect):
        raise ValueError("Invalid crop")
    left, top, width, height = rect
    if not (0 <= left < left + width <= 128 and 0 <= top < top + height <= 96):
        raise ValueError("Out of bounds crop")
    rgb, distances = scan.get("rgb"), scan.get("distances")
    if not all(isinstance(a, list) and len(a) == width * height for a in (rgb, distances)):
        raise ValueError("Incomplete RGB-D channels")
    scale = math.tan(scan["fov_y"] / 2)
    points = []
    for i, color in enumerate(rgb):
        if color is None:
            continue
        if type(color) is not int or not 0 <= color <= 0xFFFFFF:
            raise ValueError("Invalid color")
        if color >> 16 < 205 or (color >> 8) & 255 > 120 or color & 255 > 66:
            continue
        d = distances[i]
        if d is None:
            continue
        if type(d) not in (float, int) or not 0 < d <= 5:
            raise ValueError("Invalid depth")
        u = (left + i % width - 63.5) * scale * scan["aspect"] / 64
        v = (top + i // width - 47.5) * scale / 48
        z = d / math.hypot(u, v, 1)
        points.append((u * z, v * z, z))
    if len(points) < 8:
        raise ValueError("Payload not visible")
    center = sphere(points)
    # At a glancing angle a few pixels can see fittings on the reverse
    # side. Refit only the near hemisphere to keep the optical centre.
    near = [p for p in points if p[2] < center[2]]
    if len(near) >= 8 and len(near) != len(points):
        center = sphere(near)
    radii = [math.dist(p, center) for p in points]
    radius = sum(radii) / len(radii)
    if not 0.06 <= radius <= 0.24 or sum(abs(r - radius) for r in radii) / len(radii) > 0.005:
        raise ValueError("Ambiguous payload")
    return center, radius


def observe(scan):
    """Return right and downward camera-plane coordinates in metres."""
    return estimate(scan)[0][:2]


def crop(scan):
    """Target the next exposure using only the most recent visible sphere."""
    (x, y, z), radius = estimate(scan)
    scale = math.tan(scan["fov_y"] / 2)
    fx, fy = 64 / (scale * scan["aspect"]), 48 / scale
    if z <= radius + 0.12:
        raise ValueError("Object too close")
    # Budget 10 cm in-plane travel plus some perspective and range error.
    span = min(32, max(22, 2 * math.ceil((radius + 0.145) * fy / (z - radius - 0.12))))
    left = round(64 + fx * x / z - span / 2)
    top = round(48 + fy * y / z - span / 2)
    return [min(128 - span, max(0, left)), min(96 - span, max(0, top)), span, span]
