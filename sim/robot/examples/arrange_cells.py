"""A five-station table with four free workpieces and a friction gripper."""

import json
from pathlib import Path
import random


COLORS = {"red": [245, 66, 56], "green": [43, 218, 108],
          "blue": [50, 137, 245], "gold": [254, 192, 40]}
PADS = {"red": [130, 35, 31], "green": [18, 112, 54], "blue": [22, 65, 128],
        "gold": [139, 98, 13], "violet": [87, 44, 131]}
LENGTHS = (.20, .28, .36, .44)
CAMERA_Y = 2.36


def machine(seed, targets=None):
    """targets[i] is the final station of the piece initially on station i."""
    if type(seed) is not int or not 0 <= seed < 2**31:
        raise ValueError("expected a nonnegative 31-bit seed")
    rng = random.Random(seed)
    pads = rng.sample(list(PADS), 5)
    colors = rng.sample(list(COLORS), 4)
    lengths = rng.sample(LENGTHS, 4)
    if targets is None:
        targets = [pads.index(c) for c in colors]
    if (not isinstance(targets, (tuple, list)) or len(targets) != 4
            or any(type(t) is not int or not 0 <= t <= 4 for t in targets)
            or len(set(targets)) != 4):
        raise ValueError("expected four distinct destination stations in 0..4")
    scene = json.loads((Path(__file__).resolve().parents[1] / "scenes/gripper.json").read_text())
    remove = {"plate", "tray", "plate_base", "tray_base", "rim", "barrier", "barrier_cap", "piece"}
    bodies = [b for b in scene["bodies"] if b["id"] not in remove]
    links = {b["id"]: b for b in bodies}
    links["spindle"]["shapes"] = [dict(radius=.086, height=.16)]
    links["bridge"]["half"][2] = .76
    next(d for d in scene["drives"] if d["id"] == "z").update(low=-.62, high=.62)
    scene["rays"][0] = dict(id="cam", link="floor", start=[0, CAMERA_Y+.10, 0], axis=[0,-1,0], range=3.8)
    scene.update(name="arrange", eye=[1.48, 2.48, 4.38], look=[0, .81, 0], bodies=bodies, checkpoints=[])
    positions = []
    for i, row in enumerate(rng.sample(range(-2, 3), 5)):
        x, z = .58*(i-2) + rng.uniform(-.015, .015), .05*row + rng.uniform(-.004, .004)
        positions.append([x, .35, z])
        bodies.extend([
            dict(id=f"base{i}", pos=[x, .095, z], half=[.238, .095, .17], rgb=[37, 45, 53]),
            dict(id=f"pad{i}", pos=[x, .22, z], half=[.258, .03, .19], rgb=PADS[pads[i]]),
        ])
    for i, dest in enumerate(targets):
        x, _, z = positions[i]
        link = f"part{i}"
        bodies.append(dict(id=link, pos=[x, .353, z], dynamic=True, density=38, friction=1.15,
                           half=[lengths[i]/2, .10, .09], rgb=COLORS[colors[i]]))
        gate = dict(link=link, point=positions[dest], radius=.04, quat=[0,0,0,1],
                    angle_tolerance=.08, max_speed=.04, max_angular_speed=.1)
        scene["checkpoints"].append(dict(gate, id=f"placed{i}", hold=6, contact=f"pad{dest}",
                                         exclusive=True, maintain=True))
    scene["goal"] = dict(gate, hold=60)
    return scene
