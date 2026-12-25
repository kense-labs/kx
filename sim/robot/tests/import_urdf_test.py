"""Exercise both local tools through their public CLIs and the real KX simulator."""
import argparse
import json
import math
from pathlib import Path
import subprocess
import sys
import tempfile
import xml.etree.ElementTree as ET

ROOT = Path(__file__).resolve().parents[3]
EXAMPLES = ROOT / "sim/robot/examples"
IMPORT = (sys.executable, ROOT / "tools/import_urdf.py")
SOURCE = EXAMPLES / "inspection.urdf"


def run(*args, stdin=b"", code=0):
    p = subprocess.run(args, capture_output=True, input=stdin, timeout=30)
    assert p.returncode == code, (args, p.returncode, p.stdout[-256:], p.stderr[-512:])
    return p


def inspection(kx, tmp):
    model = tmp / "inspection.json"
    assert not run(*IMPORT, SOURCE, "-o", model).stdout
    original = model.read_bytes()
    assert run(*IMPORT, SOURCE).stdout == original
    run(*IMPORT, SOURCE, "-o", model, code=2)
    assert original == model.read_bytes()
    spec = json.loads(run(kx, "robot", "describe", model).stdout)
    assert spec == json.loads(original)
    bodies = {b["id"]: b for b in spec["bodies"]}
    assert not bodies["pedestal"].get("dynamic")
    assert bodies["post"]["half"] == [0.1, 0.4, 0.1]
    assert math.isclose(bodies["post"]["density"], 93.75)
    assert math.dist(bodies["probe"]["pos"], [0, 0.635, -0.655]) < 1e-8
    swivel, lift, spindle, weld = spec["drives"]
    assert [d["type"] for d in spec["drives"]] == ["hinge", "slide", "spin", "weld"]
    assert swivel["axis"] == [0, 1, 0] and swivel["anchor"] == [0, 0.305, 0]
    assert (lift["low"], lift["high"], lift["rate"], lift["effort"]) == (0, 0.4, 0.8, 100)
    assert spindle["axis"] == [0, 0, -1] and (weld["a"], weld["b"]) == ("head", "probe")
    record = tmp / "motions.jsonl"
    action = b'{"op":"step","ticks":240,"set":{"swivel":0.4,"lift":0.25,"spindle":2.5}}\n'
    cli = (kx, "robot", "run", model)
    trace = run(*cli, "--record", record, stdin=action).stdout
    assert trace == run(*cli, "--script", record).stdout
    start, end = map(json.loads, trace.splitlines())
    assert start["tick"] == 0 and end["tick"] == 240 and end["ok"]
    for link, mass in (("post", 3), ("carriage", 1), ("head", 0.4), ("probe", 0.1)):
        assert math.isclose(start["bodies"][link]["mass"], mass, rel_tol=1e-5)
    drives = end["drives"]
    assert abs(drives["swivel"]["angle"] - 0.4) < 0.01
    assert abs(drives["lift"]["position"] - 0.25) < 0.005
    assert abs(drives["spindle"]["speed"] - 2.5) < 0.05
    separation = math.dist(end["bodies"]["head"]["p"], end["bodies"]["probe"]["p"])
    assert abs(separation - math.hypot(0.21, 0.08)) < 0.002
    print("ok URDF mass, axis conversion, 4 joint types, motion and exact replay")


def quarter_turn(kx, tmp):
    # Reordering declarations must preserve the assembled frame hierarchy.
    tree = ET.parse(SOURCE)
    root = tree.getroot()
    root[:] = list(reversed(root))
    root.find("./joint[@name='swivel']/origin").set("rpy", "0 0 1.5707963267948966")
    spindle = root.find("./joint[@name='spindle']")
    spindle.remove(spindle.find("axis"))  # default is +X in the *joint* frame
    changed, model = tmp / "turned.urdf", tmp / "turned.json"
    tree.write(changed)
    run(*IMPORT, changed, "-o", model)
    spec = json.loads(run(kx, "robot", "describe", model).stdout)
    carriage = next(b for b in spec["bodies"] if b["id"] == "carriage")
    assert math.dist(carriage["pos"], [-0.195, 0.555, 0]) < 1e-8
    assert carriage["half"] == [0.09, 0.09, 0.15]
    assert all("quat" not in b for b in spec["bodies"])
    spindle = next(d for d in spec["drives"] if d["id"] == "spindle")
    assert spindle["axis"] == [-1, 0, 0]
    assert math.dist(spindle["anchor"], [-0.445, 0.555, 0]) < 1e-8
    print("ok URDF nested quarter turns and unordered links")


