"""Exercise one-frame perception, then score it against a separate KX replay."""

import argparse
import colorsys
import json
from pathlib import Path
import subprocess
import sys
import tempfile

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "examples"))
import arrange_cells
import arrange_hand
import arrange_vision as eye


def recolor(model):
    """Five novel hues with independent brightness and saturation on each plane."""
    names = list(arrange_cells.PADS)
    for body in model["bodies"]:
        pad = body["id"].startswith("pad")
        if not pad and not body["id"].startswith("part"):
            continue
        palette = arrange_cells.PADS if pad else arrange_cells.COLORS
        name = next(k for k, v in palette.items() if v == body["rgb"])
        angle = (names.index(name) * 72 + (-3 if pad else 3)) % 360
        rgb = colorsys.hsv_to_rgb(angle / 360, .62 if pad else .86, .42 if pad else .92)
        body["rgb"] = [round(v * 255) for v in rgb]


def expect_missing(scan):
    try:
        eye.observe(scan)
    except RuntimeError:
        return
    raise AssertionError("underdetermined scan unexpectedly accepted")


def inspect(call):
    """Use only sensor observations to rotate the four parts through the vacant slot."""
    snapshots = []
    for move in range(5):
        arrange_hand.park(call)
        row = call(eye.SCAN)
        assert "bodies" not in row and "goal" not in row and "ids" not in row["scan"]
        scan = row["scan"]
        result = eye.observe(scan)
        if not move:
            expect_missing(dict(scan, rgb=[None] * len(scan["rgb"])))
            expect_missing(dict(scan, distances=scan["distances"][:-1]))
            color = int.from_bytes(bytes(result["pieces"][0]["rgb"]), "big")
            expect_missing(dict(scan, rgb=[None if x == color else x for x in scan["rgb"]]))
        snapshots.append((row["tick"], result))
        if move == 4:
            break
        vacant, = [p for p in result["stations"] if p["piece"] is None]
        obj = next(p for p in result["pieces"] if p["station"] == move)
        arrange_hand.transfer(call, (obj["x"], obj["z"]), (vacant["x"], vacant["z"]))
    return snapshots


def check_snapshot(model, reading, truth, novel):
    pads, parts = reading["stations"], reading["pieces"]
    assert len(pads) == 5 and len(parts) == 4
    assert [p["station"] for p in pads] == list(range(5))
    assert [p["x"] for p in parts] == sorted(p["x"] for p in parts)
    bodies = {b["id"]: b for b in model["bodies"]}
    measured_order = [p["station"] for p in sorted(pads, key=lambda p: p["z"])]
    assert measured_order == sorted(range(5), key=lambda i: truth[f"pad{i}"]["p"][2])
    errors = []
    for kind, found in (("pad", pads), ("part", parts)):
        for idx, item in enumerate(found):
            name, = [k for k, b in bodies.items() if k.startswith(kind) and b["rgb"] == item["rgb"]]
            body = bodies[name]
            position = truth[name]["p"]
            x, y, z = position
            error = max(abs(item["x"] - x), abs(item["z"] - z))
            assert error < .016, (name, error, item, position)
            assert abs(item["top"] - (y + body["half"][1])) < .002
            assert abs(item["length"] - 2 * body["half"][0]) < .032
            assert abs(item["width"] - 2 * body["half"][2]) < .028
            if novel:
                assert item["color"] == "#" + bytes(item["rgb"]).hex()
            else:
                palette = arrange_cells.PADS if kind == "pad" else arrange_cells.COLORS
                assert palette[item["color"]] == item["rgb"]
            if kind == "part":
                pad = item["station"]
                assert f"pad{pad}" in truth[name]["contacts"] and pads[pad]["piece"] == idx
                matches = [p["station"] for p in pads if eye.compatible(item, p)]
                assert matches == [int(model["checkpoints"][int(name[-1])]["contact"][-1])]
            errors.append(error)
    lengths = [round(p["length"], 3) for p in sorted(parts, key=lambda p: p["length"])]
    assert all(abs(x - y) < .032 for x, y in zip(lengths, sorted(arrange_cells.LENGTHS)))
    return max(errors)


def run(kx, seed, novel):
    model = arrange_cells.machine(seed)
    if novel:
        recolor(model)
    with tempfile.TemporaryDirectory() as tmp:
        scene, tape = Path(tmp) / "table.json", Path(tmp) / "actions.jsonl"
        scene.write_text(json.dumps(model))
        cli = [kx, "robot", "run", scene]
        with subprocess.Popen(cli + ["--record", tape, "--sensors-only", "--noise-mm", "2",
                                    "--dropout", ".05", "--seed", str(71 + seed)],
                              stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True) as proc:
            assert json.loads(proc.stdout.readline())["ok"]

            def call(command):
                print(json.dumps(command), file=proc.stdin, flush=True)
                reply = json.loads(proc.stdout.readline())
                assert reply["ok"], reply
                return reply

            try:
                snapshots = inspect(call)
            finally:
                proc.stdin.close()
                proc.wait()
            assert not proc.returncode
        data = subprocess.check_output(cli + ["--script", tape])
    replay = [json.loads(line) for line in data.splitlines() if b'"scan":' in line]
    assert len(replay) == len(snapshots)
    worst = 0
    for (tick, reading), state in zip(snapshots, replay):
        assert state["tick"] == tick
        worst = max(worst, check_snapshot(model, reading, state["bodies"], novel))
    return worst


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("kx", type=Path)
    args = parser.parse_args()
    errors = [run(args.kx.resolve(), seed, bool(seed % 2)) for seed in (0, 1, 4, 7)]
    print(f"20 parked views, 16 transfers, maximum axis error {1000 * max(errors):.2f} mm")
