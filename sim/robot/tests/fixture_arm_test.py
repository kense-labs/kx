"""Known-geometry reachability witness for the rotary fixture. No learned control."""

import argparse
import json
import math
from pathlib import Path
import subprocess
import sys
import tempfile

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "examples"))
import fixture_arm
import fixture_audit
import fixture_cells as cells


def tape(scene, guide, seed):
    """Use the actual pivot, directions and nominal rail path to drive the pin."""
    axes = {d["b"]: d for d in scene["drives"] if not d.get("passive")}
    spin, slide, lift = (axes[name] for name in ("turret", "carrier", "tool"))
    px, _, pz = spin["anchor"]
    x0, _, z0 = next(b["pos"] for b in scene["bodies"] if b["id"] == "tool")
    ux, uz = x0 - px, z0 - pz
    home = math.hypot(ux, uz)
    handedness = math.copysign(1, ux * slide["axis"][0] + uz * slide["axis"][2])
    moves = []

    def move(x, z, height, ticks):
        dx, dz = x - px, z - pz
        turn = math.atan2(uz * dx - ux * dz, ux * dx + uz * dz)
        motors = {spin["id"]: turn * spin["axis"][1],
                  slide["id"]: (math.hypot(dx, dz) - home) * handedness,
                  lift["id"]: height * lift["axis"][1]}
        assert all(d["low"] < motors[d["id"]] < d["high"] for d in axes.values())
        moves.append(dict(op="step", ticks=ticks, set=motors))

    start = cells.path(guide, seed, 0)
    end = cells.path(guide, seed, 1)
    move(*start, 0, 180)
    move(*start, .19, 80)
    # Push the inside rim, then ease out before centring and withdrawing.
    for i in range(129):
        t = (1 - math.cos(math.pi * i / 128)) / 2
        x, z = cells.path(guide, seed, t)
        a, b = cells.path(guide, seed, t + .0001)
        gap = (cells.BORE - cells.PIN_RADIUS) / math.hypot(a - x, b - z)
        move(x + gap * (a - x), z + gap * (b - z), .19, 3 if i else 45)
    move(*end, .19, 60)
    move(*end, 0, 140)
    return moves


def check_scan(kx, scene):
    with tempfile.TemporaryDirectory() as tmp:
        model = Path(tmp) / "arm.json"
        model.write_text(json.dumps(scene))
        scan = dict(op="scan", ray="cam", width=128, height=96, rgb=True)
        result = subprocess.run([kx, "robot", "run", model, "--sensors-only"],
                                input=json.dumps(scan) + "\n", text=True, stdout=subprocess.PIPE, check=True)
    pixels = json.loads(result.stdout.splitlines()[-1])["scan"]["rgb"]
    for red, green, blue in (cells.HANDLE, cells.TARGET, cells.TOOL):
        assert pixels.count(red * 65536 + green * 256 + blue) >= 8


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("kx", type=Path)
    parser.add_argument("--seeds", type=int, nargs="+", default=[0, 1, 2, 2147483647])
    args = parser.parse_args()
    kx = args.kx.resolve(strict=True)
    successes = 0
    for seed in args.seeds:
        for guide in cells.GUIDES:
            scene = fixture_arm.machine(guide, seed)
            assert scene == fixture_arm.machine(guide, seed)
            active = [d for d in scene["drives"] if not d.get("passive")]
            assert [d["id"] for d in active] == ["m0", "m1", "m2"]
            assert all(d["low"] == -d["high"] for d in active)
            check_scan(kx, scene)
            moves = tape(scene, guide, seed)
            report = fixture_audit.audit(kx, scene, moves)
            assert report["success"], (guide, seed, report)
            if seed == args.seeds[0]:
                # Fault injection. Try only the first centimetre of the
                # same push, then centre the pin and back out.
                jammed = fixture_arm.machine(guide, seed, locked=True)
                assert scene["bodies"] == jammed["bodies"]
                trial = moves[:12] + [moves[1], moves[0]]
                fault = fixture_audit.audit(kx, jammed, trial)
                assert fault["loaded_ticks"] and fault["withdraw_tick"] is not None
                assert not fault["physical"] and "no_transfer" in fault["reasons"]
                assert abs(fault["initial_distance_m"] - fault["final_distance_m"]) < .01
            successes += 1
    print(f"Rotary fixture: {successes} reachability witnesses verified")


if __name__ == "__main__":
    main()
