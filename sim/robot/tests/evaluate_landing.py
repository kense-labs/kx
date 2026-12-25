"""Paired sensor-only KX delivery trials and three interventions on the receiving fixture."""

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
import landing_audit
import landing_cells
import robot_use_verify


OLD = dict(gripper="摆正工件", righting="摆正工件", printer_cell="取出工件并关门",
           dual_arm="换视角检查工件并取出关门")
NEW = "把工件摆正并轻放"
LAYOUTS = ("clear", "high", "low", "left", "right", "window")
NOISE, DROPOUT = 2, .05


def encode(value):
    return json.dumps(value, ensure_ascii=False, sort_keys=True, allow_nan=False)


def save(path, data):
    with path.open("x", encoding="utf-8") as f:
        print(json.dumps(data, ensure_ascii=False, indent=2, allow_nan=False), file=f)


def digest(data):
    return sha256(data).hexdigest()


def versions(kx):
    files = [Path(__file__).resolve()]
    for folder, names in (
        ("tools", "robot_agent robot_port robot_use robot_use_verify robot_use_decisions"),
        ("sim/robot/examples", "landing_cells landing_audit landing_control handling_policy "
         "use_policy grasp righting printer_cell dual_arm active_view view_cells"),
    ):
        files.extend(ROOT / folder / (name + ".py") for name in names.split())
    files.extend(ROOT / "sim/robot/scenes" / (k + ".json") for k in ("gripper", "righting", "printer"))
    return dict(kx=digest(kx.read_bytes()),
                files={str(p.relative_to(ROOT)): digest(p.read_bytes()) for p in files})


def record(kx, model, seed, instruction, session):
    """Keep a failed CLI attempt alongside its peer, even if verification fails."""
    row = dict(verified=False, success=False)
    try:
        cmd = [sys.executable, "-B", ROOT / "tools/robot_use.py", model, instruction,
               "--kx", kx, "--out", session, "--seed", str(seed), "--rounds", "1",
               "--noise-mm", str(NOISE), "--dropout", str(DROPOUT)]
        p = subprocess.run(cmd, cwd=ROOT, capture_output=True, timeout=140)
        session.mkdir(exist_ok=True)
        (session / "cli.stdout").write_bytes(p.stdout)
        (session / "cli.stderr").write_bytes(p.stderr)
        row["exit"] = p.returncode
        if p.returncode not in (0, 3):
            raise ValueError("CLI error, see cli.stdout and cli.stderr")
        result = json.loads(p.stdout)
        r = result["rounds"][-1]
        folder = session / "round-01"
        saved = json.loads((folder / "summary.json").read_bytes())
        settings = (saved["seed"], saved["noise_mm"], saved["dropout"])
        tape = folder / "actions.jsonl"
        report = landing_audit.audit(kx, folder / "model.json", tape)
        save(session / "landing.json", report)
        row.update(landing=report, cli_success=result["success"], method=r["method"],
                   stop=r["stop"], error=r["error"], actions=r["actions"], scans=r["scans"],
                   actions_sha256=digest(tape.read_bytes()), ticks=r["ticks"])
        proof = robot_use_verify.verify(session, kx)
        save(session / "verification.json", proof)
        if (settings != (seed, NOISE, DROPOUT)
                or json.loads((folder / "original-model.json").read_bytes()) != json.loads(model.read_bytes())
                or json.loads((folder / "job.json").read_bytes()) != dict(instruction=instruction)):
            raise ValueError("wrong model, job or sensor conditions")
        if (result != json.loads((session / "summary.json").read_bytes())
                or proof["success"] != result["success"] or proof["success"] != (p.returncode == 0)
                or not all(proof[k] for k in ("ok", "decisions_identical", "replay_identical", "audit_identical"))):
            raise ValueError("session verification mismatch")
        if instruction == NEW:
            row["landing_identical"] = encode(r.get("landing")) == encode(report)
            if r["method"] != "gentle" or not row["landing_identical"]:
                raise ValueError("landing report mismatch")
        row.update(verified=True, success=result["success"] and report["success"])
    except Exception as exc:
        row["failure"] = f"{type(exc).__name__}: {exc}"
    return row


