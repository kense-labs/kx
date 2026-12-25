"""Matched material and force interventions on unseen KX grip layouts."""

import argparse
from concurrent.futures import ProcessPoolExecutor
from contextlib import redirect_stdout
import hashlib
import io
import json
import math
from pathlib import Path
import random
from statistics import median
import sys
from tempfile import TemporaryDirectory

sys.path.insert(0, str(Path(__file__).resolve().parents[3] / "tools"))
import robot_grip as runner


def digest(data):
    return hashlib.sha256(data).hexdigest()


def trial(job):
    kx, seed, view, family, tray, condition, mode, mass = job
    with TemporaryDirectory() as tmp, redirect_stdout(io.StringIO()) as buf:
        d = Path(tmp) / "episode"
        args = [
            tray,
            "--kx",
            kx,
            "--out",
            str(d),
            "--family",
            family,
            "--mode",
            mode,
            "--condition",
            condition,
            "--seed",
            str(seed),
            "--view",
            str(view),
        ]
        if mass is not None:
            args.extend(["--mass-kg", str(mass)])
        code = runner.main(args)
        result = json.loads(buf.getvalue())
        if not result.get("replay_identical") or result["error"] not in (None, "goal_not_held"):
            raise RuntimeError(str(result))
        assert code == (0 if result["success"] else 3)
        original = (d / "model.json").read_bytes()
        model = json.loads(original)
        obj = next(b for b in model["bodies"] if b["id"] == "piece")
        payload = obj.pop("density") * sum(map(runner.grip.solid_volume, obj["shapes"]))
        friction = obj.pop("friction")
        del model["load_limits"]
        log = list(map(json.loads, (d / "policy.stderr").read_bytes().splitlines()))
        loc = next((e for e in log if e["event"] == "locate"), None)
        camera = next(r for r in model["rays"] if r["id"] == "top")
        floor = next(b for b in model["bodies"] if b["id"] == camera["link"])
        eye = [a + b for a, b in zip(camera["start"], floor["pos"])]
        probes = [e for e in log if e["event"] == "probe"]
        actions = (d / "actions.jsonl").read_bytes().splitlines(keepends=True)
        # Include the final response before the jaw motors are first limited.
        start = next((i for i, a in enumerate(actions) if "effort" in json.loads(a)), len(actions))
        with (d / "observations.jsonl").open("rb") as stream:
            initial = digest(b"".join(stream.readline() for _ in range(start + 1)))
        goal = result["goal"]
        row = dict(
            seed=seed,
            view=view,
            family=family,
            destination=tray,
            condition=condition,
            mode=mode,
            mass_override=mass,
            mass_kg=payload,
            friction=friction,
            pregrasp_sha256=initial,
            model_sha256=digest(original),
            geometry_sha256=digest(json.dumps(model, sort_keys=True).encode()),
            actions_sha256=result["actions_sha256"],
            observations_sha256=result["observations_sha256"],
            audit_sha256=digest((d / "audit.jsonl").read_bytes()),
            success=result["success"],
            replay_identical=result["replay_identical"],
            passed=result["passed"],
            held=goal["held"],
            error_m=goal["distance"],
            tick=result["tick"],
            loads=result["loads"],
            violation_at=result["safety"]["violation_at"],
            stop=log[-1].get("reason"),
            probes=probes,
            peak_n=max(x["peak_mean"] for x in result["loads"]),
            handoff_ticks=min(t["last_at"] for t in result["touch_pairs"][:2])
            - result["touch_pairs"][2]["first_at"]
            if result["touch_pairs"][2]["first_at"] >= 0
            else None,
            camera_m=math.dist(eye, loc["camera"]["eye"]) if loc else None,
            center_m=math.dist(obj["pos"][::2], loc["xz"]) if loc else None,
        )
        if row["success"]:
            assert row["passed"] == 5 and row["held"] >= 90 and row["violation_at"] == -1
            assert row["handoff_ticks"] >= 2 and not row["stop"]
        return row


def summarize(rows):
    accepted = [r for r in rows if r["success"]]
    return dict(
        trials=len(rows),
        success=len(accepted),
        stopped=sum(bool(r["stop"]) for r in rows),
        overload=sum(any(l["violation_at"] >= 0 for l in r["loads"]) for r in rows),
        replayed=sum(r["replay_identical"] for r in rows),
        retries=sum(len(r["probes"]) > 1 for r in rows),
        peak_n=max(r["peak_n"] for r in rows),
        min_overlap_ticks=min((r["handoff_ticks"] for r in accepted), default=None),
        median_error_mm=median(r["error_m"] * 1000 for r in accepted) if accepted else None,
        max_error_mm=max((r["error_m"] * 1000 for r in accepted), default=None),
    )


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--kx", default="./build/kx")
    parser.add_argument("--out", type=Path, required=True)
    parser.add_argument("--first", type=int, default=41000)
    parser.add_argument("--layouts", type=int, default=100)
    parser.add_argument("--jobs", type=int, default=2)
    args = parser.parse_args()
    if not (
        1 <= args.layouts <= 10000 and 0 <= args.first <= 2**31 - args.layouts and 1 <= args.jobs <= 32
    ):
        parser.error("Invalid seed range or worker count")
    args.out.mkdir(parents=True, exist_ok=False)
    jobs = []
    for i in range(args.layouts):
        seed = args.first + i
        view = random.Random(seed + 947).randrange(2**31)
        base = (args.kx, seed, view, runner.grip.FAMILIES[i % 5], ("near", "far")[i % 2])
        for cond in runner.grip.CONDITIONS:
            for m in ("adapt", "light", "firm"):
                jobs.append((*base, cond, m, None))
            jobs.append((*base, cond, "adapt", 1.6))
    rows = []
    with ProcessPoolExecutor(args.jobs) as pool, (args.out / "results.jsonl").open("x") as f:
        for row in pool.map(trial, jobs):
            print(json.dumps(row, separators=(",", ":")), file=f, flush=True)
            rows.append(row)
    for i in range(0, len(rows), 12):
        assert len({r["geometry_sha256"] for r in rows[i : i + 12]}) == 1
    for i in range(0, len(rows), 4):
        for key in ("model_sha256", "pregrasp_sha256"):
            assert len({r[key] for r in rows[i : i + 3]}) == 1
    groups = {}
    for key in ("adapt", "light", "firm", "fixed_mass"):
        chosen = [r for r in rows if (r["mode"] if r["mass_override"] is None else "fixed_mass") == key]
        groups[key] = {"total": summarize(chosen)}
        for cond in runner.grip.CONDITIONS:
            groups[key][cond] = summarize([r for r in chosen if r["condition"] == cond])
    summary = dict(
        first=args.first,
        layouts=args.layouts,
        trials=len(rows),
        matched_pregrasp=args.layouts * 3,
        max_camera_mm=max((r["camera_m"] or 0) * 1000 for r in rows),
        max_center_mm=max((r["center_m"] or 0) * 1000 for r in rows),
        groups=groups,
    )
    (args.out / "summary.json").write_text(json.dumps(summary, indent=2) + "\n")
    print(json.dumps(summary))


if __name__ == "__main__":
    main()
