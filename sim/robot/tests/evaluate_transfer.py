"""Paired tests of arm identification, reuse after rewiring and fitted placement."""

import argparse
from concurrent.futures import ProcessPoolExecutor
from contextlib import redirect_stdout
from hashlib import sha256
import io
import json
import math
from pathlib import Path
import random
from statistics import median
import subprocess
import sys
from tempfile import TemporaryDirectory

sys.path.insert(0, str(Path(__file__).resolve().parents[3] / "tools"))
import robot_transfer as runner


def digest(p):
    return sha256(p.read_bytes()).hexdigest()


def run(kx, d, kind, phase, options, prior=None):
    args = [kind, options["destination"], "--kx", kx, "--out", str(d)]
    for key, value in options.items():
        if key != "destination":
            args.extend(["--" + key, str(value)])
    if prior is not None:
        args.extend(["--load", str(prior)])
    with redirect_stdout(io.StringIO()) as out:
        code = runner.main(args)
    report = json.loads(out.getvalue())
    if (
        code not in (0, 3)
        or not report.get("replay_identical")
        or report["error"] not in (None, "goal_not_held")
    ):
        raise RuntimeError(str(report))
    log = list(map(json.loads, (d / "policy.stderr").read_bytes().splitlines()))
    model = json.loads((d / "model.json").read_bytes())
    seat = next((r for r in log if r["event"] == "seat"), None)
    ident = report["identification"] or {}
    target = report["goal"]
    place = target["point"][::2]
    aligned = [e for e in log if e["event"] == "aligned"]
    peak = max(t["peak_mean"] for t in report["loads"])
    assert report["success"] == (code == 0)
    if report["success"]:
        assert report["passed"] == 5 and target["held"] >= 90 and report["safety"]["violation_at"] == -1
        assert len(aligned) == 2 and not report["policy_stop"]
    with (d / "observations.jsonl").open("rb") as stream:
        first = sha256()
        for raw in stream:
            first.update(raw)
            if json.loads(raw)["tick"] == 503:
                break
    row = dict(
        phase=phase,
        kind=kind,
        **options,
        success=report["success"],
        passed=report["passed"],
        held=target["held"],
        stop=report["policy_stop"],
        violation_at=report["safety"]["violation_at"],
        pair=report["safety"]["pair"],
        peak_n=peak,
        tick=report["tick"],
        replay_identical=True,
        error_m=target["distance"],
        error_rad=target["angle_error"],
        identify_tick=ident.get("tick"),
        reused=ident.get("reused"),
        discarded=ident.get("discarded"),
        samples=ident.get("samples"),
        residual_m=ident.get("error_m"),
        corrections=sum(e["corrections"] for e in aligned),
        centered=sum(e["event"] == "offset" for e in log),
        socket_m=math.dist(place, seat["xz"]) if seat else None,
        position=place,
        oriented="quat" in model["goal"],
        socket_rad=abs(2 * math.atan2(model["goal"]["quat"][1], model["goal"]["quat"][3]) - seat["angle"])
        if "quat" in model["goal"] and seat and seat["angle"] is not None
        else None,
        initial_sha256=first.hexdigest(),
        model_sha256=digest(d / "model.json"),
        actions_sha256=report["actions_sha256"],
        observations_sha256=report["observations_sha256"],
        audit_sha256=digest(d / "audit.jsonl"),
        prior_sha256=digest(prior) if prior else None,
    )
    return row


def swap(kx, d, kind, opts):
    changed = dict(opts, socket=opts["socket"] + 1)
    other = runner.machine(
        kind,
        opts["rig"],
        opts["wiring"],
        opts["seed"],
        opts["view"],
        opts["family"],
        opts["condition"],
        opts["destination"],
        socket=changed["socket"],
    )
    other["name"] = "episode"
    model = d / "alternate.json"
    model.write_text(json.dumps(other, separators=(",", ":")))
    old = json.loads((d / "model.json").read_bytes())
    for key in ("drives", "rays", "ranges", "load_limits", "avoid_pairs", "touch_pairs"):
        assert old[key] == json.loads(model.read_bytes())[key]
    for a, b in zip(old["bodies"], other["bodies"]):
        if a["id"] not in ("tray", "tray_base", "rim"):
            assert a == b
    proc = subprocess.run(
        [kx, "robot", "run", model, "--script", d / "actions.jsonl", "--require-held"],
        capture_output=True,
        timeout=30,
    )
    if proc.returncode not in (0, 3):
        raise RuntimeError(proc.stderr.decode())
    last = json.loads(proc.stdout.splitlines()[-1])
    assert last["ok"]
    return dict(
        phase="swap",
        kind=kind,
        **changed,
        model_sha256=digest(model),
        actions_sha256=digest(d / "actions.jsonl"),
        success=proc.returncode == 0,
        passed=last["passed"],
        error_m=last["goal"]["distance"],
        error_rad=last["goal"]["angle_error"],
        violation_at=last["safety"]["violation_at"],
        pair=last["safety"]["pair"],
        audit_sha256=sha256(proc.stdout).hexdigest(),
        target_shift_m=math.dist(old["goal"]["point"], other["goal"]["point"]),
    )


