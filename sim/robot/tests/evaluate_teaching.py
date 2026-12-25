"""Depth-only workshop trials and a blinded, paired intervention on learned intent."""

import argparse
from concurrent.futures import ThreadPoolExecutor
import hashlib
import itertools
import json
import math
from pathlib import Path
from statistics import median
import tempfile

from evaluate_discovery import inspect
from evaluate_route import episode, route
import instructions
import lesson

NAME = "分料出库"
SOURCE = "先按左边的键，再把最近的圆片推到最远的目标区，最后按右边的键"
EXPECTED = "先按左边的键，再把最近的圆片推到最近的目标区，最后按右边的键"
TASKS = (
    SOURCE,
    "把最左边的圆片推到最右边的目标区",
    "按最远的键，再把最远的圆片推到最近的目标区",
    "把最近的圆片推到最近的目标区，再把最远的圆片推到最远的目标区",
    "push the rightmost puck to the leftmost target",
    "先把最远的圆片推到最近的目标区，然后把最近的圆片推到最远的目标区",
    "press the nearest key twice, then push the farthest puck to the nearest target",
    "把最远的圆片推到最近的目标区，再把最远的圆片推到最远的目标区",
)


def train(root, kx):
    """Demonstrations and binary corrections share no scene inputs with the learner."""
    a, b = root / "a", root / "b"
    for kind, seed, out in (("scara", 3, a), ("plotter", 4, b)):
        report = episode(kind, SOURCE, out, kx=kx, depth=True, seed=seed)
        check(out, report)
        if not report["success"] or report["policy_stop"]:
            raise RuntimeError("Teacher demonstration failed")

    def learn(file, prior=None, positive=None, negative=None):
        data = lesson.update(
            NAME,
            root / prior if prior else None,
            [positive / "observations.jsonl"] if positive else [],
            ["第2步目标区选错了"] if negative else [],
            negative / "observations.jsonl" if negative else None,
        )
        with (root / file).open("x") as f:
            json.dump(data, f, indent=2, ensure_ascii=False)
            f.write("\n")
        return data

    single = learn("one.json", positive=a)
    baseline = learn("before.json", "one.json", positive=b)
    first = learn("partial.json", "before.json", negative=a)
    after = learn("after.json", "partial.json", negative=b)
    if (
        len(lesson.questions(single)) != 4
        or len(lesson.questions(first)) != 1
        or lesson.program(baseline) != instructions.compile_task(SOURCE)
        or lesson.program(after) != instructions.compile_task(EXPECTED)
    ):
        raise RuntimeError("Unexpected learned interpretation")
    return root / "before.json", root / "after.json"


def digest(file):
    return hashlib.sha256(file.read_bytes()).hexdigest()


def check(folder, report):
    row, frame = inspect(folder, report)
    for line in (folder / "observations.jsonl").read_bytes().splitlines():
        if b'"rgb":' in line or b'"ids":' in line or b'"labels":' in line:
            raise RuntimeError("Expected colourless observations")
    if any(
        a.get("rgb") for a in map(json.loads, (folder / "actions.jsonl").read_bytes().splitlines())
    ):
        raise RuntimeError("Colour was requested")
    shape = json.loads((folder / "model.json").read_bytes())
    bodies = {b["id"]: b for b in shape["bodies"]}
    survey = next(
        (
            e
            for e in map(json.loads, (folder / "policy.stderr").read_bytes().splitlines())
            if e["event"] == "survey"
        ),
        None,
    )
    errors = {}
    if survey:
        for label, items in (
            ("keys", ("red", "gold")),
            ("pucks", ("blue", "violet")),
            ("targets", ("target_green", "target_gold")),
        ):
            truth = sorted(bodies[k]["pos"][::2] for k in items)
            errors[label] = [math.dist(a, b) for a, b in zip(truth, sorted(survey[label].values()))]
    row.update(
        variant=report["variant"],
        paint=report["paint"],
        survey_errors_m=errors,
        lesson_sha256=report.get("lesson_sha256"),
        sides=[len(bodies[k]["shapes"]) - 1 for k in ("blue", "violet")],
        model_sha256=digest(folder / "model.json"),
    )
    return row, frame


