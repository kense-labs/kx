"""Evaluate four image demonstrations on new physical rearrangement problems.

The policy receives only the camera lesson and live restricted observations.
Demo prefixes are scored retrospectively on the exact first camera response of
the four-demo run. They are not additional physical trials.
"""

import argparse
from collections import Counter
from concurrent.futures import ProcessPoolExecutor
from hashlib import sha256
import json
from pathlib import Path
from statistics import median
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[3]
sys.path[:0] = [str(ROOT / "tools"), str(ROOT / "sim/robot/examples")]
import arrange_audit
import arrange_control
import arrange_vision
import robot_teach_arrange as teacher


JOB = "按示范重新摆放工件"
COUNTS = (1, 2, 4)


def digest(raw):
    return sha256(raw).hexdigest()


def encode(obj):
    return json.dumps(obj, ensure_ascii=False, allow_nan=False, sort_keys=True)


def read(path):
    return json.loads(path.read_bytes())


def save(path, obj):
    with path.open("x", encoding="utf-8") as f:
        print(json.dumps(obj, ensure_ascii=False, allow_nan=False, indent=2), file=f)


def versions(kx, smoke):
    paths = [Path(__file__).resolve(), ROOT / "sim/robot/scenes/gripper.json"]
    if not smoke:
        paths.append(Path(__file__).with_name("arrange_challenge.py"))
    for folder, stems in (
        ("tools", "robot_use robot_use_verify robot_use_decisions robot_agent robot_port "
         "robot_arrange robot_teach_arrange"),
        ("sim/robot/examples", "use_policy arrange_vision arrange_control arrange_hand arrange_audit "
         "arrange_cells landing_audit sensor_session"),
    ):
        paths.extend(ROOT / folder / (stem + ".py") for stem in stems.split())
    return dict(kx=digest(kx.read_bytes()),
                files={str(p.relative_to(ROOT)): digest(p.read_bytes()) for p in paths})


def world(smoke, task, seed, demo):
    if smoke:
        return teacher.machine(seed, "length", "x", [0, 1, 2, 3], paint=True)
    import arrange_challenge

    return arrange_challenge.scene(task, seed, demo=demo)


def teach(args):
    kx, folder, task, start, smoke = args
    meta = dict(task=task, verified=False)
    try:
        sources = [world(smoke, task, seed, True) for seed in range(start, start+4)]
        built = teacher.build(kx, folder, sources, start)
        check = teacher.verify(kx, folder)
        if check != built or check["examples"] != 4 or not check["ok"]:
            raise ValueError("demonstration verification mismatch")
        examples = read(folder / "reference.json")["examples"]
        before, after = (arrange_vision.observe(examples[0][k]) for k in ("before", "after"))
        copy = arrange_control.placement(before, after)
        rules = {}
        for n in COUNTS:
            try:
                rules[str(n)] = arrange_control.learn(examples[:n], lambda event: None)
            except RuntimeError as exc:
                meta.setdefault("prefix_errors", {})[str(n)] = str(exc)
                rules[str(n)] = []
        demos = []
        for i, scene in enumerate(sources):
            d = folder / f"demo-{i+1:02d}"
            evidence = read(d / "evidence.json")
            if (read(d / "model.json") != scene or evidence["seed"] != start+i
                    or not evidence["audit"]["success"]):
                raise ValueError("incorrect source demonstration")
            demos.append(dict(seed=start+i, model_sha256=evidence["scene_sha256"],
                              actions_sha256=evidence["actions_sha256"],
                              transfers=len(evidence["audit"]["transfers"])))
        meta.update(verified=True, reference_sha256=check["sha256"], demos=demos,
                    copy=list(copy), rules=rules)
    except Exception as exc:
        meta["failure"] = f"{type(exc).__name__}: {exc}"
    return meta


def baselines(row, kx, model, lesson, meta):
    """Two different controls. Only the native physical tape is executed."""
    row["copy"] = dict(destinations=meta["copy"], correct=meta["copy"] == row["targets"],
                       matched_parts=sum(a == b for a, b in zip(meta["copy"], row["targets"])))
    tape = lesson / "demo-01/actions.jsonl"
    sha = digest(tape.read_bytes())
    if sha != meta["demos"][0]["actions_sha256"]:
        raise ValueError("changed demonstration tape")
    result = subprocess.run([kx, "robot", "run", model, "--script", tape, "--require-held"],
                            stdin=subprocess.DEVNULL, capture_output=True, timeout=90)
    if result.returncode not in (0, 3):
        raise ValueError("invalid transferred action replay")
    last = json.loads(result.stdout.splitlines()[-1])
    row["tape"] = dict(actions_sha256=sha, stdout_sha256=digest(result.stdout),
                       native=result.returncode == 0, exit=result.returncode,
                       ticks=last["tick"], passed=last["passed"], held=last["goal"]["held"])


