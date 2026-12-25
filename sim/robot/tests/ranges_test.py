"""Black-box tests for scalar range tags, noise separation and replay."""
import json
import math
from pathlib import Path
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[3]
sys.path[:0] = [str(ROOT / "tools"), str(ROOT / "sim/robot/examples")]
import robot_agent
import sensor_session

KX = Path(sys.argv[1] if len(sys.argv) > 1 else "./build/kx").resolve()
LIMITED = "--sensors-only"
NOISE = (LIMITED, "--noise-mm", "5", "--dropout", ".2", "--seed", "73")
SCAN = dict(op="scan", ray="eye", width=5, height=3)
ZERO = [0, 0, 0]


def fixture():
    half = math.sqrt(.5)
    scene = dict(version=1, name="anchors", gravity=0, bodies=[
        dict(id="base", pos=ZERO, half=[.1]*3),
        dict(id="wall", pos=[2.5, 0, 0], half=[.5, 1, 1]),
        dict(id="tool", pos=[1, 2, 1], half=[.1]*3, dynamic=True, density=125,
             quat=[0, half, 0, half])],
        impulses=[dict(tick=2, link="tool", point=[.08, 0, 0], impulse=[.2, 0, 0])],
        rays=[dict(id="eye", link="base", start=[.25, 0, 0], axis=[1, 0, 0], range=8)],
        goal=dict(link="tool", point=[1, 2, 1], radius=.5, hold=2, max_speed=1))
    # Four noncoplanar anchors with a shared tool-local tag.
    anchors = [ZERO, [4, 0, 0], [0, 4, 0], [0, 0, 4]]
    tags = [dict(id=k, link="tool", start=[.3, .2, 0], anchor=a, range=8)
            for k, a in zip("OXYZ", anchors)]
    static = dict(link="base", start=ZERO)
    scene["ranges"] = tags + [
        dict(static, id="occluded", anchor=[4, 0, 0]),
        dict(static, id="edge", anchor=[3, 4, 0], range=5),
        dict(static, id="outside", anchor=[3, 4, 0], range=4.999),
        dict(static, id="zero", anchor=ZERO),
        dict(static, id="default", anchor=[0, 0, 10.01]),
        dict(static, id="same", anchor=[4, 0, 0]),
        dict(static, id="eye", start=[.25, 0, 0], anchor=[2, 0, 0])]
    return scene


def step(n):
    return dict(op="step", ticks=n)


def run(model, commands, *opts, code=0):
    path.write_text(json.dumps(model))
    data = "".join(json.dumps(a) + "\n" for a in commands).encode()
    p = subprocess.run([KX, "robot", "run", path, *opts], input=data, capture_output=True, timeout=20)
    assert p.returncode == code, (p.returncode, p.stdout[-500:], p.stderr)
    return p.stdout


def values(s):
    assert all(set(tag) == {"distance"} for tag in s["ranges"].values())
    return {k: v["distance"] for k, v in s["ranges"].items()}


def position(d):
    # Subtract the sphere equations for the three axis anchors from the
    # one at the origin. This calculation needs no pose or body labels.
    return [(16 + d["O"]**2 - d[k]**2) / 8 for k in "XYZ"]


def geometry():
    model = fixture()
    commands = [step(2), step(30), step(90), dict(op="reset"), step(122)]
    full = list(map(json.loads, run(model, commands).splitlines()))
    limited = list(map(json.loads, run(model, commands, LIMITED).splitlines()))
    assert full[0] == full[-2] and full[-1] == full[3]
    assert math.dist(position(values(limited[0])), [1, 2.2, .7]) < 1e-5
    assert math.dist(position(values(limited[-1])), position(values(limited[0]))) > .3
    for actual, sensed in zip(full, limited):
        assert sensed.keys() == {"v", "ok", "scene", "hz", "tick", "drives", "rays", "ranges"}
        d = values(sensed)
        assert d == values(actual)
        assert d["edge"] == 5 and d["outside"] is None and d["default"] is None and d["zero"] == 0
        assert d["occluded"] == d["same"] == 4
        assert actual["rays"]["eye"]["hit"] == "wall"
        assert d["eye"] == sensed["rays"]["eye"]["distance"] == 1.75
        body = actual["bodies"]["tool"]
        x, y, z, w = body["q"]
        # Independent rigid transform of the noncentral local mounting.
        rotated = [.3*(1-2*y*y-2*z*z) + .4*(x*y-w*z), .6*(x*y+w*z) + .2*(1-2*x*x-2*z*z),
                   .6*(x*z-w*y) + .4*(y*z+w*x)]
        truth = [p + r for p, r in zip(body["p"], rotated)]
        assert math.dist(position(d), truth) < 1e-5
    print("ok ranges 3D recovery, moving off-centre tag, occlusion, exact reach and reset")


