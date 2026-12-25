"""Black-box checks for joint force/torque sensors and a friction-gripper scale."""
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
LIMITED = ("--sensors-only", "--noise-mm", "2", "--dropout", "0.05", "--seed", "40")
Z = [0, 0, 0]
H = math.sqrt(0.5)
INVALID = dict(valid=False, force=Z, torque=Z)


def step(n, **targets):
    return dict(op="step", ticks=n, set=targets)


def run(model, commands, *options, code=0):
    path.write_text(json.dumps(model))
    data = "".join(json.dumps(c) + "\n" for c in commands).encode()
    p = subprocess.run([KX, "robot", "run", path, *options], input=data, capture_output=True, timeout=20)
    assert p.returncode == code, (p.stdout[-600:], p.stderr)
    return p.stdout


def rows(model, commands, *options):
    states = list(map(json.loads, run(model, commands, *options).splitlines()))
    assert len(states) == len(commands) + 1
    for state in states:
        assert state["ok"] and state["hz"] == 120
        for sample in state["wrench"].values():
            assert sample.keys() == {"valid", "force", "torque"}
            if not state["tick"] or not sample["valid"]:
                assert sample == INVALID
    return states


def fixture(kind="hinge", axis=(0, 1, 0), center=(0.25, -0.2, 0.1), **settings):
    drive = dict(type=kind, id="joint", a="base", b="payload")
    if kind in ("hinge", "spin", "slide"):
        drive.update(axis=axis, anchor=Z)
    if kind in ("hinge", "slide"):
        drive.update(low=-2, high=2)
    drive.update(settings)
    # A 0.2 m cube of density 125 kg/m^3 weighs 9.81 N.
    return dict(version=1, name="scale", bodies=[
        dict(id="base", pos=Z, half=[0.1]*3),
        dict(id="payload", pos=center, half=[0.1]*3, dynamic=True, density=125)],
        drives=[drive], wrench_sensors=[dict(id="wrist", drive="joint")])


def cross(a, b):
    return [a[1]*b[2]-a[2]*b[1], a[2]*b[0]-a[0]*b[2], a[0]*b[1]-a[1]*b[0]]


def rotate(q, v):
    c = cross(q, v)
    return [x + 2*(q[3]*y + z) for x, y, z in zip(v, c, cross(q, c))]


def close(actual, expected, tolerance=0.001):
    assert math.dist(actual, expected) < tolerance, (actual, expected)


def static_loads():
    models = [
        fixture("weld"), fixture("spin"), fixture(), fixture(axis=[0, 0, 1]),
        fixture("slide", [0, 0, 1]), fixture("slide", [1, -1, 1]),
        # Force each stop to carry the load in excess of the motor's 1 N.
        fixture("slide", [0, 1, 0], low=0, effort=1),
        fixture("slide", [0, -1, 0], high=0, effort=1),
    ]
    for model in models:
        final = rows(model, [step(240)])[-1]
        wrench = final["wrench"]["wrist"]
        assert wrench["valid"]
        # Finite stiffness lets the body tilt slightly. Transform the force
        # to world coordinates, and use the known local anchor-to-COM arm.
        close(rotate(final["bodies"]["payload"]["q"], wrench["force"]), [0, 9.81, 0])
        close(wrench["torque"], cross(model["bodies"][1]["pos"], wrench["force"]))
    # A non-vertical applied force with a known line of action exercises
    # all six signed channels and disambiguates the pivot from the COM.
    model = fixture("weld", center=[0.1, -0.2, 0.04])
    model["gravity"] = 0
    model["drives"].append(dict(type="thrust", id="jet", a="payload",
                                anchor=[0.08, -0.05, 0.03], axis=[3, -4, 5], high=10))
    wrench = rows(model, [step(240, jet=math.sqrt(50))])[-1]["wrench"]["wrist"]
    close(wrench["force"], [-3, 4, -5])
    close(wrench["torque"], [0.97, 0.69, -0.03])
    model = fixture("suction", center=[0, 0.2, 0])
    _, free, held, released = rows(model, [step(60), step(120, joint=1), step(1, joint=0)])
    assert free["wrench"]["wrist"] == released["wrench"]["wrist"] == INVALID
    close(held["wrench"]["wrist"]["force"], [0, 9.81, 0])
    print("ok wrench static force, off-axis moments, both slide limits, suction attachment and release")