def case(args):
    kx, base, kind, seed, layout, control = args
    height = {"low": .17, "high": .34, "missing": .17}.get(control)
    scene = landing_cells.machine(kind, seed, layout=layout, height=height, missing=control == "missing")
    base.mkdir(parents=True)
    model = base / "model.json"
    save(model, scene)
    tray = next(body for body in scene["bodies"] if body["id"] == "tray")
    row = dict(kind=kind, seed=seed, layout=layout, height_m=tray["pos"][1] + tray["half"][1],
               model_sha256=digest(model.read_bytes()))
    if control:
        row["control"] = control
    else:
        row["old"] = record(kx, model, seed, OLD[kind], base / "old")
    row["new"] = record(kx, model, seed, NEW, base / "new")
    return row


def inspect(folder):
    """Locate the first top scan at the receiving end from measured carriage travel."""
    raw = (folder / "actions.jsonl").read_bytes().splitlines(keepends=True)
    actions = list(map(json.loads, raw))
    frames = list(map(json.loads, (folder / "input.jsonl").read_bytes().splitlines()))
    idx = next(i for i, cmd in enumerate(actions)
               if cmd.get("ray") == "top" and frames[i]["drives"]["x"]["position"] > 1)
    later = [cmd.get("set", {}) for cmd in actions[idx+1:]]
    held = ("finger1", "finger2")
    end = json.loads((folder / "audit.jsonl").read_bytes().splitlines()[-1])
    return dict(scan_tick=frames[idx]["tick"], prefix_actions=idx+1,
                prefix_sha256=digest(b"".join(raw[:idx+1])),
                depth_sha256=digest(encode(frames[idx+1]["scan"]["distances"]).encode()),
                max_lower_m=max((s["lower"] for s in later if "lower" in s), default=None),
                jaw_commands=sum(bool({"jaw1", "jaw2"} & s.keys()) for s in later),
                still_gripped=set(end["bodies"]["piece"]["contacts"]) == set(held))


def check_controls(base, rows):
    tests = {r["control"]: dict(r["new"], height_m=r["height_m"], model_sha256=r["model_sha256"])
             for r in rows}
    result = dict(kind=rows[0]["kind"], seed=rows[0]["seed"], success=False, runs=tests)
    try:
        for name, row in tests.items():
            row["evidence"] = inspect(base / name / "new/round-01")
        low, high, missing = (tests[name]["evidence"] for name in ("low", "high", "missing"))
        absent = tests["missing"]
        audit = absent["landing"]
        checks = dict(
            verified=all(r["verified"] for r in tests.values()),
            same_through_scan=len({r["evidence"]["prefix_sha256"] for r in tests.values()}) == 1,
            depth_changed=low["depth_sha256"] != high["depth_sha256"],
            both_landed=tests["low"]["success"] and tests["high"]["success"],
            deeper_for_low=low["max_lower_m"] is not None and high["max_lower_m"] is not None
            and low["max_lower_m"] > high["max_lower_m"],
            stopped_gripping=not absent["cli_success"] and absent["stop"] in
            ("no_receiving_surface", "uncertain_receiving_surface") and missing["still_gripped"]
            and not missing["jaw_commands"] and audit["lift_tick"] is not None
            and all(audit[k] is None for k in ("first_finger_loss_tick", "release_tick", "landing_tick")),
        )
        result.update(success=all(checks.values()), checks=checks)
    except Exception as exc:
        result["failure"] = f"{type(exc).__name__}: {exc}"
    return result


