"""Unmarked four-axis stamp and seven-axis overhead inspection arm."""

import argparse
import json
import random
from pathlib import Path

from motion_rigs import box, drum

KINDS = ("stamp", "rail")


def _stamp(rng, body, drive):
    # Shoulder and elbow are horizontal. A moving quill carries a rotary
    # type holder with an offset winding drum and a replaceable rectangular die.
    u, v = rng.uniform(0.55, 0.64), rng.uniform(0.57, 0.66)
    z = 0.15 - v
    body(
        "bed",
        [0, 0, 0],
        [
            box(-0.18, 0.06, -0.06, 0.89, 0.06, 0.81),
            box(-u, 0.158, z, 0.225, 0.038, 0.195),
            drum(-u, 0.252, z, 0.171, 0.112),
            drum(-u, 0.76, z, 0.099, 0.904),
            drum(-u, 1.227, z, 0.146, 0.062),
            *[
                drum(-u + x, 0.222, z + w, 0.026, 0.052)
                for x in (-0.176, 0.176)
                for w in (-0.143, 0.143)
            ],
        ],
    )
    body(
        "feed",
        [0, 0, 0],
        [
            box(0, 0.193, 0.15, 0.51, 0.073, 0.367),
            box(0, 0.289, 0.15, 0.49, 0.023, 0.32),
            *[drum(x, 0.233, 0.15, 0.096, 0.66, "z") for x in (-0.612, 0.612)],
            *[drum(x, 0.233, w, 0.061, 0.064, "z") for x in (-0.612, 0.612) for w in (-0.214, 0.514)],
            *[box(x, 0.173, w, 0.054, 0.053, 0.035) for x in (-0.612, 0.612) for w in (-0.214, 0.514)],
        ],
    )
    shoulder = [-u, 1.326, z]
    elbow = [0, 1.474, z]
    quill = [0, 0.954, 0.15]
    head = [0, 0.717, 0.15]
    body(
        "arm",
        shoulder,
        [
            drum(0, 0, 0, 0.124, 0.136),
            box(0.5 * u, 0, 0, 0.5 * u - 0.07, 0.057, 0.091),
            box(0.5 * u, 0.079, 0, 0.5 * u - 0.105, 0.022, 0.05),
            drum(u, 0, 0, 0.119, 0.136),
            drum(u, 0.086, 0, 0.084, 0.046),
        ],
        110,
    )
    drive("hinge", "bed", "arm", shoulder, 1, 0.44, 1.8, 100)
    body(
        "elbow",
        elbow,
        [
            drum(0, 0, 0, 0.115, 0.125),
            drum(0, 0.094, 0, 0.085, 0.063),
            box(0, 0, v * 0.5, 0.083, 0.053, v * 0.5 - 0.064),
            *[box(s * 0.055, 0.075, v * 0.5, 0.021, 0.022, v * 0.5 - 0.114) for s in (-1, 1)],
            drum(0, 0, v, 0.115, 0.2),
            drum(0, -0.151, v, 0.084, 0.102),
        ],
        90,
    )
    drive("hinge", "arm", "elbow", elbow, 1, 0.55, 2.1, 75)
    body(
        "quill",
        quill,
        [
            drum(0, 0.362, 0, 0.052, 1.034),
            drum(0, 0.903, 0, 0.074, 0.05),
            drum(0, -0.093, 0, 0.104, 0.104),
            drum(0, -0.169, 0, 0.081, 0.048),
        ],
        130,
    )
    drive("slide", "elbow", "quill", quill, 1, 0.17, 0.85, 430)
    width, depth = rng.uniform(0.165, 0.204), rng.uniform(0.087, 0.116)
    spool = rng.uniform(0.067, 0.087)
    sign = rng.choice((-1, 1))
    body(
        "tool",
        head,
        [
            drum(0, 0.014, 0, 0.084, 0.061),
            box(0, -0.043, 0, width, 0.034, depth),
            *[box(s * (width - 0.028), -0.119, 0, 0.028, 0.042, depth - 0.011) for s in (-1, 1)],
            box(0, -0.188, 0, width, 0.027, depth),
            box(-sign * 0.019, -0.237, 0, width - 0.022, 0.022, depth - 0.012),
            drum(sign * (width + 0.064), -0.106, 0, spool, 0.242, "z"),
            *[
                drum(sign * (width + 0.064), -0.106, s * 0.145, spool + 0.019, 0.048, "z")
                for s in (-1, 1)
            ],
            box(sign * (width + 0.03), -0.035, 0, 0.046, 0.021, 0.04),
        ],
        82,
    )
    drive("hinge", "quill", "tool", head, 1, 0.91, 2.6, 35)
    return [0, 0.70, 0.15], [[0.15, 0.16, 1.64], [1.53, 0.51, 0.62], [-1.11, 1.21, 0.89]]