def batch(args, job, lessons):
    kind, i = job
    seed = args.seed + i
    opts = dict(
        depth=True,
        kx=args.kx,
        seed=seed,
        rig=args.rig + i,
        post="returning",
        variant=args.variant + i,
        wiring=i % 8,
    )
    with tempfile.TemporaryDirectory(dir=args.out) as tmp:
        root = args.out if args.keep or i == 0 else Path(tmp)
        rows = []

        def trial(label, task, **kw):
            folder = root / f"{kind}-{seed}-{label}"
            result = episode(kind, task, folder, **opts, **kw)
            row, frame = check(folder, result)
            rows.append(dict(condition=label, **row))
            return folder, frame

        if lessons is None:
            trial("workshop", TASKS[i % len(TASKS)])
        else:
            old, before = trial("before", NAME, lesson=lessons[0], expect=EXPECTED)
            new, after = trial("after", NAME, lesson=lessons[1], expect=EXPECTED)
            paint, _ = trial("repaint", NAME, lesson=lessons[1], expect=EXPECTED, paint=1 + seed)
            if rows[0]["model_sha256"] != rows[1]["model_sha256"] or before != after:
                raise RuntimeError("Different test worlds or initial observations")
            models = [json.loads((p / "model.json").read_bytes()) for p in (paint, new)]
            colors = [[b.pop("rgb") for b in model["bodies"]] for model in models]
            if models[0] != models[1] or colors[0] == colors[1]:
                raise RuntimeError("Repainting changed more than colour")
            for name in ("observations.jsonl", "actions.jsonl", "audit.jsonl", "policy.stderr"):
                if digest(new / name) != digest(paint / name):
                    raise RuntimeError("Appearance affected behaviour")
            rows[2]["identical"] = True
        return rows


def summarize(rows):
    errors = [v for row in rows for v in row["final_errors_m"]]
    return dict(
        trials=len(rows),
        completed=sum(r["success"] and not r["policy_stop"] for r in rows),
        passed=sum(r["success"] for r in rows),
        stops=sum(bool(r["policy_stop"]) for r in rows),
        violations=sum(r["safety"]["violation_at"] >= 0 for r in rows),
        replays=sum(r["replay_identical"] for r in rows),
        identical_repaints=sum(r.get("identical", False) for r in rows),
        reroutes=sum(r["reroutes"] for r in rows),
        deliveries=len(errors),
        median_dock_m=median(errors) if errors else None,
        max_dock_m=max(errors, default=None),
        median_survey_m={
            k: median(values)
            if (values := [v for r in rows for v in r["survey_errors_m"].get(k, [])])
            else None
            for k in ("keys", "pucks", "targets")
        },
    )


def main():
    cli = argparse.ArgumentParser(description=__doc__)
    cli.add_argument("suite", choices=("workshop", "feedback"))
    cli.add_argument("--seed", type=int, default=37000)
    cli.add_argument("--rig", type=int, default=8700)
    cli.add_argument("--variant", type=int, default=925)
    cli.add_argument("--episodes", type=int, default=4)
    cli.add_argument("--jobs", type=int, default=3)
    cli.add_argument("--out", required=True, type=Path)
    cli.add_argument("--kx", default="./build/kx")
    cli.add_argument("--keep", action="store_true")
    args = cli.parse_args()
    if (
        not 1 <= args.jobs <= 32
        or args.episodes < 1
        or args.seed < 5
        or args.variant <= 0
        or min(args.seed, args.rig, args.variant) < 0
        or max(args.seed + 1, args.rig, args.variant) + args.episodes > 2**31
    ):
        cli.error("Invalid range, jobs or overlap with demonstrations")
    args.out.mkdir(parents=True)
    lessons = train(args.out, args.kx) if args.suite == "feedback" else None
    groups = {}
    with ThreadPoolExecutor(args.jobs) as pool, (args.out / "results.jsonl").open("x") as f:
        for rows in pool.map(
            lambda job: batch(args, job, lessons),
            itertools.product(route.TABLES, range(args.episodes)),
        ):
            for r in rows:
                f.write(json.dumps(r, ensure_ascii=False) + "\n")
                groups.setdefault(r["condition"], []).append(r)
            f.flush()
    results = dict(
        suite=args.suite,
        seed=args.seed,
        rig=args.rig,
        variant=args.variant,
        episodes_per_machine=args.episodes,
        noise_mm=5,
        dropout=0.1,
        results={k: summarize(rs) for k, rs in groups.items()},
        per_machine={
            k: {m: summarize([r for r in rs if r["machine"] == m]) for m in route.TABLES}
            for k, rs in groups.items()
        },
    )
    (args.out / "summary.json").write_text(json.dumps(results, indent=2) + "\n")
    print(json.dumps(results["results"]))


if __name__ == "__main__":
    main()
