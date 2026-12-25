"""True KX replays of pin engagement, passive motion and unsafe alternatives."""

from copy import deepcopy
from hashlib import sha256
import json
import math
from pathlib import Path
import subprocess
import sys
import tempfile


sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "examples"))
import fixture_audit
import fixture_cells
from fixture_cells_test import SEGMENTS, tape


def verify_trace(kx, model, moves, report, folder):
    # Independent expansion and direct native readback, including a rolling
    # sum over the raw 120 Hz tool load. No controller or evaluator events.
    scene = folder / "model.json"
    scene.write_text(json.dumps(model))
    script = folder / "trace.jsonl"
    with script.open("w") as out:
        for cmd in moves:
            print(json.dumps(dict(cmd, ticks=1)), file=out)
            for _ in range(cmd["ticks"]-1):
                print('{"op":"step","ticks":1}', file=out)
    hasher = sha256()
    forces, overlaps = [], []
    with subprocess.Popen([kx, "robot", "run", scene, "--script", script, "--require-held"],
                          stdout=subprocess.PIPE) as proc:
        for i, line in enumerate(proc.stdout):
            hasher.update(line)
            state = json.loads(line)
            assert state["tick"] == i and state["hz"] == 120
            touch = state["touch"]["tool"]
            forces.append(touch["force"])
            if touch["contact"]:
                overlaps.append(i)
            if i >= report["withdraw_tick"]:
                assert not state["bodies"]["handle"]["contacts"]
                assert state["goal"]["distance"] <= model["goal"]["radius"]
        assert proc.wait() == 0
    assert len(forces) == report["frames"]
    assert report["frames_sha256"] == hasher.hexdigest()
    assert (report["first_contact_tick"], report["last_contact_tick"]) == (min(overlaps), max(overlaps))
    assert report["contact_ticks"] == len(overlaps)
    assert report["peak_force_n"] == max(forces)
    assert report["peak_force_tick"] == forces.index(max(forces))
    for width in (12, 24):
        means = [sum(forces[max(0, i+1-width):i+1])/width for i in range(len(forces))]
        assert report[f"max_mean_{width}_n"] == max(means)
    assert report["max_mean_24_tick"] == means.index(max(means))


def check_teacher(kx):
    for rig in ("cart", "skew"):
        for guide in ("slide", "left", "right"):
            model = fixture_cells.machine(rig, guide, 0)
            moves = tape(model)
            r = fixture_audit.audit(kx, model, moves)
            assert r["success"] and r["physical"] and r["guided"] and not r["reasons"]
            assert r["frames"] == r["ticks"] + 1 == sum(m["ticks"] for m in moves) + 1
            assert r["insert_tick"] < r["first_contact_tick"] < r["goal_tick"] < r["withdraw_tick"]
            assert r["last_contact_tick"] < r["withdraw_tick"]
            assert r["loaded_ticks"] > 100 and r["contact_progress_ratio"] >= .2
            assert r["max_contact_offset_m"] <= r["max_allowed_offset_m"]
            assert math.isclose(r["max_allowed_offset_m"], .068)
            assert r["held"] >= 60 and r["independent_ticks"] >= 60
            assert r["distance_at_withdrawal_m"] <= r["radius_m"] and r["final_clearance_m"] >= .04
            assert r["max_mean_24_n"] <= r["force_limit_n"] == 16
            assert r["overload_tick"] is None and r["unexpected_contact_ticks"] == 0
            if rig == "skew" and guide == "left":
                with tempfile.TemporaryDirectory() as d:
                    verify_trace(kx, model, moves, r, Path(d))