def tilted(kx, tmp):
    source, model = EXAMPLES / "tilted.urdf", tmp / "tilted.json"
    assert b"--cylinder-hull" in run(*IMPORT, source, code=2).stderr
    conversion = run(*IMPORT, source, "--cylinder-hull", "-o", model)
    assert b"32-sided" in conversion.stderr and b"collision shapes" in conversion.stderr
    scene = json.loads(run(kx, "robot", "describe", model).stdout)
    base, rotor, barrel = scene["bodies"]
    assert [b["rgb"] for b in scene["bodies"]] == [[59, 74, 89], [255, 122, 20], [13, 194, 201]]
    assert len(base["shapes"]) == 2 and len(rotor["shapes"]) == 5
    assert math.dist(rotor["shapes"][1]["pos"], [0, 0, -0.415]) < 1e-10
    assert math.dist(rotor["shapes"][0]["quat"], [0, 0, -math.sin(0.14), math.cos(0.14)]) < 1e-10
    assert "density" in barrel and "inertial" not in barrel and "density" not in rotor
    assert (barrel["radius"], barrel["height"]) == (0.065, 0.2)
    # Independent ROS basis vectors for the rotor's X and Z after roll, pitch, yaw.
    sr, sp, sy = map(math.sin, [0.22, -0.35, 0.47])
    cr, cp, cy = map(math.cos, [0.22, -0.35, 0.47])
    forward = [-sy*cp, -sp, -cy*cp]
    up = [cy*sr - sy*sp*cr, cp*cr, -cy*sp*cr - sy*sr]
    turn, focus = scene["drives"]
    assert math.dist(turn["axis"], up) < 1e-10 and math.dist(focus["axis"], up) < 1e-10
    center = [a + 0.245*x + 0.125*z for a, x, z in zip([0, 0.65, 0], forward, up)]
    assert math.dist(focus["anchor"], center) < 1e-10
    command = b'{"op":"step","ticks":240,"set":{"turn":0.55,"focus":0.08}}\n{"op":"reset"}\n'
    tape = tmp / "tilted.jsonl"
    cli = (kx, "robot", "run", model)
    trace = run(*cli, "--record", tape, stdin=command).stdout
    assert trace == run(*cli, "--script", tape).stdout
    start, end, reset = map(json.loads, trace.splitlines())
    assert start == reset and end["tick"] == 240
    for spec, axis in ((rotor, up), (barrel, forward)):
        initial = start["bodies"][spec["id"]]
        assert math.dist(initial["p"], spec["pos"]) < 1e-6
        # The local +Y axis must line up with the intended spindle axis.
        x, y, z, w = initial["q"]
        assert math.dist([2*(x*y-z*w), 1-2*(x*x+z*z), 2*(y*z+x*w)], axis) < 1e-6
    inertia = start["bodies"]["rotor"]["inertia"]
    assert abs(start["bodies"]["rotor"]["mass"] - 1.6) < 1e-6
    assert math.dist(inertia["center"], [-0.02, 0.01, -0.03]) < 1e-6
    assert math.dist(inertia["diagonal"], [0.051, 0.075, 0.049]) < 1e-6
    assert math.dist(inertia["products"], [-0.001/math.sqrt(2), -0.01, 0.005/math.sqrt(2)]) < 1e-6
    barrel = start["bodies"]["barrel"]
    assert abs(barrel["mass"] - 0.3) < 1e-5
    assert math.hypot(*barrel["inertia"]["center"]) < 1e-6
    assert abs(end["drives"]["turn"]["angle"] - 0.55) < 0.01
    assert abs(end["drives"]["focus"]["position"] - 0.08) < 0.002
    print("ok URDF tilted compound, cylinder, COM, rotated inertia, controls and reset")


