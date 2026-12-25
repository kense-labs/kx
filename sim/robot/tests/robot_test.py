"""Black-box tests. Every interaction uses the same local CLI an agent would use."""
import argparse
import copy
import json
import math
from pathlib import Path
import struct
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]


def invoke(*args, stdin="", code=0, raw=False):
    result = subprocess.run([kx, "robot", *args], cwd=tmp, input=stdin,
                            capture_output=True, timeout=40, text=True)
    assert result.returncode == code, (args, result.returncode, result.stdout[-500:], result.stderr)
    if raw:
        return json.loads(result.stdout)
    rows = [json.loads(line) for line in result.stdout.splitlines()]
    assert rows and all(r["v"] == 1 for r in rows)
    return rows


def preset(name):
    scene = ROOT / "scenes" / (name + ".json")
    tape = ROOT / "tasks" / (name + ".jsonl")
    record = tmp / (name + ".jsonl")
    assert json.loads(scene.read_text()) == invoke("describe", name, raw=True)
    rows = invoke("demo", name, "--record", record, "--require-success")
    assert tape.read_bytes() == record.read_bytes()
    assert invoke("run", scene, "--script", record, "--require-success") == rows
    assert invoke("run", name, stdin=tape.read_text() + '{"op":"reset"}\n' +
                  tape.read_text() + '{"op":"quit"}\n') == rows + rows
    assert invoke("demo", name, "--record", record, code=2)[0]["error"] == "record_exists"
    assert record.read_bytes() == tape.read_bytes()
    goal = rows[-1]["goal"]
    assert rows[0]["tick"] == 0 and all(r["ok"] and r["hz"] == 120 for r in rows)
    assert goal["success"] and goal["distance"] <= goal["radius"] and goal["held"] >= goal["hold"]
    assert goal["hold"] <= goal["completed_at"] <= rows[-1]["tick"]
    print("ok", name, "completed at tick", goal["completed_at"], "error (m)", goal["distance"])
    return rows


def mechanisms():
    assert set(invoke("list")[0]["models"]) == {"rover", "arm", "gantry", "conveyor", "drone", "quadruped", "walker", "printer", "gripper", "righting", "printer_cell", "dual_arm", "weigh", "plotter", "polar", "scara", "route", "watch", "belt_cell", "skew", "compass", "transfer", "fit", "keys", "chimes", "press", "plate", "crane", "air", "xy", "fivebar", "spherical", "roller", "grip"}
    start, moving, stop = preset("rover")
    assert moving["drives"]["left"]["speed"] > 8 and stop["rays"]["front"]["hit"] == "wall"
    assert start["rays"]["front"]["distance"] - stop["rays"]["front"]["distance"] > 3
    assert "floor" in stop["bodies"]["wheel_l"]["contacts"]
    arm = preset("arm")[-1]
    for drive in arm["drives"].values():
        assert abs(drive["target"] - drive["angle"]) < 0.03 and abs(drive["torque"]) < 181
    gantry = preset("gantry")
    assert gantry[2]["bodies"]["parcel"]["p"][1] > 1
    assert gantry[3]["bodies"]["parcel"]["p"][0] > 0.9
    assert gantry[4]["drives"]["grip"]["attached"] and gantry[4]["goal"]["held"] == 0
    assert not gantry[-1]["drives"]["grip"]["attached"]
    assert "floor" in gantry[-1]["bodies"]["parcel"]["contacts"]
    empty = invoke("run", "gantry", stdin='{"op":"step","ticks":150,"set":{"grip":1}}')[-1]
    assert not empty["drives"]["grip"]["attached"]
    belt = preset("conveyor")
    assert belt[1]["rays"]["gate"]["hit"] == "crate"
    assert belt[-1]["bodies"]["crate"]["contacts"] == ["bay"]
    stand = preset("quadruped")
    assert stand[-1]["rays"]["clearance"]["distance"] - stand[1]["rays"]["clearance"]["distance"] > 0.30
    assert len(stand[-1]["drives"]) == 8
    for leg in ("fl", "fr", "rl", "rr"):
        assert "floor" in stand[-1]["bodies"][leg + "_foot"]["contacts"]
    preset("gripper")
    preset("righting")
    preset("printer_cell")
    preset("dual_arm")
    preset("weigh")
    for cell in ("plotter", "polar", "scara"):
        preset(cell)
    assert preset("route")[-1]["passed"] == 6
    assert preset("watch")[-1]["passed"] == 6
    assert preset("belt_cell")[-1]["passed"] == 4
    for cell in ("skew", "compass"):
        assert preset(cell)[-1]["passed"] == 6
    assert preset("transfer")[-1]["passed"] == 5
    assert preset("chimes")[-1]["score"]["matched"] == 18
    assert preset("keys")[-1]["score"]["matched"] == 77
    assert preset("xy")[-1]["goal"]["held"] >= 60
    assert preset("fivebar")[-1]["goal"]["held"] >= 60
    assert preset("spherical")[-1]["goal"]["held"] >= 60
    assert preset("roller")[-1]["goal"]["held"] >= 60
    assert preset("plate")[-1]["goal"]["held"] >= 60
    assert preset("crane")[-1]["goal"]["held"] >= 60
    assert preset("air")[-1]["goal"]["held"] >= 60
    assert preset("press")[-1]["score"]["matched"] == 56
    assert preset("fit")[-1]["passed"] == 5
    assert preset("grip")[-1]["passed"] == 5
    printing = preset("printer")
    assert [s["scan"]["ray"] for s in printing if "scan" in s] == ["profile", "gap"]
    assert printing[-1]["passed"] == 5 and printing[-1]["rays"]["portal"]["hit"] == "door"
    assert printing[-1]["bodies"]["workpiece"]["contacts"] == ["tray"]
    drone = preset("drone")
    assert abs(drone[-1]["rays"]["altimeter"]["distance"] - 1.55) < 0.01
    # Turn off thrust after a success. The latch must survive and the hold must clear.
    off = {"op": "step", "ticks": 200, "set": dict.fromkeys(drone[-1]["drives"], 0)}
    landed = invoke("run", "drone", stdin=(ROOT / "tasks/drone.jsonl").read_text() +
                    json.dumps(off) + "\n")[-1]
    assert landed["goal"]["success"] and landed["goal"]["held"] == 0
    assert "floor" in landed["bodies"]["frame"]["contacts"]