def check_geometry(kx):
    model = fixture_cells.machine("cart", "slide", 0)

    def ring(scene):
        return next(body for body in scene["bodies"] if body["id"] == "handle")

    geometry = fixture_audit.validate(model)
    for rig in ("cart", "skew", "arm"):
        scene = fixture_cells.machine(rig, "left", 2)
        panels = ring(scene)["shapes"]
        panels.reverse()
        for panel in panels:
            panel["quat"] = [-v for v in panel["quat"]]
        assert fixture_audit.validate(scene) == geometry

    def refused(scene):
        for check in (lambda: fixture_audit.validate(scene), lambda: fixture_audit.audit(kx, scene, [])):
            try:
                check()
            except ValueError:
                continue
            raise AssertionError("invalid fixture accepted")

    # Two unconnected arcs, both gaps wider than the pin. The native task
    # still passes with the normal teacher and the original total mass.
    open_scene = deepcopy(model)
    broken = ring(open_scene)
    broken["shapes"] = [b for i, b in enumerate(broken["shapes"]) if i not in {0, 1, 7, 8, 9, 15}]
    broken["density"] *= 16 / 10
    with tempfile.TemporaryDirectory() as d:
        local, script = Path(d) / "scene.json", Path(d) / "actions.jsonl"
        local.write_text(json.dumps(open_scene))
        script.write_text("".join(json.dumps(c)+"\n" for c in tape(model)))
        subprocess.run([kx, "robot", "run", local, "--script", script, "--require-held"],
                       stdout=subprocess.DEVNULL, check=True)
    refused(open_scene)
    for change in (ring(model)["shapes"][1], dict(pos=[0, .2, .15]),
                   dict(half=[.001, .07, .03]), dict(quat=[0, .6, 0, .8])):
        scene = deepcopy(model)
        ring(scene)["shapes"][0].update(change)
        refused(scene)
    scene = deepcopy(model)
    next(body for body in scene["bodies"] if body["id"] == "tool")["radius"] = .01
    refused(scene)


def check_counterexamples(kx):
    model = fixture_cells.machine("cart", "slide", 0)
    moves = tape(model)
    start = fixture_cells.path("slide", 0, 0)
    end = fixture_cells.path("slide", 0, 1)
    length = math.dist(start, end)
    ux, uz = [(b-a)/length for a, b in zip(start, end)]
    tip = next(b for b in model["bodies"] if b["id"] == "tool")["pos"]

    def to(t, *, along=0., side=0., height=.19, ticks=140):
        # Only for the orthogonal test stage. These are real servo targets
        # expressed relative to the path tangent and lateral direction.
        x = start[0] + (t*length+along)*ux - side*uz
        z = start[1] + (t*length+along)*uz + side*ux
        delta = (x-tip[0], height, z-tip[2])
        values = {d["id"]: sum(a*b for a, b in zip(delta, d["axis"]))
                  for d in model["drives"] if not d.get("passive")}
        return dict(op="step", ticks=ticks, set=values)

    def reject(actions, reason, scene=model):
        r = fixture_audit.audit(kx, scene, actions)
        # Each one still reaches and holds the native target.
        assert r["physical"] and not r["guided"] and not r["success"], r
        assert reason in r["reasons"], r
        return r

    # Push the outer wall from behind. The native task cannot distinguish
    # this from carrying the ring by its bore.
    outside = [to(0, along=-.28, height=0, ticks=260), to(0, along=-.28)]
    outside += [to(i/40, along=-.236, ticks=12) for i in range(41)]
    outside += [to(1, along=-.236), to(1, along=-.30), to(1, along=-.30, height=0)]
    r = reject(outside, "outside_contact")
    assert r["insert_tick"] is None and r["outside_contact_ticks"] == r["contact_ticks"] > 0
    assert not r["shallow_contact_ticks"] and r["max_contact_offset_m"] > .20

    # Skim the underside with a pin that never rises to the required height.
    vertical = next(d["id"] for d in model["drives"] if d["b"] == "tool")
    shallow = deepcopy(moves)
    for cmd in shallow:
        if cmd["set"][vertical]:
            cmd["set"][vertical] = math.copysign(.114, cmd["set"][vertical])
    r = reject(shallow, "shallow_contact")
    assert r["shallow_contact_ticks"] == r["contact_ticks"] > 0 and not r["outside_contact_ticks"]

    # A sideways preload against the fixed guide increases force without
    # sacrificing the endpoint, insertion depth, or independent hold.
    def preload(side):
        return moves[:2] + [to(0, side=side), moves[1]] + moves[2:]

    ok = fixture_audit.audit(kx, model, preload(.065))
    assert ok["success"] and 0 < ok["max_mean_24_n"] < 16
    over = preload(.085)
    r = reject(over, "overload")
    assert r["reasons"] == ["overload"] and r["max_mean_24_n"] > 20
    assert r["first_contact_tick"] <= r["overload_tick"] <= r["max_mean_24_tick"]
    with tempfile.TemporaryDirectory() as d:
        verify_trace(kx, model, over, r, Path(d))

    assert reject(moves[:-2], "not_withdrawn")["withdraw_tick"] is None
    short = reject(moves[:-2] + [dict(moves[-1], ticks=64)], "not_independent")
    assert short["held"] >= 60 and 0 < short["independent_ticks"] < 60
    reentry = reject(moves + [moves[-3], moves[-1]], "reentry")
    assert reentry["independent_ticks"] >= 60 and reentry["reentry_ticks"] > 0
    halfway = 3 + SEGMENTS // 2
    interrupted = moves[:halfway] + [to(.5, height=0), to(.5)] + moves[halfway:]
    early = reject(interrupted, "early_exit")
    assert early["withdraw_tick"] < early["goal_tick"] and early["post_withdrawal_loss_ticks"] > 0

    # Collide with a separate fixture after releasing the handle. No policy
    # log or explicitly declared avoid_pairs is needed to detect the strike.
    extra = deepcopy(model)
    extra["bodies"].append(dict(id="bumper", pos=[.86, .57, .50], half=[.08, .06, .04]))
    x, z = .86-start[0], .50-start[1]
    bump = to((x*ux+z*uz)/length, side=z*ux-x*uz, height=0, ticks=240)
    r = reject(moves + [bump], "unexpected_contact", extra)
    assert r["first_unexpected"]["tick"] > r["withdraw_tick"]
    assert "bumper" in r["first_unexpected"]["pair"]
    return model, moves, over


