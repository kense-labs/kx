"""Learn the actuator response of a planar machine from a sensor-space reference."""

import copy
from contextlib import redirect_stdout
import io
import json
import math
from pathlib import Path
import random
import subprocess
import sys
from tempfile import TemporaryDirectory

import robot_agent
import robot_decisions as trace

EXAMPLES = Path(__file__).resolve().parents[1] / "sim/robot/examples"
sys.path.insert(0, str(EXAMPLES))
import air_table
import motion_policy as policy
import motion_rigs
import motion_vision

KINDS = ("plate", "crane", "air")
SENSORS = ("vision", "ranges")


def install_ranges(scene, view):
    rng = random.Random(view)
    angle = rng.uniform(-math.pi, math.pi)
    sensors = []
    for theta in (angle, angle + math.pi / 2 + rng.uniform(-0.3, 0.3)):
        for _ in range(8):
            h = rng.uniform(0.3, 1.8)
            for r in (-2, 2):
                anchor = [r * math.cos(theta), h, r * math.sin(theta)]
                sensors.append(
                    dict(id=f"r{len(sensors)}", link="payload", start=[0, 0, 0], anchor=anchor, range=8)
                )
    scene["ranges"] = sensors


def machine(kind, rig=0, wiring=0, task=0, view=0, delay=0, kick=0, seed=0, sensor="vision"):
    scene = (
        air_table.machine(rig, wiring, task)
        if kind == "air"
        else motion_rigs.machine(kind, rig, wiring, task)
    )
    if sensor == "vision":
        motion_vision.mount(scene, view)
    elif sensor == "ranges":
        install_ranges(scene, view)
    else:
        raise ValueError("Unknown sensor")
    if delay:
        for d in scene["drives"]:
            if d["id"].startswith("m"):
                d["delay_ticks"] = delay
    if kick:
        rng = random.Random(seed)
        p = next(b for b in scene["bodies"] if b["id"] == "payload")
        mass = (
            p["inertial"]["mass"] if "inertial" in p else p["density"] * 4 * math.pi * p["radius"] ** 3 / 3
        )
        scene["impulses"] = []
        for tick in (rng.randint(691, 743), rng.randint(1017, 1074)):
            angle = rng.uniform(-math.pi, math.pi)
            impulse = [mass * kick * math.cos(angle), 0, mass * kick * math.sin(angle)]
            scene["impulses"].append(dict(link="payload", tick=tick, impulse=impulse))
    return scene


def capture(kx, scene, sensor, tmp):
    """Record a clean goal exposure at tick zero. No goal coordinates reach the policy."""
    target = copy.deepcopy(scene)
    next(b for b in target["bodies"] if b["id"] == "payload")["pos"] = target["goal"]["point"]
    model = tmp / "reference-model.json"
    model.write_text(policy.encode(target))
    action = policy.SCAN if sensor == "vision" else None
    line = (policy.encode(action) + "\n").encode() if action else b""
    result = subprocess.run(
        [kx, "robot", "run", model, "--sensors-only"], input=line, capture_output=True, timeout=10
    )
    if result.returncode:
        raise ValueError("Reference capture failed")
    raw = result.stdout.splitlines(keepends=True)[-1]
    robot_agent.check_observation(raw, 0, tmp, action)
    key = "scan" if action else "ranges"
    return {key: json.loads(raw)[key]}