def reject():
    cases = [
        ("!", "bad_json"), ("{}", "bad_op"), ('{"op":"reset","set":{}}', "unknown_field"),
        ('{"op":"step","ticks":0}', "bad_ticks"), ('{"op":"step","ticks":2401}', "bad_ticks"),
        ('{"op":"impulse","link":"base","impulse":[1,0,0]}', "bad_op"),
        ('{"op":"step","ticks":1.5}', "bad_ticks"),
        ('{"op":"step","ticks":1,"ticks":2}', "unknown_field"),
        ('{"op":"step","ticks":6,"set":[]}', "bad_set"),
        ('{"op":"step","ticks":6,"set":{"left":5,"right":17}}', "bad_target"),
        ('{"op":"step","ticks":6,"set":{"left":2,"left":3}}', "duplicate_drive"),
        ('{"op":"step","ticks":6,"set":{"lidar_mount":1}}', "unknown_drive"),
        ('{"op":"step","ticks":6,"set":{"left":1,"bad":2}}', "unknown_drive"),
        ('{"op":"step","ticks":6,"set":{"left":true}}', "bad_target"),
        ('{"op":"scan","ray":"front","width":129,"height":48}', "bad_resolution"),
        ('{"op":"scan","ray":"front","width":1,"height":0}', "bad_resolution"),
        ('{"op":"scan","ray":"absent","width":1,"height":1}', "unknown_ray"),
        (" " * 16385, "command_too_large"),
    ]
    valid = '{"op":"step","ticks":7,"set":{"left":1}}\n'
    lines = valid + "".join(cmd + '\n{"op":"observe"}\n' for cmd, _ in cases)
    rows = invoke("run", "rover", stdin=lines, code=2)
    assert len(rows) == 2 + 2 * len(cases)
    for i, (cmd, expected) in enumerate(cases):
        err, obs = rows[2+i*2:4+i*2]
        assert err == {"v": 1, "ok": False, "tick": 7, "error": expected}, (cmd[:80], err)
        assert obs == rows[1], cmd[:80]
    assert invoke("run", "rover", "--require-success", code=3)[0]["goal"]["success"] is False
    assert invoke("run", "gantry", stdin='{"op":"step","ticks":1,"set":{"grip":0.5}}\n',
                  code=2)[-1]["error"] == "bad_target"
    bad_tape = tmp / "invalid.jsonl"
    bad_tape.write_text(valid + "!\n" + valid)
    assert len(invoke("run", "rover", "--script", bad_tape, code=2)) == 3
    print("ok atomic actions, error responses, recovery and script failure")


