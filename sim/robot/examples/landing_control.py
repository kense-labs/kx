"""Use wrist depth and lift effort to transfer a part to a receiving surface."""

import math
from statistics import median

# KX handling cells share the same palm ray origin, wrist optics and lift.
# Dimensions are calibrated in metres at zero stroke. The yaw gripper carries
# a flat part and the tilt gripper holds a tall part upright after rotation.
PALM_Y = 1.28
EYE_Y = 1.324
APPROACH = 0.016
MAX_OVERTRAVEL = 0.010
PROBE_STEP = 0.0003


def surface(frame):
    """Back-project a patch beside the held part in a downward 64 by 48 view."""
    scan = frame["scan"]
    if (scan["width"], scan["height"], len(scan["distances"])) != (64, 48, 3072):
        raise RuntimeError("invalid_tray_view")
    scale = math.tan(scan["fov_y"] * 0.5)
    origin = EYE_Y - frame["drives"]["lower"]["position"]
    pitch = 0.003 if "yaw" in frame["drives"] else 0.0025
    points = []
    for j in range(13, 35):
        v = scale * (1 - (2 * j + 1) / 48)
        for i in range(40, 56):
            d = scan["distances"][64 * j + i]
            if d is None or d <= 0:
                continue
            u = scale * scan["aspect"] * ((2 * i + 1) / 64 - 1)
            y = origin - d * (1 - pitch * u) / math.hypot(1, u, v)
            if 0.145 <= y <= 0.365:
                points.append((i, j, y))
    if not points:
        raise RuntimeError("no_receiving_surface")
    height = median(y for _, _, y in points)
    hits = [0] * 4
    for i, j, y in points:
        if abs(y - height) <= 0.006:
            hits[(i >= 48) + 2 * (j >= 24)] += 1
    # Reject a thin edge, a small patch, and images with a blind quadrant.
    if min(hits) < 40 or sum(hits) < 230:
        raise RuntimeError("uncertain_receiving_surface")
    return height, sum(hits)


def approach(request, carry, report):
    carry(56)
    gaps = [carry(3)["rays"]["gap"]["distance"] for _ in range(7)]
    gaps = [g for g in gaps if g is not None]
    if len(gaps) < 4 or max(gaps) - min(gaps) > 0.01:
        raise RuntimeError("uncertain_palm_gap")
    frame = request(op="scan", ray="top", width=64, height=48)
    height, hits = surface(frame)
    thickness = 0.20 if "yaw" in frame["drives"] else 0.42
    gap = median(gaps)
    estimate = PALM_Y - gap - thickness - height
    axis = frame["drives"]["lower"]
    report(
        dict(
            event="tray",
            tick=frame["tick"],
            height_m=height,
            pixels=hits,
            gap_m=gap,
            expected_m=estimate,
        )
    )
    start = round(estimate - APPROACH, 6)
    if not axis["min"] < start < estimate + MAX_OVERTRAVEL < axis["max"]:
        raise RuntimeError("surface_out_of_reach")
    carry(230, lower=start)
    return start, estimate


def transfer(carry, start, estimate, loaded, weight):
    """Probe in 0.3 mm steps, then check load transfer at rest with the jaws on."""
    target = start
    while target + PROBE_STEP < estimate + MAX_OVERTRAVEL:
        target = round(target + PROBE_STEP, 6)
        axis = carry(3, lower=target)["drives"]["lower"]
        if abs(target - axis["position"]) > 0.002:
            raise RuntimeError("lift_stalled")
        if axis["force"] - loaded < 0.45 * weight:
            continue
        if abs(axis["position"] - estimate) > MAX_OVERTRAVEL:
            raise RuntimeError("early_resistance")
        # Arrest the moving setpoint. A momentary rise in force from a
        # decelerating motor cannot establish support on its own.
        target = round(axis["position"] + 0.00004, 6)
        for _ in range(10):
            if abs(target - estimate) > MAX_OVERTRAVEL:
                raise RuntimeError("no_load_transfer")
            carry(18, lower=target)
            steady = [carry(3)["drives"]["lower"] for _ in range(3)]
            relief = [s["force"] - loaded for s in steady]
            if max(relief) > 3 * weight:
                raise RuntimeError("excessive_resistance")
            if all(0.78 * weight <= f <= 1.3 * weight for f in relief) and all(
                abs(s["speed"]) < 0.001 for s in steady
            ):
                return target, min(relief)
            # Trim the stroke with an approximate 14.5 kN/m contact stiffness.
            correction = max(-0.00016, min(0.0002, (weight - median(relief)) / 14500))
            target = round(target + correction, 6)
        raise RuntimeError("unstable_support")
    raise RuntimeError("no_load_transfer")


class Placement:
    """Share the bottom-face check and release decision within one attempt."""

    def __init__(self, report):
        self.report = report
        self.residual = None

    def observe(self, event):
        if event["event"] == "face" and event["stage"] == "verify":
            self.residual = event["angle_rad"]
        self.report(event)

    @staticmethod
    def turn(carry, yaw):
        # Short corrections finish quickly. For longer turns, interpolate
        # the setpoint with zero endpoint slopes. The peak slope is 1.5
        # times the average. Limit it to 0.8 rad/s at 120 Hz.
        if abs(yaw) <= 0.3:
            carry(210, yaw=0)
            return
        steps = math.ceil(abs(yaw) * 1.5 * 120 / (4 * 0.8))
        for i in range(1, steps):
            t = i / steps
            carry(4, yaw=round(yaw * (1 - t) ** 2 * (1 + 2 * t), 6))
        carry(110, yaw=0)

    def __call__(self, request, carry, home):
        report = self.report
        start, estimate = approach(request, carry, report)
        # Down is positive. Subtract the suspended reading from the empty
        # one to cancel the mass of the carriage and the fingers.
        empty = home["drives"]["lower"]["force"]
        samples = [carry(4)["drives"]["lower"] for _ in range(5)]
        loaded = median(x["force"] for x in samples)
        weight = empty - loaded
        if not 2 < weight < 15 or any(abs(x["speed"]) > 0.001 for x in samples):
            raise RuntimeError("uncertain_payload")
        report(
            dict(
                event="load",
                tick=request()["tick"],
                empty_n=empty,
                loaded_n=loaded,
                weight_n=weight,
            )
        )
        target, relief = transfer(carry, start, estimate, loaded, weight)
        report(dict(event="support", tick=request()["tick"], stroke_m=target, offload_n=relief))
        # Reduce squeeze while holding the same target. Restore the normal
        # actuator limit for the opening stroke.
        # On a 0.20 m footprint, a 0.005 rad residual gives about 1 mm
        # of edge height difference. Keep light friction until the far
        # edge settles if that is possible or no verification was made.
        stages = [(9, 8), (3, 8)]
        if "tilt" in home["drives"] and (self.residual is None or abs(self.residual) >= 0.005):
            stages.append((0.6, 16))
        stages.append((0.3, 8))
        for limit, ticks in stages:
            request(op="step", ticks=ticks, effort=dict(jaw1=limit, jaw2=limit))
        return request(
            op="step", ticks=130, set=dict(jaw1=0, jaw2=0), effort=dict(jaw1=22, jaw2=22)
        )
