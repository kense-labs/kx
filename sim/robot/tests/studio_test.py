"""Exercise the optional spectator pipelines on a real KX GPU backend."""
import argparse
import json
import struct
import subprocess
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[3]


def invoke(*args, stdin=b"", code=0):
    p = subprocess.run([kx, "robot", "run", *args], input=stdin, capture_output=True, timeout=30)
    assert p.returncode == code, (args, p.returncode, p.stderr[-512:], p.stdout[-512:])
    return p.stdout


def png(path):
    data = path.read_bytes()
    assert data[:8] == b"\x89PNG\r\n\x1a\n"
    assert struct.unpack_from(">II", data, 16) == (1152, 720)
    return data


def frame_ranges(folder):
    commands = (
        b'{"op":"step","ticks":3}\n{"op":"step","ticks":9}\n'
        b'{"op":"observe"}\n{"op":"reset"}\n{"op":"step","ticks":11}\n'
    )
    for name, mode in [("default", []), ("studio", ["--studio"])]:
        full = folder / f"{name}-full"
        trace = invoke("rover", *mode, "--frames", full, "--fps", "24", stdin=commands)
        assert trace == invoke("rover", stdin=commands)
        assert sorted(p.name for p in full.iterdir()) == [f"{i}.png" for i in range(6)]
        # The second range crosses a reset. Repeated observations do not
        # advance the frame index. A missing tail is never padded.
        for first, last in [(0, 0), (2, 4), (5, 9), (6, 8)]:
            subset = folder / f"{name}-{first}-{last}"
            assert invoke("rover", *mode, "--frame-range", str(first), str(last),
                          "--frames", subset, "--fps", "24", stdin=commands) == trace
            expected = [f"{i}.png" for i in range(first, min(last + 1, 6))]
            assert sorted(p.name for p in subset.iterdir()) == expected
            for filename in expected:
                assert png(subset / filename) == png(full / filename)
    for bounds in [[], ["1"], ["-1", "0"], ["3", "2"], ["0", "x"],
                   ["0", "1", "--frame-range", "1", "2"]]:
        failed = invoke("rover", "--frame-range", *bounds, code=2)
        assert json.loads(failed)["error"] == "bad_frame_range"
    bad = invoke("rover", "--frame-range", "0", "1", code=2)
    assert json.loads(bad)["error"] == "frame_range_requires_fps"
    print("ok default and studio frame ranges match full export across reset")


def compare(folder):
    model = ROOT / "sim/robot/scenes/weigh.json"
    motion = b'{"op":"step","ticks":24,"set":{"x":0.2}}\n'
    expected = invoke(model, stdin=motion)
    images = []
    for name, options in (("default", []), ("studio", ["--studio"])):
        path = folder / f"{name}.png"
        assert invoke(model, *options, "--capture", path, stdin=motion) == expected
        images.append(png(path))
    assert images[0] != images[1]
    print("ok default and studio differ, same trajectory and sensor output")

    # Colour must still come from the model. The active goal position, force
    # thresholds and check completion have no place in a studio photograph.
    arm = json.loads((ROOT / "sim/robot/scenes/arm.json").read_text())
    result = []
    for name in ("original", "target", "paint"):
        if name == "target":
            arm["goal"]["point"] = [0.2, 1.4, 0.5]
        if name == "paint":
            arm["bodies"][2]["rgb"] = [10, 200, 120]
        scene = folder / f"{name}.json"
        path = folder / f"{name}.png"
        scene.write_text(json.dumps(arm))
        invoke(scene, "--studio", "--capture", path)
        result.append(png(path))
    assert result[0] == result[1] != result[2]
    print("ok goal-independent studio photograph with authored colour")

    mounted = folder / "mounted.png"
    asset = ROOT / "sim/robot/assets/arm_upper.gltf"
    assert invoke("arm", "--studio", "--capture", mounted, "--visual", "upper", asset) == invoke("arm")
    assert png(mounted) != result[0]
    print("ok mounted glTF changes appearance and preserves observations")

    commands = b'{"op":"scan","ray":"front","width":7,"height":5}\n{"op":"observe"}\n'
    captures = []
    for name, options in (("plain", []), ("photo", ["--studio"])):
        path = folder / name
        assert invoke("rover", *options, "--follow-scan", "--frames", path,
                      stdin=commands) == invoke("rover", stdin=commands)
        outer, onboard, restored = [png(path / f"{i}.png") for i in range(3)]
        assert outer == restored != onboard
        captures.append((outer, onboard))
    assert captures[0][0] != captures[1][0] and captures[0][1] == captures[1][1]
    print("ok follow-scan restores each external pipeline, identical onboard RGB")

    drone = json.loads((ROOT / "sim/robot/scenes/drone.json").read_text())
    drone["bodies"][1]["pos"][1] = 0.052
    scene = folder / "close.json"
    scene.write_text(json.dumps(drone))
    plain, photo = folder / "altimeter.png", folder / "fixed.png"
    before = invoke(scene, "--sensors-only", "--capture", plain)
    after = invoke(scene, "--sensors-only", "--studio", "--camera", "altimeter", "--capture", photo)
    assert before == after and png(plain) == png(photo)
    assert abs(json.loads(before)["rays"]["altimeter"]["distance"] - 0.002) < 1e-6
    print("ok identical 2 mm sensor-only capture and range")

    for flags, error in [(["--studio"], "studio_requires_output"),
                         (["--studio", "--studio"], "duplicate_studio")]:
        assert json.loads(invoke("arm", *flags, code=2))["error"] == error
    print("ok reject missing output and duplicate option")
    frame_ranges(folder)


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("binary", type=Path)
    parser.add_argument("--out", type=Path, help="Retain GPU comparisons in a new directory")
    args = parser.parse_args()
    kx = args.binary.resolve()
    if args.out:
        args.out.mkdir(parents=True)
        compare(args.out.resolve())
    else:
        with tempfile.TemporaryDirectory() as directory:
            compare(Path(directory))
