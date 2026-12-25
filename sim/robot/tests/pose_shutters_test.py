"""Physical reach and paired RGB-D exposures. No controller or sphere estimator."""

import math
from pathlib import Path
import sys
from tempfile import TemporaryDirectory

ROOT = Path(__file__).resolve().parents[3]
sys.path[:0] = [str(ROOT / "sim/robot/examples"), str(Path(__file__).resolve().parent)]
import pose_rig
import pose_shutters
from pose_rig_test import reference, run, SCANS


SEEDS = range(124500, 124530)


def counts(frames, colors):
    assert len(frames) == 3
    result = []
    for index, state in enumerate(frames):
        scan = state["scan"]
        assert scan["ray"] == f"v{index}"
        assert len(scan["rgb"]) == len(scan["distances"]) == 128*96
        result.append([scan["rgb"].count(c) for c in colors])
    return result


def check(file):
    mask = None
    distances, rotations, times, errors, angles, clean, noisy, unmasked = ([] for _ in range(8))
    for seed in SEEDS:
        original = pose_rig.machine(seed)
        m = pose_shutters.machine(seed)
        assert m == pose_shutters.machine(seed)
        assert m["drives"] == original["drives"] and m["rays"] == original["rays"]
        old = {b["id"]: b for b in original["bodies"]}
        for key in m["goal"].keys() - {"point", "quat"}:
            assert original["goal"][key] == m["goal"][key]
        covers = [b for b in m["bodies"] if b["id"] not in old]
        assert all(not b.get("dynamic") and not b.get("visual_only") for b in covers)
        if mask is None:
            mask = covers
        assert covers == mask
        assert all(b == old[b["id"]] for b in m["bodies"] if b["id"] in old)
        goal = m["goal"]
        distances.append(math.dist(goal["point"], old["tool"]["pos"]))
        rotations.append(2*math.acos(abs(goal["quat"][3])))
        assert distances[-1] > goal["radius"] and rotations[-1] > goal["angle_tolerance"]

        # Benchmark motors only. No reference frame or generated trajectory
        # changes the start state, the physics, or the declared thresholds.
        targets = pose_shutters.angles(seed)
        assert len(targets) == 6 and all(v != 0 for v in targets.values())
        step = dict(op="step", ticks=170, set=targets)
        tape = SCANS + [step] + SCANS
        rows = run(file, m, tape, "--require-held")
        final = rows[-1]["goal"]
        assert final["success"] and final["held"] >= 60
        errors.append(final["distance"])
        angles.append(final["angle_error"])
        times.append(final["completed_at"])
        assert errors[-1] < .001 and angles[-1] < .002
        assert all(not b.get("contacts") for b in rows[-1]["bodies"].values())
        colors = [int.from_bytes(bytes(old[f"bead{i}"]["rgb"]), "big") for i in range(3)]
        ref = reference(m)
        target = run(file, ref, SCANS, "--sensors-only")[1:]
        live = run(file, m, tape, "--sensors-only", "--seed", str(seed),
                   "--noise-mm", "2", "--dropout", ".05")
        for frames, minima in ((rows[1:4], clean), (target, clean), (rows[-3:], clean),
                               (live[1:4], noisy), (live[-3:], noisy)):
            matrix = counts(frames, colors)
            assert all(matrix[i][i] == 0 for i in range(3)), (seed, matrix)
            minima.append(min(max(column) for column in zip(*matrix)))
            assert minima[-1] >= 15, (seed, matrix)

        # Control: remove exactly the added hardware from the reference,
        # preserving the same goal, pose, marker colors and camera locations.
        ref["bodies"] = [b for b in ref["bodies"] if b["id"] in old]
        clear = run(file, ref, SCANS, "--sensors-only")[1:]
        matrix = counts(clear, colors)
        unmasked.append(min(min(row) for row in matrix))
        assert unmasked[-1] >= 15, (seed, matrix)

    print(f"{len(SEEDS)} paired scenes, {len(SEEDS)*18} RGB-D exposures, "
          f"minimum best-view counts {min(clean)} clean, {min(noisy)} noisy, "
          f"minimum per-view count with covers removed {min(unmasked)}")
    print(f"start offset {min(distances):.6f}..{max(distances):.6f} m, "
          f"{min(rotations):.6f}..{max(rotations):.6f} rad, "
          f"worst terminal error {max(errors):.6f} m and {max(angles):.6f} rad, "
          f"latest completion tick {max(times)}")


if __name__ == "__main__":
    with TemporaryDirectory() as tmp:
        check(Path(tmp)/"model.json")