def group(job):
    kx, seed, i = job
    rng = random.Random(seed)
    family = runner.grip.FAMILIES[i % 5]
    opts = dict(
        destination=("near", "far")[i % 2],
        seed=seed,
        view=rng.randrange(2**31),
        rig=rng.randrange(2**31),
        wiring=i % 8,
        family=family,
        condition=runner.grip.CONDITIONS[i % 3],
        socket=rng.randrange(2**31 - 1),
    )
    source = dict(
        opts,
        seed=seed + 10000,
        view=rng.randrange(2**31),
        wiring=(i % 8) ^ 7,
        family=runner.grip.FAMILIES[(i + 1) % 5],
        condition=runner.grip.CONDITIONS[(i + 1) % 3],
    )
    del source["socket"]
    rows = []
    with TemporaryDirectory() as tmp:
        root = Path(tmp)
        for k in runner.rigs.KINDS:
            rows.append(run(kx, root / k, k, "learn", source))
        for k, wrong in zip(runner.rigs.KINDS, ("skew", "cart", "scara", "polar")):
            cold = run(kx, root / (k + "-cold"), k, "cold", opts)
            warm = run(kx, root / (k + "-warm"), k, "reuse", opts, root / k / "experience.json")
            other = run(kx, root / (k + "-other"), k, "wrong", opts, root / wrong / "experience.json")
            for key in ("model_sha256", "initial_sha256"):
                assert cold[key] == warm[key] == other[key], (
                    opts,
                    k,
                    key,
                    cold[key],
                    warm[key],
                    other[key],
                )
            if other["discarded"]:
                assert (
                    cold["actions_sha256"] == other["actions_sha256"]
                    and cold["audit_sha256"] == other["audit_sha256"]
                )
            control = swap(kx, root / (k + "-cold"), k, opts)
            assert cold["actions_sha256"] == control["actions_sha256"]
            rows.extend([cold, warm, other, control])
    return rows


def stats(rows):
    accepted = [r for r in rows if r["success"]]
    info = dict(n=len(rows), success=len(accepted), violations=sum(r["violation_at"] >= 0 for r in rows))
    if rows[0]["phase"] == "swap":
        return dict(info, median_shift_mm=1000 * median(r["target_shift_m"] for r in rows))

    def mm(values):
        return max(values, default=0) * 1000

    return dict(
        info,
        stopped=sum(bool(r["stop"]) for r in rows),
        replayed=sum(r["replay_identical"] for r in rows),
        reused=sum(bool(r["reused"]) for r in rows),
        discarded=sum(bool(r["discarded"]) for r in rows),
        corrected=sum(bool(r["corrections"]) for r in rows),
        centered=sum(bool(r["centered"]) for r in rows),
        median_identify_tick=median(r["identify_tick"] or 0 for r in rows),
        median_end_tick=median(r["tick"] for r in rows),
        median_error_mm=1000 * median(r["error_m"] for r in accepted) if accepted else None,
        max_error_mm=mm(r["error_m"] for r in accepted),
        max_socket_mm=mm(r["socket_m"] for r in rows if r["socket_m"] is not None),
        max_oriented_error_rad=max((r["error_rad"] for r in accepted if r["oriented"]), default=None),
    )


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("--kx", default="./build/kx")
    p.add_argument("--first", type=int, default=44000)
    p.add_argument("--layouts", type=int, default=40)
    p.add_argument("--jobs", type=int, default=2)
    p.add_argument("--out", type=Path, required=True)
    a = p.parse_args()
    if not (0 <= a.first < 2**31 - 10000 - a.layouts and 1 <= a.layouts <= 10000 and 1 <= a.jobs <= 32):
        p.error("Invalid seed range or workers")
    a.out.mkdir(parents=True, exist_ok=False)
    rows = []
    jobs = [(a.kx, a.first + i, i) for i in range(a.layouts)]
    with ProcessPoolExecutor(a.jobs) as pool, (a.out / "results.jsonl").open("x") as stream:
        for results in pool.map(group, jobs):
            for row in results:
                print(json.dumps(row, separators=(",", ":")), file=stream, flush=True)
                rows.append(row)
    report = dict(first=a.first, layouts=a.layouts, trials=len(rows), phases={})
    for phase in ("learn", "cold", "reuse", "wrong", "swap"):
        subset = [r for r in rows if r["phase"] == phase]
        report["phases"][phase] = {
            "total": stats(subset),
            **{k: stats([r for r in subset if r["kind"] == k]) for k in runner.rigs.KINDS},
        }
    (a.out / "summary.json").write_text(json.dumps(report, indent=2) + "\n")
    print(json.dumps(report))


if __name__ == "__main__":
    main()
