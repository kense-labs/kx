"""Generate real depth occluders in the two-arm KX printer cell."""

import argparse
import json
import math
from pathlib import Path
import random

import dual_arm

KINDS = ("clear", "high", "low", "left", "right", "window", "blocked", "still")


def machine(kind, seed=0, *, guard_arm=True):
    """Name the accessible side of the shield. No view targets enter the scene."""
    if kind not in KINDS or type(seed) is not int or not 0 <= seed < 2**31:
        raise ValueError("Expected a known cell and integer seed in 0..2147483647")
    scene = dual_arm.machine(seed, impulse=0 if kind == "still" else None)
    if guard_arm:
        # The stand/boom and boom/observer are joined at their hinges.
        # The distant tray base starts at x=.49, beyond the 0.85 m reach
        # from x=-1.76. Excluding it keeps even the screened cell under
        # the engine's limit of 64 monitored pairs.
        scene["avoid_pairs"] = [
            [arm, other["id"]]
            for arm in ("boom", "observer") for other in scene["bodies"]
            if other["id"] not in ("boom", "observer", "tray_base")
            and not (arm == "boom" and other["id"] == "stand")
        ]
    if kind == "clear":
        return scene

    # Align the fixture to the inclined bed, independently of the disturbance
    # and of any observations or actions in the upcoming simulation.
    rng = random.Random(seed ^ 0xDF76A413)
    bed = next(b for b in scene["bodies"] if b["id"] == "plate")
    x0 = next(b for b in scene["bodies"] if b["id"] == "plate_base")["pos"][0]
    x0 -= .60 * math.sin(2 * math.atan2(bed["quat"][2], bed["quat"][3]))
    # The plate ends at z=.50 and the camera housing starts at z=.636.
    z = rng.uniform(.552, .57)
    thick = rng.uniform(.0205, .024)
    left, right = -1.78, -.56
    top = rng.uniform(.96, 1.04)
    panels = []

    def plate(x1, x2, y1, y2):
        panels.append(dict(pos=[(x1+x2)/2, (y1+y2)/2, 0],
                           half=[(x2-x1)/2, (y2-y1)/2, thick]))

    if kind == "high":
        plate(left, right, 0, rng.uniform(.635, .656))
    elif kind == "low":
        plate(left, right, rng.uniform(.449, .471), top)
    elif kind == "left":
        plate(x0-rng.uniform(.035, .057), right, 0, top)
    elif kind == "right":
        plate(left, x0+rng.uniform(.035, .057), 0, top)
    elif kind == "window":
        # Four panels surround a clear rectangular aperture. Its two
        # coordinates and margins vary independently on different machines.
        x = x0 + rng.choice((-1, 1))*rng.uniform(.083, .109)
        y = rng.uniform(.443, .633)
        w, h = rng.uniform(.052, .062), rng.uniform(.082, .111)
        plate(left, x-w, 0, top)
        plate(x+w, right, 0, top)
        plate(x-w, x+w, 0, y-h)
        plate(x-w, x+w, y+h, top)
    else:
        plate(left, right, 0, top)
    # Side posts support the elevated panel. All shapes are stationary,
    # collidable geometry, including the blind, disturbance-free control.
    plate(left-.05, left, 0, top)
    plate(right, right+.05, 0, top)
    scene["bodies"].append(dict(id="shield", pos=[0, 0, z], shapes=panels, rgb=[195, 132, 53]))
    # Guard every moving body against the shield at each physics step.
    # This leaves the required finger/workpiece contacts unrestricted.
    scene.setdefault("avoid_pairs", []).extend(
        ["shield", b["id"]] for b in scene["bodies"] if b.get("dynamic"))
    return scene


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("kind", choices=KINDS)
    p.add_argument("--seed", type=int, default=0)
    p.add_argument("--out", type=Path, required=True, help="New KX JSON model file")
    args = p.parse_args()
    try:
        scene = machine(args.kind, args.seed)
        args.out.parent.mkdir(parents=True, exist_ok=True)
        with args.out.open("x") as stream:
            stream.write(json.dumps(scene, allow_nan=False, indent=2) + "\n")
    except (OSError, ValueError) as exc:
        p.error(str(exc))


if __name__ == "__main__":
    main()
