"""Run the same gripper policy on an unknown horizontal mechanism."""

import argparse
from contextlib import redirect_stdout
import io
import json
from pathlib import Path
import sys
from tempfile import TemporaryDirectory

import robot_agent
import robot_decisions as trace

EXAMPLES = Path(__file__).resolve().parents[1] / "sim/robot/examples"
sys.path.insert(0, str(EXAMPLES))
import grip
import transfer_policy as policy
import transfer_rigs as rigs


def machine(
    kind, rig, wiring, seed, view, family, condition, dest, max_effort=40.0, mass_kg=None, socket=None
):
    scene = grip.machine(seed, view, family, condition, dest, mass_kg)
    rigs.configure(scene, kind, rig, wiring)
    for drive in scene["drives"]:
        if drive["id"] in ("jaw1", "jaw2"):
            drive["effort"] = min(max_effort, 40.0)
    if socket is not None:
        import socket_tray

        if type(socket) is not int or not 0 <= socket < 2**31:
            raise ValueError("Invalid socket seed")
        socket_tray.install(scene, socket)
    scene["name"] = "transfer"
    scene["ranges"] = [
        dict(id=f"r{8 * t + i}", link="palm", start=[0, 0, z], anchor=anchor, range=8)
        for t, z in enumerate(policy.TAGS)
        for i, anchor in enumerate(policy.BEACONS)
    ]
    return scene


def main(argv=None):
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("kind", choices=rigs.KINDS)
    p.add_argument("destination", choices=("near", "far", "近盘", "远盘"))
    p.add_argument("--kx", default="./build/kx")
    p.add_argument("--out", required=True, type=Path)
    p.add_argument("--family", choices=grip.FAMILIES, default="box")
    p.add_argument("--condition", choices=grip.CONDITIONS, default="slick")
    p.add_argument("--seed", type=int, default=7)
    p.add_argument("--view", type=int, default=7)
    p.add_argument("--rig", type=int, default=0)
    p.add_argument("--wiring", type=int, choices=range(8), default=0)
    p.add_argument("--socket", type=int, help="Use a randomly positioned fitted tray with this seed")
    p.add_argument("--max-effort", type=float, default=40.0)
    p.add_argument("--mass-kg", type=float)
    p.add_argument("--noise-mm", type=float, default=2)
    p.add_argument("--dropout", type=float, default=0.05)
    p.add_argument("--mode", choices=policy.grip_policy.MODES, default="adapt")
    p.add_argument("--load", type=Path)
    a = p.parse_args(argv)
    dest = {"近盘": "near", "远盘": "far"}.get(a.destination, a.destination)
    if not 4 <= a.max_effort <= 40 or not 0 <= a.rig < 2**31:
        p.error("Invalid rig or motor cap")
    try:
        scene = machine(
            a.kind,
            a.rig,
            a.wiring,
            a.seed,
            a.view,
            a.family,
            a.condition,
            dest,
            a.max_effort,
            a.mass_kg,
            a.socket,
        )
        raw = trace.read(a.load, 8192) if a.load else None
        prior = policy.check_model(robot_agent.decode(raw, "prior")) if raw is not None else None
    except (OSError, ValueError, robot_agent.Failure, trace.Invalid) as exc:
        p.error(str(exc))
    with TemporaryDirectory() as tmp, redirect_stdout(io.StringIO()) as buf:
        m = Path(tmp) / "machine.json"
        m.write_text(json.dumps(scene))
        code = robot_agent.main(
            [
                str(m),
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
                str(EXAMPLES / "transfer_policy.py"),
                dest,
                a.mode,
                str(a.max_effort),
                *([json.dumps(prior)] if prior else []),
            ]
        )
    result = json.loads(buf.getvalue())
    if code in (0, 3):
        task = {
            key: getattr(a, key)
            for key in (
                "kind",
                "rig",
                "wiring",
                "seed",
                "view",
                "family",
                "condition",
                "mode",
                "max_effort",
                "mass_kg",
            )
        }
        task["destination"] = dest
        if a.socket is not None:
            task["socket"] = a.socket
        (a.out / "task.json").write_text(json.dumps(task) + "\n")
        if prior:
            (a.out / "prior.json").write_bytes(raw)
        if result["replay_identical"]:
            events = list(map(json.loads, (a.out / "policy.stderr").read_bytes().splitlines()))
            learned = next((e for e in events if e["event"] == "identify"), None)
            result["identification"] = learned
            result["policy_stop"] = events[-1].get("reason")
            if learned:
                (a.out / "experience.json").write_text(json.dumps(learned["model"]) + "\n")
            (a.out / "summary.json").write_text(json.dumps(result, separators=(",", ":")) + "\n")
    print(json.dumps(result, separators=(",", ":")))
    return code


if __name__ == "__main__":
    sys.exit(main())
