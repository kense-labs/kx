"""Real KX handoffs and counterexamples with the same native goal and fixtures."""

import json
import math
from pathlib import Path
import subprocess
import sys
import tempfile


ROBOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROBOT / "examples"))
import handling_policy
from landing_audit import audit, grade
from sensor_session import run_policy


def step(ticks, **targets):
    return dict(op="step", ticks=ticks, set=targets)


def preset(name):
    return ROBOT / "scenes" / f"{name}.json", ROBOT / "tasks" / f"{name}.jsonl"


def commands(path):
    return list(map(json.loads, path.read_bytes().splitlines()))


def seat(script, millimetres):
    # Independent fixture witness. Insert slow physical approach strokes in
    # the recorded demo. No rigid body, grip or goal is edited.
    release = next(i for i, a in enumerate(script) if a.get("set", {}).get("jaw1") == 0)
    start = script[release-1]["set"]["lower"]
    approach = [step(6, lower=round(start + i/1000, 6)) for i in range(1, millimetres+1)]
    return script[:release] + approach + [step(30)] + script[release:]


def check_originals(kx):
    for name in ("gripper", "righting", "printer_cell", "dual_arm"):
        model, tape = preset(name)
        r = audit(kx, model, tape)
        assert r["physical"] and not r["gentle"] and not r["success"]
        assert r["on_tray"] and r["held"] >= 90 and r["withdraw_m"] > .4
        assert r["lift_tick"] < r["first_finger_loss_tick"] <= r["release_tick"] < r["landing_tick"]
        assert r["free_ticks"] == r["landing_tick"] - r["release_tick"] >= 5
        assert r["early_loss_ticks"] >= r["free_ticks"] and not r["overlap_ticks"]
        assert r["impact_speed_m_s"] >= -r["impact_vy_m_s"] > .5
        assert r["impact_normal_m_s"] == r["impact_vy_m_s"]
        assert .02 < r["clearance_m"] < .04 and .02 < r["drop_m"] < .04
        assert {"early_loss", "no_overlap", "too_fast"} <= set(r["reasons"])


def check_handoff(kx):
    model, tape = preset("righting")
    old = commands(tape)
    good = seat(old, 27)
    result = audit(kx, model, good)
    assert result["success"] and result["physical"] and result["gentle"] and not result["reasons"]
    assert result["pinch_tick"] < result["lift_tick"] < result["landing_tick"]
    assert result["landing_tick"] < result["first_finger_loss_tick"] <= result["release_tick"]
    assert result["release_tick"] < result["withdraw_tick"] <= result["ticks"]
    assert result["tray_ticks"] == result["frames"] - result["landing_tick"]
    assert result["overlap_ticks"] == result["first_finger_loss_tick"] - result["landing_tick"]
    assert result["free_ticks"] == result["bounce_ticks"] == result["early_loss_ticks"] == 0
    assert result["minimum_force_n"] > 2 and result["impact_speed_m_s"] < .04
    assert result["drop_m"] == 0 and abs(result["clearance_m"]) < .001
    assert result["frames"] == 1 + sum(a.get("ticks", 0) for a in good)

    # A recut, relocated tape with a different scan schedule must have
    # identical physical timing and measurements, even across motor changes.
    split = []
    for cmd in good:
        if cmd["op"] == "step":
            split.extend([dict(cmd, ticks=1), dict(op="step", ticks=cmd["ticks"]-1)])
    with tempfile.TemporaryDirectory() as tmp:
        moved = Path(tmp) / "alternate.jsonl"
        moved.write_text("".join(json.dumps(c) + "\n" for c in split))
        assert audit(kx, json.loads(model.read_text()), moved) == result
    assert audit(kx, model, good, speed_limit=result["impact_speed_m_s"])["success"]
    assert audit(kx, model, good, speed_limit=.005)["reasons"] == ["too_fast"]
    assert audit(kx, model, good, min_force=100)["reasons"] == ["weak_grip"]

    def reject(actions, reason):
        report = audit(kx, model, actions)
        # The underlying task still scores a held goal in all these cases.
        assert report["physical"] and not report["success"] and not report["gentle"]
        assert report["reasons"] == [reason], report
        return report

    fast = reject(old[:-2] + [step(60, lower=.59)] + old[-2:], "too_fast")
    assert fast["impact_speed_m_s"] > .15 and fast["free_ticks"] == 0
    rebounded = reject(good[:-2] + [step(55, lower=.55), step(55, lower=.577)] + good[-2:], "bounce")
    assert rebounded["bounce_ticks"] and rebounded["last_tray_loss_tick"] > rebounded["landing_tick"]
    assert rebounded["tray_ticks"] + rebounded["bounce_ticks"] == (
        rebounded["frames"] - rebounded["landing_tick"])
    regrip = reject(good[:-1] + [step(80, jaw1=.105, jaw2=.105)] + good[-2:], "regrasp")
    assert regrip["regrasp_ticks"] > 0
    extra = reject(good[:-2] + [step(80, lower=.65)] + good[-2:], "unexpected_contact")
    assert extra["unexpected_contact_ticks"] and extra["first_unexpected"]["pair"] == ["palm", "piece"]
    assert reject(good[:-1] + [step(250)], "not_withdrawn")["withdraw_tick"] is None
    return model, good


