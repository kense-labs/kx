"""Check closed-loop selection, retest limits and the integrity of view-choice evidence."""

import json
from pathlib import Path
import subprocess
import sys
from tempfile import TemporaryDirectory
from unittest.mock import patch

import evaluate_views as ev
from use_verify_test import alter

KX = Path(sys.argv[1]).resolve()


class Chosen(Exception):
    """Stop after the first camera decision in a counterfactual replay."""


def decision(session, substitute):
    """Replace one scan only. The original gripper and shoulder state must stay fixed."""
    actions = iter(ev.lines(session / "actions.jsonl"))
    obs = iter(ev.lines(session / "input.jsonl"))
    commands = []
    events = []

    def exchange(command):
        if commands:
            commands.append(command)
            raise Chosen()
        if command is not None:
            assert next(actions) == command
        frame = next(obs)
        assert "bodies" not in frame and "goal" not in frame
        if frame.get("scan", {}).get("ray") == "side":
            commands.append(command)
            frame["scan"] = substitute
        return frame

    with (
        patch.object(Path, "read_text", side_effect=AssertionError("read world")),
        patch.object(subprocess, "Popen", side_effect=AssertionError("launched simulator")),
    ):
        try:
            ev.use_policy.run(exchange, events.append, dict(instruction=ev.ACTIVE))
        except Chosen:
            pass
    if len(commands) == 1:
        assert events[-1].get("reason") == "no_side_returns"
        return None
    action = commands[1]
    assert set(action["set"]) == {"shoulder", "elbow"} and action["ticks"] == 186
    return action


def run(out):
    catalog = json.loads(
        subprocess.check_output([sys.executable, ev.ROOT / "tools/robot_use.py", "--list"])
    )
    spec = next(r["active_view"] for r in catalog["tasks"] if r["model"] == "dual_arm")
    assert ev.use_policy.intent(spec["zh"]) == ev.use_policy.intent(spec["en"]) == ("inspect", None)
    states, scans, moves = {}, {}, {}
    for k in ("left", "right", "high", "low", "clear", "blocked", "still"):
        r = ev.trial((KX, out, k, 0, True))
        assert all(r[m]["violation"] in (-1, None) for m in ev.MODES)
        assert r["fixed"]["success"] == (k in ("clear", "still"))
        g = r["guided"]
        folder = out / "cases" / k / "guided" / "round-01"
        if k == "blocked":
            assert g["supported"] and not g["physical"] and not g["success"]
            assert (
                g["stop"] == "no_clear_view" and len(g["poses"]) - g["lifts"] == ev.active_view.MAX_POSES
            )
            assert all(
                set(a.get("set", {})) <= {"shoulder", "elbow"}
                for a in ev.lines(folder / "actions.jsonl")[-2 * ev.active_view.MAX_POSES :]
            )
        else:
            assert g["success"] and g["physical"] and g["held"] >= 90 and g["passed"] == 7
        if k in ("still", "clear"):
            assert g["side_scans"] == (0 if k == "still" else 2)
            assert g["action_hash"] == r["fixed"]["action_hash"]
        if k not in ev.DIRECTIONS:
            continue
        assert not r["fixed"]["physical"] and r["fixed"]["supported"]
        assert len(g["poses"]) - g["lifts"] == 2 and g["side_scans"] == 3
        if k == "low":
            assert g["lifts"] == 1 and g["violation"] == -1
            events = ev.lines(folder / "policy.stderr")
            ticks = [e["tick"] for e in events]
            assert ticks == sorted(ticks)
            lift = next(e for e in events if e["event"] == "lift_camera")
            review = next(e for e in events if e.get("stage") == "verify")
            assert lift["tick"] == review["tick"]
        states[k] = folder
        scans[k] = next(
            s["scan"] for s in ev.lines(folder / "input.jsonl") if s.get("scan", {}).get("ray") == "side"
        )
        moves[k] = decision(folder, scans[k])
        assert moves[k]["set"] == g["poses"][1]
        # Matching the model alone cannot validate rewritten decision events.
        log = folder / "policy.stderr"
        original = log.read_bytes()
        changed = original.replace(b'"predicted_clear":', b'"forged":')
        assert original != changed
        alter(folder.parent, "round-01/policy.stderr", changed, "stderr_mismatch")
    for src, dst in (("left", "right"), ("right", "left"), ("high", "low"), ("low", "high")):
        assert moves[src] != moves[dst]
        assert decision(states[src], scans[dst]) == moves[dst]
    assert decision(states["left"], dict(scans["left"], distances=[None] * 3072)) is None
    print(
        "ok two arms, four one-image interventions, dropout stop, eight-position cap and event integrity"
    )
    for kind, seed in (("high", 173502), ("window", 173501), ("left", 173516)):
        trial = out / str(seed)
        trial.mkdir()
        ev.write(trial / "model.json", dict(ev.view_cells.machine(kind, seed), name="episode"))
        g = ev.record(trial, KX, seed, "guided")
        assert g["success"] and g["dense"] > 0 and g["violation"] == -1
        assert len(g["poses"]) - g["lifts"] <= ev.active_view.MAX_POSES
    print("ok higher resolution resolves sparse and conflicting fits, narrow opening found")
    # An incompatible device must never open the door on this instruction.
    incompatible = out / "printer"
    code = ev.robot_use.main(["printer_cell", spec["en"], "--kx", str(KX), "--out", str(incompatible)])
    assert code == 3
    data = json.loads((incompatible / "summary.json").read_bytes())
    assert data["rounds"][0]["actions"] == 0 and data["rounds"][0]["stop"] == "incompatible_interface"
    assert not ev.robot_use_verify.verify(incompatible, KX)["success"]
    print("ok incompatible camera interface did not move")


if __name__ == "__main__":
    with TemporaryDirectory() as temp:
        run(Path(temp))
