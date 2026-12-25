"""Verify independent physical switches, timing diversity and release under repeat loads."""

import argparse
import json
import subprocess
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT / "sim/robot/examples"))
import keyboard

MOTORS = tuple(f"m{i}" for i in range(8))
SWITCHES = tuple(f"k{i}" for i in range(8))


def step(n, target=None, axes=MOTORS):
    return {"op": "step", "ticks": n, "set": {} if target is None else dict.fromkeys(axes, target)}


def run(kx, path, scene, tape, *args):
    path.write_text(json.dumps(scene))
    lines = subprocess.check_output(
        [kx, "robot", "run", path, *args],
        text=True,
        timeout=15,
        input="".join(json.dumps(row) + "\n" for row in tape),
    )
    states = list(map(json.loads, lines.splitlines()))
    assert len(states) == len(tape) + 1 and all(r["ok"] for r in states)
    return states


def key_by_key(kx, path, kind, wiring):
    scene = keyboard.machine(kind, 17, wiring)
    assert "score" not in scene
    moves = [d for d in scene["drives"] if not d.get("passive")]
    assert tuple(d["id"] for d in moves) == MOTORS
    mapping = [int(d["b"][-1]) for d in moves]
    assert sorted(mapping) == list(range(8))
    assert (mapping == list(range(8))) == (wiring == 0)
    commands = [step(48)]
    for name in MOTORS:
        commands.extend([step(32, 0.18, [name]), step(76, 0, [name])])
    rows = run(kx, path, scene, commands, "--sensors-only")
    events = []
    for i, key in enumerate(mapping):
        down, up = rows[2 + 2 * i : 4 + 2 * i]
        assert tuple(down["drives"]) == MOTORS
        assert tuple(down["switches"]) == SWITCHES
        assert {k for k, s in down["switches"].items() if s["down"]} == {f"k{key}"}
        assert not any(s["down"] for s in up["switches"].values())
        record = up["switches"][f"k{key}"]
        assert record["count"] == 1
        events.append({"key": f"k{key}", "start": record["pressed_at"], "stop": record["released_at"]})
    # Score the measured sequence, then confirm adding the evaluator does not
    # alter any observation delivered to a restricted controller.
    scene["score"] = {"end": rows[-1]["tick"], "tolerance": 1, "events": events}
    assert run(kx, path, scene, commands, "--sensors-only") == rows
    end = run(kx, path, scene, commands, "--require-held")[-1]
    assert end["score"]["success"] and end["score"]["matched"] == 8
    assert all(pair["ticks"] > 0 for pair in end["touch_pairs"])


def remove_stop(kx, path, kind):
    # The motor can still move the workpiece but no electrical edge may be
    # synthesized by commanded travel when its physical stop is absent.
    scene = keyboard.machine(kind)
    stop = next(b for b in scene["bodies"] if b["id"] == "stop0")
    stop["pos"][0] = -3
    end = run(kx, path, scene, [step(96, 0.18, ["m0"])])[-1]
    assert "key0" in end["bodies"]["hammer0"]["contacts"]
    assert end["switches"]["k0"]["count"] == 0 and end["touch_pairs"][0]["ticks"] == 0


def chords(kx, path, kind, n):
    attack, release, repeated = [], [], []
    intervals = (10, 20, 30, 40, 64, 10, 84)
    for rig in range(n):
        wiring = rig * 19 % 97
        scene = keyboard.machine(kind, rig, wiring)
        assert scene == keyboard.machine(kind, rig, wiring)
        commands = [step(80), step(35, 0.18), step(315), step(84, 0)]
        for gap in intervals:
            commands.extend([step(26, 0.18), step(gap, 0)])
        rows = run(kx, path, scene, commands, "--require-held")
        assert rows[-1]["goal"]["held"] >= scene["goal"]["hold"]
        for row in rows:
            for i in range(8):
                bodies = row["bodies"]
                assert set(bodies[f"hammer{i}"]["contacts"]) <= {f"key{i}"}
                assert set(bodies[f"key{i}"]["contacts"]) <= {f"hammer{i}", f"stop{i}"}
        for i, key in enumerate(SWITCHES):
            states = [r["switches"][key] for r in rows]
            assert states[1]["count"] == 0
            assert states[2] == states[3] and states[3]["down"]
            assert states[2]["released_at"] == -1 and states[3]["count"] == 1
            assert not states[4]["down"] and states[4]["count"] == 1
            attack.append(states[2]["pressed_at"] - rows[1]["tick"])
            release.append(states[4]["released_at"] - rows[3]["tick"])
            contact = rows[3]["touch_pairs"][i]
            assert contact["pair"] == [f"key{i}", f"stop{i}"]
            assert contact["longest"] >= 320
            for j, _ in enumerate(intervals):
                index = 5 + 2 * j
                down, up = states[index : index + 2]
                assert down["down"] and not up["down"] and down["count"] == up["count"] == j + 2, (
                    kind,
                    rig,
                    key,
                    j,
                )
                repeated.append(down["pressed_at"] - rows[index - 1]["tick"])
                release.append(up["released_at"] - rows[index]["tick"])
    assert 5 <= min(attack) and max(attack) <= 21 and len(set(attack)) >= 5
    assert 2 <= min(release) and max(release) <= 10 and len(set(release)) >= 2
    assert 3 <= min(repeated) and max(repeated) <= 22
    print(
        json.dumps(
            {
                "kind": kind,
                "rigs": n,
                "strokes": len(attack) + len(repeated),
                "first": [min(attack), max(attack)],
                "repeat": [min(repeated), max(repeated)],
                "release": [min(release), max(release)],
            }
        )
    )


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("kx", type=Path, nargs="?", default=ROOT / "build/kx")
    parser.add_argument("--rigs", type=int, default=16)
    args = parser.parse_args()
    if not 8 <= args.rigs <= 4096:
        parser.error("Use 8 to 4096 rigs")
    for options in ({"kind": "unknown"}, {"rig": -1}, {"wiring": True}):
        try:
            keyboard.machine(**options)
        except ValueError:
            pass
        else:
            raise AssertionError(options)
    work = ROOT / "build/keys-lab"
    work.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=work) as tmp:
        path = Path(tmp) / "keys.json"
        for kind in keyboard.KINDS:
            for mask in (0, 7):
                key_by_key(args.kx, path, kind, mask)
            remove_stop(args.kx, path, kind)
            chords(args.kx, path, kind, args.rigs)


if __name__ == "__main__":
    main()
