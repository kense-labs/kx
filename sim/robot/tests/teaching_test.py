"""Blinded instruction induction and negative feedback through sensor-only KX trials."""

import json
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

from evaluate_route import ROOT, episode
from evaluate_teaching import EXPECTED, NAME, SOURCE, TASKS
import instructions
import lesson

KX = Path(sys.argv[1] if len(sys.argv) > 1 else "./build/kx").resolve()


def invoke(tool, *args, code=0):
    proc = subprocess.run(
        [sys.executable, "-B", ROOT / "tools" / ("robot_" + tool + ".py"), *args],
        capture_output=True,
        timeout=45,
    )
    assert proc.returncode == code and not proc.stderr, (
        proc.returncode,
        proc.stdout[-500:],
        proc.stderr[-300:],
    )
    return json.loads(proc.stdout)


def refusal(folder, *args):
    out = folder / "never.json"
    report = invoke("teach", NAME, *args, "--out", out, code=2)
    assert not report["ok"] and not out.exists()


def teach(folder):
    # Only these raw sensor files survive. No model, command, score or even
    # requested operation is available to the learner.
    a, b = folder / "1.jsonl", folder / "2.jsonl"
    for kind, seed, path in (("scara", 3, a), ("plotter", 4, b)):
        with tempfile.TemporaryDirectory(dir=folder) as d:
            out = Path(d) / "run"
            r = episode(kind, SOURCE, out, kx=KX, seed=seed, depth=True)
            assert r["success"] and not r["policy_stop"] and r["passed"] == 6
            shutil.copyfile(out / "observations.jsonl", path)
            assert all(
                '"' + k + '":' not in path.read_text()
                for k in ("rgb", "labels", "checkpoints", "ids", "goal")
            )
    first = folder / "first.json"
    before = folder / "before.json"
    after = folder / "after.json"
    pending = folder / "pending.json"
    direct = folder / "direct.json"
    r = invoke("teach", NAME, "--example", a, "--out", first)
    assert not r["ready"] and len(r["questions"]) == 4 and r["program"] is None
    r = invoke(
        "task", "skew", NAME, "--lesson", first, "--out", folder / "unused", "--kx", KX, code=2
    )
    assert "Ambiguous" in r["error"] and not (folder / "unused").exists()
    r = invoke("teach", NAME, "--load", first, "--example", b, "--out", before)
    assert r["ready"] and r["program"] == instructions.compile_task(SOURCE)
    old = before.read_bytes()
    r = invoke(
        "teach",
        NAME,
        "--load",
        before,
        "--attempt",
        a,
        "--feedback",
        "第二步目标区选错了",
        "--out",
        pending,
    )
    assert not r["ready"] and r["questions"] == [
        dict(step=2, field="target", choices=["nearest", "rightmost"])
    ]
    r = invoke(
        "teach",
        NAME,
        "--load",
        pending,
        "--attempt",
        b,
        "--feedback",
        "step 2 target is wrong",
        "--out",
        after,
    )
    assert r["ready"] and r["program"] == instructions.compile_task(EXPECTED)
    direct_result = invoke(
        "teach", NAME, "--load", before, "--feedback", "第2步目标区改成最近的", "--out", direct
    )
    assert r == direct_result and before.read_bytes() == old
    refusal(folder, "--load", before, "--feedback", "第3步圆片改成最近的")
    refusal(folder, "--load", before, "--feedback", "第2步目标区选错了")
    refusal(folder, "--load", before, "--feedback", "step 2 target should be red")
    refusal(folder, "--load", before, "--example", a, "--attempt", a)
    refusal(folder, "--load", after, "--example", a)
    invoke("teach", NAME, "--example", a, "--out", before, code=2)
    assert old == before.read_bytes()
    print(
        "ok induction from two anonymous traces, ambiguity refusal and contrasting negative feedback"
    )
    return before, after