def check_arm(kx):
    model, tape = preset("dual_arm")
    good = seat(commands(tape), 32)
    assert audit(kx, model, good)["success"]
    # An extra low sweep after placing the part strikes the floor in transit.
    # The original scene has no avoid_pairs and both endpoints are clear.
    base = sum(a.get("ticks", 0) for a in good)
    bad = good + [step(186, shoulder=1.203187, elbow=-2.070874), step(174, shoulder=0, elbow=0)]
    r = audit(kx, model, bad)
    assert r["physical"] and not r["success"] and r["arm_contact_ticks"] > 0
    assert r["first_unexpected"]["pair"] == ["observer", "floor"]
    assert base+186 < r["first_unexpected"]["tick"] < r["ticks"]


def check_probe(kx, model, good):
    # Confirm that adding read-only instrumentation does not change a single
    # tick of dynamics, checkpoint timing, or the existing observations.
    with tempfile.TemporaryDirectory() as tmp:
        root = Path(tmp)
        scene = json.loads(model.read_text())
        probe = root / "instrumented.json"
        probe.write_text(json.dumps(dict(scene, tactile=scene["tactile"] + ["tray"])))
        tape = root / "ticks.jsonl"
        with tape.open("w") as out:
            for cmd in good:
                if cmd["op"] == "step":
                    print(json.dumps(dict(cmd, ticks=1)), file=out)
                    out.write('{"op":"step","ticks":1}\n' * (cmd["ticks"] - 1))

        def replay(path):
            return subprocess.Popen([kx, "robot", "run", path, "--require-held", "--script", tape],
                                    stdout=subprocess.PIPE)

        peak = count = 0
        with replay(model) as original, replay(probe) as instrumented:
            for line in original.stdout:
                state = json.loads(instrumented.stdout.readline())
                force = state["touch"].pop("tray")["force"]
                peak = max(peak, force)
                assert json.loads(line) == state
                count += 1
            assert not instrumented.stdout.readline() and original.wait() == instrumented.wait() == 0
        r = audit(kx, scene, good)
        assert count == r["frames"] and peak == r["tray_peak_n"]
        assert scene["tactile"] == ["finger1", "finger2"]
        assert r["landing_tick"] <= r["tray_peak_tick"] <= r["ticks"]
        assert r["tray_peak_ratio"] == peak / r["tray_final_n"] >= 1
        assert r["tray_handoff_ratio"] == r["tray_handoff_n"] / r["tray_final_n"] > 0
        assert set(r["minimum_by_finger_n"]) == {"finger1", "finger2"}
        assert r["zero_force_ticks"] == {"finger1": 0, "finger2": 0}