def _rail(rng, body, drive):
    # A trolley supports an inverted six-revolute arm. The offset stereo
    # inspection head has two different lens barrels and a ribbed heatsink.
    height, reach = rng.uniform(0.584, 0.676), rng.uniform(0.535, 0.625)
    z = -0.575
    body(
        "bed",
        [0, 0, 0],
        [
            *[box(x, 0.082, z, 0.186, 0.082, 0.405) for x in (-1.04, 1.04)],
            *[box(x, 1.18, z, 0.082, 1.016, 0.105) for x in (-1.04, 1.04)],
            *[box(x, 2.184, z, 0.133, 0.061, 0.141) for x in (-1.04, 1.04)],
            box(0, 2.288, z, 1.19, 0.107, 0.148),
            *[box(0, 2.151, z + s * 0.097, 1.115, 0.03, 0.034) for s in (-1, 1)],
            *[box(x, 2.119, z, 0.053, 0.062, 0.164) for x in (-0.835, 0.835)],
        ],
    )
    trolley = [0, 2.07, z]
    shoulder = [0, 1.805, z]
    elbow = [0, 1.805 - height, z]
    roll = [0, elbow[1], z + reach]
    pan = [0, elbow[1], roll[2] + 0.17]
    pitch = [0, elbow[1], pan[2] + 0.17]
    tip = [0, elbow[1], pitch[2] + 0.153]
    body(
        "car",
        trolley,
        [
            box(0, 0, 0, 0.223, 0.05, 0.154),
            *[box(x, 0.065, 0, 0.042, 0.059, 0.167) for x in (-0.165, 0.165)],
            drum(0, -0.081, 0, 0.155, 0.062),
        ],
        125,
    )
    drive("slide", "bed", "car", trolley, 0, 0.345, 1.12, 780)
    body(
        "turn",
        shoulder,
        [
            drum(0, 0.12, 0, 0.145, 0.065),
            *[box(x, 0.051, 0, 0.035, 0.054, 0.081) for x in (-0.114, 0.114)],
            *[drum(x, 0, 0, 0.094, 0.07, "x") for x in (-0.114, 0.114)],
        ],
        148,
    )
    drive("hinge", "car", "turn", shoulder, 1, 0.47, 2, 132)
    body(
        "boom",
        shoulder,
        [
            drum(0, 0, 0, 0.079, 0.157, "x"),
            *[drum(x, 0, 0, 0.068, 0.043, "x") for x in (-0.17, 0.17)],
            box(0, -height / 2, 0, 0.072, height / 2 - 0.043, 0.085),
            *[box(x, -height / 2, 0, 0.022, height / 2 - 0.135, 0.049) for x in (-0.094, 0.094)],
            drum(0, -height, 0, 0.091, 0.167, "x"),
        ],
        96,
    )
    drive("hinge", "turn", "boom", shoulder, 0, 0.42, 1.85, 165)
    body(
        "reach",
        elbow,
        [
            *[drum(x, 0, 0, 0.096, 0.063, "x") for x in (-0.118, 0.118)],
            *[box(x, 0, 0.087, 0.031, 0.063, 0.087) for x in (-0.118, 0.118)],
            box(0, 0, reach * 0.5, 0.09, 0.077, reach * 0.5 - 0.117),
            drum(0, 0, reach - 0.065, 0.096, 0.13, "z"),
        ],
        95,
    )
    drive("hinge", "boom", "reach", elbow, 0, 0.5, 2.1, 106)
    body(
        "spindle",
        roll,
        [
            drum(0, 0, 0.041, 0.093, 0.082, "z"),
            *[box(0, y, 0.122, 0.05, 0.028, 0.055) for y in (-0.076, 0.076)],
            *[drum(0, y, 0.17, 0.06, 0.056) for y in (-0.076, 0.076)],
        ],
        160,
    )
    drive("hinge", "reach", "spindle", roll, 2, 0.81, 2.45, 55)
    body(
        "pan",
        pan,
        [
            drum(0, 0, 0, 0.062, 0.093),
            box(0, 0, 0.092, 0.055, 0.045, 0.058),
            *[drum(x, 0, 0.17, 0.062, 0.046, "x") for x in (-0.085, 0.085)],
            *[box(x, 0, 0.126, 0.023, 0.042, 0.049) for x in (-0.085, 0.085)],
        ],
        167,
    )
    drive("hinge", "spindle", "pan", pan, 1, 0.64, 2.35, 46)
    sign = rng.choice((-1, 1))
    span = rng.uniform(0.168, 0.194)
    lens = rng.uniform(0.064, 0.082)
    body(
        "tool",
        tip,
        [
            drum(0, 0, -0.153, 0.058, 0.123, "x"),
            box(0, 0, -0.093, 0.049, 0.042, 0.058),
            box(0, 0, 0, span, 0.093, 0.058),
            drum(sign * 0.091, 0, 0.126, lens, 0.136, "z"),
            drum(sign * 0.091, 0, 0.216, lens + 0.01, 0.045, "z"),
            drum(-sign * 0.09, 0.028, 0.105, 0.053, 0.094, "z"),
            box(-sign * 0.075, -0.061, 0.096, 0.064, 0.03, 0.038),
            box(-sign * 0.058, 0.127, 0, 0.103, 0.034, 0.055),
            *[box(sign * 0.094, y, -0.082, 0.075, 0.021, 0.024) for y in (-0.067, 0, 0.067)],
        ],
        70,
    )
    drive("hinge", "pan", "tool", pitch, 0, 0.78, 2.4, 32)
    return tip, [[0.115, 0.296, 1.65], [1.525, -0.285, 0.82], [-1.167, 0.971, 0.872]]


