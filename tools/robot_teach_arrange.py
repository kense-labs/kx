"""Generate, collect or verify KX before/after demonstrations for an arrangement lesson."""

import argparse
import colorsys
from hashlib import sha256
import json
import math
from pathlib import Path
import random
import subprocess
import sys
from tempfile import TemporaryDirectory

import robot_decisions as trace
import robot_agent
import robot_arrange
import arrange_audit
import arrange_cells
import arrange_hand
import arrange_vision
from sensor_session import run_policy

ROOT = Path(__file__).resolve().parents[1]


def save(path, data):
    with path.open("x") as f:
        print(json.dumps(data, separators=(",", ":"), allow_nan=False), file=f)


def small_json(path, limit):
    return robot_agent.decode(trace.read(path, limit), "lesson")


def recolor(scene, seed):
    """Assign distinct hues without indexing the camera's named colour table."""
    rng = random.Random(seed ^ 0x78A73E)
    start = rng.random()
    palette = {k: (start + i / 5) % 1 for i, k in enumerate(arrange_cells.PADS)}
    for b in scene["bodies"]:
        if b["id"].startswith("part"):
            colors, value = arrange_cells.COLORS, 0.96
        elif b["id"].startswith("pad"):
            colors, value = arrange_cells.PADS, 0.47
        else:
            continue
        paint = next(k for k, v in colors.items() if v == b["rgb"])
        b["rgb"] = [
            round(x * 255) for x in colorsys.hsv_to_rgb(palette[paint], 0.76, value)
        ]


def machine(seed, by, into, ranks, paint=False):
    """Teacher recipe only. Neither recipe nor seed enters the exported lesson."""
    if len(ranks) != 4 or len(set(ranks)) != 4 or not set(ranks) <= set(range(5)):
        raise ValueError("four distinct station ranks in 0..4 required")
    scene = arrange_cells.machine(seed)
    if paint:
        recolor(scene, seed)
    bodies = {b["id"]: b for b in scene["bodies"]}
    parts = [bodies[f"part{i}"] for i in range(4)]
    pads = [bodies[f"pad{i}"] for i in range(5)]

    def hue(body):
        return colorsys.rgb_to_hsv(*body["rgb"])[0]

    features = {
        "length": [2 * b["half"][0] for b in parts],
        "hue": list(map(hue, parts)),
        "x": [b["pos"][0] for b in parts],
        "z": [b["pos"][2] for b in parts],
        "base_hue": list(map(hue, pads[:4])),
    }
    if into == "matched":

        def distance(a, b):
            diff = abs(hue(a) - hue(b))
            return min(diff, 1 - diff)

        pads_order = [
            min(range(5), key=lambda i: distance(obj, pads[i]))
            for obj in sorted(parts, key=hue)
        ]
        pads_order.extend(i for i in range(5) if i not in pads_order)
    else:
        values = [
            hue(b) if into == "hue" else b["pos"][0 if into == "x" else 2] for b in pads
        ]
        pads_order = sorted(range(5), key=values.__getitem__)
    to = [None] * 4
    for i, rank in zip(sorted(range(4), key=features[by].__getitem__), ranks):
        to[i] = pads_order[rank]
    result = arrange_cells.machine(seed, to)
    if paint:
        recolor(result, seed)
    return result


def witness(request, scene):
    """Known geometry can drive the supervised teacher but not the student."""
    request()

    def call(cmd):
        return request(**cmd)

    _, pads, positions, targets = arrange_audit.validate(scene)
    arrange_hand.park(call)
    call(arrange_vision.SCAN)
    for _ in range(7):
        if positions == targets:
            break
        empty = next(iter(set(pads) - set(positions.values())))
        pending = [p for p in sorted(positions) if positions[p] != targets[p]]
        item = next((p for p in pending if targets[p] == empty), pending[0])
        arrange_hand.transfer(call, pads[positions[item]][::2], pads[empty][::2])
        positions[item] = empty
    if positions != targets:
        raise ValueError("teacher did not clear permutation")
    arrange_hand.park(call)
    call(arrange_vision.SCAN)


def cli(kx, path, seed):
    return [
        kx,
        "robot",
        "run",
        path,
        "--sensors-only",
        "--seed",
        str(seed),
        "--noise-mm",
        "2",
        "--dropout",
        "0.05",
    ]


