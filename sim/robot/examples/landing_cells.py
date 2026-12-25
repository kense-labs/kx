"""Vary the receiving fixture and physical load of four KX handling machines."""

import argparse
import json
import math
from pathlib import Path
import random

import grasp
import printer_cell
import righting
import view_cells


KINDS = ("gripper", "righting", "printer_cell", "dual_arm")
MIN_HEIGHT, MAX_HEIGHT = .17, .34


def _fixture(kind, seed, layout):
    if kind == "dual_arm":
        return view_cells.machine(layout, seed)
    if layout != "clear":
        raise ValueError("Only the two-arm cell accepts a shield layout")
    if kind == "printer_cell":
        return printer_cell.machine(seed)
    if kind == "righting":
        scene = json.loads(righting.SCENE.read_text())
        righting.randomize(scene, seed)
        return scene
    scene = json.loads(grasp.SCENE.read_text())
    part = next(body for body in scene["bodies"] if body["id"] == "piece")
    rng = random.Random(seed)
    part["pos"][0] = rng.uniform(-1.16, -.84)
    part["pos"][2] = rng.uniform(-.13, .13)
    yaw = rng.uniform(-1.02, 1.02)
    part["quat"] = [0, math.sin(yaw / 2), 0, math.cos(yaw / 2)]
    return scene


def machine(kind, seed=0, *, height=None, layout="clear", missing=False):
    """Return a KX scene. Height is the absolute surface Y in metres.

    The negative control moves the whole tray beyond the Z carriage travel,
    leaving all task requirements at the intended delivery station.
    """
    if kind not in KINDS or type(seed) is not int or not 0 <= seed < 2**31:
        raise ValueError("Expected a known cell and integer seed in 0..2147483647")
    if type(missing) is not bool:
        raise ValueError("Expected a boolean missing flag")
    if height is None:
        fixture_rng = random.Random(seed ^ 0x69E2F34D)
        low, high = fixture_rng.choice(((MIN_HEIGHT, .20), (.30, MAX_HEIGHT)))
        height = fixture_rng.uniform(low, high)
    if type(height) not in (float, int) or not MIN_HEIGHT <= height <= MAX_HEIGHT:
        raise ValueError("Tray surface must be between 0.17 and 0.34 m")

    scene = _fixture(kind, seed, layout)
    parts = {body["id"]: body for body in scene["bodies"]}
    part = parts["piece"]
    load_rng = random.Random(seed ^ 0x1F67590B)
    part["density"] *= load_rng.uniform(.94, 1.06)
    part["friction"] = load_rng.uniform(1.08, 1.22)

    # Rebuild from the floor so the support neither floats nor penetrates it.
    tray, base, rim = (parts[name] for name in ("tray", "tray_base", "rim"))
    half_slab = tray["half"][1]
    tray["pos"][1] = height - half_slab
    base["pos"][1] = base["half"][1] = (height - 2 * half_slab) / 2
    rim["pos"][1] = height + rim["shapes"][0]["half"][1]
    centre = [tray["pos"][0], height + part["half"][1], tray["pos"][2]]
    placed = next(c for c in scene["checkpoints"] if c["id"] == "placed")
    placed["point"] = centre.copy()
    scene["goal"]["point"] = centre
    if missing:
        for body in (tray, base, rim):
            body["pos"][2] = 1.21
    return scene


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("kind", choices=KINDS)
    parser.add_argument("--seed", type=int, default=0)
    parser.add_argument("--height", type=float, help="Tray surface Y in metres (0.17 to 0.34)")
    parser.add_argument("--layout", choices=view_cells.KINDS, default="clear")
    parser.add_argument("--missing", action="store_true", help="Move the tray out of reach")
    parser.add_argument("--out", type=Path, required=True, help="New KX JSON model file")
    args = parser.parse_args()
    try:
        scene = machine(args.kind, args.seed, height=args.height, layout=args.layout, missing=args.missing)
        args.out.parent.mkdir(parents=True, exist_ok=True)
        with args.out.open("x") as stream:
            stream.write(json.dumps(scene, indent=2, allow_nan=False) + "\n")
    except (OSError, ValueError) as exc:
        parser.error(str(exc))


if __name__ == "__main__":
    main()
