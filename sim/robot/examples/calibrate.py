"""Relearn KX panel calibration on eight layouts, with a fresh physics replay per board."""

import argparse
import hashlib
import json
from pathlib import Path
import random
import subprocess
import sys
import tempfile

import panel
import panel_policy
import sensor_session


MACHINES = ("plotter", "polar", "scara")
REFERENCES = Path(__file__).resolve().parents[1] / "calibrations"


def train(kx, out, kind, rig, target):
    previous = None
    rounds = []
    for seed in range(8):
        # Match evaluate_panel.py's transfer curriculum. Regenerate the
        # mechanism with the same rig and a different layout each round.
        order = random.Random(seed ^ 4130).sample(list(panel.PALETTE), 5)
        scene = panel.machine(kind, seed, order, rig)
        folder = out / f"train-{kind}-{seed}"
        folder.mkdir()
        memory = json.loads(previous.read_bytes()) if previous else {}

        def policy(request):
            return panel_policy.run(request, order, memory)

        learned, audit = sensor_session.evaluate(kx, folder, scene, policy, seed, 5, .1, False)
        # Only this audit, after learning and a byte-exact sensor replay,
        # can read the full task outcome. Never feed it to the next round.
        end = audit[-1]
        if end["passed"] != 2 * len(order) or any(
            gate["forbidden_contact_at"] != -1 for gate in end["checkpoints"]
        ):
            raise RuntimeError(f"Incomplete or incorrect key sequence in {folder}")
        previous = folder / "memory.json"
        previous.write_bytes(json.dumps(learned, indent=2, allow_nan=False).encode())
        rounds.append(
            dict(seed=seed, order=order, samples=learned["samples"], tick=end["tick"],
                 passed=end["passed"], replay_identical=True)
        )
    # The checked-in files are only read after all eight boards succeeded.
    data = previous.read_bytes()
    target.write_bytes(data)
    reference = REFERENCES / f"{kind}.json"
    matches = data == reference.read_bytes() if rig == 0 else None
    return dict(
        calibration=str(target), sha256=hashlib.sha256(data).hexdigest(), samples=rounds[-1]["samples"],
        matches_reference=matches, rounds=rounds,
    )


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("machine", choices=MACHINES, nargs="?", help="Omit to train all three machines")
    parser.add_argument("--rig", type=int, default=0, help="Mechanism seed, constant across all eight boards")
    parser.add_argument("--kx", type=Path, default=Path("./build/kx"))
    parser.add_argument("--out", type=Path, help="New output directory, defaults to a fresh folder under build")
    args = parser.parse_args()
    if not 0 <= args.rig < 2**31:
        parser.error("--rig must be in [0, 2147483647]")
    if not args.kx.is_file():
        parser.error(f"KX executable not found at {args.kx}")
    out = args.out
    if out is None:
        Path("build").mkdir(exist_ok=True)
        out = Path(tempfile.mkdtemp(prefix="calibrate.", dir="build"))
    else:
        try:
            out.mkdir(parents=True)
        except FileExistsError:
            parser.error(f"Choose a new output directory, {out} already exists")

    machines = {}
    for kind in ([args.machine] if args.machine else MACHINES):
        target = out / ("calibration.json" if args.machine else f"{kind}.json")
        try:
            machines[kind] = train(args.kx.resolve(), out, kind, args.rig, target)
        except (OSError, RuntimeError, ValueError, subprocess.SubprocessError) as exc:
            print(json.dumps(dict(success=False, directory=str(out), machine=kind, rig=args.rig, error=str(exc))))
            return 3
    success = all(result["matches_reference"] is not False for result in machines.values())
    summary = dict(directory=str(out), rig=args.rig, noise_mm=5, dropout=.1, success=success, machines=machines)
    (out / "summary.json").write_text(json.dumps(summary, indent=2, allow_nan=False) + "\n")
    print(json.dumps(summary, allow_nan=False))
    if not success:
        print("Rebuilt weights differ from the rig 0 references. See summary.json.", file=sys.stderr)
        return 3
    return 0


if __name__ == "__main__":
    sys.exit(main())
