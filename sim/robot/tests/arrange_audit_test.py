"""True KX transports and native-goal successes that must fail the handoff audit."""
from copy import deepcopy
from hashlib import sha256
import json
from pathlib import Path
import subprocess
import sys
import tempfile

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "examples"))
import arrange_audit as audit
import arrange_cells
import arrange_hand
import sensor_session


def record(kx, scene, sources):
    """Follow a chosen sequence of occupied pads with real gripper feedback."""
    positions = {b["id"]: b["pos"][::2] for b in scene["bodies"]}

    def plan(request):
        request()

        def call(command):
            return request(**command)

        arrange_hand.park(call)
        empty = 4
        for source in sources:
            arrange_hand.transfer(call, positions[f"pad{source}"], positions[f"pad{empty}"])
            empty = source
        arrange_hand.park(call)

    with tempfile.TemporaryDirectory() as tmp:
        folder = Path(tmp)
        model = folder / "model.json"
        model.write_text(json.dumps(scene))
        sensor_session.run_policy([kx, "robot", "run", model, "--sensors-only"], folder, plan)
        return [json.loads(line) for line in (folder / "actions.jsonl").read_bytes().splitlines()]


def confirm(kx, scene, commands, result):
    """Independently split the commands and match native frames and physical touch."""
    with tempfile.TemporaryDirectory() as tmp:
        model, path = Path(tmp) / "model.json", Path(tmp) / "script.jsonl"
        model.write_text(json.dumps(scene))
        with path.open("w") as out:
            for cmd in commands:
                print(json.dumps(dict(cmd, ticks=1)), file=out)
                for _ in range(cmd["ticks"]-1):
                    print('{"op":"step","ticks":1}', file=out)
        digest = sha256()
        move, = result["transfers"]
        forces = []
        with subprocess.Popen([kx, "robot", "run", model, "--script", path, "--require-held"],
                              stdout=subprocess.PIPE) as proc:
            for i, line in enumerate(proc.stdout):
                digest.update(line)
                state = json.loads(line)
                assert state["tick"] == i
                contacts = set(state["bodies"][move["piece"]]["contacts"])
                if move["lift_tick"] <= i < move["land_tick"]:
                    assert contacts == {"finger1", "finger2"}
                    forces.append(sum(v["force"] for v in state["touch"].values()))
                if i == move["land_tick"]:
                    assert contacts == {"finger1", "finger2", "pad4"}
                if i >= move["release_tick"]:
                    assert contacts == {"pad4"}
            assert not proc.wait()
        assert digest.hexdigest() == result["frames_sha256"] and i == result["ticks"]
        assert min(forces) == move["min_force_n"] and len(forces) == move["air_ticks"]


def transfers(kx):
    # Swap two disjoint pairs, starting with the second pair. No prescribed
    # checkpoint order, and the same part can use the empty pad twice.
    scene = arrange_cells.machine(0, [1, 0, 3, 2])
    commands = record(kx, scene, [2, 3, 4, 0, 1, 4])
    result = audit.audit(kx, scene, commands)
    assert result["success"] and not result["first_violation"], result
    assert result["independent_ticks"] >= 60 and result["occupancy"] == result["targets"]
    moves = result["transfers"]
    assert [m["piece"] for m in moves] == ["part2", "part3", "part2", "part0", "part1", "part0"]
    for m in moves:
        assert m["touch_tick"] <= m["grip_tick"] < m["lift_tick"] < m["land_tick"] < m["release_tick"]
        assert m["min_force_n"] > 2 and m["min_carry_clearance_m"] >= .04
        assert m["carry_ticks"] > 0 and m["landing_speed_m_s"] is not None

    # A solved permutation must be allowed to remain solved without any grasp.
    solved = arrange_cells.machine(2, [0, 1, 2, 3])
    for short in ([], [dict(op="step", ticks=60)]):
        partial = audit.audit(kx, solved, short)
        assert not partial["success"] and not partial["physical"] and not partial["transfers"]
    still = audit.audit(kx, solved, [dict(op="step", ticks=130)])
    assert still["success"] and not still["transfers"] and still["max_idle_drift_m"] < .01