def check_feedback(kx):
    # Change the support height, goal and payload mass together. The only
    # policy input is a native restricted session with noise and dropout.
    for name, offset in [("gripper", -.025), ("righting", .020),
                         ("printer_cell", -.019), ("dual_arm", .026)]:
        model, tape = preset(name)
        scene = json.loads(model.read_text())
        for body in scene["bodies"]:
            if body["id"] in ("tray", "rim"):
                body["pos"][1] += offset
            if body["id"] == "tray_base":
                body["pos"][1] += offset/2
                body["half"][1] += offset/2
            if body["id"] == "piece":
                body["density"] *= 1.08
                weight = math.prod(body["half"]) * 8 * body["density"] * 9.81
        scene["goal"]["point"][1] += offset
        next(c for c in scene["checkpoints"] if c["id"] == "placed")["point"][1] += offset
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            private = root / "model.json"
            private.write_text(json.dumps(scene))
            cli = [kx, "robot", "run", private, "--sensors-only", "--seed", "0",
                   "--noise-mm", "2", "--dropout", ".05"]
            run_policy(cli, root, lambda req: handling_policy.run(req, lambda _: None, "gentle", None))
            row = dict(method="gentle", success=True)
            assert grade(row, kx, root) is row and row["success"], row
            result = row["landing"]
            assert result["physical"] and result["gentle"] and result["success"]
            assert result["overlap_ticks"] > 0 and abs(result["clearance_m"]) < .001
            assert math.isclose(result["tray_final_n"], weight, rel_tol=.01)
            assert result["free_ticks"] == result["bounce_ticks"] == 0
            assert json.loads(private.read_text()) == scene
            assert all("tray" not in frame["touch"] for frame in commands(root / "observations.jsonl"))


def check_grade(kx):
    model, tape = preset("righting")
    with tempfile.TemporaryDirectory() as tmp:
        root = Path(tmp)
        legacy = dict(method="upright", success=True)
        assert grade(legacy, kx, root) == {"method": "upright", "success": True}
        (root / "model.json").write_bytes(model.read_bytes())
        (root / "actions.jsonl").write_bytes(tape.read_bytes())
        row = grade(dict(method="gentle", success=True), kx, root)
        assert row["landing"]["physical"] and not row["success"] and row["error"] == "landing_failed"
        (root / "actions.jsonl").write_text("")
        row = grade(dict(method="gentle", success=False, error="stopped"), kx, root)
        assert row["error"] == "stopped" and not row["success"] and not row["landing"]["success"]


def check_incomplete(kx, model, good):
    for prefix, reason in [([], "no_lift"), (good[:8], "no_landing"), (good[:-2], "no_release")]:
        r = audit(kx, model, prefix)
        assert not r["physical"] and not r["success"] and reason in r["reasons"]
        assert r["frames"] == r["ticks"] + 1 and r["withdraw_m"] is None
        if reason != "no_release":
            assert r["impact_speed_m_s"] is None and r["landing_tick"] is None
        json.dumps(r, allow_nan=False)

    changed = json.loads(model.read_text())
    next(b for b in changed["bodies"] if b["id"] == "tray")["dynamic"] = True
    for scene, tape, limits in [
        (changed, [], {}),
        (model, [step(True)], {}),
        (model, [step(2401)], {}),
        (model, [step(2400)] * 10 + [step(1)], {}),
        (model, [step(1)] * 4097, {}),
        (model, [{"op": "reset"}], {}),
        (model, [dict(op="scan", ray="top", width=1, height=1, path="../other")], {}),
        (model, [], {"speed_limit": math.nan}),
    ]:
        try:
            audit(kx, scene, tape, **limits)
        except ValueError:
            continue
        raise AssertionError("unsupported input accepted")


def main(kx):
    check_originals(kx)
    model, good = check_handoff(kx)
    check_arm(kx)
    check_incomplete(kx, model, good)
    check_probe(kx, model, good)
    check_feedback(kx)
    check_grade(kx)
    print("ok landing audit, four original releases, supported handoff and physical counterexamples")


if __name__ == "__main__":
    main(Path(sys.argv[1]).resolve())
