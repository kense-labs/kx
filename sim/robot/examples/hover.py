"""Control the KX drone over stdin/stdout, using only Python's standard library."""
import argparse
import json
from pathlib import Path
import subprocess


def control(kx, model, tape):
    # Use the model to locate the sensor. Read the mass from the actual engine.
    spec = json.loads(subprocess.check_output([kx, "robot", "describe", model]))
    sensor = next(r for r in spec["rays"] if r["id"] == "altimeter")
    gravity = -spec.get("gravity", -9.81)
    with subprocess.Popen([kx, "robot", "run", model, "--record", tape, "--require-success"],
                          stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True) as proc:
        try:
            for sample in range(201):
                line = proc.stdout.readline()
                if not line:
                    raise RuntimeError("Simulator stopped before returning an observation")
                state = json.loads(line)
                if not state["ok"]:
                    raise RuntimeError(state["error"])
                goal = state["goal"]
                body = state["bodies"][sensor["link"]]
                ray = state["rays"][sensor["id"]]
                if ray["hit"] != "floor":
                    raise RuntimeError("Expected a level drone over the reference floor at y=0")
                altitude = ray["distance"] - sensor["start"][1]
                if goal["success"] or sample == 200:
                    break
                # Vertical PD feedback plus weight compensation, split over the four motors.
                accel = 9 * (goal["point"][1] - altitude) - 6 * body["v"][1]
                thrust = body["mass"] * (gravity + accel) / 4
                motors = {k: min(d["max"], max(d["min"], thrust))
                          for k, d in state["drives"].items() if d["type"] == "thrust"}
                print(json.dumps({"op": "step", "ticks": 6, "set": motors}),
                      file=proc.stdin, flush=True)
        finally:
            proc.stdin.close()
        code = proc.wait(timeout=5)
    print(json.dumps({"mass_kg": body["mass"], "height_m": altitude,
                      "tick": state["tick"], "goal": goal}, ensure_ascii=False))
    return code


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--kx", default="./build/kx")
    parser.add_argument("--model", default="drone")
    parser.add_argument("--record", type=Path, required=True, help="New JSONL file")
    options = parser.parse_args()
    raise SystemExit(control(options.kx, options.model, options.record))
