"""Recover a parked fixture's stations and loose pieces from one overhead RGB-D scan."""

from collections import Counter, defaultdict
import colorsys
import math
from statistics import median


SCAN = dict(op="scan", ray="cam", width=128, height=96, rgb=True)
CAMERA_Y = 2.36  # calibrated height above the robot's XZ reference plane
_NAMES = {
    0xF54238: "red", 0x82231F: "red",
    0x2BDA6C: "green", 0x127036: "green",
    0x3289F5: "blue", 0x164180: "blue",
    0xFEC028: "gold", 0x8B620D: "gold",
    0x572C83: "violet",
}


def compatible(a, b):
    """Compare hue around the colour wheel, independent of material brightness."""
    h, s, _ = colorsys.rgb_to_hsv(*a["rgb"])
    k, t, _ = colorsys.rgb_to_hsv(*b["rgb"])
    distance = abs(h - k)
    return min(s, t) >= .4 and min(distance, 1 - distance) <= 15 / 360


def _pixels(scan):
    if (not isinstance(scan, dict) or "crop" in scan or scan.get("ray") != "cam"
            or (scan.get("width"), scan.get("height")) != (128, 96)
            or scan.get("aspect") != 1.6 or scan.get("fov_y") != .96
            or any(len(scan.get(k) or ()) != 128 * 96 for k in ("rgb", "distances"))):
        raise RuntimeError("expected_overhead_scan")
    scale = math.tan(scan["fov_y"] / 2)
    dx, dz = scale * scan["aspect"] / 64, scale / 48
    points = defaultdict(list)
    levels = Counter()
    for i, (color, distance) in enumerate(zip(scan["rgb"], scan["distances"])):
        if color is None or distance is None:
            continue
        r, g, b = color >> 16, (color >> 8) & 255, color & 255
        high = max(r, g, b)
        if high < 55 or min(r, g, b) > high * .60:
            continue
        x, z = i % 128 - 63.5, i // 128 - 47.5
        # The sensor reports slant range, even on a horizontal face.
        y = CAMERA_Y - distance / math.hypot(1, dx * x, dz * z)
        if .05 < y < .75:
            points[color].append((x, z, y))
            levels[round(y * 100)] += 1
    # Two large, flat surfaces dominate the saturated returns. Recover
    # their heights before grouping by colour, even for matching paints.
    peaks = []
    for level, count in levels.most_common():
        if count >= 80 and all(abs(level - other) >= 6 for other in peaks):
            peaks.append(level)
            if len(peaks) == 2:
                break
    if len(peaks) != 2:
        raise RuntimeError("missing_surface")
    heights = [median(y for group in points.values() for _, _, y in group
                      if abs(y - h / 100) < .007) for h in sorted(peaks)]
    return points, heights, dx, dz


def _surface(color, points, plane, dx, dz, station):
    face = [(x, z, y) for x, z, y in points if abs(y - plane) < .0035]
    if len(face) < 30:
        return None
    xs, zs, ys = zip(*face)
    top = median(ys)
    pitch_x, pitch_z = dx * (CAMERA_Y - top), dz * (CAMERA_Y - top)
    left, right = (min(xs) - .5) * pitch_x, (max(xs) + .5) * pitch_x
    near, far = (min(zs) - .5) * pitch_z, (max(zs) + .5) * pitch_z
    area = (right - left) * (far - near)
    filled = len(face) * pitch_x * pitch_z / area
    if min(right - left, far - near) < .11 or filled < (.2 if station else .64):
        raise RuntimeError("incomplete_outline")

    # Where an X end face is visible below the top, its points estimate
    # the near edge more precisely than the projected half-pixel boundary.
    if left * right > 0:
        edge = left if left > 0 else right
        wall = []
        for x, z, y in points:
            depth = CAMERA_Y - y
            if (.007 < top - y < .18
                    and near + .035 < z * depth * dz < far - .035
                    and abs(x * depth * dx - edge) < pitch_x * .7):
                wall.append(x * depth * dx)
        if len(wall) >= 4:
            if left > 0:
                left = median(wall)
            else:
                right = median(wall)
    return dict(x=(left + right) / 2, z=(near + far) / 2, top=top,
                length=right - left, width=far - near,
                color=_NAMES.get(color, f"#{color:06x}"), rgb=list(color.to_bytes(3, "big")))


def observe(scan):
    """Return both lists in increasing X. A station's piece index may be None."""
    pixels, planes, dx, dz = _pixels(scan)
    groups = []
    for i, count in enumerate((5, 4)):
        objects = []
        for color, points in pixels.items():
            obj = _surface(color, points, planes[i], dx, dz, i == 0)
            if obj:
                objects.append(obj)
        if len(objects) != count:
            raise RuntimeError("ambiguous_surfaces")
        groups.append(sorted(objects, key=lambda item: item["x"]))
    stations, pieces = groups
    for i, station in enumerate(stations):
        station.update(station=i, piece=None)
    for i, piece in enumerate(pieces):
        nearby = [s for s in stations if abs(s["x"] - piece["x"]) < s["length"] / 2
                  and abs(s["z"] - piece["z"]) < s["width"] / 2]
        if len(nearby) != 1 or nearby[0]["piece"] is not None:
            raise RuntimeError("ambiguous_station")
        nearby[0]["piece"] = i
        piece["station"] = nearby[0]["station"]
    return dict(stations=stations, pieces=pieces)