def compound(kx, tmp):
    source, model = tmp / "pair.urdf", tmp / "pair.json"
    source.write_text("""<robot name="pair"><link name="bar">
        <collision><origin xyz="-0.3 0 0"/><geometry><sphere radius="0.1"/></geometry></collision>
        <collision><origin xyz="0.3 0 0"/><geometry><sphere radius="0.1"/></geometry></collision>
        <inertial><mass value="2"/>
          <inertia ixx="0.008" iyy="0.188" izz="0.188" ixy="0" ixz="0" iyz="0"/></inertial>
        <visual><geometry><mesh filename="package://missing/model.obj"/></geometry>
          <material name="paint"><color rgba="0.2 0.4 0.6 0.5"/>
          <texture filename="missing.png"/></material></visual>
        <visual><geometry><sphere radius="0.1"/></geometry>
          <material name="other"><color rgba="1 1 1 1"/></material></visual>
    </link></robot>""")
    conversion = run(*IMPORT, source, "-o", model)
    for warning in (b"texture ignored", b"opacity ignored", b"mesh", b"first RGB"):
        assert warning in conversion.stderr
    scene = json.loads(model.read_bytes())
    link, = scene["bodies"]
    assert not scene["drives"] and link["rgb"] == [51, 102, 153]
    assert "density" in link and "inertial" not in link
    body = json.loads(run(kx, "robot", "run", model).stdout)["bodies"]["bar"]
    assert abs(body["mass"] - 2) < 1e-5
    assert math.dist(body["inertia"]["diagonal"], [0.188, 0.188, 0.008]) < 1e-5
    print("ok URDF compound density, parallel axes, visual color and loss warnings")


def shape_limits(kx, tmp):
    source, model = tmp / "limits.urdf", tmp / "limits.json"
    # Sixteen rigid links with sixteen non-overlapping spheres each.
    xml = ['<robot name="limits">']
    for i in range(16):
        xml.append(f'<link name="part{i}"><inertial><mass value="1"/></inertial>')
        for j in range(16):
            xml.append(f'<collision><origin xyz="{(j-7.5)/10} 0 0"/>'
                       '<geometry><sphere radius="0.03"/></geometry></collision>')
        xml.append('</link>')
        if i:
            xml.append(f'<joint name="join{i}" type="fixed"><parent link="part{i-1}"/>'
                       f'<child link="part{i}"/><origin xyz="0 0 0.1"/></joint>')
    source.write_text("".join(xml) + "</robot>")
    run(*IMPORT, source, "-o", model)
    spec = json.loads(run(kx, "robot", "describe", model).stdout)
    assert sum(len(b["shapes"]) for b in spec["bodies"]) == 256
    state = json.loads(run(kx, "robot", "run", model).stdout)
    assert len(state["bodies"]) == 16
    assert all(abs(b["mass"] - 1) < 1e-5 for b in state["bodies"].values())
    source.write_text("".join(xml) + """<link name="extra">
        <collision><geometry><sphere radius="0.1"/></geometry></collision>
        <inertial><mass value="1"/></inertial></link>
        <joint name="extra_weld" type="fixed"><parent link="part15"/><child link="extra"/></joint>
        </robot>""")
    assert b"256 shapes" in run(*IMPORT, source, code=2).stderr
    print("ok URDF 256 shapes accepted, 257 rejected")


