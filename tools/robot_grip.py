"""Run one blind KX pick-and-place trial, retaining both views of the episode."""

import argparse
import json
from pathlib import Path
import sys
from tempfile import TemporaryDirectory

import robot_agent

EXAMPLES = Path(__file__).resolve().parents[1] / "sim/robot/examples"
sys.path.insert(0, str(EXAMPLES))
import grip
from grip_policy import MODES


def main(argv=None):
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("destination", choices=["near", "far", "近盘", "远盘"])
    p.add_argument("--kx", default="./build/kx")
    p.add_argument("--out", type=Path, required=True)
    p.add_argument("--mode", choices=MODES, default="adapt")
    p.add_argument("--family", choices=grip.FAMILIES, default="box")
    p.add_argument("--condition", choices=grip.CONDITIONS, default="standard")
    p.add_argument("--seed", default=7, type=int)
    p.add_argument("--view", default=7, type=int)
    p.add_argument("--mass-kg", type=float, help="Override test mass in kg, from 0.3 to 1.6")
    p.add_argument("--max-effort", type=float, default=40.0, help="Operator cap per finger in N (4 to 40)")
    p.add_argument("--noise-mm", type=float, default=2.0)
    p.add_argument("--dropout", type=float, default=0.05)
    a = p.parse_args(argv)
    if not 4 <= a.max_effort <= 40:
        p.error("max-effort must be in [4,40] N")
    dest = {"近盘": "near", "远盘": "far"}.get(a.destination, a.destination)
    try:
        model = grip.machine(a.seed, a.view, a.family, a.condition, dest, a.mass_kg)
    except ValueError as exc:
        p.error(str(exc))
    for drive in model["drives"]:
        if drive["id"] in ("jaw1", "jaw2"):
            drive["effort"] = min(drive["effort"], a.max_effort)
    with TemporaryDirectory() as d:
        scene = Path(d) / "machine.json"
        scene.write_text(json.dumps(model))
        code = robot_agent.main(
            [
                str(scene),
                "--kx",
                a.kx,
                "--out",
                str(a.out),
                "--hide-scene-name",
                "--noise-mm",
                str(a.noise_mm),
                "--dropout",
                str(a.dropout),
                "--seed",
                str(a.seed),
                "--",
                sys.executable,
                str(EXAMPLES / "grip_policy.py"),
                dest,
                a.mode,
                str(a.max_effort),
            ]
        )
    if code in (0, 3):
        task = dict(
            destination=dest,
            seed=a.seed,
            view=a.view,
            family=a.family,
            condition=a.condition,
            mode=a.mode,
            mass_kg=a.mass_kg,
            max_effort=a.max_effort,
        )
        (a.out / "task.json").write_text(json.dumps(task) + "\n")
    return code


if __name__ == "__main__":
    sys.exit(main())
