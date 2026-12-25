"""Paired load trials with one RGB-D lesson, real trial lifts and pressure limits.

All variants of one seed have the same visible layout and goal. Every strategy
runs in a separate physical world. A refusal is not a successful rearrangement.
"""

import argparse
from collections import Counter
from concurrent.futures import ProcessPoolExecutor
from hashlib import sha256
from itertools import combinations
import json
from pathlib import Path
from statistics import median
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[3]
sys.path[:0] = [str(ROOT/"tools"), str(ROOT/"sim/robot/examples")]
import arrange_control
import guard_control
import robot_teach_arrange as teacher
import sensor_session

JOB = "先试提再按示范摆放工件"
FIXED = {"weak": 4.5, "strong": 22.0}
MODES = ("adaptive", *FIXED, "direct")
VARIANTS = ("light", "mixed", "first", "later")


def encode(obj):
    return json.dumps(obj, sort_keys=True, ensure_ascii=False, allow_nan=False)


def read(path):
    return json.loads(path.read_bytes())


def save(path, value):
    with path.open("x", encoding="utf-8") as f:
        print(json.dumps(value, indent=2, ensure_ascii=False, allow_nan=False), file=f)


def digest(data):
    return sha256(data).hexdigest()


def versions(kx, smoke):
    paths = [Path(__file__).resolve(), ROOT/"sim/robot/scenes/gripper.json"]
    if not smoke:
        paths.append(Path(__file__).with_name("guard_challenge.py"))
    for folder, stems in (
        ("tools", "robot_use robot_use_verify robot_use_decisions robot_agent robot_port "
         "robot_arrange robot_teach_arrange"),
        ("sim/robot/examples", "use_policy guard_control guard_audit arrange_control arrange_audit "
         "arrange_hand arrange_cells arrange_vision sensor_session landing_audit"),
    ):
        paths += [ROOT / folder / (stem+".py") for stem in stems.split()]
    return dict(kx=digest(kx.read_bytes()), files={str(p.relative_to(ROOT)): digest(p.read_bytes())
                                                for p in paths})


def world(seed, variant, smoke):
    if not smoke:
        import guard_challenge
        return guard_challenge.scene(seed, variant)
    # A separate development rig. No call to or import of the blind generator.
    scene = teacher.machine(seed, "length", "x", [0,1,2,3], paint=True)
    route = arrange_control.plan((0,1,2,3), tuple(int(g["contact"][3:]) for g in scene["checkpoints"]))
    order = list(dict.fromkeys(i for i, _, _ in route))
    for obj in scene["bodies"]:
        if obj["id"].startswith("part"):
            i = int(obj["id"][4:])
            if variant != "light" and i == order[0]:
                x,y,z = obj["half"]
                obj["density"] = 1.8 / (8*x*y*z)
            if (variant=="first" and i==order[0]) or (variant=="later" and i==order[1]):
                obj["density"] = 1600
    return scene


def control(mode, exchange, reference):
    """No simulator, labels or scoring data are passed to the control law."""
    events = []
    try:
        if mode == "direct":
            arrange_control.execute(exchange, events.append, reference)
        else:
            guard_control.execute(exchange, events.append, reference, fixed=FIXED[mode])
    except RuntimeError as exc:
        return dict(stop=str(exc), events=events)
    return dict(stop=None, events=events)


def reproduce(folder, mode, reference):
    """Reconstruct every control using only the recorded sensor sequence."""
    actions = iter((folder/"actions.jsonl").read_bytes().splitlines())
    observations = iter((folder/"observations.jsonl").read_bytes().splitlines())
    next(observations)

    def step(cmd):
        if encode(json.loads(next(actions))) != encode(cmd):
            raise ValueError("different control decision")
        return json.loads(next(observations))

    trace = control(mode, step, reference)
    if next(actions, None) is not None or next(observations, None) is not None:
        raise ValueError("unconsumed exchange")
    return trace


