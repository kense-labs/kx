"""Generate a KX inspection workstation. The demonstration is separate from the controller."""

import argparse
from importlib import import_module
import json
from pathlib import Path
import random
import sys
import subprocess
from tempfile import TemporaryDirectory

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "sim/robot/examples"))
DEPTH_STATIONS = ("bench", "lathe", "mill")
PATH_KINDS = (*DEPTH_STATIONS, "tower")
VARIABLE_KINDS = ("stamp", "rail", "indexer", "swivel")
VARIANTS = (0, 1, 2)

STATIONS = {
    "inspection": "pose_rig",
    "unseen": "unseen_pose",
    "shutters": "pose_shutters",
    "bench": "bare_tools",
    "lathe": "bare_tools",
    "mill": "blind_tool",
}


def station(kind, seed):
    rig = import_module(STATIONS[kind])
    return rig.elbow(seed) if kind == "lathe" else rig.machine(seed)


def novel_steps(kind, seed, scene):
    """Three independent physical tool poses, specified before port permutation."""
    # Each column actuates the named child link in positive machine coordinates.
    # Hinge values are radians, slide values metres. These commands are only
    # for the teacher. KX measures the resulting tool poses and depth frames.
    links, dwell, poses = {
        "stamp": (
            ("arm", "elbow", "quill", "tool"),
            360,
            (
                (0.165, -0.333, -0.054, 0.310),
                (-0.168, 0.331, 0.068, -0.267),
                (0.030, 0.292, 0.081, -0.190),
            ),
        ),
        "indexer": (
            ("saddle", "carrier", "fork", "trunnion", "tool"),
            300,
            (
                (-0.054, 0.010, 0.112, 0.261, -0.237),
                (0.052, -0.015, -0.110, -0.231, 0.209),
                (0.051, 0.158, 0.019, -0.173, -0.152),
            ),
        ),
        "rail": (
            ("car", "turn", "boom", "reach", "spindle", "pan", "tool"),
            360,
            (
                (-0.080, 0.075, -0.130, -0.054, 0.193, 0.170, -0.015),
                (0.042, -0.102, 0.116, 0.075, -0.132, -0.158, 0.058),
                (0.166, 0.040, 0.098, -0.124, -0.175, 0.155, 0.133),
            ),
        ),
    }[kind]
    rng = random.Random(seed ^ 0x6A732D11)
    drives = {d["b"]: d for d in scene["drives"]}
    steps = []
    for pose in poses:
        settings = {}
        for name, q in zip(links, pose):
            d = drives[name]
            settings[d["id"]] = q * rng.uniform(0.97, 1.03) * sum(d["axis"])
        steps.append(dict(op="step", ticks=dwell, set=settings))
    return steps


def teach_path(kx, kind, seed, stops, out, variant=0):
    import robot_teach_path as teacher

    if kind not in (*PATH_KINDS, *VARIABLE_KINDS) or stops not in (3, 5):
        raise ValueError("unsupported_path")
    if variant not in VARIANTS or (variant and kind not in VARIABLE_KINDS):
        raise ValueError("unsupported_variant")
    if kind in VARIABLE_KINDS:
        if stops != 3:
            raise ValueError("expected_three_stops")
        if kind == "swivel":
            import novel_holdout

            scene, steps = novel_holdout.machine(seed), novel_holdout.steps(seed, variant)
        else:
            # Keep both original generators and their demonstrations frozen.
            if kind == "indexer":
                import variable_holdout as rig

                args = (seed,)
            else:
                import variable_rigs as rig

                args = (kind, seed)
            scene = rig.machine(*args)
            steps = novel_steps(kind, seed, scene) if variant == 2 else rig.steps(*args, variant)
    elif kind == "tower":
        if stops != 3:
            raise ValueError("tower_requires_three_stops")
        import path_holdout

        scene, steps = path_holdout.machine(seed), path_holdout.steps(seed)
    else:
        import path_rigs

        scene, steps = path_rigs.machine(kind, seed), path_rigs.steps(kind, seed, stops=stops)
    if out.exists() or out.is_symlink():
        raise ValueError("output_exists")
    with TemporaryDirectory() as tmp:
        files, source = teacher.build(
            kx, teacher.line(scene), b"".join(map(teacher.line, steps)), "tool", None, Path(tmp)
        )
    if len(source["at"]) != stops:
        raise ValueError("missing_demonstrated_stops")
    out.mkdir(exist_ok=False, parents=True)
    for name, data in files.items():
        with (out / name).open("xb") as dest:
            dest.write(data)
    return source


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("kind", choices=(*STATIONS, "tower", *VARIABLE_KINDS))
    p.add_argument(
        "--variant", type=int, choices=VARIANTS, default=0, help="Choose A-B-A, C-D-A or E-F-G"
    )
    p.add_argument(
        "--path",
        type=int,
        choices=(3, 5),
        help="Build a scored depth path using a physical demonstration",
    )
    p.add_argument("--kx", type=Path, default=ROOT / "build/kx")
    p.add_argument("--out", required=True, type=Path, help="A new directory for model.json")
    p.add_argument("--seed", type=int, default=0)
    p.add_argument("--demo", action="store_true", help="Also export the builder's reachability witness")
    a = p.parse_args()
    if not 0 <= a.seed < 2**31:
        p.error("seed out of range")
    try:
        if a.path:
            info = teach_path(a.kx.resolve(strict=True), a.kind, a.seed, a.path, a.out, a.variant)
            print(
                json.dumps(
                    dict(
                        ok=True,
                        kind=a.kind,
                        seed=a.seed,
                        model=str(a.out / "model.json"),
                        reference=str(a.out / "reference.json"),
                        at=info["at"],
                    )
                )
            )
            return 0
        if a.kind not in STATIONS or a.variant:
            p.error("use --path 3 on a compatible rig")
        model = station(a.kind, a.seed)
        a.out.mkdir(exist_ok=False, parents=True)
        (a.out / "model.json").write_text(json.dumps(model, indent=2, allow_nan=False) + "\n")
        if a.demo:
            rig = import_module(STATIONS[a.kind])
            angles = rig.elbow_angles if a.kind == "lathe" else rig.angles
            moves = dict(op="step", set=angles(a.seed), ticks=360)
            (a.out / "show.jsonl").write_text(json.dumps(moves, allow_nan=False) + "\n")
    except (ValueError, OSError, subprocess.TimeoutExpired) as exc:
        print(json.dumps(dict(ok=False, error=str(exc))))
        return 2
    print(
        json.dumps(dict(ok=True, kind=a.kind, seed=a.seed, model=str(a.out / "model.json"), demo=a.demo))
    )
    return 0


if __name__ == "__main__":
    sys.exit(main())
