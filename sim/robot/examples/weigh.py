"""Build a two-lane KX sorting job. Only the evaluator sees the workpieces."""

import argparse
import json
import math
from pathlib import Path
import random
import tempfile

from sensor_session import evaluate
from weigh_policy import sort

ROOT = Path(__file__).resolve().parents[1]
FAMILIES = ("box", "drum", "bottle", "spool", "bar")


def profile(rng, family):
    """Return collision solids in body coordinates and their total height."""
    h = rng.uniform(0.155, 0.238)
    r = rng.uniform(0.072, 0.116)

    def cylinder(bottom, top, radius):
        return dict(pos=[0, h * ((bottom + top) / 2 - 0.5), 0], radius=radius, height=h * (top - bottom))

    if family == "box":
        shapes = [dict(pos=[0] * 3, half=[rng.uniform(0.15, 0.206), h / 2, r])]
    elif family == "drum":
        shapes = [cylinder(0, 1, r)]
    elif family == "bottle":
        h = rng.uniform(0.206, 0.252)
        shapes = [cylinder(0, 0.60, r), cylinder(0.60, 0.80, 0.75 * r), cylinder(0.80, 1, 0.43 * r)]
    elif family == "spool":
        h = rng.uniform(0.190, 0.247)
        shapes = [cylinder(0, 0.22, r), cylinder(0.22, 0.78, r * 0.64), cylinder(0.78, 1, r)]
    elif family == "bar":
        # A slim cap above a wider, lower rectangular foot.
        a = rng.uniform(0.15, 0.20)
        shapes = [
            dict(pos=[0, -0.15 * h, 0], half=[a, 0.35 * h, r]),
            dict(pos=[0, 0.35 * h, 0], half=[a * 0.7, 0.15 * h, r * 0.64]),
        ]
    else:
        raise ValueError(family)
    return shapes, h


def solid_volume(shape):
    if "half" in shape:
        return 8 * math.prod(shape["half"])
    return math.pi * shape["radius"] ** 2 * shape["height"]


def machine(seed=None, families=None, masses=None, twins=False):
    """Generate both payloads and the independent contact/placement gates."""
    scene = json.loads((ROOT / "scenes/gripper.json").read_text())
    scene.update(
        name="weigh",
        eye=[1.7, 2.9, 4.1],
        look=[0, 1.05, 0],
        wrench_sensors=[dict(id="wrist", drive="yaw")],
        checkpoints=[],
    )
    bodies = [b for b in scene["bodies"] if b["id"] not in {"piece", "tray", "tray_base", "rim"}]
    scene["bodies"] = bodies
    for body in bodies:
        if body["id"] in ("plate", "plate_base"):
            body["half"][2] = 0.65
    for j, x in enumerate((0.52, 1.20)):
        for color, z, rgb in (("light", -0.32, [27, 176, 169]), ("heavy", 0.32, [237, 142, 36])):
            bodies.extend(
                [
                    dict(id=color + str(j), pos=[x, 0.22, z], half=[0.288, 0.03, 0.27], rgb=rgb),
                    dict(
                        id=color + str(j) + "_base",
                        pos=[x, 0.095, z],
                        half=[0.251, 0.095, 0.237],
                        rgb=[39, 62, 77],
                    ),
                ]
            )
    rng = random.Random(1 if seed is None else seed)
    if families is None:
        families = ("bottle", "box") if seed is None else [rng.choice(FAMILIES) for _ in range(2)]
    if masses is None:
        masses = (
            (0.58, 1.32)
            if seed is None
            else [rng.choice([rng.uniform(0.32, 0.91), rng.uniform(1.09, 1.68)]) for _ in range(2)]
        )
    for i, (lane, x, mass, family) in enumerate(zip((-0.32, 0.32), (0.52, 1.20), masses, families)):
        if i == 0 or not twins:
            shapes, height = profile(rng, family)
            yaw = rng.uniform(-1.06, 1.06)
        name = "part" + str(i)
        pos = [rng.uniform(-1.18, -0.82), 0.254 + height / 2, lane + rng.uniform(-0.065, 0.065)]
        bodies.append(
            dict(
                id=name,
                pos=pos,
                dynamic=True,
                shapes=shapes,
                friction=rng.uniform(0.82, 1.25),
                density=mass / sum(map(solid_volume, shapes)),
                quat=[0, math.sin(yaw / 2), 0, math.cos(yaw / 2)],
                rgb=[198, 76, 51],
            )
        )
        # The tray's Z coordinate depends only on the weight. X encodes
        # source order, so two items in the same class never share a pad.
        z = -0.32 if mass < 1 else 0.32
        pad = ("light" if mass < 1 else "heavy") + str(i)
        fingers = ["finger1", "finger2"]
        at = dict(link=name, max_speed=0.12, hold=6, up=[0, 1, 0], angle_tolerance=0.10)
        place = dict(
            link=name,
            point=[x, 0.25 + height / 2, z],
            radius=0.04,
            up=[0, 1, 0],
            angle_tolerance=0.055,
            max_speed=0.04,
            max_angular_speed=0.10,
        )
        scene["checkpoints"].extend(
            [
                dict(
                    at,
                    id="pinch" + str(i),
                    point=pos,
                    radius=0.07,
                    contact=fingers + ["plate"],
                    exclusive=True,
                ),
                dict(
                    at,
                    id="weigh" + str(i),
                    point=[pos[0], 1.06, pos[2]],
                    radius=0.155,
                    contact=fingers,
                    exclusive=True,
                    contact_until="dock" + str(i),
                ),
                dict(
                    at,
                    id="dock" + str(i),
                    point=[x, 0.25 + height / 2 + 0.03, z],
                    radius=0.064,
                    contact=fingers,
                    exclusive=True,
                ),
                dict(place, id="placed" + str(i), hold=24, contact=pad, exclusive=True, maintain=True),
            ]
        )
        scene["goal"] = dict(place, hold=90)
    return scene