def retrospective(row, folder, meta):
    # Every prefix sees the same first observation. Never substitute an ideal
    # generated scene or a different sensor seed when perception fails.
    raw = (folder / "input.jsonl").read_bytes()
    if raw != (folder / "observations.jsonl").read_bytes():
        raise ValueError("unexpected observation adapter")
    row["input_sha256"] = digest(raw)
    frame = next((line for line in raw.splitlines(keepends=True) if "scan" in json.loads(line)), None)
    row["prefixes"] = {}
    view = None
    if frame is not None:
        (folder.parent.parent / "first.jsonl").write_bytes(frame)
        data = json.loads(frame)
        row.update(first_sha256=digest(frame), first_tick=data["tick"])
        try:
            view = arrange_vision.observe(data["scan"])
        except RuntimeError as exc:
            row["perception_error"] = str(exc)
    for n, rules in meta["rules"].items():
        out = dict(hypotheses=len(rules), alternatives=None, certain=False, correct=False)
        row["prefixes"][n] = out
        if view is None:
            continue
        try:
            answers = sorted({arrange_control.predict(rule, view) for rule in rules})
            unique = list(answers[0]) if len(answers) == 1 else None
            out.update(alternatives=len(answers), certain=unique is not None, answer=unique,
                       correct=unique == row["targets"], includes_truth=tuple(row["targets"]) in answers)
        except RuntimeError as exc:
            out["error"] = str(exc)
    last = row["prefixes"]["4"]
    info = row["round"]["lesson"]
    if (last["alternatives"] and (info["alternatives"] != last["alternatives"]
            or info["destinations"] != last["answer"] or len(info["rules"]) != last["hypotheses"])):
        raise ValueError("four-example prediction disagrees with actual controller")


def operate(row, kx, base, lesson, meta):
    ref = lesson / "reference.json"
    session = base / "session"
    folder = session / "round-01"
    cli = [sys.executable, "-B", ROOT / "tools/robot_use.py", base / "model.json", JOB,
           "--reference", ref, "--seed", str(row["seed"]), "--kx", kx, "--out", session]
    run = subprocess.run(cli, cwd=ROOT, capture_output=True, timeout=180)
    row["exit"] = run.returncode
    if run.returncode not in (0, 3):
        (base / "cli.stdout").write_bytes(run.stdout)
        (base / "cli.stderr").write_bytes(run.stderr)
        raise ValueError("robot_use failed")
    summary = json.loads(run.stdout)
    trial, = summary["rounds"]
    row["round"] = trial
    check = subprocess.run([sys.executable, "-B", ROOT / "tools/robot_use_verify.py",
                            session, "--kx", kx], cwd=ROOT, capture_output=True, timeout=180)
    (base / "verification.json").write_bytes(check.stdout)
    proof = json.loads(check.stdout)
    if (check.returncode or not all(proof[key] for key in
            ("ok", "decisions_identical", "replay_identical", "audit_identical"))
            or proof["success"] != summary["success"] or summary["success"] != (run.returncode == 0)
            or summary != read(session / "summary.json")):
        raise ValueError("session verification mismatch")
    saved = read(folder / "summary.json")
    if ((saved["seed"], saved["noise_mm"], saved["dropout"]) != (row["seed"], 2, .05)
            or read(folder / "original-model.json") != read(base / "model.json")
            or digest(ref.read_bytes()) != meta["reference_sha256"]
            or read(folder / "job.json") != dict(instruction=JOB, reference=read(ref))
            or trial["method"] != "arrange" or trial["lesson"]["examples"] != 4
            or trial["lesson"]["sha256"] != meta["reference_sha256"]):
        raise ValueError("incorrect task, lesson or sensor settings")
    row["actions_sha256"] = digest((folder / "actions.jsonl").read_bytes())
    retrospective(row, folder, meta)
    row.update(verified=True, strict=trial["success"] and trial["arrange"]["success"],
               native=trial["arrange"]["physical"])
    if not row["full"] and row["strict"]:
        # An abbreviated record keeps the physical model, actions, policy events,
        # scores and first real camera frame. The lesson itself is shared.
        for stem in ("observations.jsonl", "audit.jsonl", "input.jsonl", "replay.jsonl",
                     "job.json", "reference.json"):
            (folder / stem).unlink()
    else:
        row["full"] = True


