"""Paired fixture trials, jammed guides and open-loop slide-tape counterfactuals.

Each case is one rig/seed. Results keep unsuccessful policies in the denominator.
All time statistics are simulated 120 Hz ticks, independent of host performance.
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
sys.path.insert(0, str(ROOT / "sim/robot/examples"))
import fixture_audit
import fixture_cells

RIGS = (*fixture_cells.RIGS, "arm")
OPEN = ("slide", "left", "right")
ALL = (*OPEN, "locked")
JOB = "把手柄移到绿标并退销"


def dump(obj):
    return json.dumps(obj, ensure_ascii=False, sort_keys=True, allow_nan=False)


def save(path, obj):
    with path.open("x", encoding="utf-8") as f:
        print(json.dumps(obj, ensure_ascii=False, allow_nan=False, indent=2), file=f)


def digest(raw):
    return sha256(raw).hexdigest()


def files(kx, rigs):
    scripts = [Path(__file__).resolve()]
    for folder, names in (
        (
            "tools",
            "robot_use robot_use_verify robot_use_decisions robot_agent robot_port",
        ),
        (
            "sim/robot/examples",
            "fixture_cells fixture_vision fixture_control fixture_audit "
            "motion_rigs landing_audit use_policy"
            + (" fixture_arm" if "arm" in rigs else ""),
        ),
    ):
        scripts += [ROOT / folder / (stem + ".py") for stem in names.split()]
    return {
        "kx": digest(kx.read_bytes()),
        **{str(s.relative_to(ROOT)): digest(s.read_bytes()) for s in scripts},
    }


def evidence(folder, report):
    """Hash actual policy input. Include the last command issued before first contact."""
    first = report["first_contact_tick"]
    actions = (folder / "actions.jsonl").read_bytes().splitlines(keepends=True)
    policy = (folder / "policy.log").read_bytes().splitlines(keepends=True)
    prefix = 0
    clock = 0
    with (folder / "input.jsonl").open("rb") as stream:
        initial = stream.readline()
        scan = next((line for line in stream if "scan" in json.loads(line)), None)
    for raw in actions:
        if first is None or clock >= first:
            break
        clock += json.loads(raw).get("ticks", 0)
        prefix += 1
    return dict(
        observation_sha256=digest(initial),
        scan_sha256=digest(scan) if scan else None,
        scan_tick=json.loads(scan)["tick"] if scan else None,
        prefix_actions=prefix,
        through_tick=clock,
        prefix_sha256=digest(b"".join(actions[:prefix])) if prefix else None,
        policy_sha256=digest(b"".join(policy[:prefix])) if prefix else None,
    )


def run_cli(kx, session, model, seed):
    row = dict(verified=False, success=False, model_sha256=digest(model.read_bytes()))
    try:
        cmd = [
            sys.executable,
            "-B",
            ROOT / "tools/robot_use.py",
            model,
            JOB,
            "--kx",
            kx,
            "--seed",
            str(seed),
            "--rounds",
            "1",
            "--out",
            session,
        ]
        proc = subprocess.run(
            cmd, text=True, capture_output=True, cwd=ROOT, timeout=160
        )
        row["exit"] = proc.returncode
        if proc.returncode not in (0, 3):
            session.mkdir(exist_ok=True)
            (session / "cli.stderr").write_text(proc.stderr)
            (session / "cli.stdout").write_text(proc.stdout)
            raise ValueError("robot_use failed")
        result = json.loads(proc.stdout)
        (report,) = result["rounds"]
        folder = session / "round-01"
        saved = json.loads((folder / "summary.json").read_bytes())
        row.update(
            report,
            actions_sha256=digest((folder / "actions.jsonl").read_bytes()),
            input_sha256=saved["input_sha256"],
        )
        verify = subprocess.run(
            [
                sys.executable,
                "-B",
                ROOT / "tools/robot_use_verify.py",
                session,
                "--kx",
                kx,
            ],
            capture_output=True,
            cwd=ROOT,
            timeout=160,
        )
        (session / "verification.json").write_bytes(verify.stdout)
        proof = json.loads(verify.stdout)
        if (
            verify.returncode
            or not all(
                proof[key]
                for key in (
                    "ok",
                    "decisions_identical",
                    "replay_identical",
                    "audit_identical",
                )
            )
            or proof["success"] != result["success"]
            or result["success"] != (proc.returncode == 0)
            or result != json.loads((session / "summary.json").read_bytes())
        ):
            raise ValueError("offline verification mismatch")
        if (
            report["method"] != "guide"
            or report["ticks"] != report["fixture"]["ticks"]
            or (saved["seed"], saved["noise_mm"], saved["dropout"]) != (seed, 2, 0.05)
            or json.loads((folder / "original-model.json").read_bytes())
            != json.loads(model.read_bytes())
            or json.loads((folder / "job.json").read_bytes()) != {"instruction": JOB}
        ):
            raise ValueError("wrong task, timing, model or sensors")
        row["evidence"] = evidence(folder, row["fixture"])
        row["verified"] = True
    except Exception as exc:
        row["failure"] = f"{type(exc).__name__}: {exc}"
    return row


def commands(session):
    """Requested native motor targets per tick. Ignore scans and step packet boundaries."""
    targets = {}
    with (session / "round-01/actions.jsonl").open("rb") as f:
        for raw in f:
            cmd = json.loads(raw)
            if cmd["op"] == "step":
                targets = {**targets, **cmd.get("set", {})}
                yield from [targets] * cmd["ticks"]


def compare(base, runs):
    inputs = [runs[g]["evidence"] for g in OPEN]

    def identical(key):
        return inputs[0][key] is not None and len({v[key] for v in inputs}) == 1

    evidence = dict(
        same_initial=identical("observation_sha256"),
        same_image=identical("scan_sha256"),
        same_prefix=identical("prefix_sha256") and identical("policy_sha256"),
    )
    # The first contact can differ by a tick between different joints.
    # Retain the full-prefix comparison and also compare at a shared cutoff.
    count = min(v["prefix_actions"] for v in inputs)

    def common(name):
        return (
            len(
                {
                    digest(
                        b"".join(
                            (base / g / "round-01" / name)
                            .read_bytes()
                            .splitlines(keepends=True)[:count]
                        )
                    )
                    for g in OPEN
                }
            )
            == 1
        )

    evidence.update(
        common_actions=count,
        same_until_first_contact=bool(
            count and common("actions.jsonl") and common("policy.log")
        ),
    )
    divergence = {}
    for a, b in combinations(OPEN, 2):
        times = [runs[name]["fixture"]["first_contact_tick"] for name in (a, b)]
        first = None
        peak = 0.0
        if None not in times:
            for tick, (x, y) in enumerate(
                zip(commands(base / a), commands(base / b)), 1
            ):
                if tick <= max(times):
                    continue
                change = max(
                    (abs(x.get(k, 0.0) - y.get(k, 0.0)) for k in x.keys() | y.keys()),
                    default=0.0,
                )
                peak = max(peak, change)
                if first is None and change > 0:
                    first = tick
        divergence[f"{a}-{b}"] = dict(
            first_different_tick=first, max_native_target_delta=peak
        )
    locked, left = runs["locked"]["evidence"], runs["left"]["evidence"]
    evidence.update(
        divergence=divergence,
        diverged=all(
            v["first_different_tick"] is not None for v in divergence.values()
        ),
        locked_matches_left=all(
            locked[k] is not None and locked[k] == left[k]
            for k in (
                "observation_sha256",
                "scan_sha256",
                "prefix_sha256",
                "policy_sha256",
            )
        ),
    )
    return evidence


def case(args):
    kx, out, rig, seed, full = args
    base = out / "cases" / f"{rig}-{seed}"
    base.mkdir(parents=True)
    row = dict(rig=rig, seed=seed, full=full, runs={}, transfer={}, verified=False)
    try:
        original = None
        for name in ALL:
            jam = name == "locked"
            scene = fixture_cells.machine(
                rig, "left" if jam else name, seed, locked=jam
            )
            common = dict(
                scene, drives=[d for d in scene["drives"] if d["id"] != "guide"]
            )
            if original is None:
                original = common
            if common != original or len(common["drives"]) + 1 != len(scene["drives"]):
                raise ValueError("unpaired models: changes outside the passive joint")
            if name == "left":
                left = next(d for d in scene["drives"] if d["id"] == "guide")
            if jam:
                stop = next(d for d in scene["drives"] if d["id"] == "guide")
                if (
                    dict(stop, low=left["low"], high=left["high"]) != left
                    or not left["low"] < stop["low"] < 0 < stop["high"] < left["high"]
                ):
                    raise ValueError("locked guide must change only the two stops")
            model = base / (name + ".json")
            save(model, scene)
            row["runs"][name] = run_cli(kx, base / name, model, seed)
        if not all(r["verified"] for r in row["runs"].values()):
            raise ValueError("one or more sessions could not be verified")
        row["comparison"] = compare(base, row["runs"])
        # Replay precisely the original physical actions. No calls to the controller.
        tape = base / "slide/round-01/actions.jsonl"
        for guide in ("left", "right"):
            report = fixture_audit.audit(kx, base / guide / "round-01/model.json", tape)
            save(base / f"slide-on-{guide}.json", report)
            row["transfer"][guide] = dict(
                fixture=report, actions_sha256=digest(tape.read_bytes())
            )
        if not full:
            # Retain the four models, commands, events and scores. Only the first
            # seed for each rig is a complete robot_use_verify archive.
            for name in ALL:
                for stem in ("input", "observations", "replay", "audit"):
                    (base / name / "round-01" / (stem + ".jsonl")).unlink(
                        missing_ok=True
                    )
        row["verified"] = True
    except Exception as exc:
        row.update(failure=f"{type(exc).__name__}: {exc}", full=True)
    return row


def unloaded(a):
    return (
        a["withdraw_tick"] is not None
        and a["last_contact_tick"] is not None
        and a["last_contact_tick"] < a["withdraw_tick"]
        and not a["reentry_ticks"]
        and a["final_clearance_m"] >= fixture_audit.CLEARANCE_M
    )


def stopped(row):
    return (
        not row["success"]
        and row.get("stop") in ("obstructed_guide", "handle_stalled")
        and not row["fixture"]["physical"]
        and row["fixture"]["loaded_ticks"] > 0
    )


def statistics(rows, expected):
    audits = [r["fixture"] for r in rows]
    stats = dict(
        n=expected,
        checked=len(rows),
        strict=sum(a["success"] for a in audits),
        native=sum(a["physical"] for a in audits),
        unloaded=sum(unloaded(a) for a in audits),
        overload=sum(a["overload_tick"] is not None for a in audits),
        outside=sum(a["outside_contact_ticks"] > 0 for a in audits),
        reasons=dict(Counter(k for a in audits for k in a["reasons"])),
    )
    if rows and "stop" in rows[0]:
        stats.update(
            cli_success=sum(r["success"] for r in rows),
            stops=dict(Counter(r["stop"] for r in rows if r["stop"])),
            total_scans=sum(r["scans"] for r in rows),
        )
    if audits:
        # Excess over the ideal inscribed circle includes the polygonal bore's
        # own radial variation. This is not exact mesh penetration.
        gap = fixture_cells.BORE - fixture_cells.PIN_RADIUS
        measures = dict(
            ticks=[a["ticks"] for a in audits],
            seconds=[a["ticks"] / 120 for a in audits],
            final_mm=[1000 * a["final_distance_m"] for a in audits],
            radial_excess_mm=[
                1000 * max(0.0, a["max_contact_offset_m"] - gap) for a in audits
            ],
            peak_force_n=[a["peak_force_n"] for a in audits],
            max_mean_24_n=[a["max_mean_24_n"] for a in audits],
            clear_ticks=[
                a["ticks"] - a["withdraw_tick"] + 1 if unloaded(a) else 0
                for a in audits
            ],
            independent_ticks=[a["independent_ticks"] for a in audits],
        )
        for name, values in measures.items():
            stats[name] = dict(min=min(values), median=median(values), max=max(values))
    return stats


def summarize(rows):
    n = len(rows)
    runs = {
        g: [r["runs"][g] for r in rows if r["runs"].get(g, {}).get("verified")]
        for g in ALL
    }
    replay = [v for r in rows for v in r["transfer"].values()]
    locked = statistics(runs["locked"], n)
    locked.update(
        stopped=sum(stopped(r) for r in runs["locked"]),
        stopped_unloaded=sum(
            stopped(r) and unloaded(r["fixture"]) for r in runs["locked"]
        ),
        stopped_unloaded_no_overload=sum(
            stopped(r)
            and unloaded(r["fixture"])
            and r["fixture"]["overload_tick"] is None
            for r in runs["locked"]
        ),
    )
    checks = (
        "same_initial",
        "same_image",
        "same_prefix",
        "same_until_first_contact",
        "diverged",
        "locked_matches_left",
    )
    return dict(
        groups=n,
        verified=sum(r["verified"] for r in rows),
        verified_sessions=sum(map(len, runs.values())),
        comparison={
            k: sum(bool(r.get("comparison", {}).get(k)) for r in rows) for k in checks
        },
        normal=statistics([v for g in OPEN for v in runs[g]], 3 * n),
        locked=locked,
        slide_replay=statistics(replay, 2 * n),
    )


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("--kx", type=Path, default=ROOT / "build/kx")
    p.add_argument("--out", type=Path, required=True)
    p.add_argument("--start", type=int, required=True)
    p.add_argument("--seeds", type=int, required=True)
    p.add_argument("--jobs", type=int, default=4)
    p.add_argument("--rigs", choices=RIGS, nargs="+", default=RIGS)
    a = p.parse_args()
    if not (
        0 <= a.start < a.start + a.seeds <= 2**31
        and 1 <= a.jobs <= 4
        and a.kx.is_file()
        and len(set(a.rigs)) == len(a.rigs)
    ):
        p.error(
            "expected a KX binary, distinct rigs, a valid seed interval and 1..4 workers"
        )
    kx, out = a.kx.resolve(), a.out.resolve()
    if out.exists() or a.out.is_symlink():
        p.error("--out must be a new directory")
    initial = files(kx, a.rigs)
    out.mkdir(parents=True)
    save(
        out / "manifest.json",
        dict(
            start=a.start,
            seeds=a.seeds,
            rigs=a.rigs,
            instruction=JOB,
            noise_mm=2,
            dropout=0.05,
            hz=120,
            files=initial,
            full_seed=a.start,
            nominal_gap_m=fixture_cells.BORE - fixture_cells.PIN_RADIUS,
            mean_force_limit_n=fixture_audit.MEAN_FORCE_LIMIT_N,
        ),
    )
    jobs = [
        (kx, out, r, s, s == a.start)
        for s in range(a.start, a.start + a.seeds)
        for r in a.rigs
    ]
    rows = []
    with (
        ProcessPoolExecutor(max_workers=a.jobs) as pool,
        (out / "results.jsonl").open("x") as f,
    ):
        for row in pool.map(case, jobs):
            rows.append(row)
            print(dump(row), file=f, flush=True)
            print(
                row["rig"],
                row["seed"],
                row.get("failure")
                or [g for g, r in row["runs"].items() if r["success"]],
                flush=True,
            )
    result = dict(
        all=summarize(rows),
        by_rig={r: summarize([s for s in rows if s["rig"] == r]) for r in a.rigs},
        unchanged=initial == files(kx, a.rigs),
    )
    save(out / "summary.json", result)
    print(dump(result["all"]))
    # Task failure is a measured outcome. Incomplete evidence is a harness failure.
    return 0 if result["unchanged"] and all(r["verified"] for r in rows) else 2


if __name__ == "__main__":
    sys.exit(main())