def compare(folder, before, after):
    original, wrong, right, paint = (folder / k for k in ("original", "wrong", "right", "paint"))
    flags = ["--seed", "8", "--variant", "3", "--wiring", "7", "--post", "returning", "--kx", KX]
    results = []
    for out, model, goal in (
        (original, before, SOURCE),
        (wrong, before, EXPECTED),
        (right, after, EXPECTED),
        (paint, after, EXPECTED),
    ):
        r = invoke(
            "task",
            "compass",
            NAME,
            *flags,
            "--lesson",
            model,
            "--expect",
            goal,
            "--out",
            out,
            "--paint",
            "151" if out == paint else "0",
            code=3 if out == wrong else 0,
        )
        results.append(r)
        assert (
            r["replay_identical"]
            and not r["policy_stop"]
            and r["passed"] == (3 if out == wrong else 6)
        )
        assert (out / "lesson.json").read_bytes() == model.read_bytes()
        assert invoke("decisions", out)["ok"]
    assert not results[1]["success"] and results[1]["safety"]["violation_at"] > 0
    assert results[2]["success"] and results[2]["safety"]["violation_at"] == -1
    for name in ("observations.jsonl", "actions.jsonl", "policy.stderr"):
        assert (original / name).read_bytes() == (wrong / name).read_bytes()
        assert (right / name).read_bytes() == (paint / name).read_bytes()
    assert (wrong / "model.json").read_bytes() == (right / "model.json").read_bytes()
    assert (wrong / "actions.jsonl").read_bytes() != (right / "actions.jsonl").read_bytes()
    assert (right / "model.json").read_bytes() != (paint / "model.json").read_bytes()
    assert (right / "audit.jsonl").read_bytes() == (paint / "audit.jsonl").read_bytes()
    (paint / "lesson.json").write_bytes(before.read_bytes())
    assert invoke("decisions", paint, code=2)["error"] == "invalid_lesson"
    for name, args in (
        ("other", ["--lesson", after]),
        ("按红键", ["--depth"]),
        ("按最近的键", ["--expect", EXPECTED]),
    ):
        invoke("task", "skew", name, *args, "--out", folder / "unused", "--kx", KX, code=2)
        assert not (folder / "unused").exists()
    print(
        "ok hidden scoring intervention, changed lesson on identical model, recolour and decision replay"
    )


def malformed(folder):
    lines = (folder / "1.jsonl").read_bytes().splitlines(keepends=True)
    states = list(map(json.loads, lines))
    index = next(i for i, r in enumerate(states) if r["touch"]["tip"]["contact"])
    other = max(i for i, r in enumerate(states) if "scan" in r)

    def reject(rows):
        try:
            lesson.infer(rows)
        except (RuntimeError, ValueError):
            return
        raise AssertionError("Taught an invalid trace")

    for rows in ([], lines[:-1], lines[1:], lines[: index + 3], lines[:2] + lines[1:]):
        reject(rows)

    def replace(i, mutate):
        row = json.loads(lines[i])
        mutate(row)
        copy = lines[:]
        copy[i] = json.dumps(row).encode() + b"\n"
        reject(copy)

    replace(-1, lambda r: r["drives"]["j0"].update(speed=float("nan")))
    replace(-1, lambda r: r["drives"]["j0"].update(angle=1.5))
    replace(-1, lambda r: r.update(goal={}))
    replace(1, lambda r: r["touch"]["tip"].update(contact=True, force=5))
    replace(index, lambda r: r["touch"]["tip"].update(force=True))
    replace(index - 1, lambda r: r["scan"].update(rgb=[]))
    replace(index - 1, lambda r: r.update(scan=states[other]["scan"]))
    print("ok incomplete, stale, malformed and extra-contact teaching data rejected")


def varied(folder):
    # Include two deliveries, repeated keys, re-engaging a moved puck and
    # remapping a previous depth-only calibration under reversed wiring.
    memory = None
    for i in (1, 3, 5, 6, 7):
        out = folder / str(i)
        r = episode(
            "skew",
            TASKS[i],
            out,
            kx=KX,
            seed=97 + i,
            variant=140 + i,
            post="returning",
            wiring=i,
            load=memory,
        )
        assert r["success"] and not r["policy_stop"]
        if memory:
            assert r["identification"]["reused"]
        memory = out / "experience.json"
        inferred, _ = lesson.observe(out)
        expected = instructions.compile_task(TASKS[i])
        assert len(inferred) == len(expected)
        for actual, want in zip(inferred, expected):
            assert actual["op"] == want["op"]
            assert all(want[k] in actual[k] for k in instructions.FIELDS[want["op"]])
    print(
        "ok raw demonstrations with repeated keys, two deliveries, moved objects and warm calibration"
    )


if __name__ == "__main__":
    with tempfile.TemporaryDirectory() as d:
        root = Path(d)
        compare(root, *teach(root))
        malformed(root)
        varied(root)
