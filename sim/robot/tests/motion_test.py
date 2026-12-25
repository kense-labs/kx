"""Black-box controls, matched disturbances, custom models and loss of feedback."""

import json
from pathlib import Path
import subprocess
import sys
import tempfile

import evaluate_motion as bench
import motion_control as control
from motion_policy import encode

KX = Path(sys.argv[1] if len(sys.argv) > 1 else "./build/kx").resolve()
RUN = bench.ROOT / "tools/robot_motion.py"


def call(dest, *args, code=0):
    p = subprocess.run(
        [sys.executable, RUN, *args, "--kx", KX, "--out", dest], capture_output=True, timeout=30
    )
    assert p.returncode == code and not p.stderr, (args, p.stdout[-300:], p.stderr[-300:])
    return json.loads(p.stdout)


def check_pair(base, kind, sensor):
    trial = bench.pair(KX, base, kind, sensor, dict(seed=71, rig=8, wiring=5, view=3, delay=8), 0.34)
    for mode in ("closed", "calm"):
        r = trial[mode]
        assert r["held"] and r["ticks"] >= 60 and r["duration"] == 1560, (mode, trial)
    assert not trial["open"]["held"]
    assert trial["first_change_tick"] == 720
    closed = base / "closed"
    fit = trial["identification"]
    assert fit["rmse"] < 0.009 and (fit["k"] > 5) == (kind == "crane")
    assert all(5 <= d <= 11 if kind == "air" else 14 <= d <= 27 for d in fit["delay"])
    for line in (closed / "observations.jsonl").read_bytes().splitlines():
        row = json.loads(line)
        assert row["scene"] == "episode" and not {"model", "goal", "impulses", "bodies"} & row.keys()
        assert all(not {"delay_ticks", "applied_target", "axis"} & d.keys() for d in row["drives"].values())
        if "scan" in row:
            assert sensor == "vision" and not {"hits", "ids"} & row["scan"].keys()
        else:
            assert ("ranges" in row) == (sensor == "ranges")
    print("ok", kind, sensor, "closed, open (m)", trial["closed"]["distance"], trial["open"]["distance"])


def custom(base):
    fixture = base / "air-vision/closed"
    model = json.loads((fixture / "model.json").read_bytes())
    ref = fixture / "reference.json"
    # Change the names, command order and individual delays. No generator is called.
    for i, d in enumerate(model["drives"]):
        d.update(id=("port", "keel", "aft", "bow")[i], delay_ticks=6 + i)
    custom = base / "renamed.json"
    custom.write_text(encode(model))
    r = call(base / "custom", custom, "--reference", ref)
    assert r["goal"]["held"] >= 60 and r["replay_identical"]
    assert call(base / "bad", custom, code=2)["error"] == "usage"
    assert (
        call(base / "bad", custom, "--reference", ref, "--sensor", "ranges", code=2)["error"]
        == "invalid_input"
    )
    assert call(base / "bad", custom, "--reference", ref, "--kick", ".2", code=2)["error"] == "usage"
    assert call(base / "bad", "air", "--delay", "121", code=2)["error"] == "usage"
    for sensor in ("vision", "ranges"):
        r = call(base / ("lost-" + sensor), "crane", "--sensor", sensor, "--dropout", "1", code=3)
        assert r["tick"] == 0 and r["replay_identical"] and not r["identification"]
        assert r["policy_stop"] in ("Payload not visible", "missing_range_pairs")
    print("ok motion custom JSON, missing and incompatible reference, dropout stop")


def unknown_system():
    # Sensor coordinates deliberately share no axis with a drive.
    inputs = control.excitation([-1] * 2)
    expected = dict(k=6.25, delay=[8, 14], gains=[[2.1, -1.5], [1.3, 2.7]])
    positions = [0j]
    v = 0j
    for i in range(len(inputs)):
        x, v = control.predict(expected, inputs, i * control.STEP, (i + 1) * control.STEP, positions[-1], v)
        positions.append(x)
    fit = control.fit(inputs, positions)
    assert fit["rmse"] < 1e-6 and fit["delay"] == expected["delay"] and abs(fit["k"] - 6.25) < 1e-6, fit
    for collapsed in ([x.real for x in positions], [0j] * len(positions)):
        try:
            control.fit(inputs, collapsed)
        except ValueError:
            continue
        raise AssertionError("singular motion accepted")


if __name__ == "__main__":
    unknown_system()
    with tempfile.TemporaryDirectory() as tmp:
        folder = Path(tmp)
        for kind in bench.robot_motion.KINDS:
            for sensor in bench.robot_motion.SENSORS:
                d = folder / f"{kind}-{sensor}"
                d.mkdir()
                check_pair(d, kind, sensor)
        custom(folder)
        # Seed 81016 previously missed the hold on the last two range readings.
        jitter = call(
            folder / "jitter",
            "plate",
            "--sensor",
            "ranges",
            "--seed",
            "81016",
            "--rig",
            "1169137444",
            "--wiring",
            "1970418943",
            "--task",
            "1610445540",
            "--view",
            "1995378082",
            "--delay",
            "3",
            "--kick",
            "0.34600420170057694",
        )
        assert jitter["goal"]["held"] >= 60
