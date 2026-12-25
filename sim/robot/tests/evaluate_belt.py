"""Evaluate conveyor instructions, speed changes and swapped action recordings."""

import argparse
from concurrent.futures import ThreadPoolExecutor
import json
import math
from pathlib import Path
import statistics
import tempfile

from evaluate_route import episode, read_end, swapped

LOSS_RATES = (0.9, 0.92, 0.94, 0.96)
COLORS = ("red", "green", "blue")
POSITIONS = ("leftmost", "middle", "rightmost")
TASKS = (
    "请把传送带上的红色工件推入侧盘",
    "sort the green block",
    "分拣蓝色方块",
    "divert the leftmost part into the side tray",
    "把中间的积木送到收集槽",
    "sort the rightmost cube",
)


def measure(folder, report):
    if not (
        report["replay_identical"]
        and report["hide_scene_name"]
        and report["error"] in (None, "goal_not_held")
    ):
        raise RuntimeError(("Protocol or process failure", report))
    model = json.loads((folder / "model.json").read_bytes())
    bodies = {b["id"]: b for b in model["bodies"]}
    speed = bodies["belt"]["surface_velocity"][0]
    order = sorted(COLORS, key=lambda c: bodies[c]["pos"][0])
    reference = report["program"][0]["part"]
    target = order[POSITIONS.index(reference)] if reference in POSITIONS else reference
    if target != model["checkpoints"][1]["link"]:
        raise RuntimeError("Wrong target in independent scorer")
    event = json.loads((folder / "policy.stderr").read_bytes())
    end = read_end(folder)
    touched = {p["pair"][1]: p["first_at"] for p in end["touch_pairs"]}
    chosen = event.get("target")
    fire = None
    elapsed = 0
    for cmd in map(json.loads, (folder / "actions.jsonl").read_bytes().splitlines()):
        if cmd["op"] == "step":
            if cmd.get("set", {}).get("push", 0) > 0:
                if fire is not None:
                    raise RuntimeError("Multiple extensions")
                fire = elapsed
            elapsed += cmd["ticks"]
    if fire != event.get("fire_tick") or elapsed != end["tick"]:
        raise RuntimeError("Physical action differs from reported timing")
    if report["success"]:
        if (
            target != chosen
            or end["passed"] != 4
            or end["safety"]["violation_at"] >= 0
            or end["goal"]["held"] < 24
            or fire is None
            or touched[target] <= fire
            or any(touched[c] >= 0 for c in COLORS if c != target)
        ):
            raise RuntimeError("Wrong sorting contact or incomplete motor return")
        for spec, result in zip(model["checkpoints"][1:], end["checkpoints"][1:]):
            obj = end["bodies"][spec["link"]]
            support = "tray" if spec["link"] == target else "belt"
            if (
                not result["satisfied"]
                or support not in obj["contacts"]
                or math.dist(obj["p"], spec["point"]) > spec["radius"]
            ):
                raise RuntimeError("Part missing from expected tray or stop")
    return dict(
        seed=report["seed"],
        mode=report["mode"],
        task=report["task"],
        reference=reference,
        order=order,
        target=target,
        selected=chosen,
        speed=speed,
        spacing=bodies[order[1]]["pos"][0] - bodies[order[0]]["pos"][0],
        estimated_speed=event.get("speed_mps"),
        fire_tick=fire,
        dropout=report["dropout"],
        stop=event.get("stop"),
        passed=report["passed"],
        success=report["success"],
        safety=end["safety"],
        touches=touched,
        held=end["goal"]["held"],
        scans=report["scans"],
        actions_sha256=report["actions_sha256"],
        observations_sha256=report["observations_sha256"],
        replay_identical=True,
    )


