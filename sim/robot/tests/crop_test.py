"""Compare KX partial scans with full-frame pixels, including seeded noise."""

import json
from pathlib import Path
import subprocess
import sys
import tempfile


ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT / "sim/robot/examples"))
sys.path.insert(0, str(ROOT / "tools"))
import sensor_session
import robot_agent


KX = Path(sys.argv[1] if len(sys.argv) > 1 else "./build/kx").resolve()
LIMIT = ("--sensors-only",)
NOISE = (*LIMIT, "--seed", "71", "--noise-mm", "5", "--dropout", ".18")
DEPTH = dict(op="scan", ray="eye", width=64, height=48)
RGB = dict(DEPTH, width=128, height=96, rgb=True)
MOVE = dict(op="step", ticks=36, set={"pan": 1})


def fixture():
    # A narrow rear plane gives real misses. A nearer box and ball occlude
    # it. After MOVE the camera translates horizontally in zero gravity.
    return dict(
        version=1,
        name="crop",
        gravity=0,
        bodies=[
            dict(id="camera", pos=[0, 0, 0.2], half=[0.1] * 3, dynamic=True, density=125),
            dict(id="back", pos=[0, 0, -3], half=[1.9, 1.2, 0.1], rgb=[2, 5, 9]),
            dict(id="front", pos=[0, 0, -1.5], half=[0.32, 0.3, 0.2], rgb=[235, 27, 32]),
            dict(id="ball", pos=[0.72, 0.14, -1.7], radius=0.24, rgb=[3, 175, 99]),
        ],
        rays=[dict(id="eye", link="camera", start=[0, 0, -0.2], axis=[0, 0, -1], range=6)],
        drives=[dict(id="pan", type="thrust", a="camera", axis=[1, 0, 0], anchor=[0] * 3, high=2)],
        goal=dict(link="camera", point=[0, 0, 0.2], hold=1, radius=1, max_speed=1),
    )


def run(actions, *options, code=0):
    tape = b"".join(json.dumps(cmd).encode() + b"\n" for cmd in actions)
    p = subprocess.run(
        [KX, "robot", "run", model, *options], input=tape, capture_output=True, timeout=15
    )
    assert p.returncode == code, (options, p.returncode, p.stderr[-300:], p.stdout[-300:])
    return p.stdout.splitlines()


def expected(frame, crop):
    x, y, w, h = crop
    scan = dict(frame["scan"], crop=crop)
    for channel in ("distances", "ids", "rgb"):
        if channel in scan:
            scan[channel] = [
                scan[channel][j * scan["width"] + i] for j in range(y, y + h) for i in range(x, x + w)
            ]
    return dict(frame, scan=scan)