def moving_wrist():
    model = fixture(axis=[0, 0, 1], center=[0, -0.2, 0])
    model["wrench_sensors"].append(dict(id="side", drive="joint", quat=[H, 0, 0, H]))
    model["rays"] = [dict(id="probe", link="base", start=[0, 0, 0.2], axis=[0, 0, 1])]
    move = dict(joint=math.pi/2)
    commands = [step(1, **move), step(17), dict(op="observe"),
                dict(op="scan", ray="probe", width=2, height=2),
                step(222), dict(op="reset"), step(240, **move)]
    full = rows(model, commands)
    hidden = rows(model, commands, *LIMITED)
    dense = rows(model, [step(1, **move)] + [step(1)]*239, *LIMITED)
    for state, limited in zip(full, hidden):
        assert state["wrench"] == limited["wrench"] == dense[state["tick"]]["wrench"]
        assert limited.keys() <= {"v", "ok", "scene", "hz", "tick", "wrench", "rays", "drives", "scan"}
        assert "payload" not in json.dumps(limited)
        wrist, side = (state["wrench"][k] for k in ("wrist", "side"))
        for field in ("force", "torque"):
            x, y, z = wrist[field]
            close(side[field], [x, z, -y])
    assert full[-2] == full[0] and full[-1] == full[5]
    wrist = full[-1]["wrench"]["wrist"]
    close(wrist["force"], [9.81, 0, 0])
    close(wrist["torque"], [0, 0, 1.962])
    # A continuous spin crosses the quaternion sign boundary. The
    # supporting couple must keep the same sign in payload coordinates.
    spinning = fixture("spin", center=[0.15, -0.1, 0])
    before, after = rows(spinning, [step(300, joint=1), step(180)])[1:]
    assert before["drives"]["joint"]["angle"] > 0 > after["drives"]["joint"]["angle"]
    for state in (before, after):
        assert state["wrench"]["wrist"]["torque"][2] > 1
    print("ok wrench rotating body and sensor, spin, scans, split commands and reset")


def gripper():
    model = json.loads((ROBOT / "scenes/gripper.json").read_text())
    commands = list(map(json.loads, (ROBOT / "tasks/gripper.jsonl").read_text().splitlines()))
    original = run(model, commands)
    assert b'"wrench"' not in original and original == run(dict(model, wrench_sensors=[]), commands)
    model["wrench_sensors"] = [dict(id="wrist", drive="yaw")]
    audit = rows(model, commands)
    for state, baseline in zip(audit, map(json.loads, original.splitlines())):
        assert {k: v for k, v in state.items() if k != "wrench"} == baseline

    def measure(request):
        stream = [request()] + [request(**c) for c in commands]
        samples = {s["tick"]: s["wrench"]["wrist"] for s in stream}
        tare, raised, released = (samples[t]["force"][1] for t in (96, 902, 1908))
        assert abs(tare-released) < 0.05
        return (raised-tare)/9.81

    mass = run_policy([KX, "robot", "run", path, *LIMITED], path.parent, measure)
    states = list(map(json.loads, (path.parent / "replay.jsonl").read_bytes().splitlines()))
    assert [s["wrench"] for s in states] == [s["wrench"] for s in audit]
    contacts = {s["tick"]: set(s["bodies"]["piece"]["contacts"]) for s in audit}
    assert contacts[96] == {"plate"} and contacts[902] == {"finger1", "finger2"} and contacts[1908] == {"tray"}
    piece = next(body for body in model["bodies"] if body["id"] == "piece")
    expected = piece["density"]*8*math.prod(piece["half"])
    assert abs(mass-expected) < 0.002, (mass, expected)
    print(f"ok wrench tare and friction grasp {mass:.5f} kg vs {expected:.5f} kg, byte-exact sensor replay")


def invalid_models():
    model = fixture()
    model["drives"].extend([dict(id="fan", type="thrust", a="payload", axis=[0, 1, 0], anchor=Z, high=10),
                            dict(id="belt", type="belt", a="base", axis=[1, 0, 0], high=1)])
    mount = model["wrench_sensors"][0]
    many = [dict(mount, id=f"sensor{i}") for i in range(33)]
    assert len(rows(dict(model, wrench_sensors=many[:32]), [step(1)])[-1]["wrench"]) == 32
    for invalid in (None, {}, many, [mount, mount], [0], [{}], [dict(mount, id="bad id")],
                    [dict(mount, drive="missing")], [dict(mount, drive="fan")], [dict(mount, drive="belt")],
                    [dict(mount, pos=Z)], [dict(mount, quat=Z)], [dict(mount, quat=[0]*4)]):
        error = json.loads(run(dict(model, wrench_sensors=invalid), [], code=2))
        assert not error["ok"] and error["error"] in ("bad_wrench", "bad_wrench_count")
    print("ok wrench schema, count, joint requirements and invalid mount orientations")


with tempfile.TemporaryDirectory() as directory:
    path = Path(directory) / "model.json"
    static_loads()
    moving_wrist()
    gripper()
    invalid_models()
