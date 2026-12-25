"""Real sensor-only sessions, perturbed mechanics, and fixed-tape counterfactuals."""

import json
from pathlib import Path
import subprocess
import sys
from tempfile import TemporaryDirectory


ROOT = Path(__file__).resolve().parents[3]
KX = Path(sys.argv[1] if len(sys.argv) > 1 else "./build/kx").resolve()
CASES = {
    "rover": ("停到墙前", "park", "wheel_probe", "no_wall_reading", 1.8),
    "drone": ("起飞并悬停", "hover", "lift_probe", "no_height_reading", 2.4),
    "conveyor": ("把包裹送到目标", "transport", "align", "gate_camera_unavailable", .9),
}


def trial(folder, source, instruction, success=True, seed=71, dropout=.05):
    p = subprocess.run(
        [sys.executable, ROOT/"tools/robot_use.py", source, instruction, "--kx", KX,
         "--out", folder, "--seed", str(seed), "--noise-mm", "2", "--dropout", str(dropout)],
        capture_output=True, timeout=25,
    )
    assert p.returncode == (0 if success else 3), (instruction, p.stdout, p.stderr)
    row, = json.loads(p.stdout)["rounds"]
    assert row["success"] == success and row["replay_identical"], row
    d = folder/"round-01"
    samples = (d/"observations.jsonl").read_bytes()
    assert samples == (d/"replay.jsonl").read_bytes()
    for state in map(json.loads, samples.splitlines()):
        assert state["scene"] == "episode" and not state.keys() & {"goal", "bodies", "checkpoints"}
        assert all(set(ray) == {"distance"} for ray in state["rays"].values())
    events = [json.loads(s) for s in (d/"policy.stderr").read_bytes().splitlines()]
    if success:
        assert events[-1]["event"] == "end"
        assert row["held"] >= json.loads((d/"model.json").read_bytes())["goal"]["hold"]
    return d, row, {e["event"]: e for e in events}


def changed(name, fixture):
    b = {body["id"]: body for body in fixture["bodies"]}
    if name == "rover":
        for body in b.values():
            if body.get("dynamic"):
                body["pos"][2] += .64
        for wheel in fixture["drives"][:2]:
            wheel["anchor"][2] += .64
            wheel["axis"][0] *= -1
        b["base"]["density"] = 134
        b["floor"]["friction"] = .68
    elif name == "drone":
        b["frame"].update(density=53, pos=[0, .24, 0])
        fixture["impulses"] = [dict(link="frame", tick=195, impulse=[0, -.24, 0])]
    else:
        b["crate"].update(pos=[-.89, .92, .03], density=168, friction=1.07)
        b["belt"]["friction"] = 1.09
        fixture["drives"][1]["rate"] = .91
    return fixture


def check(tmp):
    for name, (text, method, probe, failure, target) in CASES.items():
        d, row, base = trial(tmp/name, name, text)
        assert row["method"] == method and probe in base
        model = tmp/(name+".json")
        model.write_text(json.dumps(changed(name, json.loads((d/"model.json").read_bytes()))))
        other, row, varied = trial(tmp/(name+"-varied"), model, text)
        assert varied[probe] != base[probe]
        assert (d/"actions.jsonl").read_bytes() != (other/"actions.jsonl").read_bytes()
        if method == "park":
            assert base[probe]["travel_per_rad"] > 0 > varied[probe]["travel_per_rad"]
        elif method == "hover":
            assert varied[probe]["mass"] > 1.2 * base[probe]["mass"]
        else:
            assert varied["gate"]["tick"] < base["gate"]["tick"] and "ram_retry" in varied
        # Blindly repeating the nominal actions on the same changed model must fail.
        fixed = subprocess.run(
            [KX, "robot", "run", model, "--script", d/"actions.jsonl", "--require-held"],
            capture_output=True, timeout=15,
        )
        assert fixed.returncode == 3, (name, fixed.stdout[-300:], fixed.stderr)
        # A new sensor target must affect the physical outcome. Only this test
        # fixture moves its goal so that the simulator can grade the new task.
        fixture = json.loads((d/"model.json").read_bytes())
        point = fixture["goal"]["point"]
        if method == "park":
            point[2] = target-2.46
        elif method == "hover":
            point[1] = target+.05
        else:
            point[2] = target
        model.write_text(json.dumps(fixture))
        _, row, log = trial(tmp/(name+"-target"), model, f"{method} {target} m")
        assert row["distance"] < .04 and any(e.get("requested") == target for e in log.values())
        blank, row, _ = trial(tmp/(name+"-blank"), name, text, False, dropout=1)
        assert row["stop"] == failure
        for line in (blank/"actions.jsonl").read_bytes().splitlines():
            assert not any(json.loads(line).get("set", {}).values())
        _, row, _ = trial(tmp/(name+"-invalid"), name, f"{method} 9 m", False)
        assert row["stop"] == "invalid_transit_target" and row["actions"] == 0


if __name__ == "__main__":
    with TemporaryDirectory() as folder:
        check(Path(folder))
    print("transit: park, hover, transport, changed physics, fixed-tape rejection and blackout passed")
