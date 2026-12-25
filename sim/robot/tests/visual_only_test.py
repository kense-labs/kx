"""An optical landmark must never become a platform, obstacle or contact."""
import argparse
import json
import math
from pathlib import Path
import subprocess
import tempfile


SCAN = dict(op="scan", ray="eye", width=3, height=3, rgb=True)
RED = [238, 34, 17]


def fixture(**geometry):
    # The probe falls through the marker off the optical axis. With a real
    # platform it rests at y=.4. Without support it lands on the floor at y=.1.
    marker = dict(id="marker", pos=[0, .15, 0], rgb=RED, visual_only=True,
                  **(geometry or dict(radius=.45, height=.3)))
    goal = dict(link="probe", point=[.2, .1, 0], radius=.02, max_speed=.01, hold=2)
    return dict(version=1, name="marks", bodies=[
        dict(id="floor", pos=[0, -.1, 0], half=[2, .1, 2], rgb=[123]*3),
        dict(id="camera", pos=[0, 2.2, 0], half=[.1]*3),
        dict(id="probe", pos=[.2, .85, 0], half=[.1]*3, dynamic=True, density=125),
        marker], goal=goal, tactile=["probe"], touch_pairs=[["probe", "floor"]],
        rays=[dict(id="eye", link="camera", axis=[0, -1, 0], start=[0, -.2, 0], range=5)],
        checkpoints=[dict(goal, id="land", contact=["floor"], exclusive=True)])


def run(scene, commands=(), *flags, error=None):
    model.write_text(json.dumps(scene))
    data = "".join(json.dumps(cmd)+"\n" for cmd in commands)
    process = subprocess.run([kx, "robot", "run", model, *flags], input=data,
                             capture_output=True, text=True, timeout=20)
    rows = [json.loads(line) for line in process.stdout.splitlines()]
    assert process.returncode == (2 if error else 0), (error, process.stderr[-500:], rows[-1:])
    if error:
        assert len(rows) == 1 and rows[0]["error"] == error, (error, rows)
    else:
        assert len(rows) == len(commands)+1
    return rows


def physics():
    commands = [dict(op="step", ticks=1)]*120
    empty = fixture()
    empty["bodies"].pop()
    reference = run(empty, commands, "--require-held")
    floor = reference[0]["rays"]["eye"]
    assert floor["hit"] == "floor" and math.isclose(floor["distance"], 2, abs_tol=1e-5)
    assert reference[-1]["bodies"]["probe"]["contacts"] == ["floor"]
    assert reference[-1]["passed"] == 1 and reference[-1]["goal"]["success"]
    assert reference[-1]["touch"]["probe"]["force"] > 9
    shapes = [({}, 1.7), (dict(half=[.45, .15, .45]), 1.7), (dict(radius=.35), 1.5),
              (dict(shapes=[dict(pos=[.2, 0, 0], half=[.12]*3),
                            dict(pos=[0, .05, 0], radius=.08, height=.2)]), 1.7)]
    for geometry, distance in shapes:
        scene = fixture(**geometry)
        trace = run(scene, commands, "--require-held")
        for tick, (actual, expected) in enumerate(zip(trace, reference)):
            assert actual["tick"] == tick
            assert actual["bodies"]["probe"] == expected["bodies"]["probe"], (geometry, tick)
            for field in ("touch", "goal", "checkpoints", "touch_pairs"):
                assert actual[field] == expected[field], (geometry, tick, field)
        assert trace[42]["touch"]["probe"] == dict(contact=False, force=0)
        assert trace[-1]["bodies"]["probe"]["contacts"] == ["floor"]
        normal = run(scene, [SCAN])[-1]
        eye = normal["rays"]["eye"]
        assert eye["hit"] == "marker" and math.isclose(eye["distance"], distance, abs_tol=1e-5)
        scan = normal["scan"]
        assert scan["labels"][scan["ids"][4]] == "marker"
        assert scan["distances"][4] == eye["distance"] and scan["rgb"][4] == 0xEE2211
        limited = run(scene, [SCAN], "--sensors-only")[-1]
        assert limited["rays"]["eye"] == dict(distance=eye["distance"])
        assert limited["scan"] == {key: scan[key] for key in
                                   ("ray", "width", "height", "fov_y", "aspect", "distances", "rgb")}
        assert "marker" not in json.dumps(limited)
    print("ok box, cylinder, sphere and compound visible in ray and RGB-D, unchanged 120-tick physics")

    solid = fixture()
    del solid["bodies"][-1]["visual_only"]
    control = run(solid, commands)
    solid["bodies"][-1]["visual_only"] = False
    assert run(solid, commands) == control
    last = control[-1]
    assert last["bodies"]["probe"]["contacts"] == ["marker"]
    assert abs(last["bodies"]["probe"]["p"][1] - .4) < .01
    assert last["touch"]["probe"]["contact"] and not last["goal"]["success"]
    print("ok omitted and false flags are identical and support a physical load")


def validation():
    for value in [None, 0, 1, "true", {}, []]:
        scene = fixture()
        scene["bodies"][-1]["visual_only"] = value
        run(scene, error="bad_body")
    scene = fixture()
    scene["bodies"][-1]["dynamic"] = True
    run(scene, error="bad_body")
    scene = fixture()
    for drive in [dict(type="belt", a="marker", axis=[1, 0, 0], high=1),
                  dict(type="weld", a="marker", b="probe"), dict(type="weld", a="probe", b="marker")]:
        run(dict(scene, drives=[dict(drive, id="drive")]), error="bad_drive")
    for field in ("avoid_pairs", "touch_pairs"):
        for pair in (["probe", "marker"], ["marker", "probe"]):
            run(dict(scene, **{field: [pair]}), error="bad_"+field)
    for fields in [dict(contact="marker"), dict(contact=["floor", "marker"]),
                   dict(avoid_contact=["marker"]), dict(link="marker")]:
        stage = dict(scene["goal"], id="check", **fields)
        run(dict(scene, checkpoints=[stage]), error="bad_checkpoint")
    run(dict(scene, goal=dict(scene["goal"], link="marker")), error="bad_goal")
    run(dict(scene, impulses=[dict(link="marker", tick=0, impulse=[1, 0, 0])]), error="bad_impulse")
    run(dict(scene, tactile=["probe", "marker"]), error="bad_tactile")
    print("ok strict boolean, static-only, invalid drives, safety rules, checkpoints, impulses and tactile")


def render():
    images = []
    for i, color in enumerate([RED, RED, [17, 238, 34]]):
        scene = fixture()
        scene["bodies"][-1]["rgb"] = color
        path = model.with_name(f"view{i}.png")
        result = run(scene, [SCAN], "--sensors-only", "--camera", "eye", "--capture", path)
        assert result == run(scene, [SCAN], "--sensors-only")
        png = path.read_bytes()
        assert png.startswith(b"\x89PNG\r\n\x1a\n")
        images.append(png)
    assert images[0] == images[1] != images[2]
    print("ok onboard GPU capture reproduces authored marker colour changes, identical sensor output")


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("kx", type=Path, nargs="?", default=Path("./build/kx"))
    parser.add_argument("--gpu", action="store_true", help="run only the onboard GPU capture check")
    args = parser.parse_args()
    kx = args.kx.resolve()
    with tempfile.TemporaryDirectory() as folder:
        model = Path(folder) / "markers.json"
        if args.gpu:
            render()
        else:
            physics()
            validation()
