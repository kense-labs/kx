"""Open a print cell, lift a leaning part, turn it upright, unload and close."""
import argparse
import json
import math
from pathlib import Path
import tempfile

import righting
from sensor_session import evaluate


def machine(seed=None, obstruct=False):
    """Combine the two KX fixtures, preserving the finger and workpiece physics."""
    scene = json.loads(righting.SCENE.read_text())
    if seed is not None:
        righting.randomize(scene, seed)
    printer = json.loads(righting.SCENE.with_name("printer.json").read_text())
    scene.update(name="printer_cell", eye=[2.05, 2.32, 4.56])
    scene["bodies"] = [b for b in scene["bodies"] if b["id"] not in {"barrier", "barrier_cap"}]
    ids = {"enclosure", "printer_head", "status", "display", "switch", "sill", "track", "door"}
    parts = {b["id"]: b for b in printer["bodies"] if b["id"] in ids}
    # The inclined bed is supported from the floor. Clear its low end and
    # move the parked print head behind the cantilever depth sensor.
    parts["enclosure"]["shapes"].pop(0)
    # At maximum tilt the depth sensor reaches x = -1.87. Keep the
    # original left wall and mount the gantry post outside the enclosure.
    rail = next(body for body in scene["bodies"] if body["id"] == "rail")
    for shape in rail["shapes"]:
        if shape["pos"][0] == -2:
            shape["pos"][0] = -2.22
    rail["shapes"][0].update(pos=[-.11, 0, 0], half=[2.25, .08, .15])
    parts["enclosure"]["shapes"].extend([
        {"pos": [-.91, .13, 0], "half": [.05, .13, 1.02]},
        {"pos": [.9, .13, 0], "half": [.06, .13, 1.02]},
        {"pos": [0, .13, -.97], "half": [.86, .13, .05]},
    ])
    parts["printer_head"]["pos"][0] = -1.56
    parts["printer_head"]["pos"][2] = -.66
    scene["bodies"].extend(parts.values())
    scene["bodies"].append(dict(id="reflector", pos=[.3, 1.05, -.8], half=[.055, .055, .02],
                                rgb=[254, 172, 47]))
    scene["bodies"].append(dict(id="emitter", pos=[-.3, 1.05, .8], half=[.055, .055, .02],
                                rgb=[40, 211, 199]))
    for x, z, name in [(-.3, .8, "emitter_post"), (.3, -.8, "reflector_post")]:
        scene["bodies"].append(dict(id=name, pos=[x, .5, z], half=[.022, .5, .02], rgb=[57, 76, 98]))
    scene["rays"].append(dict(id="clearance", link="emitter", start=[0, 0, -.021],
                              axis=[.6, 0, -1.559], range=1.8))
    if obstruct:
        scene["bodies"].append(dict(id="jam", pos=[-.13, 1.05, .34], half=[.065, .12, .03]))
    scene["drives"].extend(d for d in printer["drives"] if d["id"] == "open")
    checks = scene["checkpoints"]
    checks.insert(0, printer["checkpoints"][0])
    checks.insert(-1, dict(checks[-2], id="through", point=[0, 1.04, .2], radius=.075))
    checks.append(printer["checkpoints"][-1])
    return scene


def operate(request, inspect=None, place=None):
    """A calibrated light barrier and slide encoder guard the transfer path."""
    def gate(position):
        state = request(op="step", ticks=268, set={"open": position})
        drive = state["drives"]["open"]
        if abs(drive["position"] - position) > .01 or abs(drive["speed"]) > .03:
            raise RuntimeError("Door drive did not settle")
        return state

    def clear(state):
        for _ in range(5):
            d = state["rays"]["clearance"]["distance"]
            if d is not None:
                if abs(d - math.hypot(.6, 1.559)) > .008:
                    raise RuntimeError("Transfer path obstructed")
                return
            state = request(op="step", ticks=1)
        raise RuntimeError("Missing clearance measurement")

    request()
    clear(gate(1.95))
    result = righting.right(request, inspect, place)
    clear(request())
    gate(0)
    request(op="step", ticks=120)
    return result


def experiment(kx, out, seed, noise_mm, dropout, capture):
    scene = machine(seed)
    (estimate, forces), rows = evaluate(kx, out, scene, operate, seed, noise_mm, dropout, capture)
    final = rows[-1]
    goal = final["goal"]
    if (final["passed"] != 7 or final["bodies"]["piece"]["contacts"] != ["tray"]
            or not goal["success"] or goal["held"] < goal["hold"]):
        raise RuntimeError("Incomplete transfer or door closure")
    q = rows[0]["bodies"]["piece"]["q"]
    angle = 2 * math.atan2(q[2], q[3])
    result = dict(directory=str(out), seed=seed, noise_mm=noise_mm, dropout=dropout,
                  initial_tilt_rad=angle, estimated_tilt_rad=estimate[0],
                  scan_error_rad=abs(estimate[0]-angle), grip_newtons=forces,
                  error_m=goal["distance"], angle_error_rad=goal["angle_error"],
                  held=goal["held"], tick=final["tick"], completed_at=goal["completed_at"],
                  checkpoints={c["id"]: c["completed_at"] for c in final["checkpoints"]},
                  success=True, replay_identical=True)
    (out / "summary.json").write_text(json.dumps(result, indent=2) + "\n")
    return result


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--kx", default="./build/kx")
    parser.add_argument("--seed", type=int)
    parser.add_argument("--noise-mm", type=float, default=2)
    parser.add_argument("--dropout", type=float, default=.05)
    parser.add_argument("--out", type=Path)
    parser.add_argument("--capture", action="store_true")
    args = parser.parse_args()
    if args.seed is not None and not 0 <= args.seed <= 2147483647:
        parser.error("Seed must be in [0, 2147483647]")
    if not (0 <= args.noise_mm <= 1000 and 0 <= args.dropout <= 1):
        parser.error("Use noise in [0, 1000] mm and dropout in [0, 1]")
    if args.out:
        args.out.mkdir(parents=True, exist_ok=False)
    else:
        Path("build").mkdir(exist_ok=True)
        args.out = Path(tempfile.mkdtemp(prefix="cell.", dir="build"))
    print(json.dumps(experiment(args.kx, args.out, args.seed, args.noise_mm, args.dropout, args.capture)))


if __name__ == "__main__":
    main()
