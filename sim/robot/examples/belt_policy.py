"""Track one coloured parcel with cropped RGB-D scans and time a moving pick-off."""

import argparse
import json
import math
import sys


# Public camera calibration and colour chart. The conveyor drive, scene model,
# object names and scoring data are intentionally unavailable to this process.
EYE_X, EYE_Y, EYE_Z = -0.85, 4.0, 0.10
COLORS = dict(red=0xE6333E, green=0x45CE61, blue=0x365FF6)
POSITIONS = ("leftmost", "middle", "rightmost")
TARGETS = (*COLORS, *POSITIONS)
VIEW = dict(op="scan", ray="eye", width=128, height=96, rgb=True)
SEARCH = [0, 34, 100, 22]
LEAD = 0.26


def locate(scan, color):
    """Recover the centre of a visible, upright parcel from top-face samples."""
    left, top, width, _ = scan.get("crop", [0, 0, scan["width"], scan["height"]])
    sy = math.tan(scan["fov_y"] / 2)
    sx = sy * scan["aspect"]
    points = []
    for i, (c, d) in enumerate(zip(scan["rgb"], scan["distances"])):
        if c != color or d is None:
            continue
        col = left + i % width
        row = top + i // width
        u = ((col + 0.5) * 2 / scan["width"] - 1) * sx
        v = ((row + 0.5) * 2 / scan["height"] - 1) * sy
        axial = d / math.sqrt(1 + u * u + v * v)
        x, y, z = EYE_X + axial * u, EYE_Y - axial, EYE_Z + axial * v
        if 0.51 < y < 0.57 and abs(z) < 0.17:
            points.append((x, col))
    if len(points) < 5:
        return None
    lo, hi = min(points), max(points)
    if not 0.11 < hi[0] - lo[0] < 0.32:
        return None
    return (hi[0] + lo[0]) / 2, (hi[1] + lo[1]) / 2


def resolve(scan, reference):
    """Choose a colour once, before following a moving parcel across the belt."""
    visible = []
    for name, color in COLORS.items():
        point = locate(scan, color)
        if point is None:
            return None
        visible.append((point[0], name))
    visible.sort()
    if any(b[0] - a[0] < 0.3 for a, b in zip(visible, visible[1:])):
        return None
    return visible[POSITIONS.index(reference)][1]


def fit(samples, hz):
    """Least-squares position and speed, ignoring the belt's initial acceleration."""
    recent = [(t, x) for t, x in samples if t >= 24][-6:]
    if len(recent) < 2 or recent[-1][0] - recent[0][0] < 36:
        return None
    mean_t = sum(t for t, _ in recent) / len(recent)
    mean_x = sum(x for _, x in recent) / len(recent)
    slope = sum((t - mean_t) * (x - mean_x) for t, x in recent) / sum(
        (t - mean_t) ** 2 for t, _ in recent
    )
    return mean_x + slope * (recent[-1][0] - mean_t), slope * hz


def sort(request, target, *, estimate_velocity=True):
    if target not in TARGETS:
        raise ValueError("Unknown sort reference")
    reference = target
    state = request()
    hz = state["hz"]
    travel = state["drives"]["push"]["max"]
    samples = []
    crop = None if reference in POSITIONS else SEARCH
    speed = None
    for _ in range(48):
        frame = request(**VIEW, crop=crop) if crop else request(**VIEW)
        tick = frame["tick"]
        if target not in COLORS:
            name = resolve(frame["scan"], reference)
            if name is None:
                if tick >= 24:
                    raise RuntimeError("No unambiguous initial ordering")
                request(op="step", ticks=12)
                continue
            target = name
        found = locate(frame["scan"], COLORS[target])
        if found is None:
            crop = SEARCH
            request(op="step", ticks=12)
            continue
        x, col = found
        samples.append((tick, x))
        # Leave room to the right for up to 0.7 seconds of conveyor motion.
        crop = [min(98, max(0, round(col) - 8)), 34, 30, 22]
        if x > 0.12:
            raise RuntimeError("Parcel already passed the pusher")
        if not estimate_velocity:
            if x >= 0:
                break
            delay = 30 if x < -0.22 else 5
        elif (motion := fit(samples, hz)) is None:
            delay = 30 if tick < 24 else 54
        else:
            current, speed = motion
            if not 0.15 < speed < 1.1:
                raise RuntimeError("Inconsistent conveyor motion")
            remaining = round(hz * (-current / speed - LEAD))
            # A late reacquisition can still identify the right parcel,
            # but the return stroke would now cross the next one's path.
            # Require useful lead time from both the fit and the latest image.
            if remaining < -round(hz * 0.05) or -x / speed < 0.15:
                raise RuntimeError("Missed safe interception window")
            if remaining <= 12:
                if remaining > 0:
                    request(op="step", ticks=remaining)
                break
            delay = min(84, remaining - 8)
        request(op="step", ticks=delay)
    else:
        raise RuntimeError("No reliable target track")

    extended = request(op="step", ticks=62, set={"push": travel})
    request(op="step", ticks=1550, set={"push": 0})
    return dict(
        reference=reference,
        target=target,
        samples=samples,
        speed_mps=speed,
        fire_tick=extended["tick"] - 62,
    )


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("target", choices=TARGETS)
    parser.add_argument(
        "--no-velocity", action="store_true", help="wait until the centre crosses the pusher"
    )
    args = parser.parse_args()

    def request(**cmd):
        if cmd:
            print(json.dumps(cmd), flush=True)
        return json.loads(input())

    try:
        result = sort(request, args.target, estimate_velocity=not args.no_velocity)
    except RuntimeError as exc:
        # A lost track ends a scored episode without a speculative push.
        result = dict(reference=args.target, stop=str(exc))
    print(json.dumps(result), file=sys.stderr)
    print('{"op":"done"}', flush=True)


if __name__ == "__main__":
    main()
