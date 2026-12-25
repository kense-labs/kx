"""Compare two fixed views, equal-budget geometric exploration and depth-guided search."""

import argparse
from collections import Counter
from concurrent.futures import ProcessPoolExecutor
from contextlib import redirect_stdout
from hashlib import sha256
import io
import json
from pathlib import Path
from statistics import median
import subprocess
import sys
from tempfile import TemporaryDirectory
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[3]
sys.path[:0] = [str(ROOT / "tools"), str(ROOT / "sim/robot/examples")]
import active_view
import sensor_session
import use_policy
import view_cells
import robot_use
import robot_use_verify

MODES = ("fixed", "explore", "guided")
DIRECTIONS = ("left", "right", "high", "low")
ACTIVE = "换视角检查工件并取出关门"
FIXED = "取出工件并关门"
NOISE = 2
DROPOUT = 0.05


def lines(path):
    return list(map(json.loads, path.read_bytes().splitlines()))


def encode(data):
    return json.dumps(data, sort_keys=True, separators=(",", ":"), allow_nan=False)


def write(path, data):
    with path.open("x") as file:
        print(encode(data), file=file)


def digest(data):
    return sha256(encode(data).encode()).hexdigest()


def versions():
    # Only files used to generate, control, verify and score these trials.
    files = [
        "sim/robot/tests/evaluate_views.py",
        "sim/robot/robot.mk",
        "sim/robot/scenes/printer.json",
        "sim/robot/scenes/righting.json",
        "k.lock",
        "tools/robot_motion.py",
    ]
    for folder, names in [
        (
            "sim/robot/examples",
            "active_view dual_arm handling_policy printer_cell righting sensor_session use_policy view_cells",
        ),
        (
            "tools",
            "robot_use robot_agent robot_use_verify robot_port robot_decisions robot_use_decisions",
        ),
    ]:
        files.extend(f"{folder}/{name}.py" for name in names.split())
    files.extend(str(p.relative_to(ROOT)) for p in sorted((ROOT / "sim/robot").rglob("*.k")))
    return {f: sha256((ROOT / f).read_bytes()).hexdigest() for f in files}


def unguided(folder, kx, model, seed):
    """Same estimator, correction, limits, and camera frustum. Withhold the occlusion map and edge cue."""
    folder.mkdir()
    command = [kx, "robot", "run", model]
    cli = [
        *command,
        "--sensors-only",
        "--seed",
        str(seed),
        "--noise-mm",
        str(NOISE),
        "--dropout",
        str(DROPOUT),
    ]
    events = []

    def policy(request):
        def exchange(cmd):
            return request(**(cmd or {}))

        use_policy.run(exchange, events.append, dict(instruction=ACTIVE))

    # Separate worker processes prevent this test-only ablation from touching a live agent.
    with (
        patch.object(active_view, "integrate", lambda *_: None),
        patch.object(active_view, "aperture", lambda _: None),
    ):
        sensor_session.run_policy(cli, folder, policy)
        observations = iter(lines(folder / "observations.jsonl"))
        actions = iter(lines(folder / "actions.jsonl"))
        before = events
        events = []

        def replay(**cmd):
            if cmd and encode(next(actions)) != encode(cmd):
                raise ValueError("action_mismatch")
            return next(observations)

        policy(replay)
        if encode(events) != encode(before) or next(actions, None) or next(observations, None):
            raise ValueError("exploration_replay_mismatch")
    with (folder / "policy.stderr").open("x") as log:
        for e in events:
            print(encode(e), file=log)
    run = subprocess.run(
        [*command, "--script", folder / "actions.jsonl", "--require-held"],
        capture_output=True,
        timeout=30,
    )
    if run.returncode not in (0, 3):
        run.check_returncode()
    (folder / "audit.jsonl").write_bytes(run.stdout)
    return run.returncode == 0 and events[-1]["event"] == "end"


def record(base, kx, seed, mode):
    path = base / mode
    if mode == "explore":
        folder = path
        success = unguided(folder, kx, base / "model.json", seed)
    else:
        task = FIXED if mode == "fixed" else ACTIVE
        folder = path / "round-01"
        with redirect_stdout(io.StringIO()) as output:
            code = robot_use.main(
                [
                    str(base / "model.json"),
                    task,
                    "--out",
                    str(path),
                    "--kx",
                    str(kx),
                    "--seed",
                    str(seed),
                    "--noise-mm",
                    str(NOISE),
                    "--dropout",
                    str(DROPOUT),
                ]
            )
        if code not in (0, 3):
            raise RuntimeError(output.getvalue())
        verified = robot_use_verify.verify(path, kx)
        success = code == 0
        if (
            not all(
                verified[k] for k in ("ok", "decisions_identical", "replay_identical", "audit_identical")
            )
            or success != verified["success"]
        ):
            raise ValueError("session_mismatch")
    obs = lines(folder / "observations.jsonl")
    actions = lines(folder / "actions.jsonl")
    events = lines(folder / "policy.stderr")
    audit = lines(folder / "audit.jsonl")
    first = next((i for i, s in enumerate(obs) if s.get("scan", {}).get("ray") == "side"), len(obs) - 1)
    if any("bodies" in s or "goal" in s or "safety" in s or "eye" in s.get("scan", {}) for s in obs):
        raise ValueError("private_state_in_observations")
    end = audit[-1]
    goal = end["goal"]
    violation = end["safety"]["violation_at"]
    physical = (
        end["passed"] == 7
        and goal["success"]
        and goal["held"] >= goal["hold"]
        and end["bodies"]["piece"]["contacts"] == ["tray"]
        and violation == -1
    )
    if success != (physical and events[-1]["event"] == "end"):
        raise ValueError("physical_disagreement")
    views = [e for e in events if e["event"] == "viewpoint"]
    return dict(
        success=success,
        physical=physical,
        ticks=end["tick"],
        passed=end["passed"],
        held=goal["held"],
        distance=goal["distance"],
        angle=goal["angle_error"],
        violation=violation,
        stop=events[-1].get("reason"),
        actions=len(actions),
        side_scans=sum(a.get("ray") == "side" for a in actions),
        side_pixels=sum(a["width"] * a["height"] for a in actions if a.get("ray") == "side"),
        dense=sum(a.get("ray") == "side" and a["width"] == 128 for a in actions),
        lifts=sum(e["event"] == "lift_camera" for e in events),
        contact=end["safety"]["pair"],
        poses=[a["set"] for a in actions if a.get("set", {}).get("shoulder")],
        planned=[e["xy_m"] for e in views],
        cues=sum(e["hint_m"] is not None for e in views),
        supported=set(end["bodies"]["piece"]["contacts"]) == {"finger1", "finger2"},
        prefix=digest([actions[:first], obs[: first + 1]]),
        action_hash=digest(actions),
        evidence=digest([events, obs, audit]),
    )


