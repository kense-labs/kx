"""Measure anonymous range-only scans against independent KX scene and replay data."""

import json
import math
from pathlib import Path
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT / "sim/robot/examples"))
import depth_table
import route
import workshop

KX = Path(sys.argv[1] if len(sys.argv) > 1 else "./build/kx").resolve()
SCAN = dict(op="scan", ray="eye", width=128, height=96)
CROP = [52, 31, 24, 34]


def acquire(model, scene, seed, dropout=0.1):
    model.write_text(json.dumps(scene))
    actions = [
        dict(op="step", ticks=72),
        SCAN,
        dict(SCAN, crop=CROP),
        dict(op="step", ticks=88, set={"tap": 0.085}),
        SCAN,
        dict(op="step", ticks=88, set={"tap": 0}),
        SCAN,
    ]
    raw = subprocess.check_output(
        [
            KX, "robot", "run", model, "--sensors-only",
            "--seed", str(seed), "--noise-mm", "5", "--dropout", str(dropout),
        ],
        input=b"".join(json.dumps(x).encode() + b"\n" for x in actions),
        timeout=15,
    )
    rows = list(map(json.loads, raw.splitlines()))
    assert len(rows) == len(actions) + 1 and all(row["ok"] for row in rows)
    scans = [r["scan"] for r in rows if "scan" in r]
    for scan in scans:
        assert not set(scan) - {"ray", "width", "height", "aspect", "fov_y", "distances", "crop"}
    return scans


def must_refuse(fn, scan):
    try:
        fn(scan)
    except RuntimeError:
        return
    raise AssertionError(f"{fn.__name__} accepted inadequate evidence")


def cameras(model):
    errors = dict(marker=[], keys=[], pucks=[], targets=[], post=[])
    for kind in route.TABLES:
        # Include narrow broken rims, square caps and a visible rotary bearing.
        cases = [(3, 0, 0), (12, 1538, 12), (34013, 8013, 14)]
        if kind == "compass":
            cases.extend([(35205, 8205, 1006), (35230, 8230, 1031)])
        for seed, rig, variant in cases:
            scene = workshop.machine(kind, seed, rig=rig, variant=variant)
            frame, crop, lowered, raised = acquire(model, scene, seed)
            mark = depth_table.marker(frame)
            probe = depth_table.marker(lowered)
            back = depth_table.marker(raised)
            assert abs(probe[2] - mark[2] - 0.085) < 0.012
            assert math.dist(mark, back) < 0.021
            keys, pucks, targets, post = depth_table.survey(frame)
            if seed in (35205, 35230):
                # A carriage corner crosses the key plane. Both keys and
                # the extra L-shaped contour must be present in the fixture.
                layer = depth_table.layer(depth_table.points(frame), 0.300)
                assert len(list(depth_table.groups(layer, 10))) == 3
                assert len(keys) == 2
            assert list(pucks.values()) == depth_table.pucks(frame)
            json.dumps([mark, keys, pucks, targets, post], allow_nan=False)
            # Labels, geometry and body origins are consulted only by this scorer.
            truth = {b["id"]: b["pos"][::2] for b in scene["bodies"]}
            errors["marker"].append(math.dist(mark[:2], truth["tip"]))
            errors["post"].append(math.dist(post, truth["post"]))
            for name, measured, labels in (
                ("keys", keys, workshop.KEYS),
                ("pucks", pucks, workshop.PUCKS),
                ("targets", targets, workshop.TARGETS),
            ):
                actual = sorted(truth[k] for k in labels)
                assert len(measured) == len(actual) == 2
                errors[name].extend(math.dist(p, q) for p, q in zip(measured.values(), actual))
            full = depth_table.post_scan(frame)["rgb"]
            partial = depth_table.post_scan(crop)["rgb"]
            x, z, w, h = CROP
            assert sum(partial) >= 10 and set(partial) == {0, 1}
            assert partial == [full[j * 128 + i] for j in range(z, z + h) for i in range(x, x + w)]
            if not variant:
                for b in scene["bodies"]:
                    b["rgb"] = [3, 17, 103]
                assert frame == acquire(model, scene, seed)[0]
    worst = {k: round(max(v) * 1000, 2) for k, v in errors.items()}
    assert max(worst.values()) < 35 and worst["pucks"] < 17, worst
    print("ok five mechanisms, 17 tables, colour-independent depth, maximum error in mm", worst)


def refusals(model):
    scene = workshop.machine("plotter", 7)
    blind = acquire(model, scene, 7, 1)[0]
    assert all(d is None for d in blind["distances"])
    for fn in (depth_table.marker, depth_table.survey, depth_table.pucks):
        must_refuse(fn, blind)
    assert not any(depth_table.post_scan(blind)["rgb"])
    # Leave the full table geometry in place but hide the relief of the
    # two target pads under the deck. Their colour cannot substitute for depth.
    for b in scene["bodies"]:
        if b["id"] in workshop.TARGETS:
            b["pos"][1] = 0.19
    flat = acquire(model, scene, 7)[0]
    must_refuse(depth_table.survey, flat)
    assert len(depth_table.pucks(flat)) == 2
    print("ok no detection under complete dropout or missing target relief")


def occlusion(out):
    # The boom crosses the cap during the second delivery. At least one
    # crop must retain the two visible arcs separated by empty columns.
    task = "把最近的圆片推到最近的目标区，再把最远的圆片推到最远的目标区"
    raw = subprocess.check_output(
        [
            sys.executable, ROOT / "tools/robot_task.py", "plotter", task, "--depth",
            "--seed", "34003", "--rig", "8003", "--variant", "4", "--wiring", "3",
            "--post", "returning", "--kx", KX, "--out", out,
        ],
        timeout=45,
    )
    report = json.loads(raw)
    assert report["passed"] == 4 and report["replay_identical"] and not report["policy_stop"]
    assert report["safety"]["violation_at"] == -1
    checks = {
        e["tick"] for e in map(json.loads, (out / "policy.stderr").read_bytes().splitlines())
        if e["event"] == "inspect"
    }
    split = False
    inspected = set()
    with (out / "observations.jsonl").open("rb") as observed, (out / "audit.jsonl").open("rb") as audit:
        for line, truth in zip(observed, audit):
            row = json.loads(line)
            if "scan" not in row:
                continue
            image = row["scan"]
            assert "rgb" not in image and "ids" not in image and "bodies" not in row
            if "crop" in image:
                mask = depth_table.post_scan(image)["rgb"]
                cols = {k % image["crop"][2] for k, bit in enumerate(mask) if bit}
                if cols and max(cols) - min(cols) + 1 - len(cols) >= 2:
                    split = True
            elif row["tick"] in checks:
                measured = depth_table.pucks(image)
                bodies = json.loads(truth)["bodies"]
                actual = [bodies[k]["p"][::2] for k in workshop.PUCKS]
                assert all(min(math.dist(p, q) for q in measured) < 0.018 for p in actual)
                inspected.add(row["tick"])
    assert split and len(inspected) >= 2 and inspected == checks
    print("ok split post support, two physical deliveries, depth-only inspections and exact replay")


if __name__ == "__main__":
    with tempfile.TemporaryDirectory() as temp:
        root = Path(temp)
        cameras(root / "table.json")
        refusals(root / "table.json")
        occlusion(root / "moving")
