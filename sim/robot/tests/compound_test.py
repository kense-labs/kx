"""Exercise KX model JSON, mass data, compound contacts and joint frames via the CLI."""
import argparse
import json
import math
from pathlib import Path
import subprocess
import tempfile


R = math.sqrt(0.5)
X90 = [R, 0, 0, R]
Y90 = [0, R, 0, R]
Z90 = [0, 0, R, R]
ZERO = [0, 0, 0]


def step(ticks, **controls):
    return dict(op="step", ticks=ticks, set=controls)


def close(actual, expected, tolerance=1e-4):
    assert abs(actual - expected) < tolerance, (actual, expected)


def test_contacts(run):
    # Both feet rest on the same body via two independent contact manifolds.
    # The other load reaches only the belt's second shape.
    floor = dict(id="floor", pos=[0, -0.1, 0], shapes=[
        dict(pos=[x, 0, 0], half=[0.1, 0.1, 2]) for x in (-0.3, 0.3)])
    bridge = dict(id="bridge", pos=[0, 0.3, 0], dynamic=True, shapes=[
        dict(pos=[x, 0, 0], half=[0.08, 0.1, 0.08]) for x in (-0.3, 0.3)])
    load = dict(id="load", pos=[0.3, 0.3, -0.6], dynamic=True, half=[0.08, 0.1, 0.08])
    belt = dict(id="belt", type="belt", a="floor", axis=[0, 0, 1], high=1)
    start, rest, moving, stopped, reverse = run([floor, bridge, load], [
        step(120), step(90, belt=0.5), step(60, belt=0), step(90, belt=-0.5)], drives=[belt])
    for name in ("bridge", "load"):
        assert start["bodies"][name]["contacts"] == []
        for row, speed in ((rest, 0), (moving, 0.5), (stopped, 0), (reverse, -0.5)):
            body = row["bodies"][name]
            assert body["contacts"] == ["floor"], body
            close(body["p"][1], 0.1, 0.002)
            close(body["v"][2], speed, 0.01)
        assert moving["bodies"][name]["p"][2] - rest["bodies"][name]["p"][2] > 0.3
        assert stopped["bodies"][name]["p"][2] - reverse["bodies"][name]["p"][2] > 0.3
    print("ok deduplicated contacts, both tracks start under load, stop and reverse")


def test_suction(run):
    floor = dict(id="floor", pos=[0, -0.1, 0], half=[2, 0.1, 2])
    # Only the small pads, both second in their shape arrays, can meet.
    pad = dict(half=[0.06, 0.02, 0.06])
    cup = dict(id="cup", pos=[0, 0.64, 0], dynamic=True, shapes=[
        dict(half=[0.08, 0.04, 0.08]), dict(pad, pos=[0, -0.08, 0])])
    box = dict(id="box", pos=[0, 0.12, 0], dynamic=True, shapes=[
        dict(half=[0.15, 0.1, 0.15]), dict(pad, pos=[0, 0.12, 0])])
    lift = dict(id="lift", type="slide", a="floor", b="cup", axis=[0, 1, 0],
                anchor=cup["pos"], low=-0.34, high=0.3, effort=100, rate=1)
    grip = dict(id="grip", type="suction", a="cup", b="box")
    _, gap, down, attach, up, released = run([floor, cup, box], [
        step(10, grip=1), step(120, lift=-0.32, grip=0), step(1, grip=1),
        step(180, lift=0.2), step(120, grip=0)], drives=[lift, grip])
    assert not gap["drives"]["grip"]["attached"]
    assert down["bodies"]["cup"]["contacts"] == ["box"]
    assert sorted(down["bodies"]["box"]["contacts"]) == ["cup", "floor"]
    assert down["bodies"]["cup"]["p"][1] - down["bodies"]["box"]["p"][1] > 0.22
    assert attach["drives"]["grip"]["attached"] and up["drives"]["grip"]["attached"]
    assert up["bodies"]["box"]["p"][1] > 0.55 and up["bodies"]["box"]["contacts"] == []
    assert not released["drives"]["grip"]["attached"]
    assert released["bodies"]["box"]["contacts"] == ["floor"]
    print("ok suction across secondary pads, lift and release")