def experiment(kx, out, seed=None, noise_mm=2, dropout=0.05, capture=False, **settings):
    scene = machine(seed, **settings)
    estimates, rows = evaluate(kx, out, scene, sort, seed, noise_mm, dropout, capture)
    first, end = rows[0], rows[-1]
    if end["passed"] != 8 or end["goal"]["held"] < end["goal"]["hold"]:
        raise RuntimeError("Sorting failed")
    for i, result in enumerate(estimates):
        name = "part" + str(i)
        body = first["bodies"][name]
        placed = scene["checkpoints"][4 * i + 3]
        final = end["bodies"][name]
        if (
            final["contacts"] != [placed["contact"]]
            or result["tray"] != placed["contact"]
            or end["checkpoints"][4 * i + 1]["contact_lost_at"] != -1
        ):
            raise RuntimeError("Incorrect support or delivery")
        result.update(
            mass_kg=body["mass"],
            mass_error_kg=abs(body["mass"] - result["estimate_kg"]),
            scan_error_m=math.dist(body["p"][::2], result["pick_xz"]),
            position_error_m=math.dist(placed["point"], final["p"]),
            angle_error_rad=end["checkpoints"][4 * i + 3]["angle_error"],
        )
    report = dict(
        directory=str(out),
        seed=seed,
        noise_mm=noise_mm,
        dropout=dropout,
        success=True,
        replay_identical=True,
        items=estimates,
        tick=end["tick"],
        held=end["goal"]["held"],
        checkpoints={c["id"]: c["completed_at"] for c in end["checkpoints"]},
    )
    (out / "summary.json").write_text(json.dumps(report, indent=2) + "\n")
    return report


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--kx", default="./build/kx")
    parser.add_argument("--seed", type=int)
    parser.add_argument("--shapes", nargs=2, choices=FAMILIES)
    parser.add_argument("--masses", type=float, nargs=2, metavar=("KG1", "KG2"))
    parser.add_argument("--noise-mm", type=float, default=2)
    parser.add_argument("--dropout", type=float, default=0.05)
    parser.add_argument("--capture", action="store_true")
    parser.add_argument("--out", type=Path)
    args = parser.parse_args()
    if args.seed is not None and not 0 <= args.seed <= 2147483647:
        parser.error("Use a seed between 0 and 2147483647")
    if not (0 <= args.noise_mm <= 1000 and 0 <= args.dropout <= 1):
        parser.error("Use noise in [0, 1000] mm and dropout in [0, 1]")
    if args.masses and not all(0.1 <= m <= 3 for m in args.masses):
        parser.error("Use payload masses from 0.1 to 3 kg")
    if args.out:
        args.out.mkdir(parents=True)
    else:
        Path("build").mkdir(exist_ok=True)
        args.out = Path(tempfile.mkdtemp(prefix="weigh.", dir="build"))
    print(
        json.dumps(
            experiment(
                args.kx,
                args.out,
                args.seed,
                args.noise_mm,
                args.dropout,
                args.capture,
                families=args.shapes,
                masses=args.masses,
            )
        )
    )
