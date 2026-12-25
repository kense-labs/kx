"""Real CLI handoffs, altered depth frames, missing support and tampered grades."""

import json
from pathlib import Path
import subprocess
import sys
from tempfile import TemporaryDirectory
from unittest.mock import patch

from use_verify_test import KX, RUN, alter, check, record

import landing_audit
import landing_cells
import landing_control
from sensor_session import run_policy
import use_policy


JOB = "把工件摆正并轻放"


def lines(path):
    return list(map(json.loads, path.read_bytes().splitlines()))


def intervene(root, depth):
    """Show an unoccupied cell one real depth image of a tray from a second cell."""
    actions = []
    events = []

    def policy(request):
        def exchange(command):
            if command is not None:
                actions.append(command)
            frame = request(**(command or {}))
            if frame.get("scan", {}).get("ray") == "top" and frame["drives"]["x"]["position"] > 1:
                assert frame["scan"] != depth
                frame = dict(frame, scan=depth)
            return frame

        with (
            patch.object(Path, "read_text", side_effect=AssertionError("policy read model")),
            patch.object(
                subprocess, "Popen", side_effect=AssertionError("policy launched simulator")
            ),
        ):
            use_policy.run(exchange, events.append, dict(instruction=JOB))

    cli = [
        KX,
        "robot",
        "run",
        root / "model.json",
        "--sensors-only",
        "--seed",
        "0",
        "--noise-mm",
        "2",
        "--dropout",
        ".05",
    ]
    run_policy(cli, root, policy)
    assert events[-1]["reason"] == "no_load_transfer", events
    assert [e["event"] for e in events[-3:]] == ["tray", "load", "stop"]
    assert len(actions) < 140
    assert not any("effort" in a or a.get("set", {}).get("jaw1") == 0 for a in actions)
    assert all(t["contact"] for t in lines(root / "observations.jsonl")[-1]["touch"].values())


def disturbances():
    """An early stop, a jam, a load spike or a transient cannot authorize release."""
    for cause in ("early_resistance", "lift_stalled", "excessive_resistance", "unstable_support"):
        count = 0

        def carry(ticks, **targets):
            nonlocal count
            count += 1
            x = targets.get("lower", 0.60)
            force = -45
            if cause == "early_resistance" or x >= 0.60:
                force = -39
            if ticks == 3 and not targets:
                force = -18 if cause == "excessive_resistance" else -45
            axis = dict(position=0 if cause == "lift_stalled" else x, speed=0, force=force)
            return dict(drives=dict(lower=axis))

        try:
            landing_control.transfer(carry, 0.584, 0.60, -45, 6)
        except RuntimeError as exc:
            assert str(exc) == cause, (cause, exc)
        else:
            raise AssertionError(cause)
        assert count < 110


def regressions(root):
    # The yaw gripper lost load during lift or rotation. The tall boxes
    # touched down on one edge and hit hard during decompression.
    for kind, seed in (
        ("gripper", 9),
        ("gripper", 175918),
        ("righting", 175817),
        ("printer_cell", 175817),
        ("dual_arm", 175913),
    ):
        model = root / f"{kind}-{seed}.json"
        layout = "high" if kind == "dual_arm" else "clear"
        model.write_text(json.dumps(landing_cells.machine(kind, seed, layout=layout)))
        session = root / f"{kind}-{seed}"
        record(session, model, JOB, "--seed", str(seed))
        score = json.loads((session / "summary.json").read_text())["rounds"][0]["landing"]
        assert score["success"] and score["minimum_force_n"] > 2
        folder = session / "round-01"
        actions = lines(folder / "actions.jsonl")
        if kind == "gripper":
            assert not score["early_loss_ticks"]
            if seed == 175918:
                turns = [i for i, a in enumerate(actions) if "yaw" in a.get("set", {})][1:]
                assert len(turns) > 1
                control = actions[: turns[0]] + [dict(op="step", ticks=210, set=dict(yaw=0))]
                other = landing_audit.audit(KX, model, control)
                assert other["early_loss_ticks"] > 0
            continue
        assert score["tray_peak_ratio"] < 1.5
        # Remove the intermediate stage only, with identical initial
        # conditions and all preceding commands held fixed.
        control = [a for a in actions if a.get("effort", {}).get("jaw1") != 0.6]
        assert len(control) + 1 == len(actions)
        other = landing_audit.audit(KX, model, control)
        assert other["landing_tick"] == score["landing_tick"]
        assert other["success"] and other["tray_peak_ratio"] > 2.5