def _build(kind, seed):
    if kind not in KINDS or type(seed) is not int or not 0 <= seed < 2**31:
        raise ValueError("Expected stamp or rail and integer seed in 0..2147483647")
    rng = random.Random(seed ^ (0x823A if kind == "stamp" else 0x978D))
    bodies, drives = [], []

    def body(name, pos, shapes, density=None):
        b = {"id": name, "pos": pos, "rgb": [158, 158, 158], "shapes": shapes}
        if density:
            b.update(dynamic=True, density=density)
        bodies.append(b)

    def drive(kind, a, b, anchor, axis, limit, rate, effort):
        drives.append(
            {
                "type": kind,
                "a": a,
                "b": b,
                "anchor": anchor,
                "axis": [int(i == axis) for i in range(3)],
                "low": -limit,
                "high": limit,
                "rate": rate,
                "effort": effort,
                "constraint_hz": 285,
            }
        )

    center, views = (_stamp if kind == "stamp" else _rail)(rng, body, drive)
    order = list(range(len(drives)))
    rng.shuffle(order)
    for d, i in zip(drives, order):
        d["id"] = f"m{i}"
        sign = rng.choice((-1, 1))
        d["axis"] = [v * sign for v in d["axis"]]
    rng.shuffle(views)
    rays = [
        {
            "id": f"v{i}",
            "link": "bed",
            "start": [a + b for a, b in zip(center, v)],
            "axis": [-x for x in v],
            "range": 4,
        }
        for i, v in enumerate(views)
    ]
    scene = {
        "version": 1,
        "name": "station",
        "gravity": -9.81,
        "substeps": 12,
        "eye": [2.4, 2.15, 3.1],
        "look": [-0.1, 1.09, 0],
        "bodies": bodies,
        "drives": sorted(drives, key=lambda d: d["id"]),
        "rays": rays,
    }
    return scene, drives, rng


def machine(kind, seed=0):
    return _build(kind, seed)[0]


def steps(kind, seed=0, variant=0):
    if type(variant) is not int or variant not in (0, 1):
        raise ValueError("Expected variant 0 or 1")
    _, drives, rng = _build(kind, seed)
    if kind == "stamp":
        goals = [
            [0.146, -0.045, 0.069, 0.256],
            [-0.155, 0.059, -0.083, -0.243],
            [0.081, 0.16, -0.052, -0.088],
            [-0.095, -0.149, 0.045, 0.13],
        ]
    else:
        goals = [
            [0.121, 0.051, 0.116, -0.069, 0.205, -0.149, 0.143],
            [-0.128, -0.031, -0.085, 0.122, -0.196, 0.103, -0.176],
            [0.082, -0.132, -0.112, 0.045, -0.117, -0.156, 0.197],
            [-0.087, 0.142, 0.092, -0.12, 0.143, 0.121, -0.204],
        ]
    factors = [rng.uniform(0.88, 1.1) for _ in drives]
    flip = rng.choice((-1, 1))
    settings = [
        {d["id"]: flip * q * f * sum(d["axis"]) for d, q, f in zip(drives, goal, factors)}
        for goal in goals
    ]
    return [
        {"op": "step", "ticks": 360, "set": settings[i].copy()}
        for i in ((2, 3, 0) if variant else (0, 1, 0))
    ]


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("kind", choices=KINDS)
    p.add_argument("--seed", type=int, default=0)
    p.add_argument("--variant", type=int, choices=(0, 1), default=0)
    p.add_argument("--out", type=Path, required=True)
    args = p.parse_args()
    try:
        scene = machine(args.kind, args.seed)
        moves = steps(args.kind, args.seed, args.variant)
        args.out.mkdir(parents=True, exist_ok=False)
        (args.out / "model.json").write_text(json.dumps(scene, indent=2, allow_nan=False) + "\n")
        (args.out / "show.jsonl").write_text(
            "".join(json.dumps(x, allow_nan=False) + "\n" for x in moves)
        )
    except (ValueError, OSError) as exc:
        p.error(str(exc))


if __name__ == "__main__":
    main()
