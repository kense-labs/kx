"""Check camera-only query selection and the resulting physical teaching evidence."""

from collections import Counter
from hashlib import sha256
import json
from pathlib import Path
import subprocess
import sys
from tempfile import TemporaryDirectory

ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT / "tools"))
import robot_ask_arrange as ask
import robot_teach_arrange as teach
import arrange_control as control
import arrange_vision


def request(kx, folder, *flags, expected=0):
    proc = subprocess.run(
        [sys.executable, "-B", ROOT / "tools/robot_ask_arrange.py", "--kx", kx,
         "--seed", "0", "--pool", "8", "--budget", "3", "--by", "length", "--into", "x",
         "--ranks", "0", "1", "2", "3", "--out", folder, *flags],
        cwd=ROOT, capture_output=True, timeout=60,
    )
    assert proc.returncode == expected, (proc.stdout, proc.stderr)
    return json.loads(proc.stdout)


def inspect(folder, sequential):
    log = json.loads((folder / "selection.json").read_bytes())
    lesson = folder / "lesson"
    reference = (lesson / "reference.json").read_bytes()
    examples = json.loads(reference)["examples"]
    assert sha256(reference).hexdigest() == log["lesson_sha256"]
    assert len(examples) == len(log["rounds"]) == len(list(lesson.glob("demo-*")))
    assert log["selected"][0] == 0 and log["stop"] == "unique"
    pool = {}
    for member in log["candidates"]:
        raw = (folder / member["before"]).read_bytes()
        assert sha256(raw).hexdigest() == member["sha256"]
        scan = json.loads(raw)
        assert set(scan) == {"ray", "width", "height", "fov_y", "aspect", "distances", "rgb"}
        pool[member["seed"]] = scan
    assert list(pool) == list(range(8))
    for i, pair in enumerate(examples):
        row = log["rounds"][i]
        selected = row["selected"]
        assert selected == log["selected"][i] and pair["before"] == pool[selected]
        evidence = json.loads((lesson / f"demo-{i+1:02d}/evidence.json").read_bytes())
        assert evidence["seed"] == selected and evidence["audit"]["success"]
        if i:
            # Reconstruct every bucket without calling choose or reading
            # the selected answer, the machine model or a future example.
            rules = control.learn(examples[:i], lambda _: None)
            scores = {}
            assert [p["seed"] for p in row["candidates"]] == list(pool)
            for candidate in row["candidates"]:
                seed = candidate["seed"]
                view = arrange_vision.observe(pool[seed])
                counts = Counter(control.predict(rule, view) for rule in rules)
                assert candidate["buckets"] == [
                    dict(placement=list(key), count=counts[key]) for key in sorted(counts)
                ]
                scores[seed] = sum(n**2 for n in counts.values())
                assert scores[seed] == candidate["score"]
            winner = next(iter(pool)) if sequential else min(scores, key=scores.get)
            assert winner == selected
            before, after = (arrange_vision.observe(pair[k]) for k in ("before", "after"))
            answer = control.placement(before, after)
            assert sum(control.predict(rule, before) == answer for rule in rules) == row["remaining"]
        else:
            assert not row["candidates"]
        actual = control.learn(examples[:i+1], lambda _: None)
        assert row["remaining"] == log["remaining"][i] == len(actual)
        del pool[selected]
    assert actual == [("length", "x", (0, 1, 2, 3))]
    # Supplying identical unlabelled views must preserve the first tie.
    image = examples[1]["before"]
    index, buckets = ask.choose(examples[:1], [image, image])
    assert index == 0 and buckets[0] == buckets[1]
    return log


def test(kx, root):
    active, seq = root / "active", root / "sequential"
    result = request(kx, active)
    assert result["selected"] == [0, 2] and result["remaining"] == [20, 1]
    assert teach.verify(kx, active / "lesson")["sha256"] == result["sha256"]
    baseline = request(kx, seq, "--sequential")
    assert baseline["selected"] == [0, 1, 2] and baseline["remaining"] == [20, 3, 1]
    a, b = inspect(active, False), inspect(seq, True)
    assert a["candidates"] == b["candidates"]
    assert a["rounds"][1]["candidates"] == b["rounds"][1]["candidates"]
    for extra in (("--budget", "9"), ("--pool", "2"), ("--seed", "2147483647"),
                  ("--ranks", "0", "0", "1", "2")):
        assert not request(kx, root / "bad", *extra, expected=2)["ok"]
        assert not (root / "bad").exists()


if __name__ == "__main__":
    with TemporaryDirectory() as work:
        test(Path(sys.argv[1]).resolve(strict=True), Path(work))
    print("ok camera-only queries, physical lesson and sequential baseline (2 vs 3 examples)")
