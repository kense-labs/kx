"""Check planning, perception-only teaching, counterfactual goals and evidence integrity."""

from collections import deque
from itertools import permutations
import json
from pathlib import Path
import shutil
import subprocess
import sys
from tempfile import TemporaryDirectory

from use_verify_test import KX, ROOT, CHECK, alter, check, record

sys.path.insert(0, str(ROOT / "tools"))
import arrange_control as control
import robot_arrange
import robot_teach_arrange as teacher

PROMPT = "按示范重新摆放工件"


def shortest_paths():
    """Independent vacancy graph without the policy's pruning of placed items."""
    states = list(permutations(range(5), 4))
    neighbours = {
        s: {
            tuple((10 - sum(s)) if k == i else v for k, v in enumerate(s))
            for i in range(4)
        }
        for s in states
    }
    for start in states:
        depth = {start: 0}
        queue = deque([start])
        while queue:
            state = queue.popleft()
            for nxt in neighbours[state] - depth.keys():
                queue.append(nxt)
                depth[nxt] = depth[state] + 1
        for goal in states:
            path = control.plan(start, goal)
            assert len(path) == depth[goal]
            state = list(start)
            for piece, source, destination in path:
                assert state[piece] == source and destination not in state
                state[piece] = destination
            assert tuple(state) == goal


def load(path):
    return json.loads(path.read_bytes())


def row(path):
    return load(path / "summary.json")["rounds"][0]


def verify(session, lesson, code=0):
    p = subprocess.run(
        [sys.executable, "-B", CHECK, session, "--kx", KX, "--demonstration", lesson],
        capture_output=True,
        timeout=60,
    )
    result = json.loads(p.stdout)
    assert p.returncode == code and not p.stderr, (p.returncode, result)
    if not code:
        assert result["ok"] and result["success"] and result["demonstration_identical"]
    return result


def rejects(fn, message):
    try:
        fn()
    except ValueError as exc:
        assert str(exc) == message, exc
        return
    raise AssertionError(message)


def terminal(session, stop):
    check(session, success=False)
    assert row(session)["stop"] == stop, row(session)
    for cmd in map(
        json.loads, (session / "round-01/actions.jsonl").read_bytes().splitlines()
    ):
        assert not any(cmd.get("set", {}).get(k) for k in ("lower", "jaw1", "jaw2"))


def exercise(root):
    lesson, swap = root / "lesson", root / "swap"
    order = [0, 1, 2, 3]
    for d, by, ranks in [(lesson, "length", order), (swap, "x", [1, 0, 3, 2])]:
        scenes = [teacher.machine(i, by, "x", ranks) for i in range(3)]
        teacher.build(KX, d, scenes, 0)
    model = root / "machine.json"
    teacher.save(model, teacher.machine(35, "length", "x", order, True))

    run = root / "student"
    record(run, model, PROMPT, "--seed", "35", "--demonstration", lesson)
    verify(run, lesson)
    assert verify(run, swap, 3)["error"] == "demonstration_mismatch"
    check(run)
    learned = row(run)["lesson"]
    assert learned["planned_lifts"] == learned["confirmed"] == 5
    assert learned["rules"] == [dict(by="length", into="x", ranks=order)]
    assert row(run)["arrange"]["success"]
    folder = run / "round-01"
    assert set(load(folder / "job.json")) == {"instruction", "reference"}
    alter(
        run,
        "summary.json",
        lambda s: s["rounds"][0]["lesson"].update(confirmed=8),
        "session_summary_mismatch",
    )
    saved = lesson / "demo-01/evidence.json"
    original = saved.read_bytes()
    saved.write_text(json.dumps(dict(load(saved), seed=9)))
    rejects(lambda: teacher.verified_reference(KX, lesson), "changed_demonstration")
    saved.write_bytes(original)
    other = root / "same-goal"
    record(
        other,
        model,
        PROMPT,
        "--seed",
        "35",
        "--reference",
        swap / "reference.json",
        success=False,
    )
    check(other, success=False)
    assert row(other)["lesson"]["destinations"] == [1, 0, 3, 2]
    assert row(other)["lesson"]["confirmed"] == 6
    assert row(other)["arrange"]["occupancy"] != row(run)["arrange"]["occupancy"]

    def first(path):
        return (path / "round-01/input.jsonl").read_bytes().splitlines()[:4]

    assert len(first(run)) == 4 and first(other) == first(run)
    pairs = load(lesson / "reference.json")["examples"]
    for n, alternatives in [(1, 20), (2, 3)]:
        path = root / f"short{n}.json"
        teacher.save(path, dict(examples=pairs[:n]))
        early = root / f"stop{n}"
        record(early, model, PROMPT, "--seed", "35", "--reference", path, success=False)
        terminal(early, "ambiguous_examples")
        assert row(early)["lesson"]["alternatives"] == alternatives

    ambiguous = root / "inconsistent.json"
    other_pairs = load(swap / "reference.json")["examples"]
    assert pairs[0]["before"] == other_pairs[0]["before"]
    teacher.save(ambiguous, dict(examples=[pairs[0], other_pairs[0]]))
    record(root / "conflict", model, PROMPT, "--reference", ambiguous, success=False)
    terminal(root / "conflict", "inconsistent_examples")
    record(
        root / "blind",
        model,
        PROMPT,
        "--dropout",
        "1",
        "--reference",
        lesson / "reference.json",
        success=False,
    )
    terminal(root / "blind", "missing_surface")
    rejects(
        lambda: robot_arrange.validate(dict(examples=pairs * 3)),
        "invalid_arrange_examples",
    )
    rejects(
        lambda: robot_arrange.validate(dict(examples=[dict(pairs[0], order=order)])),
        "invalid_arrange_pair",
    )
    pairs[0]["before"]["goal"] = order
    rejects(
        lambda: robot_arrange.validate(dict(examples=pairs)), "invalid_arrange_frame"
    )

    # Keep the entire successful physical tape but substitute a second final
    # scan for the original pre-contact scan. This must not qualify as a lesson.
    copied = root / "recorded"
    teacher.build(KX, copied, [folder], 35)
    teacher.verify(KX, copied)
    bogus = root / "bogus"
    shutil.copytree(copied / "demo-01", bogus)
    tape = bogus / "actions.jsonl"
    commands = tape.read_bytes().splitlines(keepends=True)
    motions = [x for x in commands if json.loads(x)["op"] != "scan"]
    tape.write_bytes(b"".join(motions + [commands[-1]] * 2))
    rejects(
        lambda: teacher.build(KX, root / "invalid", [bogus], 35),
        "missing_precontact_view",
    )


if __name__ == "__main__":
    with TemporaryDirectory() as name:
        exercise(Path(name))
    shortest_paths()
    print(
        "14,400 shortest paths, changed lesson on identical model, abstentions and provenance verified"
    )