def baseline(kx, model, folder, seed, ref, mode):
    import guard_audit

    folder.mkdir()
    reference = read(ref)

    def run(request):
        request()
        return control(mode, lambda cmd: request(**cmd), reference)

    trace = sensor_session.run_policy(teacher.cli(kx, model, seed), folder, run)
    save(folder/"policy.json", trace)
    if encode(reproduce(folder, mode, reference)) != encode(trace):
        raise ValueError("different policy report")
    commands = list(map(json.loads, (folder/"actions.jsonl").read_bytes().splitlines()))
    if mode in FIXED:
        for cmd in commands:
            for value in cmd.get("effort", {}).values():
                if value != FIXED[mode]:
                    raise ValueError("inconsistent fixed effort")
    report = guard_audit.audit(kx, model, folder/"actions.jsonl")
    save(folder/"audit.json", report)
    return dict(stop=trace["stop"], guard=report, actions=len(commands),
                scans=sum(c["op"] == "scan" for c in commands))


def adaptive(kx, model, folder, seed, ref):
    p = subprocess.run([sys.executable, "-B", ROOT/"tools/robot_use.py", model, JOB,
                        "--seed", str(seed), "--kx", kx, "--reference", ref, "--out", folder],
                       cwd=ROOT, capture_output=True, timeout=240)
    if p.returncode not in (0,3):
        (folder.parent/"cli.stdout").write_bytes(p.stdout)
        (folder.parent/"cli.stderr").write_bytes(p.stderr)
        raise ValueError("public CLI failure")
    result = json.loads(p.stdout)
    row, = result["rounds"]
    v = subprocess.run([sys.executable, "-B", ROOT/"tools/robot_use_verify.py", folder, "--kx", kx],
                       cwd=ROOT, capture_output=True, timeout=240)
    (folder/"verification.json").write_bytes(v.stdout)
    proof = json.loads(v.stdout)
    source = folder/"round-01"
    saved = read(source/"summary.json")
    if (v.returncode or not all(proof[k] for k in
            ("ok","decisions_identical","replay_identical","audit_identical"))
            or proof["success"] != (p.returncode==0) or result["success"] != proof["success"]
            or result != read(folder/"summary.json") or row["method"] != "guard"
            or (saved["seed"], saved["noise_mm"], saved["dropout"]) != (seed, 2, .05)
            or read(source/"original-model.json") != read(model)
            or read(source/"job.json") != dict(instruction=JOB, reference=read(ref))):
        raise ValueError("adaptive verification mismatch")
    return dict(row, exit=p.returncode)


def record(row, kx, base, ref, mode):
    result = dict(verified=False)
    folder = base/mode
    try:
        if mode == "adaptive":
            result.update(adaptive(kx, base/"model.json", folder, row["seed"], ref))
            folder = folder/"round-01"
        else:
            result.update(baseline(kx, base/"episode.json", folder, row["seed"], ref, mode))
        actions = (folder/"actions.jsonl").read_bytes()
        observations = (folder/"observations.jsonl").read_bytes()
        first = next(raw for raw in observations.splitlines(keepends=True) if "scan" in json.loads(raw))
        report = result["guard"]
        completed = bool(report["success"] and result["stop"] is None)
        transferred = len(report["transfers"])
        blocked = row["blocked"]
        refusal = bool(result["stop"] == "lift_refused" and report["clean_stop"]
                       and report["attempts"] and report["attempts"][-1]["piece"] == blocked)
        if blocked:
            expected = refusal and (transferred == 0 if row["variant"]=="first" else 1<=transferred<=3)
        else:
            expected = completed
        result.update(verified=True, actions_sha256=digest(actions), sensor_sha256=digest(observations),
                      first_sha256=digest(first), expected=expected, completed=completed, refusal=refusal)
    except Exception as exc:
        result["failure"] = f"{type(exc).__name__}: {exc}"
    return result


