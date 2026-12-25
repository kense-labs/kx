"""Depth-guided viewpoint selection for the calibrated KX two-arm print cell."""

import math

import dual_arm
from dual_arm import EYE_Z, PITCH

# At most eight camera placements across the pre-turn and post-turn observations.
# The first look matches the fixed policy so both start with identical evidence.
MAX_POSES = 8
CELL = 0.0125


def integrate(layers, state, z):
    """Accumulate visible foreground surfaces, without ground truth or labels.

    Store one plane of occupied squares per depth bin. Dilate by a pixel-scale
    margin for quantization, finite beam spacing and missing returns. Absence
    from the map never certifies a clear path. The real scan must confirm it.
    """
    for px, py, pz in dual_arm.cloud(state):
        if not (z + 0.12 < pz < EYE_Z and 0.16 < py < 0.96 and -1.72 < px < -0.65):
            continue
        squares = layers.setdefault(round(pz / CELL), set())
        i, j = round(px / CELL), round(py / CELL)
        for u in range(i - 1, i + 2):
            for v in range(j - 1, j + 2):
                squares.add((u, v))


def sightlines(x, z, angle, after):
    """Approximate the moving underside with a grid before and after wrist roll."""
    # Held about the middle of the fingers. Turning the wrist around the
    # gantry pivot adds a lateral displacement of about 0.60 sin(angle).
    for turned in (True,) if after else (False, True):
        cx = x + (-0.38 if turned else 0.22) * math.sin(angle)
        tilt = 0 if turned else angle
        for dx in (-0.098, -0.049, 0, 0.049, 0.098):
            for dz in (-0.061, 0, 0.061):
                yield cx + dx * math.cos(tilt), 0.832 + dx * math.sin(tilt), z + dz


def rank(layers, sample, pose, roll, scan):
    """Trace proposed lines of sight through all previously measured surfaces."""
    cx, cy = pose
    cr, sr = math.cos(roll), math.sin(roll)
    cp, sp = math.cos(PITCH), math.sin(PITCH)
    fy = math.tan(scan["fov_y"] / 2)
    fx = fy * scan["aspect"]
    clear = 0
    margin = 1.0
    for x, y, z in sample:
        dx, dy, dz = x - cx, y - cy, EYE_Z - z
        a, b = dx * cr + dy * sr, dy * cr - dx * sr
        depth = b * sp + dz * cp
        if depth <= 0:
            return None
        edge = max(abs(a) / (depth * fx), abs(b * cp - dz * sp) / (depth * fy))
        if edge >= 0.99:
            return None
        margin = min(margin, 1 - edge)
        for layer, squares in layers.items():
            t = (EYE_Z - layer * CELL) / dz
            if (round((cx + dx * t) / CELL), round((cy + dy * t) / CELL)) in squares:
                break
        else:
            clear += 1
    return clear, margin


