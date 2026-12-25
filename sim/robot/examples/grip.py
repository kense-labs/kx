"""One free payload, a parallel gripper and an independent placement and load audit."""

import json
import math
from pathlib import Path
import random

from weigh import FAMILIES, profile, solid_volume

BASE = Path(__file__).resolve().parents[1] / "scenes/gripper.json"
CONDITIONS = ("fragile", "standard", "slick")
PADS = {"near": (1.0, 0.36), "far": (1.0, 0.04)}
FINGERS = ["finger1", "finger2"]


def machine(seed=0, view=0, family="box", condition="standard", destination="near", mass_kg=None):
    import grip_vision

    if condition not in CONDITIONS or family not in FAMILIES or destination not in PADS:
        raise ValueError("Invalid grip scenario")
    if any(type(i) is not int or not 0 <= i < 2**31 for i in (seed, view)):
        raise ValueError("Invalid camera or item seed")
    scene = json.loads(BASE.read_bytes())
    world = {b["id"]: b for b in scene["bodies"]}
    scene.update(name="grip", wrench_sensors=[dict(id="wrist", drive="yaw")])
    rng = random.Random(seed)
    shapes, h = profile(rng, family)
    yaw = rng.uniform(-1.02, 1.02)
    x, z = rng.uniform(-1.16, -0.84), rng.uniform(-0.13, 0.13)
    # Change only material, mass and the hidden assessment threshold across conditions.
    if condition == "fragile":
        mass, friction, ceiling = rng.uniform(0.36, 0.60), rng.uniform(0.83, 1.14), 9.0
    elif condition == "standard":
        mass, friction, ceiling = rng.uniform(0.78, 1.23), rng.uniform(0.32, 0.72), 19.0
    else:
        mass, friction, ceiling = rng.uniform(1.28, 1.60), rng.uniform(0.070, 0.13), 40.0
    if mass_kg is not None:
        if type(mass_kg) not in (float, int) or not 0.3 <= mass_kg <= 1.6:
            raise ValueError("Payload must be in [0.3,1.6] kg")
        mass = mass_kg
    part = world["piece"]
    del part["half"]
    part.update(
        pos=[x, 0.254 + h / 2, z],
        quat=[0, math.sin(yaw / 2), 0, math.cos(yaw / 2)],
        shapes=shapes,
        friction=friction,
        density=mass / sum(map(solid_volume, shapes)),
    )
    for drive in scene["drives"]:
        if drive["id"] in ("jaw1", "jaw2"):
            drive.update(effort=40, rate=0.13)
    grip_vision.set_camera(scene, view)
    # Only one pad is in use. Its centre is fixed by the external instruction.
    tx, tz = PADS[destination]
    for k in ("tray", "tray_base", "rim"):
        world[k]["pos"][2] = tz
    base = dict(link="piece", up=[0, 1, 0], angle_tolerance=0.11, max_speed=0.12, hold=6, exclusive=True)
    placed = dict(
        link="piece",
        point=[tx, 0.25 + h / 2, tz],
        radius=0.043,
        up=[0, 1, 0],
        angle_tolerance=0.065,
        max_speed=0.04,
        max_angular_speed=0.11,
    )
    scene["checkpoints"] = [
        dict(base, id="pinch", point=part["pos"], radius=0.065, contact=FINGERS + ["plate"]),
        dict(base, id="lift", point=[x, 1.06, z], radius=0.166, contact=FINGERS, contact_until="dock"),
        dict(
            base,
            id="dock",
            point=[tx, 0.28 + h / 2, tz],
            radius=0.066,
            contact=FINGERS,
            exclusive=False,
            contact_until="land",
        ),
        dict(placed, id="land", contact="tray", hold=3, contact_until="placed"),
        dict(placed, id="placed", contact="tray", exclusive=True, hold=24, maintain=True),
    ]
    scene["goal"] = dict(placed, hold=90)
    scene["avoid_pairs"] = [
        [k, i]
        for k in ["piece", *FINGERS]
        for i in (
            "floor",
            "barrier",
            "barrier_cap",
            "rim",
            "reference0",
            "reference1",
            "reference2",
            "reference3",
        )
    ]
    scene["avoid_pairs"].extend([k, i] for k in FINGERS for i in ("plate", "tray"))
    scene["avoid_pairs"].append(["palm", "piece"])
    # No regrasp after the placement checkpoint has been consumed.
    stages = [c["id"] for c in scene["checkpoints"]]
    scene["avoid_pairs"].extend({"pair": [k, "piece"], "except": stages} for k in FINGERS)
    scene["touch_pairs"] = [[k, "piece"] for k in FINGERS] + [["piece", "tray"], ["piece", "plate"]]
    scene["load_limits"] = [dict(link=k, window=12, max_mean=ceiling) for k in FINGERS]
    return scene