def test_cylinders(run):
    sensor = dict(id="sensor", pos=ZERO, half=[0.1] * 3)
    shape = dict(radius=0.2, height=1.2, pos=[0.25, 0.1, -0.3])
    upright = dict(id="upright", pos=[1, 2, 3], shapes=[shape], dynamic=True, density=10)
    # Local Z rotation takes +Y to -X, then the body rotation takes -X to +Z.
    turned = dict(upright, id="turned", pos=[-1, 2, 1], quat=Y90,
                  shapes=[dict(shape, quat=Z90, pos=[0.2, 0.25, 0.3])])
    checks = [
        ("bottom", [1.25, 0, 2.7], [0, 1, 0], "upright", 1.5),
        ("top", [1.25, 4, 2.7], [0, -1, 0], "upright", 1.3),
        ("side", [3, 2.1, 2.7], [-1, 0, 0], "upright", 1.55),
        ("front", [-0.7, 2.25, 2.4], [0, 0, -1], "turned", 1.0),
        ("back", [-0.7, 2.25, -0.8], [0, 0, 1], "turned", 1.0),
    ]
    rays = [dict(id=name, link="sensor", start=p, axis=a) for name, p, a, _, _ in checks]
    first, reset = run([sensor, upright, turned], [dict(op="reset")], gravity=0, rays=rays)
    assert first == reset
    for name, _, _, body, distance in checks:
        ray = first["rays"][name]
        assert ray["hit"] == body, ray
        close(ray["distance"], distance, 0.002)
    for model, axis in ((upright, 1), (turned, 0)):
        body = first["bodies"][model["id"]]
        mass = 10 * math.pi * 0.2**2 * 1.2
        close(body["mass"], mass)
        assert math.dist(body["inertia"]["center"], model["shapes"][0]["pos"]) < 1e-5
        # The 32-sided hull approximates the axial moment of a solid cylinder.
        close(body["inertia"]["diagonal"][axis], mass * 0.2**2 / 2, 0.0004)
    print("ok cylinder cap and side rays, composed rotations, local centroid, mass and reset")


def test_inertia(run):
    # At 125 kg/m^3 the two boxes weigh 1 and 2 kg. The second is turned
    # through 90 degrees, exchanging its local X and Y moments.
    pair = dict(id="pair", pos=ZERO, dynamic=True, density=125, shapes=[
        dict(pos=[-0.45, 0, 0], half=[0.1] * 3),
        dict(pos=[0.45, 0, 0], half=[0.2, 0.1, 0.1], quat=Z90)])
    body = run([pair])[0]["bodies"]["pair"]
    close(body["mass"], 3)
    assert math.dist(body["inertia"]["center"], [0.15, 0, 0]) < 1e-5
    assert math.dist(body["inertia"]["diagonal"], [0.04, 0.56, 0.58]) < 1e-5

    explicit = dict(mass=4, center=[0.12, 0.17, 0.03], diagonal=[1.2, 1.3, 1.4],
                    products=[0.06, -0.04, 0.17])
    part = dict(id="part", pos=[1, 2, 3], dynamic=True, inertial=explicit, quat=Z90,
                shapes=[dict(radius=0.2), dict(half=[0.1, 0.2, 0.3], pos=[0.5, 0, 0])])
    thrust = dict(id="force", type="thrust", a="part", anchor=explicit["center"], axis=[1, 0, 0], high=10)
    start, end = run([part], [step(120, force=8)], gravity=0, drives=[thrust])
    body = start["bodies"]["part"]
    close(body["mass"], 4)
    for key in ("center", "diagonal", "products"):
        assert math.dist(body["inertia"][key], explicit[key]) < 1e-5
    # An 8 N force through the centre of mass for 1 s moves the 4 kg body
    # at 2 m/s along its local X axis, which points up in world space.
    assert math.dist(end["bodies"]["part"]["v"], [0, 2, 0]) < 1e-4
    assert math.hypot(*end["bodies"]["part"]["omega"]) < 1e-4
    print("ok combined moments, explicit tensor and thrust through rotated centre of mass")


def test_rotating_joints(run):
    base = dict(id="base", pos=ZERO, quat=X90, half=[0.10] * 3)
    arm = dict(id="arm", pos=[0.5, 0, 0], quat=Y90, half=[0.05, 0.05, 0.24], dynamic=True)
    tool = dict(id="tool", pos=[0.5, 0.25, 0], quat=Z90, half=[0.07] * 3, dynamic=True)
    pivot = dict(id="pivot", type="hinge", a="base", b="arm", anchor=ZERO,
                 axis=[0, 0, 1], low=-2, high=2, rate=2, effort=100)
    rotor = dict(id="rotor", type="spin", a="arm", b="tool", anchor=arm["pos"],
                 axis=[0, 1, 0], rate=4, effort=10)
    initial, turning, settled, next_tick, reverse = run([base, arm, tool], [
        step(15, pivot=1.2, rotor=3), step(160), step(1), step(50, pivot=0, rotor=-2)],
        drives=[pivot, rotor], gravity=0)
    close(initial["drives"]["pivot"]["angle"], 0)
    close(turning["drives"]["pivot"]["speed"], 2, 0.02)
    close(settled["drives"]["pivot"]["angle"], 1.2)
    close(reverse["drives"]["pivot"]["speed"], -2, 0.02)
    for row, expected in ((turning, 3), (settled, 3), (reverse, -2)):
        angle = row["drives"]["pivot"]["angle"]
        moving_axis = (-math.sin(angle), math.cos(angle), 0)
        a, b = (row["bodies"][name]["omega"] for name in ("arm", "tool"))
        observed = row["drives"]["rotor"]["speed"]
        close(observed, sum((v - u) * n for u, v, n in zip(a, b, moving_axis)), 0.002)
        close(observed, expected, 0.01)
    delta = next_tick["drives"]["rotor"]["angle"] - settled["drives"]["rotor"]["angle"]
    close(delta * 120, settled["drives"]["rotor"]["speed"], 0.005)
    print("ok hinge and rotor velocities on rotated and moving parents")


