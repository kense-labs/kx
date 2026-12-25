"""Verify the complete friction transfer from the print cell using only sensor input."""
import json
from pathlib import Path
import subprocess
import sys
import tempfile

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "examples"))
import printer_cell
from sensor_session import run_policy

KX = Path(sys.argv[1]).resolve()
STAGES = ["opened", "pinched", "raised", "upright", "through", "placed", "closed"]


def replay_policy(directory):
    # The evaluator never supplies the policy with the scenario or random seed.
    commands = iter(json.loads(line) for line in (directory/"actions.jsonl").read_text().splitlines())
    sensors = iter(json.loads(line) for line in (directory/"observations.jsonl").read_text().splitlines())
    current = next(sensors)

    def exchange(**cmd):
        nonlocal current
        if cmd:
            assert cmd == next(commands)
            current = next(sensors)
        assert not {"bodies", "checkpoints", "goal", "passed"}.intersection(current)
        return current

    printer_cell.operate(exchange)
    assert next(sensors, None) is None and next(commands, None) is None


def obstruction(directory, block):
    directory.mkdir()
    model = directory / "model.json"
    model.write_text(json.dumps(printer_cell.machine(obstruct=block)))
    cli = [KX, "robot", "run", model, "--sensors-only", "--dropout", "0" if block else "1"]
    try:
        run_policy(cli, directory, printer_cell.operate)
    except RuntimeError as error:
        assert str(error) == ("Transfer path obstructed" if block else "Missing clearance measurement")
    else:
        raise AssertionError("moved on an obstructed or unobserved path")
    for cmd in map(json.loads, (directory / "actions.jsonl").read_text().splitlines()):
        assert set(cmd.get("set", {})) <= {"open"}


with tempfile.TemporaryDirectory() as tmp:
    root = Path(tmp)
    for seed in [None, 0, 2, 22, 40, 42, 106]:
        output = root / str(seed)
        output.mkdir()
        r = printer_cell.experiment(KX, output, seed, 2, .05, False)
        assert r["success"] and r["replay_identical"] and r["held"] >= 90
        assert r["error_m"] < .025 and r["angle_error_rad"] < .03
        assert list(r["checkpoints"]) == STAGES and min(r["checkpoints"].values()) > 0
        replay_policy(output)
        if seed is None:
            # Keep the embedded task synchronized with the composed scene.
            model = json.loads(subprocess.check_output([KX, "robot", "describe", "printer_cell"]))
            assert model == json.loads((output / "model.json").read_bytes())
            tape = Path(__file__).resolve().parents[1] / "tasks/printer_cell.jsonl"
            assert (output / "actions.jsonl").read_bytes() == tape.read_bytes()
        audit = list(map(json.loads, (output / "audit.jsonl").read_text().splitlines()))
        for state in audit:
            for part in ["spindle", "palm", "finger1", "finger2", "piece"]:
                assert not {"enclosure", "door", "printer_head"}.intersection(state["bodies"][part]["contacts"])
        for stage in [3, 4, 5]:
            hit = next(s for s in audit if s["passed"] == stage)
            assert set(hit["bodies"]["piece"]["contacts"]) == {"finger1", "finger2"}
            if stage == 3:
                assert hit["goal"]["angle_error"] > .35
            else:
                assert hit["goal"]["angle_error"] < .08
        # Leave the door open for the same time after an otherwise good transfer.
        actions = list(map(json.loads, (output / "actions.jsonl").read_text().splitlines()))
        for cmd in actions:
            if cmd.get("set", {}).get("open") == 0:
                del cmd["set"]["open"]
        trial = subprocess.run([KX, "robot", "run", output / "model.json", "--require-held"],
                               text=True, input="\n".join(map(json.dumps, actions))+"\n",
                               capture_output=True, timeout=20)
        last = json.loads(trial.stdout.splitlines()[-1])
        assert trial.returncode == 3 and last["passed"] == 6 and last["goal"]["held"] == 0
    obstruction(root / "blocked", True)
    obstruction(root / "lost", False)
    print("ok 7-stage print cell, sensor-only policy replay, unsupported rotation, open door and blocked path")
