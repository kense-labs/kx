"""A depth, touch and wrist-force policy for KX. No scene or score inputs."""

import json
import math
from statistics import median
import sys


def cloud(state, lane):
    """Transform unlabelled ranges using encoder readings and camera calibration."""
    scan, axes = state["scan"], state["drives"]
    width, height = scan["width"], scan["height"]
    sy = math.tan(scan["fov_y"] / 2)
    cx = axes["x"]["position"] - 0.998
    cy = 1.324 - axes["lower"]["position"]
    cz = axes["z"]["position"]
    pitch = 0.003
    for k, distance in enumerate(scan["distances"]):
        if distance is None:
            continue
        u = sy * scan["aspect"] * ((2 * (k % width) + 1) / width - 1)
        v = sy * ((2 * (k // width) + 1) / height - 1)
        depth = distance / math.hypot(1, u, v)
        x = cx + depth * (u + pitch)
        y = cy - depth * (1 - pitch * u)
        z = cz + depth * v
        if -1.49 < x < -0.51 and abs(z - lane) < 0.307 and 0.273 < y < 0.538:
            yield x, z, y


def outline(points):
    """Convex boundary of the observed footprint, including stepped shoulders."""

    def chain(order):
        edge = []
        for x, z in order:
            while len(edge) > 1:
                a, b = edge[-2]
                c, d = edge[-1]
                if (c - a) * (z - b) > (d - b) * (x - a):
                    break
                edge.pop()
            edge.append((x, z))
        return edge[:-1]

    ordered = sorted((x, z) for x, z, _ in points)
    return chain(ordered) + chain(reversed(ordered))


def locate(points):
    """Orient the jaws across the thinner dimension of a minimum-area box."""
    if len(points) < 42:
        raise RuntimeError("No reliable surface in the pickup area")
    hull = outline(points)
    if len(hull) < 3:
        raise RuntimeError("Degenerate depth image")

    def fit(yaw):
        c, s = math.cos(yaw), math.sin(yaw)
        u = [x * c - z * s for x, z in hull]
        v = [x * s + z * c for x, z in hull]
        length, width = max(u) - min(u), max(v) - min(v)
        a, b = (max(u) + min(u)) / 2, (max(v) + min(v)) / 2
        return length * width, a * c + b * s, b * c - a * s, length, width, yaw

    # Each minimum rectangle has an edge parallel to the convex outline.
    edges = zip(hull, hull[1:] + hull[:1])
    _, x, z, length, width, yaw = min(fit(math.atan2(b - d, c - a)) for (a, b), (c, d) in edges)
    if length < width:
        length, width = width, length
        yaw += math.pi / 2
    yaw = (yaw + math.pi / 2) % math.pi - math.pi / 2
    # Round sections give a noisy long axis, but a rotated square has
    # opposing flats. Gripping its corners lets the part turn and slip.
    compact = length < 1.24 * width or (abs(yaw) >= 1.40 and length < 0.25)
    if compact:
        straight = fit(0)
        if straight[0] > 1.10 * length * width:
            # Choose the nearer of the two orthogonal pairs of faces.
            _, x, z, length, width, yaw = fit((yaw + math.pi / 4) % (math.pi / 2) - math.pi / 4)
        else:
            _, x, z, length, width, yaw = straight
    top = median(sorted(y for _, _, y in points)[-7:])
    if not (
        0.106 < width < 0.28
        and 0.11 < length < 0.46
        and abs(yaw) < 1.40
        and abs(x + 1) < 0.26
        and abs(z) < 0.415
        and 0.37 < top < 0.523
    ):
        raise RuntimeError("Unreachable grasp or inconsistent outline")
    return x, z, yaw, width, top, compact


def sort(request):
    """Tare the wrist, inspect two lanes and sort each load independently."""

    def step(ticks, **targets):
        return request(op="step", ticks=ticks, set=targets)

    def carry(ticks, **targets):
        state = step(ticks, **targets)
        for finger in ("finger1", "finger2"):
            sample = state["touch"][finger]
            if not sample["contact"] or sample["force"] < 2:
                raise RuntimeError(f"Grip lost at {finger} on tick {state['tick']}")
        return state

    def move(state, ticks, **targets):
        # Quintic blend between poses. A full motor-speed jump can disturb
        # the payload more than the friction contacts can resist.
        start = {k: state["drives"][k]["target"] for k in targets}
        step_size = 4 if "yaw" in targets else 12
        for i in range(1, ticks // step_size + 1):
            t = i / (ticks // step_size)
            u = t**3 * (10 - 15 * t + 6 * t * t)
            state = carry(
                step_size, **{k: round(start[k] + u * (v - start[k]), 6) for k, v in targets.items()}
            )
        return carry(70)

    def weigh(sample):
        values = []
        for _ in range(7):
            state = sample(3)
            sensor = state["wrench"]["wrist"]
            if not sensor["valid"] or abs(state["drives"]["lower"]["speed"]) > 0.005:
                raise RuntimeError("Wrist not settled")
            values.append(sensor["force"][1])
        if max(values) - min(values) > 0.5:
            raise RuntimeError("Unstable wrist reading")
        return median(values)

    def clearance():
        # Measure at rest. Heavy loads can slide down between closed fingers.
        samples = []
        for _ in range(12):
            distance = carry(2)["rays"]["gap"]["distance"]
            if distance is not None:
                samples.append(distance)
            if len(samples) == 7:
                break
        if len(samples) < 4 or max(samples) - min(samples) > 0.018:
            raise RuntimeError("Unstable palm clearance")
        return median(samples)

    request()
    step(96)
    tare = weigh(step)
    results = []
    for i, lane in enumerate((-0.32, 0.32)):
        # Scan twice from separated camera poses after the boom settles.
        step(240, x=-0.043, z=lane - 0.017, yaw=0)
        step(126, lower=0.29)
        points = []
        for view in range(2):
            if view:
                step(230, x=0.042, z=lane + 0.017)
            image = request(op="scan", ray="top", width=64, height=48)
            points.extend(cloud(image, lane))
        x, z, yaw, width, top, compact = locate(points)
        above = step(212, x=round(x + 0.4, 5), z=round(z, 5), yaw=round(yaw, 5))
        readings = []
        for _ in range(10):
            gap = above["rays"]["gap"]["distance"]
            if gap is not None:
                readings.append(gap)
            if len(readings) >= 4:
                break
            above = step(1)
        if len(readings) < 3 or abs(0.989 - median(readings) - top) > 0.022:
            raise RuntimeError("Top face could not be verified under the wrist")
        depth = round(min(0.733, 1.28 - top - 0.045), 5)
        step(158, lower=depth)
        closure = round(min(0.15, 0.188 - width / 2 + 0.026), 5)
        pinched = carry(144, jaw1=closure, jaw2=closure)
        # Centre the grip without assuming the width from the camera is exact.
        closed = sum(pinched["drives"][j]["position"] for j in ("jaw1", "jaw2")) / 2
        grip = round(min(0.15, closed + 0.005), 6)
        centred = carry(48, jaw1=grip, jaw2=grip)
        high = move(centred, 288, lower=0)
        load = weigh(carry)
        mass = (load - tare) / 9.81
        # A reading in the dead band cannot reliably select a bin.
        if mass < 0.08 or abs(mass - 1) < 0.02:
            raise RuntimeError("Cannot resolve the weight class")
        zone = -0.32 if mass < 1 else 0.32
        # The quintic peaks at 1.875 times its mean speed. Cap the wrist
        # velocity for heavy loads to avoid unloading a finger mid-turn.
        yaw_rate = 0.23 if mass >= 1.0 else 0.5
        ticks = 4 * math.ceil(1.875 * abs(yaw) * 120 / (4 * yaw_rate))
        # The trays accept any upright heading. Keep a compact part at
        # its grasp angle to avoid twisting it between the fingers.
        forward = move(high, max(444, ticks), yaw=0) if yaw and not compact else high
        across = move(forward, 360 if i else 300, x=(0.92, 1.60)[i], z=zone)
        slipped = clearance() - (median(readings) + 0.29 - depth)
        if not -0.015 <= slipped <= 0.075:
            raise RuntimeError("Unexpected in-hand displacement")
        dock = move(across, 288, lower=round(depth - 0.03 - max(0, slipped), 5))
        released = step(148, jaw1=0, jaw2=0)
        if any(t["contact"] for t in released["touch"].values()):
            raise RuntimeError("Release incomplete")
        step(220, lower=0)
        results.append(
            dict(
                pick_xz=[x, z],
                yaw=yaw,
                width_m=width,
                top_m=top,
                tare_n=tare,
                loaded_n=load,
                estimate_kg=mass,
                dock_tick=dock["tick"],
                slip_m=slipped,
                tray=("light" if mass < 1 else "heavy") + str(i),
            )
        )
    return results


def main():
    def request(**cmd):
        if cmd:
            print(json.dumps(cmd, separators=(",", ":")), flush=True)
        state = json.loads(input())
        if not state["ok"]:
            raise RuntimeError("Invalid simulator response")
        return state

    try:
        sort(request)
    except RuntimeError as err:
        print(err, file=sys.stderr)
    print('{"op":"done"}', flush=True)


if __name__ == "__main__":
    main()