def perception():
    for name, ray, target in [("rover", "front", "wall"), ("drone", "altimeter", "floor"),
                              ("gantry", "gap", "parcel"), ("arm", "tool_range", None)]:
        cmd = dict(op="scan", ray=ray, width=17, height=11)
        rows = invoke("run", name, stdin=json.dumps(cmd) + '\n{"op":"observe"}\n')
        assert len(rows) == 3 and rows[0] == rows[2]
        image = rows[1].pop("scan")
        assert rows[0] == rows[1]
        assert len(image["distances"]) == len(image["ids"]) == 187
        mid = len(image["ids"]) // 2
        assert rows[0]["rays"][ray]["hit"] == target
        if target is None:
            assert image["ids"][mid] == -1 and image["distances"][mid] is None
        else:
            assert image["labels"][image["ids"][mid]] == target
            assert abs(image["distances"][mid] - rows[0]["rays"][ray]["distance"]) < 0.0001
        if name == "rover":
            assert image["ids"][0] == -1 and image["labels"][image["ids"][-1]] == "floor"
    print("ok body-mounted scans, vertical cameras, misses and unmodified physics state")


def models():
    source = invoke("describe", "drone", raw=True)
    file = tmp / "model.json"
    invalid = [
        ({"version": 9}, "bad_version"), ({"name": "a b"}, "bad_name"),
        ({"gravity": 1}, "bad_environment"), ({"bodies": []}, "bad_body_count"),
        ({"bodies": source["bodies"] * 2}, "bad_body"),
        ({"bodies": source["bodies"] * 65}, "bad_body_count"),
        ({"drives": [dict(source["drives"][0], axis=[0, 0, 0])]}, "bad_drive"),
        ({"drives": [dict(source["drives"][0], a="floor")]}, "bad_drive"),
        ({"rays": [dict(source["rays"][0], link="none")]}, "bad_ray"),
        ({"goal": dict(source["goal"], link="floor")}, "bad_goal"),
        ({"goal": dict(source["goal"], hold=0)}, "bad_hold"),
        ({"unknown": 0}, "bad_model"),
    ]
    for patch, error in invalid:
        file.write_text(json.dumps({**source, **patch}))
        assert invoke("run", file, code=2)[0]["error"] == error, patch
    model = {"version": 1, "name": "gravity", "bodies": [
        {"id": "ball", "pos": [0, 2, 0], "radius": 0.1, "dynamic": True}]}
    file.write_text(json.dumps(model))
    assert invoke("run", file, "--require-success", code=2)[0]["error"] == "missing_goal"
    falling = invoke("run", file, stdin='{"op":"step","ticks":60}\n')[-1]
    assert abs(falling["bodies"]["ball"]["p"][1] - (2 - 9.81 / 8)) < 0.01
    assert falling["goal"] is None
    print("ok model limits and 0.5 s of free fall")
    # In a heavier model the bundled open-loop controller cannot take off.
    heavy = copy.deepcopy(source)
    heavy["bodies"][1]["density"] *= 1.25
    file.write_text(json.dumps(heavy))
    failed = invoke("run", file, "--script", ROOT / "tasks/drone.jsonl", "--require-success", code=3)
    assert not failed[-1]["goal"]["success"]
    record = tmp / "closed-loop.jsonl"
    summary = json.loads(subprocess.check_output([
        sys.executable, ROOT / "examples/hover.py", "--kx", kx, "--model", file,
        "--record", record], timeout=20))
    replay = invoke("run", file, "--script", record, "--require-success")[-1]
    assert summary["goal"] == replay["goal"] and summary["mass_kg"] == 1.25
    print("ok closed-loop hover after 25% mass increase and exact replay", summary["tick"])


def contact():
    file = tmp / "cup.json"
    model = {"version": 1, "name": "cup", "gravity": 0, "bodies": [
        {"id": "cup", "pos": [0, 0, 0], "half": [0.1] * 3},
        {"id": "box", "pos": [0, 0, 0], "half": [0.1] * 3, "dynamic": True}],
        "drives": [{"id": "grip", "type": "suction", "a": "cup", "b": "box"}]}
    for gap in (0.019, 0.001, 0.0):
        model["bodies"][1]["pos"][1] = 0.2 + gap
        file.write_text(json.dumps(model))
        _, first, second = invoke("run", file, stdin='{"op":"step","ticks":1,"set":{"grip":1}}\n' * 2)
        assert ("cup" in first["bodies"]["box"]["contacts"]) == (gap == 0)
        assert second["drives"]["grip"]["attached"] == (gap == 0)
    arm = invoke("describe", "arm", raw=True)
    arm["drives"][0].update(low=-math.pi, high=math.pi)
    file.write_text(json.dumps(arm))
    assert invoke("run", file)[0]["ok"]
    print("ok speculative contacts excluded and full hinge range supported")


