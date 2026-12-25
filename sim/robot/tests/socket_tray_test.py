"""Verify slot geometry, single-image registration, physical walls and seating gates."""

import argparse
import copy
import json
import math
import subprocess
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT / "sim/robot/examples"))
import grip
import socket_tray as socket
import transfer_rigs as rigs


def model(i):
    scene = grip.machine(i, i, grip.FAMILIES[i % 5], destination="far" if i % 2 else "near")
    rigs.configure(scene, rigs.KINDS[i % 4], i, i % 8)
    before = copy.deepcopy(scene)
    assert socket.install(scene, i) is scene
    assert scene == socket.install(copy.deepcopy(before), i)
    bodies = {b["id"]: b for b in scene["bodies"]}
    tray, base, rim = (bodies[n] for n in ("tray", "tray_base", "rim"))
    assert scene["rays"][:-1] == before["rays"] and scene["rays"][-1]["id"] == "seat"
    assert scene["checkpoints"][:2] == before["checkpoints"][:2]
    assert scene["avoid_pairs"] == before["avoid_pairs"]
    assert scene["load_limits"] == before["load_limits"]
    assert tray["pos"][::2] == base["pos"][::2] == rim["pos"][::2]
    assert tray["quat"] == base["quat"] == rim["quat"]
    assert not rim.get("visual_only") and not rim.get("dynamic")
    shapes = bodies["piece"]["shapes"]
    round_part = "radius" in shapes[0]
    assert len(rim["shapes"]) == 4
    for j, wall in enumerate(rim["shapes"]):
        axis = 0 if j < 2 else 2
        extent = max(s["radius"] if round_part else s["half"][axis] for s in shapes)
        assert math.isclose(abs(wall["pos"][axis]) - wall["half"][axis] - extent, 0.016)
        assert math.isclose(rim["pos"][1] - wall["half"][1], 0.25)
        assert math.isclose(rim["pos"][1] + wall["half"][1], 0.295)
    for gate in [*scene["checkpoints"][2:], scene["goal"]]:
        assert gate["point"][::2] == tray["pos"][::2] and gate["radius"] == 0.014
        if round_part:
            assert gate["up"] == [0, 1, 0] and "quat" not in gate
        else:
            assert gate["quat"] == tray["quat"] and gate["angle_tolerance"] == 0.055 and "up" not in gate
    return scene, tray, round_part


def scan(kx, path, scene, seed):
    path.write_text(json.dumps(scene))
    command = [
        kx,
        "robot",
        "run",
        path,
        "--sensors-only",
        "--noise-mm",
        "2",
        "--dropout",
        ".05",
        "--seed",
        str(seed),
    ]
    tape = '{"op":"step","ticks":111,"set":{}}\n{"op":"scan","ray":"seat","width":128,"height":96}\n'
    lines = subprocess.check_output(command, input=tape, timeout=10, text=True)
    image = json.loads(lines.splitlines()[-1])["scan"]
    assert set(image) == {"ray", "width", "height", "fov_y", "aspect", "distances"}
    return image


def rejected(image):
    try:
        socket.locate(image)
    except RuntimeError:
        return
    raise AssertionError("Invalid registration was accepted")


def registration(kx, path, samples):
    worst = [0.0, 0.0]
    for seed in range(samples):
        scene, tray, round_part = model(seed)
        image = scan(kx, path, scene, seed)
        x, z, yaw = socket.locate(image)
        assert (yaw is None) == round_part, (seed, yaw)
        position = math.dist([x, z], tray["pos"][::2])
        angle = 0 if round_part else abs(yaw - 2 * math.asin(tray["quat"][1]))
        assert position < 0.003 and angle < 0.004, (seed, position, angle)
        worst = [max(worst[0], position), max(worst[1], angle)]
        if seed == 0:
            rejected({**image, "eye": [1, 2, 3]})
            rejected({**image, "ids": []})
            rejected({**image, "distances": [None] * 12288})
            rejected({**image, "distances": image["distances"][:-1]})
            for wall in range(4):
                missing = copy.deepcopy(scene)
                rim = next(b for b in missing["bodies"] if b["id"] == "rim")
                rim["shapes"].pop(wall)
                rejected(scan(kx, path, missing, seed))
    return worst


def seating(kx, path, family):
    scene = grip.machine(7, 7, family)
    socket.install(rigs.configure(scene, "scara"), 1)
    bodies = {b["id"]: b for b in scene["bodies"]}
    # Isolate the original final checkpoint and goal. The object begins above
    # the tray, so this diagnostic cannot count as a pick-and-place episode.
    scene["checkpoints"] = scene["checkpoints"][-1:]
    assert scene["checkpoints"][0]["id"] == "placed"
    for rule in scene["avoid_pairs"]:
        if isinstance(rule, dict):
            rule["except"] = ["placed"]
    yaw = 2 * math.asin(bodies["tray"]["quat"][1])
    x, y, z = scene["goal"]["point"]
    c, s = math.cos(yaw), math.sin(yaw)

    def drop(dx=0, dz=0, rotation=0, success=False):
        piece = bodies["piece"]
        piece["pos"] = [x + c * dx + s * dz, y + 0.052, z - s * dx + c * dz]
        piece["quat"] = [0, math.sin((yaw + rotation) / 2), 0, math.cos((yaw + rotation) / 2)]
        path.write_text(json.dumps(scene))
        trial = subprocess.run(
            [kx, "robot", "run", path, "--require-held"],
            check=False,
            text=True,
            input='{"op":"step","ticks":270,"set":{}}\n',
            capture_output=True,
            timeout=10,
        )
        assert trial.returncode == (0 if success else 3), (family, dx, dz, rotation, trial.stdout[-320:])
        last = json.loads(trial.stdout.splitlines()[-1])
        assert last["goal"]["success"] == success
        return last

    assert drop(success=True)["bodies"]["piece"]["contacts"] == ["tray"]
    off = drop(dx=0.015)
    assert off["safety"]["violation_at"] == -1 and off["goal"]["distance"] > 0.014
    circular = "radius" in bodies["piece"]["shapes"][0]
    turned = drop(rotation=0.06, success=circular)
    assert turned["safety"]["violation_at"] == -1
    if not circular:
        assert turned["goal"]["angle_error"] > 0.055
    for dx, dz in ((-0.033, 0), (0.033, 0), (0, -0.033), (0, 0.033)):
        result = drop(dx, dz)
        assert result["safety"]["pair"] == ["piece", "rim"] and result["safety"]["violation_at"] > 0


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("kx", type=Path, nargs="?", default=ROOT / "build/kx")
    parser.add_argument("--samples", type=int, default=40)
    args = parser.parse_args()
    if args.samples < 5:
        parser.error("Need at least five samples")
    root = ROOT / "build/seat-lab"
    root.mkdir(exist_ok=True, parents=True)
    with tempfile.TemporaryDirectory(dir=root) as tmp:
        path = Path(tmp) / "scene.json"
        err, angle = registration(args.kx.resolve(), path, args.samples)
        for family in grip.FAMILIES:
            seating(args.kx.resolve(), path, family)
    print(
        json.dumps({"samples": args.samples, "max_xz_m": err, "max_yaw_rad": angle, "drop_checks": 35})
    )


if __name__ == "__main__":
    main()
