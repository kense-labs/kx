"""Depth-feedback leg control for KX's two level-floor simulation fixtures."""

from math import atan, cos, degrees, hypot, pi, sin, tan
from statistics import median

import walk


JOINTS = {leg + suffix for leg in walk.LEGS for suffix in ("_hip", "_knee")}
HEIGHT = 0.705


def instrument(scene):
    """Optional host-side setup. Never pass scene information to the policy."""
    if scene.get("name") == "walker" and not any(s.get("id") == "front" for s in scene.get("ranges", [])):
        scene.setdefault("ranges", []).append(
            dict(id="front", link="trunk", start=[0, 0, 0], anchor=[3, 0.61, 0], range=8)
        )
    return scene


def choose(state, task):
    if task not in ("stand", "walk") or "clearance" not in state.get("rays", {}):
        return None
    drives = state.get("drives", {})
    if set(drives) != JOINTS or state.get("hz") != 120:
        return None
    # The two rigs have different leg ordering and mirrored joint conventions.
    limit = 1.2 if task == "stand" else 1.8
    if all(
        d.get("type") == "hinge" and d.get("min") == -limit and d.get("max") == limit
        for d in drives.values()
    ):
        return "rise" if task == "stand" else "trot"
    return None


def clip(x, bound):
    return min(bound, max(-bound, x))


def fit(points):
    """Fit downward depth = height + sx*x + sz*z in the trunk frame."""
    if len(points) < 32:
        raise ValueError("ground_lost")
    x, z, y = (sum(v) / len(v) for v in zip(*points))
    xx = xz = zz = xy = zy = 0.0
    for a, b, c in points:
        a, b, c = a - x, b - z, c - y
        xx += a * a
        zz += b * b
        xz += a * b
        xy += a * c
        zy += b * c
    det = xx * zz - xz * xz
    if det < 1e-7:
        raise ValueError("ground_lost")
    sx, sz = (xy * zz - zy * xz) / det, (zy * xx - xy * xz) / det
    return y - sx * x - sz * z, sx, sz