def aperture(state):
    """Estimate direction from nearby returns toward a coherent gap."""
    scan, drives = state["scan"], state["drives"]
    w, h = scan["width"], scan["height"]
    roll = sum(drives[k]["angle"] for k in ("shoulder", "elbow"))
    cr, sr = math.cos(roll), math.sin(roll)
    # Project rays into an XY plane at unit forward Z displacement.
    pts = []
    for a, b, f, length, d in dual_arm.beams(scan):
        pts.append(((a * cr - b * sr) / f, (a * sr + b * cr) / f, None if d is None else d * f / length))
    observed = [d for _, _, d in pts if d is not None]
    if not observed:
        raise dual_arm.MissingFace("no_side_returns")
    # Estimate the front of the obstruction from the lower depth octile.
    ref = sorted(observed)[len(observed) // 8]
    near = [d is not None and d < ref + 0.009 for _, _, d in pts]
    if sum(near) < len(near) * 0.15:
        return None
    # Coherent gaps, including regions where the beam passed all the way
    # through the cell. A single random dropout cannot create an opening.
    free = []
    for r in range(0, h, 4):
        for c in range(0, w, 4):
            ids = [j * w + i for j in range(r, r + 4) for i in range(c, c + 4)]
            if sum(near[i] for i in ids) <= 5:
                free.extend((pts[i][0], pts[i][1]) for i in ids if not near[i])
    if len(free) < 20:
        return None

    def mean(points):
        return tuple(sum(p[k] for p in points) / len(points) for k in [0, 1])

    ux, uy = mean(free)
    bx, by = mean([pt for pt, hit in zip(pts, near) if hit])
    if math.hypot(ux - bx, uy - by) < 0.14:
        return None
    return ref, ux, uy, ux - bx, uy - by, len(free)


def propose(layers, state, visited, angle, after):
    """Maximize predicted coverage while staying in reach and avoiding repeat looks."""
    drives = state["drives"]
    x, z = drives["x"]["position"] - 0.4, drives["z"]["position"]
    sample = list(sightlines(x, z, angle, after))
    clue = aperture(state)
    hint = None
    if clue:
        depth, ux, uy, dx, dy, _ = clue
        radius = 0.065 / math.hypot(dx, dy)
        hint = (
            visited[-1][0] + ux * depth + dx * radius,
            visited[-1][1] + (uy - 0.53) * depth + dy * radius,
        )
    options = []
    # If the entire frustum is blocked, explore the uncovered extent on
    # each axis. Bound the reward once the angular baseline is substantial.
    span = [(min(u), max(u)) for u in zip(*visited)]
    for i in range(-10, 11):
        for j in range(15):
            pose = round(x + 0.03 * i, 6), round(0.27 + 0.03 * j, 6)
            separation = min(math.dist(pose, p) for p in visited)
            if separation < 0.068:
                continue
            try:
                joints = dual_arm.arm(*pose)
            except RuntimeError:
                continue
            if any(not drives[k]["min"] <= v <= drives[k]["max"] for k, v in joints.items()):
                continue
            outcome = rank(layers, sample, pose, sum(joints.values()), state["scan"])
            if outcome is None:
                continue
            clear, margin = outcome
            motion = sum(abs(v - drives[k]["angle"]) for k, v in joints.items())
            # Prefer broad parallax and incidence over grazing the bottom.
            # Newly revealed obstacles can change the ranking on the next scan.
            if hint:
                gain = -math.dist(pose, hint)
            elif len(visited) >= 5:
                # A large camera baseline can step right over a narrow
                # opening. Fill gaps in the surveyed region near the load.
                radial = math.dist(pose, (x, 0.49))
                gain = 0.9 * min(separation, 0.16) - 2.8 * radial**2
            else:
                extension = max(max(lo - v, v - hi, 0) for (lo, hi), v in zip(span, pose))
                gain = (
                    0.45 * min(separation, 0.17)
                    + 0.85 * min(extension, 0.28)
                    - 0.13 * math.dist(pose, (x, 0.49))
                )
            score = (
                clear / len(sample) + gain + 0.1 * margin - 0.07 * abs(pose[1] - 0.49) - 0.014 * motion
            )
            options.append((score, pose, clear))
    if not options:
        raise dual_arm.MissingFace("no_reachable_view")
    _, pose, clear = max(options)
    return pose, clear, len(sample), len(options), hint


def clearance(start, end):
    """Nominal camera height along a rate-limited two-joint transit.

    Servo acceleration and contact dynamics are absent here. Keep margin
    around the mount and check actual contacts in the separate KX audit.
    """

    def move(joint, rate, t):
        return start[joint] + max(-rate * t, min(rate * t, end[joint] - start[joint]))

    def height(t):
        shoulder = move("shoulder", 1.8, t)
        roll = shoulder + move("elbow", 2.2, t)
        return 0.27 + 0.4 * math.sin(shoulder) + 0.45 * math.sin(roll)

    duration = max(abs(end[k] - start[k]) / rate for k, rate in (("shoulder", 1.8), ("elbow", 2.2)))
    return min(height(duration * i / 64) for i in range(65))


def inspector(report):
    """Provide the inspection callback used while the grasp is maintained."""

    def inspect(request, carry):
        state, difference = dual_arm.palm(carry)
        if abs(difference) < 0.0038:
            report(dict(event="symmetric", tick=state["tick"], gap_delta_m=difference))
            return 0

        x = state["drives"]["x"]["position"] - 0.4
        z = state["drives"]["z"]["position"]
        estimated = math.atan(difference / 0.08)
        visited, layers = [], {}

        current = {k: state["drives"][k]["angle"] for k in ("shoulder", "elbow")}
        tick = state["tick"]

        def move(target):
            nonlocal tick
            reached = carry(186, **target)
            if any(abs(reached["drives"][j]["angle"] - v) > 0.01 for j, v in target.items()):
                raise RuntimeError("Camera arm stalled")
            current.update({k: reached["drives"][k]["angle"] for k in target})
            tick = reached["tick"]

        def route(target):
            minimum = clearance(current, target)
            if minimum >= 0.16:
                return
            # The shoulder can reach zero before the elbow has straightened.
            # Break that sweep at a raised transit pose, without taking a scan.
            transit = dual_arm.arm(x, 0.585)
            if min(clearance(current, transit), clearance(transit, target)) < 0.16:
                raise RuntimeError("insufficient_camera_clearance")
            report(dict(event="lift_camera", tick=tick, predicted_min_m=minimum, via=transit))
            move(transit)

        def aim(pose):
            target = dual_arm.arm(*pose)
            route(target)
            move(target)
            visited.append(pose)

        def look(after):
            nonlocal tick
            while True:
                coarse = request(op="scan", ray="side", width=64, height=48)
                # Wrist correction advances the clock while the camera stays still.
                tick = coarse["tick"]
                stamp = dict(
                    tick=tick, stage="verify" if after else "estimate", pose=list(visited[-1])
                )
                reason = None
                for scan in (coarse, None):
                    fine = scan is None
                    if fine:
                        report(dict(event="rescan", **stamp, reason=reason))
                        scan = request(op="scan", ray="side", width=128, height=96)
                    try:
                        angle, centre, points = dual_arm.measure(scan)
                    except dual_arm.MissingFace as exc:
                        reason = str(exc)
                        # Magnification cannot recover an entirely hidden face.
                        if not fine and sum(1 for _ in dual_arm.underside(scan)) >= 3:
                            continue
                        break
                    # Before rolling, compare the independent palm range pair
                    # against the face fit. Do not act on unresolved disagreement.
                    delta = abs(angle) if after else abs(angle - estimated)
                    if delta > (0.035 if after else 0.024):
                        reason = "Residual tilt" if after else "Palm and camera estimates disagree"
                        if not fine:
                            continue
                        if delta > 0.035:
                            break
                    report(dict(event="face", **stamp, angle_rad=angle, centre_m=centre, points=points))
                    return angle, centre, points

                scan = coarse
                integrate(layers, scan, z)
                report(dict(event="obscured", **stamp, reason=reason, layers=len(layers)))
                if len(visited) >= MAX_POSES:
                    raise dual_arm.MissingFace("no_clear_view")
                pose, clear, total, choices, hint = propose(layers, scan, visited, estimated, after)
                report(
                    dict(
                        event="viewpoint",
                        tick=scan["tick"],
                        xy_m=list(pose),
                        hint_m=hint,
                        predicted_clear=clear,
                        sampled=total,
                        candidates=choices,
                    )
                )
                aim(pose)

        aim((x, 0.585))
        estimated, _, _ = look(False)
        return dual_arm.correct(
            carry,
            x,
            difference,
            estimated,
            lambda: look(True),
            before_park=lambda: route(dict(shoulder=0, elbow=0)),
        )

    return inspect