def slices():
    # Preserve the legacy sensor-only scan wire format, including field order.
    pixel = dict(DEPTH, width=1, height=1)
    _, depth, color = run([pixel, dict(pixel, rgb=True)], *LIMIT)
    legacy = b',"scan":{"ray":"eye","width":1,"height":1,"fov_y":0.96,"aspect":1.6,"distances":[1.3]'
    assert depth.endswith(legacy + b"}}") and color.endswith(legacy + b',"rgb":[15407904]}}')
    for action in (DEPTH, RGB, dict(DEPTH, width=17, height=13), dict(RGB, width=17, height=13)):
        w, h = action["width"], action["height"]
        crops = [
            [0, 0, w, h],
            [0, 0, 1, 1],
            [w - 1, h - 1, 1, 1],
            [w // 2, 0, 1, h],
            [0, h // 2, w, 1],
            [3, 2, w - 5, h - 4],
            [w - 7, h - 5, 7, 5],
        ]
        batch = [action, *(dict(action, crop=rect) for rect in crops), action]
        for options in ((), LIMIT, NOISE, (*LIMIT, "--dropout", "1")):
            rows = run([*batch, MOVE, *batch, {"op": "reset"}, *batch], *options)
            assert len(rows) == 3 * (len(batch) + 1)
            assert rows[: len(batch) + 1] == rows[-len(batch) - 1 :]
            for offset in (1, len(batch) + 2):
                raw = rows[offset]
                frame = json.loads(raw)
                assert "crop" not in frame["scan"] and rows[offset + len(crops) + 1] == raw
                for rect, line in zip(crops, rows[offset + 1 :]):
                    assert json.loads(line) == expected(frame, rect), (action, options, rect, offset)
                # A crop spanning the frame adds only its explicit metadata.
                tag = (',"crop":[0,0,%d,%d]' % (w, h)).encode()
                assert rows[offset + 1].replace(tag, b"", 1) == raw
            full = json.loads(rows[1])["scan"]
            if not options:
                assert set(full["ids"]) == {-1, 1, 2, 3}
                assert full["ids"] != json.loads(rows[len(batch) + 2])["scan"]["ids"]
            if options == NOISE:
                plain = json.loads(run([action], *LIMIT)[1])["scan"]
                samples = list(zip(full["distances"], plain["distances"]))
                assert any(noisy is None and clean is not None for noisy, clean in samples)
                assert any(noisy is not None and noisy != clean for noisy, clean in samples)
            if options[-1:] == ("1",):
                assert full["distances"] == [None] * (w * h)
    print("ok full, odd and edge crops before and after motion, reset, IDs, RGB, noise and dropout")


def invalid():
    wrong = [
        None,
        True,
        1,
        {},
        "0,0,1,1",
        [],
        [0, 0, 1],
        [0, 0, 1, 1, 1],
        [0, 0, 0, 1],
        [0, 0, 1, 0],
        [64, 0, 1, 1],
        [0, 48, 1, 1],
        [63, 47, 1, 2],
        [63, 47, 2, 1],
        [1, 1, 2**63 - 1, 1],
        [2**63 - 1, 0, 2, 2],
    ]
    for index in range(4):
        for value in (None, False, 1.0, "1", -1, [1]):
            case = [0, 0, 1, 1]
            case[index] = value
            wrong.append(case)
    bad = [dict(DEPTH, crop=crop) for crop in wrong]
    tiny = [0, 0, 1, 1]
    bounds = [dict(DEPTH, crop=tiny, width=129), dict(RGB, crop=tiny, height=97)]
    accepted = dict(RGB, crop=tiny)
    tape = model.with_suffix(".jsonl")
    lines = run(
        [MOVE, accepted, *bad, *bounds, accepted, {"op": "observe"}], *NOISE, "--record", tape, code=2
    )
    assert lines[1] == lines[-1] and lines[2] == lines[-2]
    errors = [json.loads(line) for line in lines[3:-2]]
    assert [r["error"] for r in errors] == ["bad_crop"] * len(bad) + ["bad_resolution"] * len(bounds)
    assert all(r["tick"] == 36 and not r["ok"] and "scan" not in r for r in errors)
    assert run([], *NOISE, "--script", tape) == lines[:3] + lines[-2:]
    print("ok invalid rectangles rejected atomically, no overflow or bypass of full-frame limits")


def validate_response():
    cmd = dict(RGB, crop=[0, 1, 2, 1])
    scan = json.loads(run([cmd], *LIMIT)[1])["scan"]

    def check(reply, request, valid):
        assert robot_agent.valid_scan({"scan": reply}, request) is valid
        assert sensor_session.valid_scan(reply, request) is valid

    check(scan, cmd, True)
    for value in [True, -0.1, {}, "0.1", float("inf"), float("nan")]:
        check(dict(scan, rgb=[1, 1], distances=[value, 1]), cmd, False)
        check(dict(scan, fov_y=value), cmd, False)
        check(dict(scan, aspect=value), cmd, False)
        depth = dict(scan, distances=[1, value])
        del depth["rgb"]
        check(depth, dict(cmd, rgb=False), False)
    plain = dict(scan)
    del plain["crop"]
    check(plain, cmd, False)
    check(scan, RGB, False)
    for bad in [
        dict(scan, ids=[0, 0]),
        dict(scan, crop=[1, 1, 2, 1]),
        dict(scan, width=64),
        dict(scan, rgb=[]),
        dict(scan, distances=[]),
        dict(scan, crop=[False, 1, 2, 1]),
        dict(scan, rgb=[0, None], distances=[None, None]),
    ]:
        check(bad, cmd, False)
    for bad in ([127, 0, 2, 1], [0, -1, 2, 1], [0, 0, 2.0, 1], [0, 1, 0, 0]):
        check(dict(scan, crop=bad), dict(cmd, crop=bad), False)
    print("ok both policy transports reject malformed or shifted crop metadata and misaligned samples")


def transport(folder):
    commands = [dict(DEPTH, crop=[10, 9, 21, 12]), MOVE, dict(RGB, crop=[40, 33, 47, 27])]

    def policy(request):
        request()
        for cmd in commands:
            request(**cmd)

    session = folder / "session"
    session.mkdir()
    sensor_session.run_policy([KX, "robot", "run", model, *NOISE], session, policy)
    script = (
        """
import json
json.loads(input())
for action in %r:
    print(json.dumps(action), flush=True)
    row = json.loads(input())
    if 'crop' in action:
        assert row['scan']['crop'] == action['crop']
        assert 'ids' not in row['scan']
print('{"op":"done"}', flush=True)
"""
        % commands
    )
    episode = folder / "agent"
    result = subprocess.check_output(
        [
            sys.executable,
            "-B",
            ROOT / "tools/robot_agent.py",
            model,
            "--kx",
            KX,
            "--out",
            episode,
            *NOISE[1:],
            "--",
            sys.executable,
            "-B",
            "-c",
            script,
        ],
        timeout=15,
    )
    report = json.loads(result)
    assert report["success"] and report["replay_identical"] and report["scans"] == 2
    assert (episode / "observations.jsonl").read_bytes() == (session / "observations.jsonl").read_bytes()
    assert [
        json.loads(line) for line in (episode / "actions.jsonl").read_bytes().splitlines()
    ] == commands
    print("ok cropped depth and RGB-D through both sensor sessions, exact replay and full audit")


if __name__ == "__main__":
    with tempfile.TemporaryDirectory() as tmp:
        model = Path(tmp) / "world.json"
        model.write_text(json.dumps(fixture()))
        slices()
        invalid()
        validate_response()
        transport(Path(tmp))