def evaluate(args, seed):
    with tempfile.TemporaryDirectory(dir=args.out) as tmp:
        parent = args.out if args.keep or seed == args.seed else Path(tmp)
        rows, folders, images = {}, {}, []

        def trial(label, task, mode="intercept", **options):
            folder = folders[label] = parent / f"{seed}-{label}"
            report = episode("belt_cell", task, folder, kx=args.kx, seed=seed, mode=mode, **options)
            rows[label] = measure(folder, report)
            with (folder / "observations.jsonl").open("rb") as f:
                images.append((f.readline(), f.readline()))
            return json.loads((folder / "model.json").read_bytes())

        if args.suite == "dropout":
            for loss in LOSS_RATES:
                trial(f"missing-{loss}", TASKS[0], speed=0.78, spacing=0.88, dropout=loss)
            return rows
        if args.suite == "random":
            task = TASKS[(seed - args.seed) % len(TASKS)]
            if trial("intercept", task) != trial("late", task, mode="late"):
                raise RuntimeError("Scenes differ")
        elif args.suite == "speed":
            slow = trial("slow", TASKS[-1], speed=0.40, spacing=0.88)
            fast = trial("fast", TASKS[-1], speed=0.78, spacing=0.88)
            trial("late", TASKS[-1], mode="late", speed=0.78, spacing=0.88)
            for m in (slow, fast):
                next(b for b in m["bodies"] if b["id"] == "belt").pop("surface_velocity")
            if slow != fast:
                raise RuntimeError("Speed must be the only scene change")
            for a, b in [("slow", "fast"), ("fast", "slow")]:
                rows[b]["swapped"] = swapped(args.kx, folders[a], folders[b])
        else:
            layouts = [trial(label, task)["bodies"] for label, task in zip(POSITIONS, TASKS[-3:])]
            if layouts[1:] != layouts[:-1]:
                raise RuntimeError("Instruction changed the physical layout")
            for a, b in zip(POSITIONS, POSITIONS[1:] + POSITIONS[:1]):
                rows[b]["swapped"] = swapped(args.kx, folders[a], folders[b])
        if len(set(images)) != 1 or not json.loads(images[0][1])["scan"].get("rgb"):
            raise RuntimeError("Expected identical initial observations and image")
        return rows


def stats(rows):
    errors = [abs(r["estimated_speed"] - r["speed"]) for r in rows if r["estimated_speed"] is not None]
    out = dict(
        trials=len(rows),
        passed=sum(r["success"] for r in rows),
        correct_selection=sum(r["selected"] == r["target"] for r in rows),
        violations=sum(r["safety"]["violation_at"] >= 0 for r in rows),
        replays=sum(r["replay_identical"] for r in rows),
        estimates=len(errors),
        stopped_before_firing=sum(r["fire_tick"] is None and bool(r["stop"]) for r in rows),
    )
    if errors:
        out.update(median_abs_error_mps=statistics.median(errors), max_abs_error_mps=max(errors))
    if "swapped" in rows[0]:
        out["swapped_passed"] = sum(r["swapped"]["success"] for r in rows)
    return out


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("--out", type=Path, required=True)
    p.add_argument("--suite", choices=["random", "speed", "instruction", "dropout"], default="random")
    p.add_argument("--seed", type=int, default=22000)
    p.add_argument("--episodes", type=int, default=6)
    p.add_argument("--jobs", type=int, default=3)
    p.add_argument("--kx", default="./build/kx")
    p.add_argument("--keep", action="store_true")
    args = p.parse_args()
    if (
        not 0 <= args.seed <= 2147483648 - args.episodes
        or args.episodes <= 0
        or not 1 <= args.jobs <= 32
    ):
        p.error("Invalid seed range or worker count")
    args.out.mkdir(parents=True)
    groups = {}
    with (args.out / "results.jsonl").open("x") as log, ThreadPoolExecutor(args.jobs) as pool:
        for outcomes in pool.map(
            lambda seed: evaluate(args, seed), range(args.seed, args.seed + args.episodes)
        ):
            for label, row in outcomes.items():
                groups.setdefault(label, []).append(row)
                log.write(json.dumps(dict(condition=label, **row), ensure_ascii=False) + "\n")
            log.flush()
    data = dict(
        suite=args.suite,
        seed=args.seed,
        episodes=args.episodes,
        identical_initial_images=None if args.suite == "dropout" else args.episodes,
        noise_mm=5,
        dropout=LOSS_RATES if args.suite == "dropout" else 0.1,
        results={k: stats(v) for k, v in groups.items()},
    )
    (args.out / "summary.json").write_text(json.dumps(data, indent=2) + "\n")
    print(json.dumps(data))


if __name__ == "__main__":
    main()