def floor(scan):
    w, h = scan["width"], scan["height"]
    vf = tan(scan["fov_y"] / 2)
    pts = []
    for i, distance in enumerate(scan["distances"]):
        if distance is None:
            continue
        x = (2 * ((i % w) + 0.5) / w - 1) * vf * scan["aspect"]
        z = (2 * ((i // w) + 0.5) / h - 1) * vf
        if abs(x) < 0.54 and abs(z) < 0.38:
            d = distance / hypot(1, x, z)
            pts.append((x * d, z * d, d))
    # Legs can occlude the floor at the edges. Refit after rejecting outliers.
    y, sx, sz = fit(pts)
    y, sx, sz = fit([(x, z, d) for x, z, d in pts if abs(y + sx * x + sz * z - d) < 0.006])
    if not (0.245 < y < 0.80 and hypot(sx, sz) < 0.22):
        raise ValueError("unsafe_posture")
    return y, sx, sz


def sense(request):
    row = request(op="scan", ray="clearance", width=16, height=12)
    return row, floor(row["scan"])


def raise_body(request, report):
    bend = 0.0
    steady = 0
    for _ in range(55):
        row, (height, sx, sz) = sense(request)
        delta = HEIGHT - height
        if abs(delta) < 0.0025 and hypot(sx, sz) < 0.015:
            steady += 1
        else:
            steady = 0
        if steady >= 4:
            report(dict(event="upright", tick=row["tick"], clearance=height, bend=bend))
            return
        # Track measured clearance without advancing far ahead of the motors.
        angle = median(abs(d["angle"]) for d in row["drives"].values())
        if abs(bend - angle) < 0.05 and abs(delta) >= 0.0025:
            bend = min(1.03, max(0.0, bend + clip(0.85 * delta, 0.042)))
        pose = {}
        for leg in walk.LEGS:
            sign = 1 if leg[1] == "l" else -1
            tilt = -sign * 0.78 * sx + (-0.33 if leg[0] == "f" else 0.33) * sz
            value = round(sign * (bend - clip(0.45 * tilt, 0.03)), 5)
            pose[leg + "_hip"], pose[leg + "_knee"] = value, -value
        request(op="step", ticks=6, set=pose)
    raise ValueError("rise_unstable")


def gait(cycle, sx, sz, stride, cycles):
    scale = min(1, 2 * cycle, 2 * (cycles - cycle))
    pose = {}
    for leg in walk.LEGS:
        phase = (cycle + (0 if leg in ("fl", "rr") else 0.5)) % 1
        if phase < walk.STANCE:
            travel, lift = 1 - 2 * phase / walk.STANCE, 0
        else:
            swing = pi * (phase - walk.STANCE) / (1 - walk.STANCE)
            travel, lift = -cos(swing), sin(swing)**2
        fore = 1 if leg[0] == "f" else -1
        lateral = -1 if leg[1] == "l" else 1
        err = 0.49 * fore * sx + 0.30 * lateral * sz
        correction = clip(0.06 * err, 0.004) * scale
        forward = 0.06 * fore + stride * scale * travel
        down = 0.55 - 0.09 * scale * lift - correction
        pose.update(walk.angles(leg, forward, down))
    return pose


def travel(request, report, distance, ranged):
    standing = gait(0, 0, 0, 0.095, 1)
    for i in range(1, 17):
        request(op="step", ticks=6, set={j: round(v * i / 16, 5) for j, v in standing.items()})
    request(op="step", ticks=60)
    half = walk.PERIOD // 2
    # The first half-cycle transfers weight. Nominal travel thereafter
    # is 131 mm per half-cycle with a small loss at takeoff and braking.
    units = max(4, round((distance + 0.016) / 0.131) + 1)
    pace = (distance + 0.016) / (units - 1)
    # Locally calibrated foot excursion in metres, adjusted by measured progress.
    base = 0.085 + 0.55 * (pace - 0.122)
    stride = base
    seen, last = None, None
    for tick in range(0, units * half + 1, walk.INTERVAL):
        row, (height, sx, sz) = sense(request)
        if not 0.435 < height < 0.60:
            raise ValueError("unsafe_clearance")
        cycle = tick / walk.PERIOD
        if ranged:
            # A single forward anchor approximates progress for level straight travel.
            d = row.get("ranges", {}).get("front", {}).get("distance")
            if d is not None:
                seen, last = 3.0 - d, tick
            if tick - (last or 0) > 48:
                raise ValueError("front_lost")
        if tick % half == 0:
            i = tick // half
            delta = None
            if ranged and i >= 3 and seen is not None and seen < 0.045:
                # With no effective traction, further steps cannot close the error.
                request(op="step", ticks=60, set=standing)
                raise ValueError("no_progress")
            if i >= 2 and last == tick and i < units:
                delta = pace * (i - 1) - 0.006 - seen
                stride = min(0.102, max(0.065, base + clip(0.49 * delta / max(2, units - i), 0.009)))
            report(dict(
                event="stride", tick=row["tick"], cycle=cycle, clearance=height,
                tilt_deg=degrees(atan(hypot(sx, sz))), forward=seen if last == tick else None,
                error=delta, stride=stride,
            ))
        request(op="step", ticks=walk.INTERVAL, set=gait(cycle, sx, sz, stride, units / 2))


def run(request, report, method, params):
    task = {"rise": "stand", "trot": "walk"}.get(method)
    if not task or choose(request(), task) != method:
        raise ValueError("incompatible_interface")
    distance = 1.5 if params is None else params
    if method == "trot" and (type(distance) not in (int, float) or not 0.4 <= distance <= 2.0):
        raise ValueError("walking_distance")
    row, (height, _, _) = sense(request)
    ranged = "front" in row.get("ranges", {})
    report(dict(event="ground", tick=row["tick"], clearance=height, ranged=ranged))
    request(op="step", ticks=30)
    if method == "rise":
        raise_body(request, report)
    else:
        travel(request, report, distance, ranged)
    request(op="step", ticks=366)
    row, (height, sx, sz) = sense(request)
    target = HEIGHT if method == "rise" else 0.52
    if abs(height - target) > 0.025 or hypot(sx, sz) > 0.08:
        raise ValueError("unstable_stance")
    report(dict(
        event="settled", tick=row["tick"], clearance=height,
        tilt_deg=degrees(atan(hypot(sx, sz))),
    ))