def noise():
    model = fixture()
    commands = [dict(op="observe"), SCAN, *[step(1)]*100, dict(op="reset"), step(100)]
    tape = path.with_suffix(".jsonl")
    raw = run(model, commands, *NOISE, "--record", tape)
    assert run(model, [], *NOISE, "--script", tape) == raw
    assert run(model, commands, *NOISE[:-1], "74") != raw
    rows = list(map(json.loads, raw.splitlines()))
    assert rows[0] == rows[1] == rows[-2] and rows[-1] == rows[-3]
    assert values(rows[2]) == values(rows[0])
    assert rows[2]["scan"]["distances"][7] == rows[0]["rays"]["eye"]["distance"]
    samples = list(map(values, rows))
    observed = [d["occluded"] for d in samples]
    assert 5 < observed.count(None) < 45
    assert all(v is None or abs(v - 4) <= .005001 for v in observed)
    assert any(d["same"] != d["occluded"] for d in samples)
    assert any(d["eye"] != r["rays"]["eye"]["distance"] for d, r in zip(samples, rows))
    assert all(d["outside"] is None and d["default"] is None for d in samples)
    assert all(d["edge"] is None or d["edge"] <= 5 for d in samples)
    assert all(d["zero"] is None or d["zero"] >= 0 for d in samples)
    missing = json.loads(run(model, [], LIMITED, "--dropout", "1"))
    assert set(values(missing).values()) == {None}
    old = dict(model)
    del old["ranges"]
    legacy = run(old, commands, *NOISE)
    assert b'"ranges"' not in legacy and run(dict(old, ranges=[]), commands, *NOISE) == legacy
    for r in rows:
        del r["ranges"]
    assert rows == list(map(json.loads, legacy.splitlines()))
    no_camera = dict(model, rays=[])
    assert list(map(values, map(json.loads, run(no_camera, [step(100)], *NOISE).splitlines()))) == [
        samples[0], samples[-1]]
    print("ok ranges deterministic noise and dropout, old camera streams, repeat and split tick replay")


def invalid():
    scene = fixture()
    r = scene["ranges"][0]
    many = [dict(r, id="tag"+str(i)) for i in range(32)]
    assert len(values(json.loads(run(dict(scene, ranges=many), [])))) == 32
    for wrong in [many + [r], None, {}]:
        err = json.loads(run(dict(scene, ranges=wrong), [], code=2))
        assert err["error"] == "bad_range_count"
    bad = [[r, r], [None], [{}], [dict(r, axis=ZERO)]]
    bad += [[{k: v for k, v in r.items() if k != missing}] for missing in ("id", "link", "start", "anchor")]
    for k, vals in [("id", ["", "a b", "x"*33]), ("link", ["ghost"]),
                    ("start", [[0], [0, False, 0], [0, 0, -1001]]),
                    ("anchor", [None, [0, 0, 1001]]), ("range", [0, .0099, 1001, True, "8"])]:
        bad += [[dict(r, **{k: v})] for v in vals]
    for wrong in bad:
        err = json.loads(run(dict(scene, ranges=wrong), [], code=2))
        assert err["error"] == "bad_range", wrong
    print("ok ranges model size, required fields, finite vectors, units and duplicate IDs")


def adapters(folder):
    scene = fixture()
    initial = json.loads(run(scene, [], LIMITED))
    for wrong in [None, [], {"id": []}, {"id": {"distance": 3, "link": "tool"}},
                  *[{"id": {"distance": v}} for v in [False, -1, 1001, "3", {"anchor": ZERO}]]]:
        assert not sensor_session.valid_ranges(wrong)
        try:
            robot_agent.check_observation(json.dumps(dict(initial, ranges=wrong)).encode(), 0, folder)
        except robot_agent.Failure:
            pass
        else:
            raise AssertionError(wrong)
    session = folder / "session"
    session.mkdir()

    def policy(request):
        assert "ranges" in request()
        return values(request(op="step", ticks=32))

    sensor_session.run_policy([KX, "robot", "run", path, *NOISE], session, policy)
    script = """
import json
assert "ranges" in json.loads(input())
print('{"op":"step","ticks":32}', flush=True)
assert len(json.loads(input())["ranges"]) == 11
print('{"op":"done"}', flush=True)
"""
    episode = folder / "episode"
    report = json.loads(subprocess.check_output([
        sys.executable, "-B", ROOT / "tools/robot_agent.py", path, "--kx", KX, "--out", episode,
        *NOISE[1:], "--", sys.executable, "-B", "-c", script], timeout=20))
    assert report["success"] and report["replay_identical"]
    assert (episode / "observations.jsonl").read_bytes() == (session / "observations.jsonl").read_bytes()
    print("ok ranges restricted channels, rejected metadata and agent replays")


if __name__ == "__main__":
    with tempfile.TemporaryDirectory() as temp:
        path = Path(temp) / "anchors.json"
        geometry()
        noise()
        invalid()
        adapters(path.parent)
