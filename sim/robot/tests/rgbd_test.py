"""Calibrated CPU ray colours, range dropout and sensor-only transport."""
import json
import math
from pathlib import Path
import subprocess
import sys
import tempfile

ROBOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROBOT / "examples"))
from sensor_session import run_policy

KX = Path(sys.argv[1] if len(sys.argv) > 1 else "./build/kx").resolve()
LIMIT = "--sensors-only"
NOISE = (LIMIT, "--noise-mm", "3", "--dropout", ".15", "--seed", "42")
FIELDS = {"ray", "width", "height", "fov_y", "aspect", "distances", "rgb"}
IMAGE = dict(op="scan", ray="eye", width=128, height=96, rgb=True)
STEP = dict(op="step", ticks=120)


def run(model, actions, *flags, code=0):
    path.write_text(json.dumps(model))
    data = "".join(json.dumps(op)+"\n" for op in actions).encode()
    p = subprocess.run([KX, "robot", "run", path, *flags], input=data, capture_output=True, timeout=20)
    assert p.returncode == code, (p.returncode, p.stderr[-500:], p.stdout[-500:])
    lines = p.stdout.splitlines()
    assert len(lines) == len(actions)+1
    return lines


def board(view):
    # A calibrated 3x3 pattern. Each front face intersects its pixel ray at
    # axial depth 2 m. The off-centre range must be longer than 2 m.
    colors = [0xFF0000, 0x00FF00, 0x0000FF, 0xFFFFFF, 0, None, 0x6B8298, 0x123456, None]
    h = math.sqrt(.5)
    config = {
        "forward": ([0, 0, -1], [0, 0, 0, 1], lambda x, y, z: [x, y, -z]),
        "down": ([0, -1, 0], [0, 0, 0, 1], lambda x, y, z: [x, -z, -y]),
        "yaw": ([0, 0, -1], [0, h, 0, h], lambda x, y, z: [-z, y, -x]),
    }
    axis, quat, place = config[view]
    camera = dict(id="hidden_mount", pos=place(0, 0, -.25), half=[.1]*3, quat=quat)
    ray = dict(id="eye", link=camera["id"], start=[a*.25 for a in axis], axis=axis, range=5)
    bodies = [camera, dict(id="behind", pos=place(0, 0, 3), half=[.1]*3, rgb=[255, 0, 0])]
    ranges = []
    for k, color in enumerate(colors):
        u = (k % 3 - 1)*2/3 * math.tan(.48)*1.6
        v = (1 - k // 3)*2/3 * math.tan(.48)
        ranges.append(2*math.hypot(1, u, v) if color is not None else None)
        if color is None:
            continue
        body = dict(id=f"pixel{k}", pos=place(2*u, 2*v, 2.1), half=[.1]*3)
        if k != 6:  # Exercise the default body colour.
            body["rgb"] = [color >> 16, (color >> 8) & 255, color & 255]
        if k == 7:
            body["shapes"] = [dict(pos=[10]*3, half=[.1]*3), dict(half=body.pop("half"))]
        bodies.append(body)
    return dict(version=1, name="board", bodies=bodies, rays=[ray]), colors, ranges


def calibration():
    small = dict(IMAGE, width=3, height=3)
    for view in ("forward", "down", "yaw"):
        model, colors, expected = board(view)
        full = json.loads(run(model, [small])[1])
        limited = run(model, [small], LIMIT)[1]
        assert all(name not in limited for name in (b"hidden_mount", b"pixel", b"behind"))
        image = json.loads(limited)["scan"]
        assert image.keys() == FIELDS
        assert image == {k: full["scan"][k] for k in FIELDS}
        assert image["rgb"] == colors and image["fov_y"] == .96 and image["aspect"] == 1.6
        assert full["scan"]["labels"][full["scan"]["ids"][4]] == "pixel4"
        assert abs(full["scan"]["distances"][4] - full["rays"]["eye"]["distance"]) < 1e-6
        for actual, distance in zip(image["distances"], expected):
            if distance is None:
                assert actual is None
            else:
                assert abs(actual - distance) < 1e-5, (view, actual, distance)
        # Renaming and reordering bodies must not change the limited pixels.
        for k, link in enumerate(model["bodies"][1:]):
            link["id"] = "other"+str(k)
        model["bodies"].reverse()
        assert run(model, [small], LIMIT)[1] == limited
    print("ok RGB-D calibrated forward, vertical and rotated cameras, occlusion, black, misses and compounds")


def panel():
    return dict(version=1, name="panel", gravity=0, bodies=[
        dict(id="mount", pos=[0, 0, 3], half=[.1]*3, density=125, dynamic=True),
        dict(id="near", pos=[0, 0, 1], half=[.15]*3, rgb=[7, 8, 9]),
        dict(id="wide", pos=[0, 0, -1], half=[10, 10, .1], rgb=[255]*3)],
        rays=[dict(id="eye", link="mount", start=[0, 0, -.2], axis=[0, 0, -1], range=10)],
        goal=dict(link="mount", point=[0, 0, 3], hold=2))


def masks_and_replay():
    model = panel()
    plain = dict(op="scan", ray="eye", width=64, height=48)
    for flags in ((), (LIMIT,), NOISE):
        old = run(model, [plain], *flags)
        assert run(model, [dict(plain, rgb=False)], *flags) == old
        image = json.loads(run(model, [dict(plain, rgb=True)], *flags)[1])
        image["scan"].pop("rgb")
        assert json.loads(old[1]) == image
    # The sampling grid and its missing rays must be identical with colour disabled.
    for flags in ((), (LIMIT,), NOISE):
        for rect in ({}, {"crop": [37, 19, 51, 36]}):
            image = dict(IMAGE, **rect)
            expected = json.loads(run(model, [image], *flags)[1])
            expected["scan"].pop("rgb")
            image.pop("rgb")
            plain = run(model, [image], *flags)
            assert json.loads(plain[1]) == expected
            assert run(model, [dict(image, rgb=False)], *flags) == plain
    tape = path.with_name("tape.jsonl")
    commands = [IMAGE, IMAGE, STEP, IMAGE, {"op": "reset"}, IMAGE]
    trace = run(model, commands, *NOISE, "--record", tape)
    assert trace[1] == trace[2] == trace[6] and trace[1] != trace[4]
    assert trace[0] == trace[5]
    original = subprocess.check_output([KX, "robot", "run", path, *NOISE, "--script", tape], timeout=15)
    assert original == b"\n".join(trace)+b"\n"
    noisy = json.loads(trace[1])["scan"]
    exact = json.loads(run(model, [IMAGE], LIMIT)[1])["scan"]
    assert len(noisy["rgb"]) == len(noisy["distances"]) == 128*96
    assert set(exact["rgb"]) == {0xFFFFFF, 0x070809}
    assert .10 < noisy["rgb"].count(None)/(128*96) < .20
    for k, (c, d) in enumerate(zip(noisy["rgb"], noisy["distances"])):
        assert (c is None) == (d is None)
        if d is not None:
            assert c == exact["rgb"][k] and abs(d-exact["distances"][k]) <= .00301
    lost = json.loads(run(model, [IMAGE], LIMIT, "--dropout", "1")[1])["scan"]
    assert lost["rgb"] == lost["distances"] == [None]*(128*96)

    model["impulses"] = [dict(link="mount", tick=0, impulse=[1, 0, 0])]
    center = dict(IMAGE, width=1, height=1)
    initial, moved = [json.loads(line)["scan"] for line in run(model, [center, STEP, center], LIMIT)[1::2]]
    assert initial["rgb"] == [0x070809] and moved["rgb"] == [0xFFFFFF]
    assert initial["distances"][0] < moved["distances"][0]
    print("ok RGB-D legacy replies, common masks, noise, moving camera, reset and exact replay")


def validation():
    invalid = [dict(IMAGE, rgb=value) for value in (None, 0, 1, "true", [], {})]
    bounds = [dict(IMAGE, width=129), dict(IMAGE, height=97), dict(IMAGE, height=0),
              dict(IMAGE, width=-1), dict(IMAGE, width=1.5), dict(IMAGE, rgb=False, height=97),
              dict(op="scan", ray="eye", width=129, height=48),
              dict(op="scan", ray="eye", width=64, height=97)]
    result = run(panel(), invalid+bounds+[dict(op="observe")], LIMIT, code=2)
    assert result[-1] == result[0]
    assert [json.loads(line)["error"] for line in result[1:-1]] == (
        ["bad_rgb"]*len(invalid) + ["bad_resolution"]*len(bounds))
    print("ok RGB-D strict booleans, shared resolution limits and atomic rejection")


def transport(directory):
    path.write_text(json.dumps(panel()))

    def policy(request):
        request()
        row = request(**IMAGE)
        assert row["scan"].keys() == FIELDS and "bodies" not in row
        request(**STEP)
        return row

    work = directory / "helper"
    work.mkdir()
    observed = run_policy([KX, "robot", "run", path, *NOISE], work, policy)
    script = """
import json
json.loads(input())
print(json.dumps(%r), flush=True)
scan = json.loads(input())["scan"]
assert len(scan["rgb"]) == 12288 and "ids" not in scan
print(json.dumps(%r), flush=True)
json.loads(input())
print('{"op":"done"}', flush=True)
""" % (IMAGE, STEP)
    out = directory / "agent"
    result = subprocess.check_output([
        sys.executable, ROBOT.parents[1] / "tools/robot_agent.py", path, "--kx", KX, "--out", out,
        *NOISE[1:], "--", sys.executable, "-c", script], timeout=20)
    report = json.loads(result)
    assert report["success"] and report["replay_identical"]
    data = (out / "observations.jsonl").read_bytes()
    assert data == (work / "observations.jsonl").read_bytes()
    line = data.splitlines()[1]
    assert 65536 < len(line) < 1048576 and json.loads(line) == observed
    print(f"ok RGB-D {len(line)} byte frame via both sensor sessions, exact replay and final audit")


with tempfile.TemporaryDirectory() as root:
    path = Path(root) / "model.json"
    calibration()
    masks_and_replay()
    validation()
    transport(Path(root))