def run(root):
    tasks = json.loads(subprocess.check_output([sys.executable, RUN, "--list"]))["tasks"]
    jobs = {t["model"]: t["gentle_place"] for t in tasks if "gentle_place" in t}
    assert set(jobs) == set(landing_cells.KINDS) and len(tasks) == 34
    english = jobs["dual_arm"]["en"]
    for entry in jobs.values():
        assert use_policy.intent(entry["zh"]) == use_policy.intent(entry["en"]) == ("seat", None)
    paths, scans = {}, {}
    for kind, h in (("low", 0.17), ("high", 0.34), ("missing", 0.17)):
        absent = kind == "missing"
        scene = landing_cells.machine("dual_arm", 0, layout="right", height=h, missing=absent)
        path = root / kind
        model = root / (kind + ".json")
        model.write_text(json.dumps(scene))
        record(path, model, english if kind == "high" else JOB, success=not absent)
        check(path, success=not absent)
        row = json.loads((path / "summary.json").read_text())["rounds"][0]
        audit = row["landing"]
        assert row["method"] == "gentle" and audit["success"] == (not absent)
        folder = path / "round-01"
        actions = lines(folder / "actions.jsonl")
        frames = lines(folder / "input.jsonl")
        assert all(
            not {"goal", "bodies", "seed"} & f.keys() and "tray" not in f["touch"] for f in frames
        )
        index = next(
            i
            for i, a in enumerate(actions)
            if a.get("ray") == "top" and frames[i]["drives"]["x"]["position"] > 1
        )
        scans[kind] = frames[index + 1]["scan"]
        paths[kind] = (actions[: index + 1], actions[index + 1 :])
        if absent:
            assert not paths[kind][1] and row["stop"] == "no_receiving_surface"
            assert audit["release_tick"] is None and audit["landing_tick"] is None
            assert audit["lift_tick"] and not audit["early_loss_ticks"]
        else:
            assert audit["impact_speed_m_s"] <= 0.10 and audit["withdraw_m"] >= 0.05
            assert not audit["bounce_ticks"] and not audit["unexpected_contact_ticks"]
            events = {e["event"]: e for e in lines(folder / "policy.stderr")}
            assert audit["landing_tick"] <= events["support"]["tick"] < audit["release_tick"]
            assert abs(events["tray"]["height_m"] - h) < 0.002
            assert abs(events["load"]["weight_n"] - audit["tray_final_n"]) < 0.10
            assert 0.78 <= events["support"]["offload_n"] / events["load"]["weight_n"] <= 1.3
    assert paths["high"][0] == paths["low"][0] == paths["missing"][0]
    diff = paths["low"][1][0]["set"]["lower"] - paths["high"][1][0]["set"]["lower"]
    assert abs(diff - 0.17) < 0.002
    alter(
        root / "high",
        "summary.json",
        lambda s: s["rounds"][0]["landing"].update(overlap_ticks=0),
        "session_summary_mismatch",
    )
    false = root / "false"
    false.mkdir()
    (false / "model.json").write_bytes((root / "missing.json").read_bytes())
    intervene(false, scans["low"])
    occluded = dict(scans["high"])
    occluded["distances"] = [
        None if (i % 64 < 48 and i // 64 < 24) else d for i, d in enumerate(occluded["distances"])
    ]
    frame = dict(scan=occluded, drives={"lower": {"position": 0}})
    try:
        landing_control.surface(frame)
    except RuntimeError as exc:
        assert str(exc) == "uncertain_receiving_surface"
    else:
        raise AssertionError("blind quadrant accepted")
    for model, flags in (("printer", []), ("gripper", ["--dropout", "1"])):
        dest = root / model
        record(dest, model, JOB, *flags, success=False)
        check(dest, success=False)
        row = json.loads((dest / "summary.json").read_bytes())["rounds"][0]
        if model == "printer":
            assert row["stop"] == "incompatible_interface" and row["actions"] == 0
        else:
            assert row["stop"] and not row["landing"]["lift_tick"]


if __name__ == "__main__":
    disturbances()
    with TemporaryDirectory() as directory:
        run(Path(directory))
        regressions(Path(directory))
    print(
        "ok gentle handoff, identical approach, false depth, missing tray, sensor faults and grade integrity"
    )
