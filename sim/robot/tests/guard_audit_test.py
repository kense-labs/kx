"""Exercise the physical gate on independent, open-loop KX witnesses."""
from collections import deque
import hashlib
import json
import math
from pathlib import Path
import subprocess
import sys
import tempfile

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "examples"))
import arrange_cells
import guard_audit as guard
from landing_audit import _expand


def scene(mass=.36, *, partial=False):
    model = arrange_cells.machine(0, [0, 1, 3 if partial else 2, 4])
    for b in model["bodies"]:
        if b["id"].startswith("part"):
            kg = mass if b["id"] == "part3" else 14 if b["id"] == "part2" else .36
            b["density"] = kg / (8 * math.prod(b["half"]))
    return model


def step(ticks, effort=None, **targets):
    action = dict(op="step", ticks=ticks)
    if targets:
        action["set"] = targets
    if effort is not None:
        action["effort"] = dict(jaw1=effort, jaw2=effort)
    return action


def ramp(start, end, n=10):
    for i in range(1, n + 1):
        t = i / n
        yield step(5, lower=start + (end - start) * t*t*(3 - 2*t))


def move(model, src, dst, efforts=(4.5,), *, height=.02, lateral=0., drop=False):
    """Use surveyed station positions, with no policy or controller events."""
    pads = {b["id"]: b["pos"][::2] for b in model["bodies"]}
    x, z = pads[f"pad{src}"]
    probe = .724 - height
    plan = [step(352, x=x+.4, z=z, yaw=0), step(212, lower=.724),
            step(160, efforts[0], jaw1=.108, jaw2=.108)]
    for i, effort in enumerate(efforts):
        if i:
            plan.append(step(40, effort))
        if height:
            plan.extend([*ramp(.724, probe), step(50)])
            if lateral:
                plan.extend([step(90, x=x+.4+lateral), step(90, x=x+.4)])
            if (i+1 < len(efforts) or src == dst) and not drop:
                plan.extend([*ramp(probe, .724), step(50)])
    if src != dst:
        plan.extend([*ramp(probe, .22, 43), step(45)])
        u, v = pads[f"pad{dst}"]
        for i in range(1, 27):
            t = i / 26
            a = t*t*(3-2*t)
            plan.append(step(12, x=x+.4+(u-x)*a, z=z+(v-z)*a))
        plan.extend([step(64), *ramp(.22, .71, 43), step(65, lower=.729)])
    plan.extend([step(142, jaw1=0, jaw2=0), step(218, lower=0)])
    return plan


def rejects(fn, *args):
    try:
        fn(*args)
    except ValueError:
        return
    raise AssertionError("incorrect input passed validation")


def check_limits(kx):
    for key, value in (("effort", 21.99), ("effort", None), ("effort", "22"),
                       ("id", "other"), ("passive", True)):
        model = scene()
        next(d for d in model["drives"] if d["id"] == "jaw2")[key] = value
        rejects(guard.validate, model)
    model = scene()
    next(b for b in model["bodies"] if b["id"] == "part3")["inertial"] = {}
    rejects(guard.validate, model)
    rejects(guard.validate, dict(scene(), impulses=[dict(tick=30, link="part3", impulse=[0, 1, 0])]))
    model = scene()
    scan = dict(op="scan", ray="cam", width=1, height=1)
    with tempfile.TemporaryDirectory() as tmp:
        path = Path(tmp)/"tape"
        # Older replay helpers keep both original limits.
        rejects(_expand, [step(2400)]*10 + [step(1)], model, path)
        rejects(_expand, [scan]*4097, model, path)
        assert _expand([step(2400)]*20, model, path, max_ticks=48000) == 48000
    rejects(guard.audit, kx, model, [step(2400)]*20 + [step(1)])
    rejects(guard.audit, kx, model, [scan]*8193)
    result = guard.audit(kx, model, [scan]*8191 + [step(100)])
    assert result["clean_stop"] and not result["attempts"]


def check_trace(kx, model, actions, result):
    """Expand once more without the audit helper. Include both idle margins."""
    digest = hashlib.sha256()
    names = ("finger1", "finger2")
    samples = {name: deque([0.]*12, maxlen=12) for name in names}
    peak, mean = [0., 0.], [0., 0.]
    with tempfile.TemporaryDirectory() as tmp:
        model_path, tape = Path(tmp)/"model.json", Path(tmp)/"actions.jsonl"
        model_path.write_text(json.dumps(model))
        with tape.open("w") as stream:
            for action in actions:
                for i in range(action["ticks"]):
                    stream.write(json.dumps(step(1) if i else dict(action, ticks=1)) + "\n")
        cmd = [kx, "robot", "run", model_path, "--script", tape, "--require-held"]
        with subprocess.Popen(cmd, stdout=subprocess.PIPE) as proc:
            for line in proc.stdout:
                digest.update(line)
                frame = json.loads(line)
                for i, name in enumerate(names):
                    force = frame["touch"][name]["force"]
                    samples[name].append(force)
                    peak[i] = max(peak[i], force)
                    mean[i] = max(mean[i], sum(samples[name])/12)
            assert proc.wait() == 0
    assert result["frames_sha256"] == digest.hexdigest()
    for i, name in enumerate(names):
        assert result["loads"]["part3"]["by_finger"][name] == dict(
            peak_force_n=peak[i], max_mean_12_n=mean[i])


