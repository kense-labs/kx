"""Change vacancy, colours, lengths, density and friction beneath a frozen lesson."""

import argparse
from concurrent.futures import ThreadPoolExecutor
from hashlib import sha256
import json
from pathlib import Path
import random
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT / "tools"))
import robot_teach_arrange as teacher
import robot_use_verify


def workshop(seed, heavy):
    """The long-axis ordering survives the resize. Body IDs no longer give source order."""
    scene = teacher.machine(seed, "length", "x", [0, 1, 2, 3], paint=True)
    rng = random.Random(seed ^ 451)
    vacancy = seed % 5
    pads = [i for i in range(5) if i != vacancy]
    rng.shuffle(pads)
    bodies = {b["id"]: b for b in scene["bodies"]}
    # At least one block must move in both runs.
    goal = [int(c["contact"][3:]) for c in scene["checkpoints"]]
    if pads == goal:
        pads.reverse()
    for i, pad in enumerate(pads):
        b = bodies[f"part{i}"]
        x, _, z = bodies[f"pad{pad}"]["pos"]
        length = 2 * b["half"][0]
        b["half"][0] = (length + rng.uniform(0.005, 0.016)) / 2
        b["pos"] = [x, 0.353, z]
        b["friction"] = rng.uniform(0.81, 1.33)
        density = rng.uniform(24, 72)
        b["density"] = 1600 if heavy else density
    assert sorted(range(4), key=lambda i: bodies[f"part{i}"]["half"][0]) == sorted(
        range(4), key=goal.__getitem__
    )
    return scene


def trial(kx, lesson, base, seed, heavy):
    out = base / f"{seed}-{'overload' if heavy else 'varied'}"
    out.mkdir()
    model = out / "model.json"
    session = out / "run"
    teacher.save(model, workshop(seed, heavy))
    proc = subprocess.run(
        [
            sys.executable,
            "-B",
            ROOT / "tools/robot_use.py",
            model,
            "按示范重新摆放工件",
            "--reference",
            lesson / "reference.json",
            "--seed",
            str(seed),
            "--kx",
            kx,
            "--out",
            session,
        ],
        capture_output=True,
        timeout=180,
    )
    if proc.returncode not in (0, 3):
        raise RuntimeError((seed, proc.stdout[-320:], proc.stderr[-320:]))
    (row,) = json.loads(proc.stdout)["rounds"]
    report = robot_use_verify.verify(session, kx)
    if not report["ok"] or report["success"] != row["success"]:
        raise ValueError("recording mismatch")
    folder = session / "round-01"
    data = (folder / "input.jsonl").read_bytes().splitlines(keepends=True)
    initial = next(x for x in data if "scan" in json.loads(x))
    audit = row["arrange"]
    commands = (folder / "actions.jsonl").read_bytes().splitlines()
    return (
        dict(
            seed=seed,
            overload=heavy,
            success=row["success"],
            stop=row["stop"],
            initial_sha256=sha256(initial).hexdigest(),
            inferred=row["lesson"]["destinations"],
            confirmed=row["lesson"]["confirmed"],
            native=audit["physical"],
            reasons=audit["reasons"],
            ticks=audit["ticks"],
        ),
        json.loads(initial)["scan"],
        commands,
    )


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--kx", type=Path, default=ROOT / "build/kx")
    parser.add_argument("--jobs", type=int, default=3)
    parser.add_argument("--out", type=Path, required=True)
    args = parser.parse_args()
    kx = args.kx.resolve(strict=True)
    args.out.mkdir(parents=True)
    lesson = args.out / "lesson"
    teacher.build(
        kx,
        lesson,
        [teacher.machine(i, "length", "x", [0, 1, 2, 3]) for i in range(3)],
        0,
    )
    teacher.verify(kx, lesson)

    def pair(seed):
        (light, a, xs), (heavy, b, ys) = [
            trial(kx, lesson, args.out, seed, overload) for overload in (False, True)
        ]
        # The solver settles bodies with different masses separately. Measure
        # even sub-micrometre depth changes and retain both original hashes.
        depth_pairs = list(zip(a["distances"], b["distances"]))
        if any((x is None) != (y is None) for x, y in depth_pairs):
            raise ValueError(f"seed {seed} has different missing pixels")
        heavy["depth_delta_m"] = max(
            abs(x - y) for x, y in depth_pairs if x is not None
        )
        heavy["changed_pixels"] = sum(x != y for x, y in depth_pairs)
        if (
            a["rgb"] != b["rgb"]
            or heavy["depth_delta_m"] > 0.000002
            or light["inferred"] != heavy["inferred"]
        ):
            raise ValueError(
                f"seed {seed} has unequal colours, depth outside tolerance or different decisions"
            )
        heavy["same_motion_through_lift"] = (
            ys == xs[: len(ys)]
            and json.loads(ys[-1]).get("set", {}).get("lower") == 0.22
        )
        return light, heavy

    with ThreadPoolExecutor(args.jobs) as pool:
        records = list(pool.map(pair, range(42000, 42020)))
    teacher.save(args.out / "results.json", records)
    for group in zip(*records):
        print(
            dict(
                overload=group[0]["overload"],
                completed=sum(x["success"] for x in group),
                transfers=sum(x["confirmed"] for x in group),
                stops=[x["stop"] for x in group if x["stop"]],
            )
        )


if __name__ == "__main__":
    main()
