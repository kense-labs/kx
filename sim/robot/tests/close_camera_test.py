"""Check that RGB can see the same close targets as the physical altimeter."""
import json
import math
from pathlib import Path
import subprocess
import sys
import tempfile


KX = Path(sys.argv[1]).resolve()
ROOT = Path(__file__).resolve().parents[3]
SCAN = json.dumps(dict(op="scan", ray="altimeter", width=3, height=3)) + "\n"


def capture(name, scene, *options):
    model = folder / f"{name}.json"
    image = folder / f"{name}.png"
    model.write_text(json.dumps(scene))
    result = subprocess.run([KX, "robot", "run", model, "--sensors-only", "--capture", image, *options],
                            input=SCAN, capture_output=True, text=True, timeout=20, check=True)
    start, end = map(json.loads, result.stdout.splitlines())
    distance = start["rays"]["altimeter"]["distance"]
    assert distance == end["scan"]["distances"][4]
    return distance, image.read_bytes()


def check_target(name, gap, *options, inside=False):
    scene = json.loads((ROOT / "sim/robot/scenes/drone.json").read_text())
    scene["bodies"][1]["pos"][1] = 0.05 + gap
    if inside:
        # Put the sensor inside its convex parent. Rays starting inside the
        # holder ignore its exit face, just like the renderer's backface cull.
        scene["bodies"][1]["half"][1] = 0.061
    scene["bodies"][0]["rgb"] = [255, 5, 5]
    distance, red = capture(name + "-red", scene, *options)
    scene["bodies"][0]["rgb"] = [5, 255, 5]
    other, green = capture(name + "-green", scene, *options)
    assert math.isclose(distance, gap, abs_tol=1e-6) and other == distance
    # Only the target colour changes. Identical images mean either the
    # near plane or the camera housing obscured the entire ground plane.
    assert red != green, (name, distance)


with tempfile.TemporaryDirectory() as tmp:
    folder = Path(tmp)
    check_target("default", 0.05)
    check_target("close", 0.002, "--camera", "altimeter")
    check_target("inside", 0.05, inside=True)
    # An imported housing can extend beyond the physical sensor aperture.
    # A solid cap 11 mm in front of the camera would cover the entire image.
    mesh = json.loads((ROOT / "engine/tests/assets/two_materials.gltf").read_text())
    mesh["nodes"][0].update(translation=[0, -0.065, 0], scale=[0.04, 0.008, 0.04])
    housing = folder / "camera.gltf"
    housing.write_text(json.dumps(mesh))
    check_target("housing", 0.05, "--visual", "frame", housing)
    print("ok onboard RGB at 50 mm and 2 mm, convex parent and imported sensor housing")