def test_origin_speed(run):
    mount = dict(id="mount", pos=ZERO, half=[0.1] * 3)
    disk = dict(id="disk", pos=[0.3, 0, 0], dynamic=True, shapes=[dict(radius=0.1, pos=[-0.3, 0, 0])])
    spin = dict(id="spin", type="spin", a="mount", b="disk", anchor=ZERO, axis=[0, 0, 1], rate=3)
    goal = dict(link="disk", point=ZERO, radius=0.4, max_speed=0.03, hold=12)
    _, moving, later, stopped = run([mount, disk], [step(60, spin=2), step(1), step(60, spin=0)],
                                    gravity=0, drives=[spin], goal=goal)
    # The COM is on the spin axis. The reported origin travels in a 0.3 m circle.
    body = moving["bodies"]["disk"]
    close(math.hypot(*body["v"]), 0.6)
    close(120 * math.dist(body["p"], later["bodies"]["disk"]["p"]), 0.6)
    assert moving["goal"]["held"] == 0 and not moving["goal"]["success"]
    assert stopped["goal"]["success"] and stopped["goal"]["completed_at"] > later["tick"]
    print("ok offset body origin velocity and goal speed gate")


def test_rejections(run):
    sphere = dict(radius=0.1)
    base = dict(id="item", pos=ZERO, dynamic=True)
    invalid = [
        dict(shapes=[]), dict(shapes=[sphere] * 17), dict(shapes=[sphere], half=[1] * 3),
        dict(shapes=[dict(radius=0.2, half=[0.1] * 3)]), dict(shapes=[dict(height=0.4)]),
        dict(shapes=[dict(radius=0.2, height=0.01)]), dict(shapes=[dict(half=[0.2, 0, 0.2])]),
        dict(shapes=[dict(sphere, density=1)]), dict(shapes=[dict(sphere, quat=[0] * 4)]),
        dict(shapes=[dict(sphere, pos=[1, 2])]), dict(radius=0.1, quat=[1, 1, 0, 0]),
    ]
    good = dict(mass=2, diagonal=[1, 1, 1])
    invalid += [dict(sphere, inertial=bad) for bad in (
        dict(diagonal=[1, 1, 1]), dict(mass=1), dict(good, mass=0), dict(good, center=[1, 2]),
        dict(good, diagonal=[0, 1, 1]), dict(good, diagonal=[1, 1, 3]),
        dict(good, products=[1.1, 0, 0]), dict(good, products=[0.6, 0, 0]))]
    invalid += [dict(sphere, inertial=good, dynamic=False), dict(sphere, inertial=good, density=1)]
    for fields in invalid:
        run([dict(base, **fields)], reject=True)
    # Exactly 256 shapes total is permitted. A further shape must be rejected.
    links = [dict(id=f"part{i}", pos=[i, 0, 0], shapes=[sphere] * 16) for i in range(16)]
    run(links)
    run(links + [dict(base, **sphere)], reject=True)
    print(f"ok {len(invalid) + 1} invalid geometry and inertia models rejected")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("kx", nargs="?", default="./build/kx")
    args = parser.parse_args()
    Path("build").mkdir(exist_ok=True)
    with tempfile.TemporaryDirectory(dir="build", prefix="compound.") as work:
        path = Path(work) / "model.json"

        def run(bodies, actions=(), reject=False, **fields):
            path.write_text(json.dumps(dict(version=1, name="compound", bodies=bodies, **fields)))
            commands = "".join(json.dumps(action) + "\n" for action in actions)
            result = subprocess.run([args.kx, "robot", "run", path], input=commands,
                                    text=True, capture_output=True, timeout=10)
            assert result.returncode == (2 if reject else 0), (bodies, result.stdout[-400:], result.stderr)
            rows = [json.loads(line) for line in result.stdout.splitlines()]
            if reject:
                assert len(rows) == 1 and not rows[0]["ok"] and rows[0]["error"] == "bad_body", rows
            else:
                assert len(rows) == len(actions) + 1 and all(r["ok"] for r in rows), rows
            return rows

        test_contacts(run)
        test_suction(run)
        test_cylinders(run)
        test_inertia(run)
        test_rotating_joints(run)
        test_origin_speed(run)
        test_rejections(run)


if __name__ == "__main__":
    main()