def impulses():
    path = tmp / "impulses.json"
    q = math.sqrt(.5)
    item = dict(id="cube", pos=[0, 0, 0], quat=[0, 0, q, q],
                dynamic=True, density=2, half=[.5, .5, .5])
    base = dict(tick=0, link="cube", impulse=[2, 0, 0])
    model = dict(version=1, name="pulse", gravity=0, bodies=[item],
                 impulses=[base, dict(base, tick=12, point=[.25, 0, 0]),
                           dict(base, tick=12, impulse=[0, 0, 1])])
    path.write_text(json.dumps(model))
    steps = '{"op":"step","ticks":12}\n{"op":"observe"}\n{"op":"step","ticks":1}\n'
    rows = invoke("run", path, stdin=steps)
    assert [s["impulses_applied"] for s in rows] == [0, 1, 1, 3]
    assert rows[1] == rows[2]
    end = rows[-1]["bodies"]["cube"]
    # The rotated local application point lies on +Y. Lz = -0.5 and Izz = 1/3.
    assert math.dist(end["v"], [2, 0, .5]) < .0001 and abs(end["omega"][2] + 1.5) < .002
    assert abs(rows[1]["bodies"]["cube"]["p"][0] - .1) < 1e-5
    assert invoke("run", path, stdin='{"op":"step","ticks":13}\n')[-1] == rows[-1]
    assert invoke("run", path, stdin=steps + '{"op":"reset"}\n' + steps) == rows * 2
    item["inertial"] = dict(mass=2, center=[.2, .1, 0], diagonal=[.4, .4, .4])
    del item["density"]
    model["impulses"] = [base]
    path.write_text(json.dumps(model))
    body = invoke("run", path, stdin=steps)[1]["bodies"]["cube"]
    assert math.hypot(*body["omega"]) < 1e-6
    for bad in [None, [base]*257, [dict(base, tick=2), base], [dict(base, tick=-1)],
                [dict(base, tick=1.5)], [dict(base, impulse=[3, 4])], [dict(base, point=None)],
                [dict(base, unknown=True)], [dict(base, link="gone")]]:
        path.write_text(json.dumps(dict(model, impulses=bad)))
        assert invoke("run", path, code=2)[0]["error"].startswith("bad_impulse")
    print("ok impulse timing, local moment arm, offset COM, grouping, reset and validation")


def recordings():
    blank = tmp / "empty.jsonl"
    initial = invoke("run", "arm", "--record", blank, stdin='{"op":"quit"}\n')
    assert blank.read_bytes() == b"" and invoke("run", "arm", "--script", blank) == initial
    crlf = tmp / "crlf.jsonl"
    crlf.write_bytes(b'\r\n{"op":"observe"}\r\n\r\n{"op":"observe"}')
    assert invoke("run", "arm", "--script", crlf) == initial * 3
    conflict = tmp / "conflict"
    problem = invoke("run", "arm", "--record", conflict / "1.png", "--frames", conflict, code=2)
    assert problem[0]["error"] == "record_is_png" and not conflict.exists()
    big = tmp / "long.jsonl"
    actions = ('{"op":"observe"}'.ljust(16384) + "\n") * 256
    assert invoke("run", "arm", "--record", big, stdin=actions) == initial * 257
    assert big.stat().st_size > 4 * 1024 * 1024
    assert invoke("run", "arm", "--script", big) == initial * 257
    print("ok empty and long recordings, chunk boundaries, CRLF and output collisions")