def render(kx, d, seed):
    """Replay on the original mechanism and extract two camera scans only."""
    model = d / "model.json"
    tape = d / "actions.jsonl"
    audit = arrange_audit.audit(kx, model, tape)
    if not audit["success"]:
        raise ValueError("unverified_transfer:" + ",".join(audit["reasons"]))
    commands = trace.read(tape, 2 << 20).splitlines()
    scans = []
    for c in commands:
        cmd = robot_agent.decode(c, "command")
        if cmd["op"] == "scan":
            if cmd != arrange_vision.SCAN:
                raise ValueError("invalid_demonstration_camera")
            scans.append(cmd)
    if not 2 <= len(scans) <= 10 or json.loads(commands[-1]) != arrange_vision.SCAN:
        raise ValueError("need_before_and_final_scans")
    r = subprocess.run(
        [*cli(kx, model, seed), "--script", tape],
        capture_output=True,
        check=True,
        timeout=60,
    )
    frames = [j for j in map(json.loads, r.stdout.splitlines()) if "scan" in j]
    if len(frames) != len(scans):
        raise ValueError("incomplete_camera_replay")
    pair = dict(before=frames[0]["scan"], after=frames[-1]["scan"])
    if frames[0]["tick"] >= frames[-1]["tick"] or (
        audit["transfers"] and frames[0]["tick"] >= audit["transfers"][0]["touch_tick"]
    ):
        raise ValueError("missing_precontact_view")
    links = {b["id"]: b for b in json.loads(model.read_bytes())["bodies"]}
    pads = sorted(arrange_audit.PADS, key=lambda key: links[key]["pos"][0])
    for side, layout in (("before", "initial"), ("after", "occupancy")):
        view = arrange_vision.observe(pair[side])
        by_pad = {pad: p for p, pad in audit[layout].items()}
        for station, key in zip(view["stations"], pads):
            pad = links[key]
            centre = pad["pos"][::2]
            if (
                station["rgb"] != pad["rgb"]
                or math.dist([station["x"], station["z"]], centre) > 0.030
                or (station["piece"] is None) != (key not in by_pad)
            ):
                raise ValueError("unrepresentative_" + side)
            if key not in by_pad:
                continue
            obj = links[by_pad[key]]
            seen = view["pieces"][station["piece"]]
            if (
                obj["rgb"] != seen["rgb"]
                or abs(seen["length"] - 2 * obj["half"][0]) > 0.045
                or math.dist([seen["x"], seen["z"]], centre) > 0.060
            ):
                raise ValueError("wrong_demonstrated_object")
    meta = dict(
        seed=seed,
        frames=[frames[0]["tick"], frames[-1]["tick"]],
        actions_sha256=sha256(tape.read_bytes()).hexdigest(),
        scene_sha256=sha256(model.read_bytes()).hexdigest(),
        audit=audit,
    )
    return pair, meta


def build(kx, out, sources, start):
    """A source is a simulation model dict or a directory with a model and tape."""
    if not 1 <= len(
        sources
    ) <= robot_arrange.MAX_EXAMPLES or not 0 <= start <= 2**31 - len(sources):
        raise ValueError("expected 1..8 examples with valid sensor seeds")
    out.mkdir(parents=True, exist_ok=False)
    pairs = []
    for i, source in enumerate(sources):
        d = out / f"demo-{i + 1:02d}"
        d.mkdir()
        seed = start + i
        if isinstance(source, dict):
            save(d / "model.json", source)
            with TemporaryDirectory() as tmp:
                work = Path(tmp)
                run_policy(
                    cli(kx, d / "model.json", seed),
                    work,
                    lambda request: witness(request, source),
                )
                (d / "actions.jsonl").write_bytes((work / "actions.jsonl").read_bytes())
        else:
            for name, limit in (("model.json", 262144), ("actions.jsonl", 2 << 20)):
                (d / name).write_bytes(trace.read(source / name, limit))
        pair, record = render(kx, d, seed)
        save(d / "evidence.json", record)
        pairs.append(pair)
    reference = robot_arrange.validate(dict(examples=pairs))
    save(out / "reference.json", reference)
    return result(out, len(pairs))


def result(out, n):
    digest = sha256(
        trace.read(out / "reference.json", robot_arrange.MAX_LESSON)
    ).hexdigest()
    return dict(
        ok=True, examples=n, reference=str(out / "reference.json"), sha256=digest
    )


