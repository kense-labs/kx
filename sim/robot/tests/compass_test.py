"""Measure a translating swing arm, then give its anonymous motors to the shared policy."""
import json
import math
from pathlib import Path
import subprocess
import sys
import tempfile


ROOT = Path(__file__).resolve().parents[3]
EXAMPLES = ROOT / "sim/robot/examples"
sys.path.insert(0, str(EXAMPLES))
import panel
import panel_compass
import route


KX = Path(sys.argv[1] if len(sys.argv) > 1 else "./build/kx").resolve()
SCAN = dict(op="scan", ray="eye", width=128, height=96, rgb=True)
POINTS = [(x, z) for x in (-1.27, 0, 1.27) for z in (-.78, .78)] + [(0, panel.HOME)]


def motors(scene, x, z):
    # Test oracle only. Determine the actual pivot from the generated JSON
    # and solve the circular path on the home side of the hinge.
    slide, = (d for d in scene["drives"] if d["b"] == "carriage")
    hinge, = (d for d in scene["drives"] if d["b"] == "swing")
    assert slide["type"] == "slide" and hinge["type"] == "hinge" and slide["b"] == hinge["a"]
    px, _, pz = hinge["anchor"]
    radius = math.hypot(px, panel.HOME-pz)
    dx = math.copysign(math.sqrt(radius**2 - (pz-z)**2), -px)
    # Signed angle in XZ from the home vector to the desired arm vector.
    turn = math.atan2((panel.HOME-pz)*dx+px*(z-pz), -px*dx+(panel.HOME-pz)*(z-pz))
    q = {slide["id"]: (x-px-dx)*slide["axis"][0], hinge["id"]: turn*hinge["axis"][1]}
    assert q.keys() == {"m0", "m1"}
    for drive in (slide, hinge):
        assert drive["low"] < q[drive["id"]] < drive["high"]
    return q


def packed(rgb):
    r, g, b = rgb
    return (r << 16) | (g << 8) | b


def marker(row):
    # Every ray through the inner 80 mm radius of the 94 mm tracking disc
    # should see the marker, even when looking obliquely at a table corner.
    scan, (x, y, z) = row["scan"], row["bodies"]["tip"]["p"]
    w, h = scan["width"], scan["height"]
    height = (scan["eye"][1] - (y+.56)) * math.tan(scan["fov_y"]/2)
    count = 0
    for j in range(h):
        dz = ((j+.5)*2/h-1)*height-z
        if abs(dz) >= .08:
            continue
        for i in range(w):
            dx = ((i+.5)*2/w-1)*height*scan["aspect"]-x
            if math.hypot(dx, dz) < .08:
                assert scan["rgb"][j*w+i] == packed(panel.MARKER)
                count += 1
    assert count >= 20, count


def run(model, scene, commands, *flags):
    model.write_text(json.dumps(scene))
    script = "".join(json.dumps(c)+"\n" for c in commands)
    p = subprocess.run([KX, "robot", "run", model, *flags], text=True, input=script,
                       capture_output=True, timeout=20)
    assert p.returncode == 0, (p.returncode, p.stdout[-1200:], p.stderr[-300:])
    rows = list(map(json.loads, p.stdout.splitlines()))
    assert len(rows) == len(commands)+1
    return rows


def reach(model):
    layouts, directions, sides, lengths = set(), set(), set(), set()
    for rig in range(10):
        scene = route.machine("compass", seed=19, rig=rig)
        drives = scene["drives"]
        layouts.add(tuple(d["type"] for d in drives[:2]))
        slide, = (d for d in drives[:2] if d["type"] == "slide")
        hinge, = (d for d in drives[:2] if d["type"] == "hinge")
        directions.add((slide["axis"][0], hinge["axis"][1]))
        px, _, pz = hinge["anchor"]
        sides.add(px > 0)
        lengths.add(round(math.hypot(px, pz-panel.HOME), 3))
        commands = []
        for x, z in POINTS:
            commands.extend((dict(op="step", ticks=330, set=motors(scene, x, z)), SCAN))
        rows = run(model, scene, commands)
        assert rows[0]["bodies"]["tip"]["p"] == [0, .56, panel.HOME]
        for (x, z), row in zip(POINTS, rows[2::2]):
            tip = row["bodies"]["tip"]["p"]
            assert math.dist(tip[::2], (x, z)) < .001 and abs(tip[1]-.56) < .005, (rig, x, z, tip)
            assert all(not row["bodies"][name]["contacts"] for name in ("carriage", "swing", "tip"))
            marker(row)
    assert len(layouts) == 2 and len(directions) == 4 and len(sides) == 2 and len(lengths) >= 5
    print("ok 10 assemblies, both drive orders and mirrors, 70 physical stops with unobstructed tip")


def taps(model):
    for rig in (0, 3):
        scene = panel_compass.machine(42, panel.ORDER, rig)
        assert scene == panel.machine("compass", 42, panel.ORDER, rig)
        keys = {b["id"]: b["pos"] for b in scene["bodies"] if b["id"] in panel.PALETTE}
        commands = [SCAN]
        for name in panel.ORDER:
            x, _, z = keys[name]
            commands.extend((dict(op="step", ticks=240, set=motors(scene, x, z)),
                             dict(op="step", ticks=90, set={"tap": .23}),
                             dict(op="step", ticks=90, set={"tap": 0})))
        rows = run(model, scene, commands, "--require-held")
        assert set(map(packed, panel.PALETTE.values())) <= set(rows[1]["scan"]["rgb"])
        marker(rows[1])
        for name, pressed, lifted in zip(panel.ORDER, rows[3::3], rows[4::3]):
            assert pressed["bodies"]["tip"]["contacts"] == [name]
            assert pressed["touch"]["tip"]["contact"] and pressed["touch"]["tip"]["force"] > 0
            assert not lifted["touch"]["tip"]["contact"]
        assert rows[-1]["passed"] == 2*len(panel.ORDER)
    print("ok all key colours initially visible, physical press and release on both mountings")


def anonymous(folder):
    for seed, post in [(0, "fixed"), (3, "returning")]:
        out = folder / f"case{seed}"
        cmd = [sys.executable, "-B", ROOT / "tools/robot_task.py", "compass", route.DEFAULT,
               "--discover", "--rig", str(seed), "--seed", str(seed), "--post", post,
               "--out", out, "--kx", KX]
        result = subprocess.run(cmd, capture_output=True, timeout=45)
        assert result.returncode == 0, (result.stdout[-1200:], result.stderr[-300:])
        report = json.loads(result.stdout)
        assert report["discover"] and report["success"] and not report["policy_stop"]
        assert report["replay_identical"] and report["passed"] == 6
        assert report["safety"]["violation_at"] == -1
        assert not (out / "calibration.json").exists()
        with (out / "observations.jsonl").open() as stream:
            start = json.loads(next(stream))
            assert start["scene"] == "episode" and "goal" not in start and "bodies" not in start
            assert len(start["drives"]) == 3 and not {"m0", "m1", "tap"} & start["drives"].keys()
            assert "eye" not in start["rays"]
        contacts = {item["pair"][1]: item["ticks"] for item in report["touch_pairs"]}
        assert contacts["violet"] == 0 and all(contacts[name] > 0 for name in ("red", "blue", "gold"))
        assert report["goal"]["held"] >= report["goal"]["hold"]
    print("ok shared policy with anonymous drives, no stored calibration, fixed and returning obstacle")


if __name__ == "__main__":
    with tempfile.TemporaryDirectory() as temp:
        folder = Path(temp)
        reach(folder / "arm.json")
        taps(folder / "arm.json")
        anonymous(folder)