def trial(args):
    kx, out, kind, seed, keep = args
    with TemporaryDirectory() as tmp:
        base = out / "cases" / kind if keep else Path(tmp)
        base.mkdir(exist_ok=not keep, parents=True)
        scene = dict(view_cells.machine(kind, seed), name="episode")
        write(base / "model.json", scene)
        row = dict(kind=kind, seed=seed, model=digest(scene))
        for mode in MODES:
            row[mode] = record(base, kx, seed, mode)
        if len({row[m]["prefix"] for m in MODES}) != 1:
            raise ValueError("different_observations_before_choice")
        return row


def summarize(rows):
    def group(items):
        stats = {}
        for mode in MODES:
            sample = [r[mode] for r in items]
            ok = [s for s in sample if s["success"]]
            stats[mode] = dict(
                n=len(items),
                success=len(ok),
                physical=sum(s["physical"] for s in sample),
                violations=sum(s["violation"] not in (None, -1) for s in sample),
                stopped_gripping=sum(s["supported"] and not s["success"] for s in sample),
                stops=dict(Counter(s["stop"] for s in sample if s["stop"])),
                total_side_scans=sum(s["side_scans"] for s in sample),
                total_ticks=sum(s["ticks"] for s in sample),
                total_side_pixels=sum(s["side_pixels"] for s in sample),
                total_transits=sum(s["lifts"] for s in sample),
                total_fine_scans=sum(s["dense"] for s in sample),
                max_distance=max((s["distance"] for s in ok), default=None),
                max_angle=max((s["angle"] for s in ok), default=None),
            )
        a, b = "explore", "guided"
        paired = [r for r in items if r[a]["success"] and r[b]["success"]]
        diffs = [r[b]["ticks"] - r[a]["ticks"] for r in paired]
        stats["pairs"] = dict(
            both=len(paired),
            explore_only=stats[a]["success"] - len(paired),
            guided_only=stats[b]["success"] - len(paired),
            faster=sum(d < 0 for d in diffs),
            slower=sum(d > 0 for d in diffs),
            ties=diffs.count(0),
            median_change=median(diffs) if diffs else None,
            **{
                m: dict(
                    ticks=sum(r[m]["ticks"] for r in paired),
                    scans=sum(r[m]["side_scans"] for r in paired),
                    pixels=sum(r[m]["side_pixels"] for r in paired),
                )
                for m in (a, b)
            },
        )
        return stats

    return dict(
        all=group(rows),
        shield=group([r for r in rows if r["kind"] in (*DIRECTIONS, "window")]),
        by_kind={
            k: group([r for r in rows if r["kind"] == k]) for k in sorted({r["kind"] for r in rows})
        },
    )


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("--kx", type=Path, default=ROOT / "build/kx")
    p.add_argument("--out", type=Path, required=True)
    p.add_argument("--start", type=int, default=173500)
    p.add_argument("--count", type=int, default=20)
    p.add_argument("--jobs", type=int, default=4)
    p.add_argument("--keep-first", action="store_true")
    p.add_argument("--kinds", nargs="+", choices=view_cells.KINDS, default=list(view_cells.KINDS))
    a = p.parse_args()
    if (
        a.start < 0
        or a.count < 1
        or a.start + a.count > 2**31
        or a.jobs < 1
        or len(set(a.kinds)) != len(a.kinds)
    ):
        p.error("Invalid or duplicate cases")
    kx = a.kx.resolve(strict=True)
    a.out.mkdir(parents=True)
    files = versions()
    write(
        a.out / "policy.json",
        dict(
            files=files,
            binary=sha256(kx.read_bytes()).hexdigest(),
            start=a.start,
            count=a.count,
            kinds=a.kinds,
            modes=MODES,
            noise_mm=NOISE,
            dropout=DROPOUT,
            max_poses=active_view.MAX_POSES,
        ),
    )
    cases = [
        (kx, a.out, k, i, a.keep_first and i == a.start)
        for i in range(a.start, a.start + a.count)
        for k in a.kinds
    ]
    rows = []
    with ProcessPoolExecutor(max_workers=a.jobs) as pool, (a.out / "results.jsonl").open("x") as f:
        for row in pool.map(trial, cases):
            rows.append(row)
            print(encode(row), file=f, flush=True)
            print(row["kind"], row["seed"], *[int(row[m]["success"]) for m in MODES], flush=True)
    if files != versions():
        raise RuntimeError("Study files changed during evaluation")
    write(a.out / "summary.json", summarize(rows))


if __name__ == "__main__":
    main()
