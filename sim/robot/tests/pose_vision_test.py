"""Test RGB-D bead localization against ray intersections and an independent KX audit."""

import argparse
import json
import math
import random
import subprocess
import sys
import tempfile
from collections import Counter
from pathlib import Path
from statistics import median

ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT / "sim/robot/examples"))
import pose_rig
import pose_vision

BEADS = (
    (0x000000, (0.02, 0.25, 2.74), 0.060),
    (0xEFEFEF, (0.22, -0.18, 1.10), 0.115),
    (0x798123, (-0.46, -0.14, 1.75), 0.073),
)


def synthetic(beads, seed=None):
    """Independent ideal pinhole rendering with a wall, a cylinder and optional missing rays."""
    rng = random.Random(seed)
    colors, distances = [], []
    for i in range(128 * 96):
        u = 1.6 * math.tan(0.48) * ((2 * (i % 128) + 1) / 128 - 1)
        v = math.tan(0.48) * ((2 * (i // 128) + 1) / 96 - 1)
        a = 1 + u * u + v * v
        depth, color = 3.05, 0x112277
        # A vertical cylinder can give a circular outline in horizontal sections.
        delta = 0.084**2 * (1 + u * u) - (0.76 - u * 1.82) ** 2
        if delta > 0 and abs(v) < 0.10:
            depth, color = (0.76 * u + 1.82 - math.sqrt(delta)) / (1 + u * u), 0x262626
        for c, (x, y, z), radius in beads:
            b = x * u + y * v + z
            discr = b * b - a * (x * x + y * y + z * z - radius * radius)
            if discr > 0:
                t = (b - math.sqrt(discr)) / a
                if t < depth:
                    depth, color = t, c
        distance = math.sqrt(a) * depth
        if seed is not None:
            distance += rng.uniform(-0.002, 0.002)
            if rng.random() < 0.05:
                distance = color = None
        colors.append(color)
        distances.append(distance)
    return {
        "width": 128,
        "height": 96,
        "ray": "test",
        "aspect": 1.6,
        "fov_y": 0.96,
        "distances": distances,
        "rgb": colors,
    }


def reject(fn, *args):
    try:
        fn(*args)
    except ValueError:
        return
    raise AssertionError("Expected invalid or ambiguous calibration to fail")


def analytical():
    views = {str(i): synthetic([bead]) for i, bead in enumerate(BEADS)}
    radii = pose_vision.identify(views)
    assert len(radii) == 3
    for c, _, r in BEADS:
        assert abs(radii[c] - r) < 1e-8
    blank = synthetic([])
    full = synthetic(BEADS)
    assert pose_vision.identify({"a": blank, "b": blank, "c": full}) == radii
    assert pose_vision.observe(blank, radii) == {}
    plane = dict(blank, rgb=[BEADS[0][0] if c == 0x112277 else BEADS[1][0] for c in blank["rgb"]])
    assert pose_vision.observe(plane, radii) == {}
    reject(pose_vision.identify, dict(views, **{"0": blank}))
    reject(
        pose_vision.identify, {"a": blank, "b": full, "c": synthetic([(0xFF0000, (0, 0, 1.2), 0.08)])}
    )
    reject(pose_vision.identify, {"a": blank, "b": full, "c": synthetic([(0, (0, 0, 1.2), 0.08)])})
    for bad in (
        dict(full, crop=[0, 0, 129, 96]),
        dict(full, crop=[True, 0, 128, 96]),
        dict(full, rgb=[]),
        dict(full, distances=[]),
        dict(full, aspect=1.0),
    ):
        reject(pose_vision.observe, bad, radii)
    for seed in range(8):
        scan = synthetic(BEADS, seed)
        points = pose_vision.observe(scan, radii)
        assert len(points) == 3
        for c, p, _ in BEADS:
            assert math.dist(points[c], p) < 0.003
    # A color trace with too little support is not a center.
    weak = dict(full, rgb=[None] * 12288, distances=[None] * 12288)
    for k in [i for i, c in enumerate(full["rgb"]) if c == BEADS[1][0]][:6]:
        for channel in ("distances", "rgb"):
            weak[channel][k] = full[channel][k]
    assert pose_vision.observe(weak, radii) == {}


def project(row, body):
    scan = row["scan"]
    p = [a - b for a, b in zip(row["bodies"][body]["p"], scan["eye"])]
    f, u = scan["forward"], scan["up"]
    right = [f[i - 2] * u[i - 1] - f[i - 1] * u[i - 2] for i in range(3)]
    down = [-a for a in u]
    return tuple(sum(x * y for x, y in zip(p, axis)) for axis in (right, down, f))


def trial(kx, path, seed):
    scene = pose_rig.machine(seed)
    path.write_text(json.dumps(scene))
    scans = [{"op": "scan", "ray": f"v{i}", "width": 128, "height": 96, "rgb": True} for i in range(3)]
    actions = [
        *scans,
        dict(scans[0], crop=[32, 20, 64, 56]),
        {"op": "step", "set": pose_rig.angles(seed), "ticks": 170},
        *scans,
    ]
    script = "".join(json.dumps(a) + "\n" for a in actions).encode()

    def run(*flags):
        raw = subprocess.check_output([kx, "robot", "run", path, *flags], input=script, timeout=15)
        rows = list(map(json.loads, raw.splitlines()))
        assert len(rows) == len(actions) + 1
        return [r for r in rows if "scan" in r]

    # Identify colors and reconstruct centers before reading any full-state data.
    clean = run("--sensors-only")
    live = run("--sensors-only", "--seed", str(seed), "--noise-mm", "2", "--dropout", "0.05")
    assert all(not {"eye", "ids", "labels", "forward", "up"} & r["scan"].keys() for r in clean + live)
    radii = pose_vision.identify({r["scan"]["ray"]: r["scan"] for r in clean[-3:]})
    detected = [pose_vision.observe(r["scan"], radii) for r in live]
    assert detected[3] == detected[0]
    if seed == 0:
        assert all(len(view) == 2 for view in detected[:3])
    assert (
        pose_vision.observe(dict(live[0]["scan"], eye=[3.0, 4.0, 5.0], ids=[], labels=[]), radii)
        == detected[0]
    )
    for group in (detected[:3], detected[-3:]):
        assert set().union(*group) == radii.keys()
    audit = run()
    beads = {
        int.from_bytes(bytes(b["rgb"]), "big"): b for b in scene["bodies"] if b["id"].startswith("bead")
    }
    assert beads.keys() == radii.keys()
    assert all(abs(radii[c] - b["radius"]) < 0.0001 for c, b in beads.items())
    errors = []
    for i, (points, frame) in enumerate(zip(detected, audit)):
        if i == 3:
            continue
        for color, actual in points.items():
            error = math.dist(actual, project(frame, beads[color]["id"]))
            assert error < 0.003, (seed, i, error)
            errors.append(error)
    return errors, Counter(len(p) for i, p in enumerate(detected) if i != 3)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("kx", type=Path, nargs="?", default=ROOT / "build/kx")
    parser.add_argument("--seeds", type=int, default=8)
    args = parser.parse_args()
    if not 1 <= args.seeds <= 4096:
        parser.error("expected 1 to 4096 seeds")
    analytical()
    errors = []
    seen = Counter()
    with tempfile.TemporaryDirectory() as tmp:
        for seed in range(args.seeds):
            sample, counts = trial(args.kx, Path(tmp) / "machine.json", seed)
            errors.extend(sample)
            seen.update(counts)
    print(
        json.dumps(
            {
                "images_by_visible_count": seen,
                "centers": len(errors),
                "median_mm": median(errors) * 1000,
                "max_mm": max(errors) * 1000,
            }
        )
    )


if __name__ == "__main__":
    main()