def check_grade(kx, model, moves, over):
    for prefix in ([], moves[:2], moves[:20]):
        r = fixture_audit.audit(kx, model, prefix)
        assert not r["physical"] and not r["success"] and not r["independent_ticks"]
        assert "native_goal" in r["reasons"] and "no_transfer" in r["reasons"]
        json.dumps(r, allow_nan=False)
    locked = fixture_cells.machine("cart", "slide", 0, locked=True)
    r = fixture_audit.audit(kx, locked, moves)
    assert not r["success"] and r["loaded_ticks"] and "insufficient_push" in r["reasons"]
    with tempfile.TemporaryDirectory() as d:
        folder = Path(d)
        legacy = dict(method="other", success=True)
        assert fixture_audit.grade(legacy, kx, folder) == {"method": "other", "success": True}
        (folder / "model.json").write_text(json.dumps(model))
        for script in (moves, over):
            scan = dict(op="scan", ray="cam", width=64, height=48, rgb=True)
            (folder / "actions.jsonl").write_text("".join(json.dumps(c)+"\n" for c in [scan, *script]))
            row = dict(method="guide", success=True)
            assert fixture_audit.grade(row, kx, folder) is row
            assert row["fixture"] == fixture_audit.audit(kx, model, script)
            assert row["success"] == (script is moves)
            if not row["success"]:
                assert row["error"] == "fixture_failed"
        (folder / "actions.jsonl").write_bytes(b"")
        failed = dict(method="guide", success=False, error="stopped")
        fixture_audit.grade(failed, kx, folder)
        assert failed["fixture"]["frames"] == 1 and not failed["success"] and failed["error"] == "stopped"


if __name__ == "__main__":
    kx = Path(sys.argv[1]).resolve()
    check_geometry(kx)
    check_teacher(kx)
    check_grade(kx, *check_counterexamples(kx))
    print("ok fixture audit, six physical transfers, unsafe pushes, load, withdrawal and independent hold")
