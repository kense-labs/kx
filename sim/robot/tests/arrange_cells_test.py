"""Exercise the KX station geometry with an analytic, non-visual witness."""

import argparse
from itertools import combinations, permutations
import json
import math
from pathlib import Path
import random
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT/"sim/robot/examples"))
import arrange_cells as cells
import arrange_hand as hand
from sensor_session import evaluate, run_policy


def witness(call, scene, *, check_camera=False, error=0, seed=0):
    """Use ground-truth geometry only for the test plan. Motions use sensor feedback."""
    pads = {b["id"]: b["pos"][::2] for b in scene["bodies"]}
    targets = [int(c["contact"][3:]) for c in scene["checkpoints"]]
    rng = random.Random(seed)

    def centre(station):
        return tuple(v+rng.uniform(-error, error) for v in pads[f"pad{station}"])

    positions = list(range(4))
    empty = 4
    hand.park(call)
    if check_camera:
        visible(call)
    moves = []
    while positions != targets:
        i = targets.index(empty) if empty in targets else next(
            j for j in range(4) if positions[j] != targets[j])
        src = positions[i]
        hand.transfer(call, centre(src), centre(empty))
        positions[i], empty = empty, src
        moves.append([i, src, positions[i]])
        assert len(moves) <= 6
    hand.park(call)
    return moves


def visible(call):
    image = call(dict(op="scan", ray="cam", width=128, height=96, rgb=True))["scan"]
    assert image["width"] == 128 and image["height"] == 96
    for rgb in (*cells.COLORS.values(), *cells.PADS.values()):
        assert image["rgb"].count(int.from_bytes(bytes(rgb), "big")) >= 32


def instrument(scene):
    """Check unintended impacts to both fingers or any workpiece at every tick."""
    links = [b["id"] for b in scene["bodies"]]
    guarded = []
    for a, b in combinations(links, 2):
        pair = {a, b}
        if not any(n.startswith(("part", "finger")) for n in pair):
            continue
        if any(pair == {d["a"], d["b"]} for d in scene["drives"]):
            continue
        if any(n.startswith("part") for n in pair) and any(
                n.startswith(("pad", "finger")) for n in pair):
            continue
        guarded.append([a, b])
    assert len(guarded) <= 128
    scene["avoid_pairs"] = guarded[:64]
    scene["touch_pairs"] = guarded[64:]


def trial(kx, folder, seed, targets, error=0, index=0):
    scene = cells.machine(seed, targets)
    assert scene == cells.machine(seed, targets)
    bodies = {b["id"]: b for b in scene["bodies"]}
    pads = [bodies[f"pad{i}"] for i in range(5)]
    assert all(q["pos"][0] - p["pos"][0] > .516 for p, q in zip(pads, pads[1:]))
    assert min(abs(p["pos"][2]-q["pos"][2]) for p, q in combinations(pads, 2)) >= .012
    if targets is None:
        for i, stage in enumerate(scene["checkpoints"]):
            rgb = bodies[f"part{i}"]["rgb"]
            name = next(k for k, v in cells.COLORS.items() if v == rgb)
            assert bodies[stage["contact"]]["rgb"] == cells.PADS[name]
    else:
        assert [s["contact"] for s in scene["checkpoints"]] == [f"pad{i}" for i in targets]
    instrument(scene)

    def perform(request):
        request()
        return witness(lambda cmd: request(**cmd), scene, check_camera=True, error=error, seed=index)

    moves, rows = evaluate(kx, folder, scene, perform, seed, 2, .05, False)
    last = rows[-1]
    assert last["passed"] == 4 and last["goal"]["held"] >= 60
    assert last["safety"]["violation_at"] == -1 and all(
        q["first_at"] == -1 for q in last["touch_pairs"])
    errors = []
    for stage in scene["checkpoints"]:
        body = last["bodies"][stage["link"]]
        assert body["contacts"] == [stage["contact"]]
        errors.append(math.dist(body["p"], stage["point"]))
    assert max(errors) <= .04
    return len(moves), last["tick"], max(errors)


def invalidated(kx, folder):
    """Moving an earlier piece after completion must invalidate the final hold."""
    scene = cells.machine(0, [0, 1, 2, 3])
    model = folder/"model.json"
    model.write_text(json.dumps(scene))
    pads = {b["id"]: b["pos"][::2] for b in scene["bodies"]}

    def displace(request):
        request()
        def call(cmd):
            return request(**cmd)

        hand.park(call)
        hand.transfer(call, pads["pad0"], pads["pad4"])

    cli = [kx, "robot", "run", model]
    run_policy([*cli, "--sensors-only"], folder, displace)
    run = subprocess.run([*cli, "--script", folder/"actions.jsonl", "--require-held"],
                         text=True, capture_output=True, timeout=15)
    rows = list(map(json.loads, run.stdout.splitlines()))
    assert run.returncode == 3 and rows[2]["goal"]["held"] >= 60
    last = rows[-1]
    assert last["goal"]["held"] == 0 and last["goal"]["distance"] < .01
    assert last["bodies"]["part0"]["contacts"] == ["pad4"]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("kx", nargs="?", type=Path, default=ROOT/"build/kx")
    parser.add_argument("--all", action="store_true", help="Exercise all 120 distinct assignments")
    parser.add_argument("--error-mm", type=float, default=0, help="Uniform X/Z error on source and destination")
    args = parser.parse_args()
    if not 0 <= args.error_mm <= 30:
        parser.error("expected 0..30 mm")
    base = ROOT/"build/arrange/layout"
    base.mkdir(parents=True, exist_ok=True)
    for bad in ([1, 2, 0], [0, 1, 2, 5], [False, 2, 1, 3], [0, 1, 2, 0]):
        try:
            cells.machine(0, bad)
        except ValueError:
            continue
        raise AssertionError(f"accepted invalid assignment {bad}")
    tasks = permutations(range(5), 4) if args.all else [
        [1, 0, 3, 2], [2, 3, 1, 0], [4, 0, 1, 2], [0, 1, 2, 3], None,
    ]
    results = []
    with tempfile.TemporaryDirectory(dir=base) as tmp:
        invalidated(args.kx, Path(tmp))
        for i, targets in enumerate(tasks):
            with tempfile.TemporaryDirectory(dir=tmp) as work:
                results.append(trial(args.kx, Path(work), i%16, targets, args.error_mm/1000, i))
    moves, ticks, errors = zip(*results)
    print(json.dumps(dict(assignments=len(results), transfers=sum(moves), max_ticks=max(ticks),
                          error_mm=args.error_mm, max_final_mm=1000*max(errors))))


if __name__ == "__main__":
    main()