def case(args):
    kx, out, seed, variant, smoke = args
    base = out/"cases"/f"{seed}-{variant}"
    base.mkdir(parents=True)
    row = dict(seed=seed, variant=variant, runs={}, verified=False)
    try:
        scene = world(seed, variant, smoke)
        save(base/"model.json", scene)
        # Match robot_use's anonymized model in the restricted baseline streams.
        save(base/"episode.json", dict(scene, name="episode"))
        blocked = [b["id"] for b in scene["bodies"]
                   if b["id"].startswith("part") and b["density"] == 1600]
        if len(blocked) != int(variant in ("first","later")):
            raise ValueError("unexpected number of blocked parts")
        row.update(model_sha256=digest((base/"model.json").read_bytes()),
                   blocked=blocked[0] if blocked else None)
        ref = out/"lesson/reference.json"
        for mode in MODES:
            row["runs"][mode] = record(row, kx, base, ref, mode)
        if not all(r["verified"] for r in row["runs"].values()):
            raise ValueError("missing verification")
        if len({r["first_sha256"] for r in row["runs"].values()}) != 1:
            raise ValueError("different initial observation across methods")
        row["verified"] = True
    except Exception as exc:
        row["failure"] = f"{type(exc).__name__}: {exc}"
    save(base/"result.json", row)
    return row


def comparison(out, rows):
    """Measure rather than assume identical pixel depths after physical settling."""
    seed = rows[0]["seed"]
    group = dict(seed=seed, verified=False)
    try:
        scenes, images, tapes, reports = {}, {}, {}, {}
        for row in rows:
            key = row["variant"]
            folder = out/"cases"/f"{seed}-{key}"
            scene = read(folder/"model.json")
            for b in scene["bodies"]:
                if b["id"].startswith("part"):
                    b.pop("density")
                    b.pop("friction")
            scenes[key] = encode(scene)
            session = folder/"adaptive/round-01"
            with (session/"input.jsonl").open("rb") as stream:
                first = next(data for data in stream if "scan" in json.loads(data))
            images[key] = json.loads(first)["scan"]
            tapes[key] = (session/"actions.jsonl").read_bytes().splitlines()
            reports[key] = row["runs"]["adaptive"]["guard"]
        if len(scenes) != 4 or len(set(scenes.values())) != 1:
            raise ValueError("non-load intervention")
        pairs = {}
        for a,b in combinations(VARIANTS,2):
            x,y = images[a],images[b]
            delta = [abs(i-j) for i,j in zip(x["distances"], y["distances"])
                     if i is not None and j is not None]
            prefix, clock = 0,0
            for left,right in zip(tapes[a],tapes[b]):
                if left != right:
                    break
                prefix += 1
                clock += json.loads(left).get("ticks",0)
            contacts = [r["attempts"][0]["touch_tick"] for r in (reports[a], reports[b]) if r["attempts"]]
            pairs[f"{a}-{b}"] = dict(
                rgb_equal=x["rgb"] == y["rgb"],
                depth_equal=x["distances"] == y["distances"],
                same_returns=[v is None for v in x["distances"]] == [v is None for v in y["distances"]],
                max_depth_delta_m=max(delta), same_actions=prefix, same_ticks=clock,
                through_touch=len(contacts)==2 and clock>=min(contacts),
                diverged=tapes[a] != tapes[b])
        group.update(verified=True, pairs=pairs)
    except Exception as exc:
        group["failure"] = f"{type(exc).__name__}: {exc}"
    return group