def summarize(rows):
    stats = {}
    for mode in ("old", "new"):
        entries = [r[mode] for r in rows]
        audited = [s["landing"] for s in entries if s["verified"]]
        speeds = [a["impact_speed_m_s"] for a in audited if a["impact_speed_m_s"] is not None]
        stats[mode] = dict(n=len(entries), verified=len(audited),
                           cli_success=sum(s["verified"] and s["cli_success"] for s in entries),
                           physical=sum(a["physical"] for a in audited),
                           gentle=sum(a["gentle"] for a in audited),
                           success=sum(s["success"] for s in entries),
                           total_ticks=sum(a["ticks"] for a in audited),
                           total_scans=sum(s["scans"] for s in entries if s["verified"]),
                           early_loss=sum(a["early_loss_ticks"] > 0 for a in audited),
                           free_fall=sum(a["free_ticks"] > 0 for a in audited),
                           overlap=sum(a["overlap_ticks"] > 0 for a in audited),
                           observed_impacts=len(speeds),
                           median_impact_m_s=median(speeds) if speeds else None,
                           max_impact_m_s=max(speeds, default=None),
                           reasons=dict(Counter(reason for a in audited for reason in a["reasons"])),
                           stops=dict(Counter(s["stop"] for s in entries if s.get("stop"))))
    pairs = dict.fromkeys(("both", "new_only", "old_only", "neither", "unverified"), 0)
    for row in rows:
        a, b = row["old"], row["new"]
        outcome = "unverified"
        if a["verified"] and b["verified"]:
            if a["success"]:
                outcome = "both" if b["success"] else "old_only"
            else:
                outcome = "new_only" if b["success"] else "neither"
        pairs[outcome] += 1
    stats["paired"] = pairs
    return stats


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("--out", type=Path, required=True)
    p.add_argument("--kx", type=Path, default=ROOT / "build/kx")
    p.add_argument("--seed", type=int, required=True)
    p.add_argument("--count", type=int, required=True)
    p.add_argument("--jobs", type=int, default=4)
    a = p.parse_args()
    if not (0 <= a.seed < a.seed + a.count <= 2**31 and 1 <= a.jobs <= 4 and a.kx.is_file()):
        p.error("Expected an existing KX binary, a valid seed range and 1..4 jobs")
    out, kx = a.out.resolve(), a.kx.resolve()
    if a.out.is_symlink() or out.exists():
        p.error("--out must be a new directory")
    out.mkdir(parents=True)
    initial = versions(kx)
    save(out / "manifest.json", dict(**initial, seed=a.seed, count=a.count, old=OLD, new=NEW,
         noise_mm=NOISE, dropout=DROPOUT, dual_layouts=LAYOUTS, control_seed=a.seed))
    cases = [(kx, out / "cases" / f"{kind}-{s}", kind, s,
              LAYOUTS[(s-a.seed) % len(LAYOUTS)] if kind == "dual_arm" else "clear", None)
             for s in range(a.seed, a.seed + a.count) for kind in OLD]
    controls = [(kx, out / "controls" / k / x, k, a.seed, "clear", x)
                for k in OLD for x in ("low", "high", "missing")]
    rows, checks = [], []
    with ProcessPoolExecutor(max_workers=a.jobs) as pool:
        with (out / "results.jsonl").open("x") as f:
            for row in pool.map(case, cases):
                print(encode(row), file=f, flush=True)
                rows.append(row)
                print(row["kind"], row["seed"], row["old"]["success"], row["new"]["success"], flush=True)
        with (out / "controls.jsonl").open("x") as f:
            experiments = list(pool.map(case, controls))
            for k in OLD:
                check = check_controls(out / "controls" / k, [r for r in experiments if r["kind"] == k])
                print(encode(check), file=f, flush=True)
                checks.append(check)
    summary = dict(seed=a.seed, count_per_kind=a.count, all=summarize(rows),
                   by_kind={k: summarize([r for r in rows if r["kind"] == k]) for k in OLD},
                   by_height={label: summarize([r for r in rows if (r["height_m"] < .25) == low])
                              for label, low in (("low", True), ("high", False))},
                   controls={r["kind"]: r["success"] for r in checks},
                   unchanged=initial == versions(kx))
    save(out / "summary.json", summary)
    print(encode(dict(all=summary["all"], controls=summary["controls"], unchanged=summary["unchanged"])))
    if not summary["unchanged"] or summary["all"]["paired"].get("unverified"):
        return 2
    return 0 if all(summary["controls"].values()) else 3


if __name__ == "__main__":
    sys.exit(main())