def case(args):
    kx, out, meta, seed, first, smoke = args
    task = meta["task"]
    base = out / "cases" / f"{task}-{seed}"
    base.mkdir(parents=True)
    row = dict(task=task, seed=seed, full=first, verified=False, strict=False)
    try:
        scene = world(smoke, task, seed, False)
        model = base / "model.json"
        save(model, scene)
        _, _, initial, goal = arrange_audit.validate(scene)
        if [initial[f"part{i}"] for i in range(4)] != [f"pad{i}" for i in range(4)]:
            raise ValueError("unexpected initial occupancy")
        row.update(targets=[int(goal[f"part{i}"][3:]) for i in range(4)], already_done=initial == goal,
                   model_sha256=digest(model.read_bytes()))
        if not meta["verified"]:
            raise ValueError("unavailable lesson")
        lesson = out / "lessons" / task
        row["reference_sha256"] = meta["reference_sha256"]
        baselines(row, kx, model, lesson, meta)
        operate(row, kx, base, lesson, meta)
    except Exception as exc:
        row["failure"] = f"{type(exc).__name__}: {exc}"
        row["verified"] = False
    save(base / "result.json", row)
    return row


def summarize(rows):
    valid = [r for r in rows if r["verified"]]
    audits = [r["round"]["arrange"] for r in valid]
    lifts = [move for audit in audits for move in audit["transfers"]]
    prefixes = {}
    for n in map(str, COUNTS):
        stats = [r["prefixes"][n] for r in valid]
        prefixes[n] = dict(hypotheses=dict(Counter(str(s["hypotheses"]) for s in stats)),
                           predictions=sum(s["alternatives"] is not None for s in stats),
                           certain=sum(s["certain"] for s in stats), correct=sum(s["correct"] for s in stats))
    return dict(n=len(rows), verified=len(valid), strict=sum(r["strict"] for r in valid),
                native=sum(r["native"] for r in valid), already_done=sum(r.get("already_done", False) for r in rows),
                active=sum(r.get("already_done") is False for r in rows),
                active_success=sum(r["strict"] and not r["already_done"] for r in valid),
                transfers=len(lifts), planned=sum(r["round"]["lesson"]["planned_lifts"] or 0 for r in valid),
                confirmed=sum(r["round"]["lesson"]["confirmed"] for r in valid),
                ticks=sum(a["ticks"] for a in audits),
                median_ticks=median(a["ticks"] for a in audits) if audits else None,
                min_independent_ticks=min((a["independent_ticks"] for a in audits), default=None),
                reasons=dict(Counter(reason for a in audits for reason in a["reasons"])),
                stops=dict(Counter(r["round"]["stop"] for r in valid if r["round"]["stop"])),
                tape_trials=sum("tape" in r for r in rows),
                tape_native=sum(r.get("tape", {}).get("native", False) for r in rows),
                copy_trials=sum("copy" in r for r in rows),
                copy_correct=sum(r.get("copy", {}).get("correct", False) for r in rows),
                copy_matched_parts=sum(r.get("copy", {}).get("matched_parts", 0) for r in rows),
                prefixes=prefixes)


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("--kx", type=Path, default=ROOT / "build/kx")
    p.add_argument("--out", type=Path, required=True)
    p.add_argument("--jobs", type=int, default=4, choices=range(1, 5))
    p.add_argument("--smoke", action="store_true", help="Use a separate development generator")
    a = p.parse_args()
    out, kx = a.out.resolve(), a.kx.resolve()
    if a.out.is_symlink() or out.exists() or not kx.is_file():
        p.error("expected a new output directory and a KX executable")
    if a.smoke:
        tasks, demos, tests = ["development"], 40, [51, 52]
    else:
        import arrange_challenge

        tasks, demos, tests = arrange_challenge.tasks(), 30100, list(range(30200, 30210))
    out.mkdir(parents=True)
    initial = versions(kx, a.smoke)
    save(out / "manifest.json", dict(**initial, tasks=tasks, smoke=a.smoke, job=JOB,
         demonstrations=list(range(demos, demos+4)), tests=tests, noise_mm=2, dropout=.05))
    rows = []
    with ProcessPoolExecutor(max_workers=a.jobs) as pool:
        lessons = list(pool.map(teach, [(kx, out/"lessons"/task, task, demos, a.smoke) for task in tasks]))
        save(out / "lessons.json", lessons)
        for meta in lessons:
            print(meta["task"], "lesson", meta.get("failure", "verified"), flush=True)
        jobs = [(kx, out, meta, seed, seed == tests[0], a.smoke) for seed in tests for meta in lessons]
        with (out/"results.jsonl").open("x", encoding="utf-8") as results:
            for row in pool.map(case, jobs):
                print(encode(row), file=results, flush=True)
                rows.append(row)
                print(row["task"], row["seed"], row.get("failure", row["strict"]), flush=True)
    report = dict(all=summarize(rows), by_task={t:summarize([r for r in rows if r["task"] == t])
                  for t in tasks}, unchanged=initial == versions(kx, a.smoke))
    save(out / "summary.json", report)
    print(encode(report["all"]))
    return 0 if report["unchanged"] and all(r["verified"] for r in rows) else 2


if __name__ == "__main__":
    sys.exit(main())