def main(kx):
    check_limits(kx)
    model = scene()
    park = [step(218, lower=0, jaw1=0, jaw2=0), step(260, x=0, z=-.59, yaw=0)]

    def verify(world, tape, status, reason=None):
        row = guard.audit(kx, world, tape)
        assert row["status"] == status, (status, row["status"], row["first_violation"])
        assert row["success"] == (status == "success")
        assert row["clean_stop"] == (status == "clean_stop")
        assert not reason or reason in row["reasons"], row["first_violation"]
        if status != "violation":
            assert not row["reasons"] and row["independent_ticks"] >= 60
            assert row["withdraw_m"] >= .04 and row["finger_span_m"] >= .26
        return row

    verify(model, [], "violation", "not_independent")
    assert not verify(model, park, "clean_stop")["attempts"]
    tape = park + move(model, 3, 4)
    ok = verify(model, tape, "success")
    assert ok["physical"] and ok["occupancy"] == ok["targets"]
    attempt, = ok["transfers"]
    assert (attempt["grip_tick"] < attempt["probes"][0]["ready_tick"] < attempt["land_tick"]
            < attempt["release_tick"] < attempt["withdraw_tick"])
    assert attempt["min_carry_clearance_m"] >= .04 and attempt["min_force_n"] > 2
    check_trace(kx, model, tape, ok)
    verify(model, tape[:-1], "violation", "not_withdrawn")
    verify(model, tape[:-2], "violation", "unreleased")
    verify(model, park + move(model, 3, 3, drop=True), "violation", "early_release")
    verify(model, park + move(model, 3, 3, lateral=.026), "violation", "probe_motion")
    verify(model, park + move(model, 3, 3, height=.052), "violation", "high_return")
    # The unguarded sweep can satisfy every native destination checkpoint.
    sweep = verify(model, park + move(model, 3, 4, height=0), "violation", "unverified_lift")
    assert sweep["physical"]
    fixed = park + move(model, 3, 4, (22,))
    high = verify(scene(.65), fixed, "violation", "overload")
    assert high["physical"] and high["loads"]["part3"]["limit_n"] == 12
    assert high["loads"]["part3"]["overload_tick"] == high["first_violation"]["overload"]
    # The same high first effort is allowed for a sufficiently heavy workpiece.
    low = verify(scene(.651), fixed, "success")
    assert 12 < low["max_mean_12_n"] <= low["loads"]["part3"]["limit_n"] == 25
    retry = verify(scene(1.8), park + move(model, 3, 4, (4.5, 8, 14)), "success")
    probes = retry["attempts"][0]["probes"]
    assert len(probes) == 3 and probes[-1]["ready_tick"] and all(p["returned_tick"] for p in probes[:-1])
    heavy = scene(14)
    slip = verify(heavy, park + move(heavy, 3, 3, (22,), height=.18), "violation", "high_return")
    assert slip["attempts"][0]["peak_clearance_m"] < .005
    # Fail at a later station without disturbing a previous placement, then
    # explicitly command its inverse on the same uninterrupted physical history.
    table = scene(partial=True)
    stop = tape + move(table, 2, 2, (4.5, 8, 14, 22))
    partial = verify(table, stop, "clean_stop")
    assert len(partial["transfers"]) == 1 and partial["occupancy"]["part3"] == "pad4"
    returned = partial["attempts"][-1]
    assert returned["outcome"] == "returned" and len(returned["probes"]) == 4
    assert all(p["returned_tick"] and p["dwell_ticks"] >= 6 for p in returned["probes"])
    assert .015 < returned["max_lift_m"] < .03 and returned["max_hand_lateral_m"] < .01
    restored = verify(table, stop + move(table, 4, 3), "clean_stop")
    assert restored["occupancy"] == restored["initial"] and len(restored["transfers"]) == 2
    assert restored["attempts"][:2] == partial["attempts"]
    print("guard audit: probes, loads, release, withdrawal, partial stop and rollback verified")


if __name__ == "__main__":
    main(sys.argv[1] if len(sys.argv) > 1 else "./build/kx")