def gpu():
    for name in invoke("list")[0]["models"]:
        # The long walking trajectory has its own locomotion tests. Sample its
        # first and last poses here without writing every intermediate command.
        if name == "walker":
            end = tmp / "walker.png"
            assert invoke("demo", name, "--capture", end, "--require-success") == invoke("demo", name)
            assert end.stat().st_size > 10000
            continue
        frames = tmp / name
        end = tmp / (name + ".png")
        # Sample the long force-feedback job throughout both lifts and drops.
        # Rendering all 400 individual command boundaries can time out on CI.
        timing = ["--fps", "1"] if name in ("weigh", "route", "watch", "belt_cell", "skew", "compass", "transfer", "fit", "keys", "chimes", "press", "plate", "crane", "air", "xy", "fivebar", "spherical", "roller", "grip") else []
        state = invoke("demo", name, "--frames", frames, *timing, "--capture", end, "--require-success")
        assert state == invoke("demo", name)
        count = 1 + state[-1]["tick"] // state[-1]["hz"] if timing else len(state)
        assert len(list(frames.glob("*.png"))) == count
        for image in [end, *(frames / (str(i) + ".png") for i in range(count))]:
            data = image.read_bytes()
            assert data.startswith(b"\x89PNG\r\n\x1a\n") and len(data) > 10000
            assert struct.unpack(">II", data[16:24]) == (1152, 720)
        assert end.read_bytes() != (frames / "0.png").read_bytes()
        print("ok", name, "GPU frames and headless trace match")
    for name, ray in [("rover", "front"), ("drone", "altimeter")]:
        image = tmp / (ray + ".png")
        result = invoke("demo", name, "--camera", ray, "--capture", image)
        assert result == invoke("demo", name)
        assert image.stat().st_size > 10000 and image.read_bytes() != (tmp / (name + ".png")).read_bytes()
        print("ok", name, "onboard camera", ray)
    image = tmp / "cargo.png"
    pose = invoke("demo", "gantry", "--visual", "parcel", ROOT / "assets/parcel.gltf",
                  "--scale", "1", "--capture", image, "--require-success")
    assert pose == invoke("demo", "gantry")
    assert image.read_bytes() != (tmp / "gantry.png").read_bytes()
    assert invoke("demo", "gantry", "--capture", image, code=2)[0]["error"] == "capture_exists"
    visuals = []
    for link in ("mount", "upper", "forearm", "tool"):
        visuals += ["--visual", link, ROOT / f"assets/arm_{link}.gltf", "--scale", "1"]
    mounted = tmp / "assembly.png"
    trace = invoke("demo", "arm", "--capture", mounted, *visuals)
    assert trace == invoke("demo", "arm") and mounted.read_bytes() != (tmp / "arm.png").read_bytes()
    # A leading scale still applies to the first mesh. Each later scale is independent.
    reduced = tmp / "reduced.png"
    args = ["--scale", ".5", *visuals[:3], *visuals[5:]]
    assert invoke("demo", "arm", "--capture", reduced, *args) == trace
    assert mounted.read_bytes() != reduced.read_bytes()
    bad = tmp / "bad.png"
    for extra, error in [(visuals[:3], "duplicate_visual"), (["--scale", "2"], "bad_option"),
                         (["--visual", "absent", "no"], "unknown_body"),
                         (["--visual", "floor", "missing.glb"], "bad_visual")]:
        result = invoke("demo", "arm", "--capture", bad, *visuals, *extra, code=2)
        assert result[0]["error"] == error and not bad.exists()
    print("ok four glTF mounts, independent scale, input validation and unmodified physics")
    views = tmp / "views"
    lines = "".join(json.dumps({"op":"scan", "ray":ray, "width":17, "height":11}) + "\n"
                    for ray in ("front", "left", "front")) + '{"op":"observe"}\n'
    state = invoke("run", "rover", "--frames", views, "--follow-scan", stdin=lines)
    assert state == invoke("run", "rover", stdin=lines)
    images = [(views / f"{i}.png").read_bytes() for i in range(5)]
    assert images[0] == images[4] and images[1] == images[3] and len(set(images)) == 3
    for i, ray in enumerate(("front", "left"), 1):
        expected = tmp / f"fixed-{ray}.png"
        invoke("run", "rover", "--camera", ray, "--capture", expected)
        assert expected.read_bytes() == images[i]
    automatic = tmp / "automatic.png"
    single = invoke("run", "rover", "--sensors-only", "--capture", automatic)
    assert automatic.read_bytes() == images[1] and "bodies" not in single[0]
    assert invoke("run", "rover", "--follow-scan", code=2)[0]["error"] == "scan_requires_command_frames"
    assert invoke("run", "rover", "--follow-scan", "--frames", views, "--fps", "24",
                  code=2)[0]["error"] == "scan_requires_command_frames"
    print("ok per-scan RGB/depth viewpoints and automatic camera restoration")
    frames = tmp / "fixed-fps"
    actions = '{"op":"observe"}\n{"op":"step","ticks":3}\n{"op":"step","ticks":9}\n'
    actual = invoke("run", "drone", "--frames", frames, "--fps", "24", stdin=actions)
    assert actual == invoke("run", "drone", stdin=actions)
    assert sorted(i.name for i in frames.iterdir()) == ["0.png", "1.png", "2.png"]
    assert invoke("run", "drone", "--frames", frames, "--fps", "23", code=2)[0]["error"] == "bad_fps"
    print("ok constant frame rate across uneven steps and repeated observations")


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("binary", type=Path)
    parser.add_argument("--render", action="store_true")
    opts = parser.parse_args()
    kx = opts.binary.resolve()
    with tempfile.TemporaryDirectory() as directory:
        tmp = Path(directory)
        if opts.render:
            gpu()
        else:
            mechanisms()
            perception()
            reject()
            models()
            contact()
            impulses()
            recordings()
