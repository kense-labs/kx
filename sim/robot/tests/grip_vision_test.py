"""Check single-frame calibration against a separate KX world-state replay."""

import argparse
import json
import math
import random
import subprocess
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT / "sim/robot/examples"))
import grip
import grip_vision


def capture(kx, model, seed, ticks, limited):
    cmd = [kx, "robot", "run", model]
    if limited:
        cmd.extend(["--sensors-only", "--noise-mm", "2", "--dropout", ".05", "--seed", str(seed)])
    tape = (
        f'{{"op":"step","ticks":{ticks},"set":{{}}}}\n'
        '{"op":"scan","ray":"top","width":128,"height":96}\n'
    )
    stream = subprocess.check_output(cmd, text=True, input=tape, timeout=10)
    state = json.loads(stream.splitlines()[-1])
    assert state["ok"] and state["tick"] == ticks
    return state


def check(kx, model, scene, seed, ticks, worst):
    model.write_text(json.dumps(scene))
    image = capture(kx, model, seed, ticks, True)["scan"]
    assert set(image) == {"width", "height", "distances", "ray", "fov_y", "aspect"}
    details = {}
    estimate = grip_vision.locate(image, details)
    x, z, yaw, width, top, compact = estimate
    # Full-state data is collected only after inference, in a new process.
    state = capture(kx, model, seed, ticks, False)
    actual = state["bodies"]["piece"]
    assert actual["contacts"] == ["plate"]
    camera = state["scan"]
    shapes = next(b for b in scene["bodies"] if b["id"] == "piece")["shapes"]
    size = max(s["radius"] if "radius" in s else s["half"][2] for s in shapes)
    cap = max(s["pos"][1] + (s["height"] / 2 if "radius" in s else s["half"][1]) for s in shapes)
    assert compact == ("radius" in shapes[0]) and details["markers"] in (3, 4)
    expected_yaw = 0 if compact else 2 * math.atan2(actual["q"][1], actual["q"][3])
    errors = {
        "eye_m": math.dist(details["eye"], camera["eye"]),
        "axis_chord": math.dist(details["axis"], camera["forward"]),
        "center_m": math.dist([x, z], actual["p"][::2]),
        "yaw_rad": abs(yaw - expected_yaw),
        "width_m": abs(width - 2 * size),
        "top_m": abs(top - (actual["p"][1] + cap)),
    }
    limits = {
        "eye_m": 0.0015,
        "axis_chord": 0.0008,
        "center_m": 0.011,
        "yaw_rad": 0.06,
        "width_m": 0.020,
        "top_m": 0.003,
    }
    for name, error in errors.items():
        assert error < limits[name], (seed, ticks, name, error)
        worst[name] = max(worst.get(name, 0), error)
    return image, camera


def rejected(scan):
    details = {}
    try:
        grip_vision.locate(scan, details)
    except RuntimeError:
        assert details == {}
        return
    raise AssertionError("Unreliable scan was accepted")


def problems(scan, full):
    rejected(full)
    rejected({**scan, "rgb": [0] * 12288})
    rejected({**scan, "distances": [None] * 12288})
    rejected({**scan, "distances": scan["distances"][:-1]})
    rejected({**scan, "crop": [0, 0, 128, 96]})

    # Remove returns using only the auditor's mask. Never pass the mask to locate.
    def without(*names):
        ids = {full["labels"].index(name) for name in names}
        return {
            **scan,
            "distances": [None if i in ids else d for i, d in zip(full["ids"], scan["distances"])],
        }

    details = {}
    grip_vision.locate(without("reference0"), details)
    assert details["markers"] == 3
    rejected(without("reference0", "reference1"))
    rejected(without("piece"))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("kx", type=Path, nargs="?", default=ROOT / "build/kx")
    parser.add_argument("--samples", type=int, default=60)
    parser.add_argument("--tick", type=int, choices=[96, 111], default=96)
    args = parser.parse_args()
    if args.samples < 5:
        parser.error("Need at least one sample of each shape")
    kx = args.kx.resolve()
    work = ROOT / "build/view-lab"
    work.mkdir(exist_ok=True, parents=True)
    worst = {}
    with tempfile.TemporaryDirectory(dir=work) as folder:
        model = Path(folder) / "scene.json"
        for seed in range(args.samples):
            view = random.Random(seed).randrange(2**31)
            family = grip.FAMILIES[seed % len(grip.FAMILIES)]
            scene = grip.machine(seed, view, family)
            original = json.dumps(scene)
            grip_vision.set_camera(scene, view)
            assert json.dumps(scene) == original
            image, full = check(kx, model, scene, seed, args.tick, worst)
            if seed == 0:
                problems(image, full)
        # Vary only the camera. Include the exact overhead orientation where KX
        # switches the image-up reference and one oblique view near each corner.
        for ex, ey, ez in ((-1, 1.96, 0), (-1.2, 1.82, 0.18), (-0.8, 2.10, -0.18)):
            eye = [ex, ey, ez]
            aim = [-1 + 0.45 * (-1 - ex), 0.32, -0.44 * ez]
            ray = next(r for r in scene["rays"] if r["id"] == "top")
            ray.update(
                start=[ex, ey + 0.1, ez], axis=[(a - b) / math.dist(aim, eye) for a, b in zip(aim, eye)]
            )
            check(kx, model, scene, seed, 111, worst)
    print(
        json.dumps({"samples": args.samples, "tick": args.tick, "extra_views": 3, "max_errors": worst})
    )


if __name__ == "__main__":
    main()