def reject(tmp):
    original = SOURCE.read_text()
    bad, model = tmp / "bad.urdf", tmp / "invalid.json"
    post = original[original.index("<inertial>"):original.index("</inertial>") + len("</inertial>")]
    cases = [
        ('<robot name=', '<!DOCTYPE robot><robot name=', "DTD"),
        ('<link name="post">', '<link name="pedestal">', "duplicate link"),
        ('<link name="head">', '<link name="head"><visual/>', "visual"),
        ('size="0.8 0.8 0.3"', 'size="0.8 0 0.3"', "box size"),
        ('sphere radius="0.05"', 'cylinder radius="0.05"', "cylinder"),
        ('radius="0.05"', 'radius="NaN"', "radius"),
        ('<mass value="3"/>', '', "missing <mass>"),
        ('<mass value="3"/>', '<mass value="1000001"/>', "mass"),
        ('<mass value="3"/>', '<mass value="-1"/>', "mass"),
        (post, '<inertial><origin xyz="0 0 0.4"/><mass value="300000"/></inertial>', "density"),
        (post, '<inertial><mass value="3"/></inertial>', "center of mass"),
        ('ixx="0.17"', 'ixx="0.001"', "inertia"),
        ('ixy="0"', 'ixy="0.2"', "inertia"),
        ('<link name="post">', '<link name="post">' +
            '<collision><geometry><sphere radius="0.1"/></geometry></collision>' * 16, "collisions"),
        ('<link name="post">', '<link name="post"><visual><geometry><sphere radius="1"/></geometry>'
            '<material name="undefined"/></visual>', "unknown material"),
        ('<link name="post">', '<link name="post"><visual><geometry><sphere radius="1"/></geometry>'
            '<material name="tint"><color rgba="1 0 0 2"/></material></visual>', "rgba"),
        ('sphere radius="0.05"', 'mesh filename="missing.obj"', "mesh"),
        ('<parent link="head"/>', '<parent link="absent"/>', "invalid joint links"),
        ('<parent link="pedestal"/>', '<parent link="head"/>', "cycle"),
        ('<child link="probe"/>', '<child link="carriage"/>', "multiple parents"),
        ('type="fixed"', 'type="floating"', "joint type"),
        ('xyz="0 0 0.305"', 'rpy="0 nan 0"', "rpy"),
        ('<axis xyz="0 0 1"/>', '<axis xyz="0 0 0"/>', "joint axis"),
        ('<limit lower="-1.5"', '<mimic joint="lift"/><limit lower="-1.5"', "mimic"),
        ('lower="-1.5"', 'lower="1.5"', "lower"),
        ('velocity="4"', 'velocity="0"', "velocity"),
        ('effort="10"', 'lower="0" effort="10"', "lower"),
    ]
    for before, after, message in cases:
        assert before in original
        bad.write_text(original.replace(before, after, 1))
        result = run(*IMPORT, bad, "-o", model, code=2)
        assert message in result.stderr.decode(), (before, result.stderr)
        assert not result.stdout and not model.exists()
    print("ok URDF rejected", len(cases), "unsupported or invalid models")


def parking(kx, tmp):
    park = (sys.executable, EXAMPLES / "park.py", "--kx", kx)
    folder = tmp / "park"
    result = json.loads(run(*park, "--out", folder).stdout)
    assert result["exact_replay"] and result["position_error_m"] <= 0.02
    assert result["baseline_error_m"] > result["position_error_m"]
    assert (folder / "observations.jsonl").read_bytes() == (folder / "replay.jsonl").read_bytes()
    lost = tmp / "lost"
    assert b"lost the wall" in run(*park, "--out", lost, "--front-range", "0.1", code=1).stderr
    actions = (lost / "actions.jsonl").read_text().splitlines()
    assert actions and all(json.loads(a)["set"] == {"left": 0, "right": 0} for a in actions)
    assert b"outside tolerance" in run(*park, "--out", tmp / "strict", "--max-error", "0.0001", code=1).stderr
    print("ok loaded rover parking, replay, loss braking and error threshold")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("kx", type=Path)
    kx = parser.parse_args().kx.resolve()
    with tempfile.TemporaryDirectory() as directory:
        tmp = Path(directory)
        inspection(kx, tmp)
        quarter_turn(kx, tmp)
        tilted(kx, tmp)
        compound(kx, tmp)
        shape_limits(kx, tmp)
        reject(tmp)
        parking(kx, tmp)