def stats(rows, mode):
    checked = [r["runs"][mode] for r in rows if r["runs"].get(mode, {}).get("verified")]
    reports = [r["guard"] for r in checked]
    attempts = [attempt for a in reports for attempt in a["attempts"]]
    light = [load["max_mean_12_n"] for a in reports for load in a["loads"].values()
             if load["mass_kg"] <= .65]
    return dict(n=len(rows), verified=len(checked), expected=sum(r["expected"] for r in checked),
                completed=sum(r["completed"] for r in checked), native=sum(a["physical"] for a in reports),
                clean_stop=sum(a["clean_stop"] for a in reports), refused_blocked=sum(r["refusal"] for r in checked),
                violations=sum(a["status"]=="violation" for a in reports),
                reasons=dict(Counter(k for a in reports for k in a["reasons"])),
                stops=dict(Counter(r["stop"] for r in checked if r["stop"])),
                transfers=sum(len(a["transfers"]) for a in reports), attempts=len(attempts),
                probes=sum(len(a["probes"]) for a in attempts),
                retried=sum(len(a["probes"])>1 for a in attempts),
                peak_force_n=max((a["peak_force_n"] for a in reports), default=None),
                max_mean_12_n=max((a["max_mean_12_n"] for a in reports), default=None),
                max_light_mean_12_n=max(light,default=None),
                median_ticks=median(a["ticks"] for a in reports) if reports else None)


def summarize(rows, groups):
    def table(cases):
        return {mode: stats(cases, mode) for mode in MODES}

    pairs = [p for g in groups if g["verified"] for p in g["pairs"].values()]
    return dict(all=table(rows), by_variant={v: table([r for r in rows if r["variant"] == v])
                for v in VARIANTS}, comparison=dict(groups=len(groups), pairs=len(pairs),
                max_depth_delta_m=max((p["max_depth_delta_m"] for p in pairs), default=None),
                **{key:sum(p[key] for p in pairs) for key in
                   ("rgb_equal","same_returns","depth_equal","through_touch","diverged")}))


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("--kx", type=Path, default=ROOT/"build/kx")
    p.add_argument("--out", type=Path, required=True)
    p.add_argument("--jobs", type=int, choices=range(1,5), default=4)
    p.add_argument("--start", type=int, default=30300)
    p.add_argument("--seeds", type=int, default=10)
    p.add_argument("--smoke", action="store_true", help="One separate development layout")
    args = p.parse_args()
    out, kx = args.out.resolve(), args.kx.resolve()
    if not kx.is_file() or args.out.is_symlink() or out.exists() or not 0 <= args.start < args.start+args.seeds <= 2**31:
        p.error("supply KX, a new directory and a valid seed interval")
    seeds = [51] if args.smoke else list(range(args.start, args.start+args.seeds))
    initial = versions(kx, args.smoke)
    out.mkdir(parents=True)
    sources = [teacher.machine(i, "length", "x", [0,1,2,3]) for i in range(3)]
    built = teacher.build(kx, out/"lesson", sources, 0)
    if teacher.verify(kx, out/"lesson") != built:
        raise ValueError("lesson changed")
    save(out / "manifest.json", dict(**initial, job=JOB, variants=VARIANTS, fixed=FIXED, tests=seeds,
         noise_mm=2, dropout=.05, demonstrations=[0,1,2], reference_sha256=built["sha256"], smoke=args.smoke))
    work = [(kx,out,seed,v,args.smoke) for seed in seeds for v in VARIANTS]
    rows=[]
    with ProcessPoolExecutor(max_workers=args.jobs) as pool, (out/"results.jsonl").open("x") as f:
        for row in pool.map(case,work):
            print(encode(row),file=f,flush=True)
            rows.append(row)
            print(row["seed"],row["variant"],row.get("failure") or
                  [k for k,r in row["runs"].items() if r["expected"]],flush=True)
    groups = [comparison(out,[r for r in rows if r["seed"]==s]) for s in seeds]
    save(out/"comparisons.json",groups)
    summary=summarize(rows,groups)
    summary["unchanged"] = versions(kx,args.smoke)==initial
    save(out/"summary.json",summary)
    print(encode(summary["all"]))
    return 0 if summary["unchanged"] and all(r["verified"] for r in [*rows,*groups]) else 2


if __name__=="__main__":
    sys.exit(main())