def counterexamples(kx):
    scene = arrange_cells.machine(0, [0, 1, 2, 4])
    commands = record(kx, scene, [3])
    good = audit.audit(kx, scene, commands)
    assert good["success"] and good["physical"] and good["arranged"], good
    confirm(kx, scene, commands, good)
    # Only the colours change. With the same commands the mechanical evidence
    # must be identical, including every frame of the physics-only replay.
    painted = deepcopy(scene)
    for body in painted["bodies"]:
        if body["id"].startswith(("part", "pad")):
            body["rgb"] = body["rgb"][1:] + body["rgb"][:1]
    assert audit.audit(kx, painted, commands) == good

    def reject(script, reason):
        report = audit.audit(kx, scene, script)
        assert report["physical"] and not report["arranged"] and not report["success"], report
        assert reason in report["reasons"] and report["first_violation"][reason] <= report["ticks"]
        return report

    # Opening over the pad from full transit height or just above its surface
    # can still leave the part stable at the right coordinates by the end.
    drop = commands[:-6] + commands[-4:]
    for script in (drop, commands[:-5] + commands[-4:]):
        bad = reject(script, "early_release")
        assert bad["transfers"][0]["land_tick"] is None and bad["independent_ticks"] >= 60
    # A tiny lift avoids the gap between pads but lacks safe carrying clearance.
    low = deepcopy(commands)
    lift = next(c for c in low if c.get("set", {}).get("lower") == .22)
    lift["set"]["lower"] = .704
    assert reject(low, "dragged")["transfers"][0]["min_carry_clearance_m"] < .04
    # Barely opening, then leaving the jaws beside the workpiece, is insufficient.
    assert reject(commands[:-3], "not_withdrawn")["withdraw_m"] < .04
    # Grip a different stationary part and release it back into the same place.
    wrong = record(kx, scene, [1])
    reject(wrong[:5] + wrong[-4:] + commands, "disturbed_fixed")

    # Lower onto an occupied station. Both the attempted contact and displaced
    # idle workpiece must be detected even though no action ends mid-impact.
    occupied = deepcopy(commands)
    pos = next(b["pos"] for b in scene["bodies"] if b["id"] == "pad2")
    for cmd in occupied[6:-7]:
        if "x" in cmd["set"]:
            cmd["set"].update(x=pos[0]+.4, z=pos[2])
    crash = audit.audit(kx, scene, occupied)
    assert not crash["success"] and {"unexpected_contact", "idle_motion"} <= set(crash["reasons"])
    for prefix in ([], commands[:5], commands[:-4]):
        early = audit.audit(kx, scene, prefix)
        assert not early["success"] and early["independent_ticks"] == 0
        json.dumps(early, allow_nan=False)

    with tempfile.TemporaryDirectory() as tmp:
        root = Path(tmp)
        (root / "model.json").write_text(json.dumps(scene))
        for script in (commands, drop):
            scan = dict(op="scan", ray="cam", width=64, height=48, rgb=True)
            (root / "actions.jsonl").write_text("".join(json.dumps(c)+"\n" for c in [scan, *script]))
            row = dict(method="arrange", success=True)
            assert audit.grade(row, kx, root) is row
            if script is commands:
                assert row["arrange"] == good and row["success"]
            else:
                assert not row["success"] and row["error"] == "arrange_failed"
        failure = dict(method="arrange", success=False, error="stopped")
        audit.grade(failure, kx, root)
        assert not failure["success"] and failure["error"] == "stopped"
        assert audit.grade(dict(method="other"), kx, root) == {"method": "other"}


def invalid():
    scene = arrange_cells.machine(1)
    forged = deepcopy(scene)
    forged["checkpoints"][0]["maintain"] = False
    altered = deepcopy(scene)
    next(b for b in altered["bodies"] if b["id"] == "pad1")["surface_velocity"] = [1, 0, 0]
    actuator = dict(type="weld", a="palm", b="part3", id="cheat", anchor=[0, .4, 0])
    kick = dict(tick=42, link="part3", impulse=[0, 1, 0])
    for bad in (forged, altered, dict(scene, impulses=[kick]), dict(scene, gravity=0),
                dict(scene, drives=scene["drives"] + [actuator])):
        try:
            audit.validate(bad)
        except ValueError:
            continue
        raise AssertionError("accepted an invalid arrangement fixture")


if __name__ == "__main__":
    engine = Path(sys.argv[1]).resolve(strict=True)
    invalid()
    transfers(engine)
    counterexamples(engine)
    print("ok arrangement transfers, idle parts, early release, obstacles, occupancy and native replay")
