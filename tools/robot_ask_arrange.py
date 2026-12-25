"""Ask for physical demonstrations where the surviving visual rules disagree."""

import argparse
from collections import Counter
from hashlib import sha256
import json
from pathlib import Path
import subprocess
from tempfile import TemporaryDirectory

import robot_teach_arrange as teach
import robot_arrange
import arrange_cells
import arrange_control as control
import arrange_hand
import arrange_vision
from sensor_session import run_policy


def choose(examples, frames):
    """Given only observed scan pairs and unlabelled scans, return a local index and partitions."""
    rules = control.learn(examples, lambda _: None)
    partitions = []
    for scan in frames:
        view = arrange_vision.observe(scan)
        counts = Counter(control.predict(rule, view) for rule in rules)
        # With a uniform prior on surviving rules, the expected number left
        # after this answer is sum(count**2) / len(rules). Ties keep input order.
        partitions.append(dict(
            score=sum(n*n for n in counts.values()),
            buckets=[dict(placement=list(key), count=counts[key]) for key in sorted(counts)],
        ))
    if not partitions:
        raise ValueError("no candidates")
    return min(range(len(partitions)), key=lambda i: partitions[i]["score"]), partitions


def preview(kx, seed, paint):
    """Use neutral targets, park the gripper and take exactly one RGB-D picture."""
    scene = arrange_cells.machine(seed, [0, 1, 2, 3])
    if paint:
        teach.recolor(scene, seed)

    def look(request):
        request()
        arrange_hand.park(lambda cmd: request(**cmd))
        return request(**arrange_vision.SCAN)["scan"]

    with TemporaryDirectory() as tmp:
        work = Path(tmp)
        model = work / "model.json"
        teach.save(model, scene)
        return run_policy(teach.cli(kx, model, seed), work, look)


def demonstrate(kx, lesson, number, seed, scene):
    """Request one demonstration and keep its original verified recording."""
    with TemporaryDirectory(dir=lesson) as temp:
        single = Path(temp) / "one"
        teach.build(kx, single, [scene], seed)
        pair, = teach.small_json(single / "reference.json", robot_arrange.MAX_LESSON)["examples"]
        (single / "demo-01").rename(lesson / f"demo-{number:02d}")
        return pair


def build(args):
    if not 1 <= args.budget <= min(args.pool, robot_arrange.MAX_EXAMPLES):
        raise ValueError("budget must be 1..8 and cannot exceed the pool")
    if not 0 <= args.seed <= 2**31 - args.pool:
        raise ValueError("candidate seeds out of range")
    if len(set(args.ranks)) != 4 or not set(args.ranks) <= set(range(5)):
        raise ValueError("expected four distinct ranks in 0..4")
    kx = args.kx.resolve(strict=True)
    out = args.out
    out.mkdir(parents=True, exist_ok=False)
    lesson = out / "lesson"
    lesson.mkdir()
    (out / "pool").mkdir()
    candidates, rounds, examples = [], [], []
    pending = []
    for i in range(args.pool):
        seed = args.seed + i
        name = f"pool/{i:03d}.json"
        scan = preview(kx, seed, args.paint)
        teach.save(out / name, scan)
        candidates.append(dict(seed=seed, before=name, sha256=sha256((out / name).read_bytes()).hexdigest()))
        pending.append((seed, scan))

    for step in range(args.budget):
        evidence = []
        index = 0
        if examples:
            best, partitions = choose(examples, (scan for _, scan in pending))
            evidence = [dict(seed=s, **p) for (s, _), p in zip(pending, partitions)]
            if not args.sequential:
                index = best
        seed, before = pending.pop(index)
        # This is the only call that supplies the hidden teaching recipe.
        scene = teach.machine(seed, args.by, args.into, args.ranks, args.paint)
        pair = demonstrate(kx, lesson, step + 1, seed, scene)
        if pair["before"] != before:
            raise ValueError("selected candidate and teacher initial scans differ")
        examples.append(pair)
        remaining = len(control.learn(examples, lambda _: None))
        rounds.append(dict(selected=seed, remaining=remaining, candidates=evidence))
        if remaining == 1:
            break

    teach.save(lesson / "reference.json", robot_arrange.validate(dict(examples=examples)))
    result = teach.result(lesson, len(examples))
    summary = dict(
        mode="sequential" if args.sequential else "disagreement",
        seed=args.seed, pool=args.pool, budget=args.budget,
        selected=[r["selected"] for r in rounds],
        remaining=[r["remaining"] for r in rounds],
        stop="unique" if remaining == 1 else "budget",
        lesson_sha256=result["sha256"],
    )
    teach.save(out / "selection.json", dict(summary, candidates=candidates, rounds=rounds))
    return dict(result, **summary)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--kx", type=Path, default=teach.ROOT / "build/kx")
    parser.add_argument("--seed", type=int, default=0, help="first pool member and first demonstration")
    parser.add_argument("--pool", type=int, default=8, help="total parked scenes, including the first")
    parser.add_argument("--budget", type=int, default=3, help="maximum number of teacher runs (1..8)")
    parser.add_argument("--by", choices=control.ITEM_KEYS, default="length")
    parser.add_argument("--into", choices=control.PAD_KEYS, default="x")
    parser.add_argument("--ranks", nargs=4, type=int, default=[0, 1, 2, 3])
    parser.add_argument("--paint", action="store_true", help="give each table an independent palette")
    parser.add_argument("--sequential", action="store_true", help="take candidates in order instead")
    parser.add_argument("--out", type=Path, required=True, help="new evidence directory")
    args = parser.parse_args()
    try:
        print(json.dumps(build(args), allow_nan=False))
        return 0
    except (OSError, ValueError, RuntimeError, KeyError, subprocess.SubprocessError,
            teach.robot_agent.Failure, teach.trace.Invalid) as exc:
        print(json.dumps(dict(ok=False, error=str(exc))))
        return 2


if __name__ == "__main__":
    raise SystemExit(main())