def verified_reference(kx, out):
    ref = robot_arrange.validate(
        small_json(out / "reference.json", robot_arrange.MAX_LESSON)
    )
    expected = {f"demo-{i + 1:02d}" for i in range(len(ref["examples"]))}
    if expected != {p.name for p in out.glob("demo-*")}:
        raise ValueError("demonstration_count")
    for name, pair in zip(sorted(expected), ref["examples"]):
        d = out / name
        if d.is_symlink() or any(
            (d / k).is_symlink() for k in ("model.json", "actions.jsonl")
        ):
            raise ValueError("invalid_demo_path")
        saved = small_json(d / "evidence.json", trace.MAX_FRAME)
        trace.read(d / "actions.jsonl", 2 << 20)
        trace.read(d / "model.json", 262144)
        seed = saved["seed"]
        if type(seed) is not int or not 0 <= seed < 2**31:
            raise ValueError("invalid_demo_seed")
        photo, evidence = render(kx, d, seed)
        if json.dumps([pair, saved], sort_keys=True) != json.dumps(
            [photo, evidence], sort_keys=True
        ):
            raise ValueError("changed_demonstration")
    return ref


def verify(kx, out):
    reference = verified_reference(kx, out)
    return result(out, len(reference["examples"]))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="op", required=True)
    for op in ("world", "teach", "collect", "verify"):
        p = commands.add_parser(op)
        if op != "world":
            p.add_argument("--kx", type=Path, default=ROOT / "build/kx")
        if op == "verify":
            p.add_argument("directory", type=Path)
            continue
        p.add_argument("--seed", default=0, type=int)
        p.add_argument("--out", type=Path, required=True)
        if op == "collect":
            p.add_argument("rounds", nargs="+", type=Path)
            continue
        if op == "world":
            p.add_argument(
                "--mass-kg", nargs=4, type=float, metavar="KG",
                help="masses of the four free parts in initial left-to-right order"
            )
            p.add_argument(
                "--friction", nargs=4, type=float, metavar="MU",
                help="friction coefficients in the same order"
            )
        if op == "teach":
            p.add_argument("--count", type=int, choices=range(1, 9), default=3)
        p.add_argument(
            "--by", choices=("length", "x", "hue", "z", "base_hue"), default="length"
        )
        p.add_argument("--into", choices=("x", "z", "hue", "matched"), default="x")
        p.add_argument(
            "--ranks",
            nargs=4,
            type=int,
            default=[0, 1, 2, 3],
            help="destination rank for each ordered item",
        )
        p.add_argument(
            "--paint", action="store_true", help="use a fresh palette for each scene"
        )
    a = parser.parse_args()
    try:
        if a.op == "verify":
            response = verify(a.kx, a.directory)
        elif a.op == "collect":
            response = build(a.kx, a.out, a.rounds, a.seed)
        else:
            scenes = [
                machine(a.seed + i, a.by, a.into, a.ranks, a.paint)
                for i in range(getattr(a, "count", 1))
            ]
            if a.op == "world":
                parts = sorted(
                    (b for b in scenes[0]["bodies"] if b["id"].startswith("part")),
                    key=lambda b: b["pos"][0],
                )
                if a.mass_kg is not None:
                    for part, kg in zip(parts, a.mass_kg):
                        if not math.isfinite(kg) or kg <= 0:
                            raise ValueError("expected positive finite masses in kg")
                        part["density"] = kg / (8 * math.prod(part["half"]))
                if a.friction is not None:
                    for part, value in zip(parts, a.friction):
                        if not math.isfinite(value) or value < 0:
                            raise ValueError("expected nonnegative finite friction")
                        part["friction"] = value
                a.out.parent.mkdir(parents=True, exist_ok=True)
                save(a.out, scenes[0])
                response = dict(ok=True, model=str(a.out))
            else:
                response = build(a.kx, a.out, scenes, a.seed)
        print(json.dumps(response))
        return 0
    except (
        RuntimeError,
        ValueError,
        TypeError,
        KeyError,
        OSError,
        subprocess.SubprocessError,
        robot_agent.Failure,
        trace.Invalid,
        IndexError,
        ArithmeticError,
        RecursionError,
    ) as exc:
        print(json.dumps(dict(ok=False, error=str(exc))))
        return 2


if __name__ == "__main__":
    sys.exit(main())
