"""Track a cylindrical obstacle in a fixed overhead RGB-D view during motion."""

from collections import deque
from itertools import combinations
import math
from statistics import median

import panel_policy as motor


def patch(xz, depth, scan, margin):
    """Project a metric square to the original frame, clipping at its edges."""
    w, h = scan["width"], scan["height"]
    sy = math.tan(scan["fov_y"] / 2)
    lengths = (depth * sy * scan["aspect"], depth * sy)
    edges = []
    for x, px, half in zip(xz, (w, h), lengths):
        start = max(0, math.floor((1 + (x - margin) / half) * px / 2))
        end = min(px, math.ceil((1 + (x + margin) / half) * px / 2))
        if end <= start:
            raise RuntimeError("Obstacle outside the camera frustum")
        edges.append((start, end - start))
    (x, w), (y, h) = edges
    return [x, y, w, h]


def locate_cap(scan, color, points, center):
    """Fit the circular top against exposed foreground and visible background."""
    # The nearer arm can hide part of the post. Its pixels constrain neither
    # the inside nor the outside of the circular silhouette.
    w, h = scan["width"], scan["height"]
    x0, y0, stride, _ = scan.get("crop", (0, 0, w, h))
    sy = math.tan(scan["fov_y"] / 2)
    valid = []
    for i, (c, d) in enumerate(zip(scan["rgb"], scan["distances"])):
        if d is None:
            continue
        u = ((2 * (x0 + i % stride) + 1) / w - 1) * sy * scan["aspect"]
        v = ((2 * (y0 + i // stride) + 1) / h - 1) * sy
        valid.append((c, d / math.hypot(1, u, v), u, v))
    depth = min(d for c, d, _, _ in valid if c == color)
    radius = 0.132
    outside = []
    hidden = 0
    for c, d, u, v in valid:
        p = (u * depth, v * depth)
        if math.dist(p, center) > 0.26:
            continue
        if d < depth - 0.05 and math.dist(p, center) < radius + 0.042:
            hidden += 1
        if c != color and d > depth + 0.035:
            outside.append(p)
    if hidden < 3 or not outside:
        return center

    def loss(candidate):
        # A ray reaching behind the top plane cannot have crossed the top.
        return (
            sum(max(0, math.dist(p, candidate) - radius) ** 2 for p in points)
            + sum(max(0, radius - math.dist(p, candidate)) ** 2 for p in outside)
            + 0.003 * math.dist(center, candidate) ** 2
        )

    x, z = center
    for step in (0.028, 0.014, 0.007, 0.0035, 0.00175):
        x, z = min(((x + i * step, z + j * step) for i in range(-2, 3) for j in range(-2, 3)), key=loss)
    return [x, z]


class Watch:
    """Pause on a moving silhouette and resume after measuring the new rest position."""

    def __init__(self, request, scan, color, note, full=False):
        self.request = request
        self.note = note
        self.color = color
        self.frame = scan
        self.full = full
        ranges = [d for d, c in zip(scan["distances"], scan["rgb"]) if c == color and d is not None]
        self.depth = median(ranges)
        self.initial_pixels = len(ranges)
        self.samples = 0
        self.readings = 0

    def observe(self, center, wide=False):
        opts = dict(op="scan", ray="eye", width=128, height=96, rgb=True)
        if not self.full:
            opts["crop"] = patch(center, self.depth, self.frame, 0.51 if wide else 0.30)
        row = self.request(**opts)
        image = row["scan"]
        self.latest = image
        self.samples += 1
        self.readings += len(image["distances"])
        try:
            points = motor.top_surface(image, self.color)
        except RuntimeError:
            if not wide and not self.full:
                return self.observe(center, True)
            return None, []
        return [sum(a) / len(a) for a in zip(*points)], points

    def monitor(self, tick, post, position):
        measured, points = self.observe(post)
        if measured is not None:
            # Arm occlusion can move a centroid by several cm. Require new
            # support outside the previous footprint as evidence of motion.
            if sum(math.dist(p, post) > 0.157 for p in points) < 3:
                return None
        self.note("pause", tick, previous=post, observed=measured, tool=position)
        center = measured or post
        recent = deque(maxlen=4)
        views = deque(maxlen=4)
        for _ in range(16):
            # Hold the current servo targets, including the inserted stylus.
            row = self.request(op="step", ticks=6, set={})
            measured, points = self.observe(center, wide=True)
            if measured is None:
                recent.clear()
                views.clear()
                continue
            center = measured
            recent.append(center)
            views.append((self.latest, points, center))
            if len(recent) == 4 and max(math.dist(a, b) for a, b in combinations(recent, 2)) < 0.027:
                settled = [median(a) for a in zip(*recent)]
                if median(len(p) for _, p, _ in views) < 0.75 * self.initial_pixels:
                    estimates = [locate_cap(scan, self.color, p, c) for scan, p, c in views]
                    corrected = [median(a) for a in zip(*estimates)]
                    if math.dist(settled, corrected) > 0.008:
                        self.note("occlusion", row["tick"], centroid=settled, corrected=corrected)
                        settled = corrected
                self.note("settled", row["tick"], observed=settled, pause_ticks=row["tick"] - tick)
                return settled, row["tick"]
        raise RuntimeError("Obstacle moving or occluded, holding position")