def main(argv=None):
    p = robot_agent.Parser(description=__doc__)
    p.add_argument("kind", help="plate, crane, air, or a compatible JSON model with --reference")
    p.add_argument("--kx", default="./build/kx")
    p.add_argument("--out", required=True, type=Path)
    p.add_argument("--reference", type=Path, help="For custom models, a single scan or ranges object")
    p.add_argument("--sensor", choices=SENSORS, default="vision")
    for name in ("rig", "wiring", "task", "view", "seed", "delay"):
        p.add_argument("--" + name, type=int, default=0)
    p.add_argument(
        "--kick", type=float, default=0, help="Two unannounced impulses, in N s per kg of payload"
    )
    p.add_argument("--noise-mm", type=float, default=2)
    p.add_argument("--dropout", type=float, default=0.05)
    a = p.parse_args(argv)
    config = {
        k: getattr(a, k) for k in ("rig", "task", "wiring", "view", "delay", "kick", "seed", "sensor")
    }
    if (
        not 0 <= a.delay <= 120
        or not 0 <= a.kick <= 1
        or not 0 <= a.seed < 2**31
        or not 0 <= a.noise_mm <= 1000
        or not 0 <= a.dropout <= 1
        or not 0 <= a.view < 2**31
    ):
        p.error("Invalid delay, impulse, seed or sensor parameter")
    if (a.kind in KINDS) == bool(a.reference):
        p.error("Supply --reference only with a custom model")
    if a.reference and any((a.rig, a.wiring, a.task, a.view, a.delay, a.kick)):
        p.error("Configure mechanisms and impulses directly in the custom model")
    with TemporaryDirectory() as directory:
        tmp = Path(directory)
        try:
            if a.reference:
                model = Path(a.kind)
                reference = robot_agent.decode(trace.read(a.reference, trace.MAX_FRAME), "reference")
                if a.sensor == "vision":
                    if not robot_agent.valid_scan(reference, policy.SCAN) or reference.keys() != {"scan"}:
                        raise ValueError("Expected a full reference scan")
                    motion_vision.observe(reference["scan"])
                else:
                    if reference.keys() != {"ranges"} or reference["ranges"].keys() != {
                        f"r{i}" for i in range(32)
                    }:
                        raise ValueError("Expected 32 reference ranges")
                    for reading in reference["ranges"].values():
                        d = reading["distance"]
                        if (
                            reading.keys() != {"distance"}
                            or d is not None
                            and (not trace.number(d) or not 0 <= d <= 1000)
                        ):
                            raise ValueError("Invalid reference distance")
                    policy.locate(reference["ranges"])
            else:
                scene = machine(a.kind, **config)
                model = tmp / "machine.json"
                model.write_text(policy.encode(scene))
                reference = capture(a.kx, scene, a.sensor, tmp)
        except (
            OSError,
            ValueError,
            TypeError,
            KeyError,
            AttributeError,
            robot_agent.Failure,
            trace.Invalid,
            subprocess.TimeoutExpired,
        ) as exc:
            print(json.dumps(dict(v=1, success=False, error="invalid_input", detail=str(exc))))
            return 2
        ref = tmp / "reference.json"
        ref.write_text(policy.encode(reference) + "\n")
        with redirect_stdout(io.StringIO()) as buf:
            code = robot_agent.main(
                [
                    str(model),
                    "--kx",
                    a.kx,
                    "--out",
                    str(a.out),
                    "--hide-scene-name",
                    "--seed",
                    str(a.seed),
                    "--noise-mm",
                    str(a.noise_mm),
                    "--dropout",
                    str(a.dropout),
                    "--",
                    sys.executable,
                    str(EXAMPLES / "motion_policy.py"),
                    str(ref),
                ]
            )
    result = json.loads(buf.getvalue())
    if code in (0, 3):
        (a.out / "task.json").write_text(
            policy.encode(dict(config, kind=a.kind, noise_mm=a.noise_mm, dropout=a.dropout)) + "\n"
        )
        (a.out / "reference.json").write_text(policy.encode(reference) + "\n")
        if result["replay_identical"]:
            events = list(map(json.loads, (a.out / "policy.stderr").read_bytes().splitlines()))
            learned = next((e["model"] for e in events if e["event"] == "identify"), None)
            result.update(identification=learned, policy_stop=events[-1].get("reason"))
            if learned:
                (a.out / "experience.json").write_text(policy.encode(learned) + "\n")
            (a.out / "summary.json").write_text(policy.encode(result) + "\n")
    print(policy.encode(result))
    return code


if __name__ == "__main__":
    sys.exit(main())
