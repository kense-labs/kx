"""Sensor isolation, physical calibration and reproducible sampling."""
import json
from pathlib import Path
import subprocess
import sys
import tempfile

KX = Path(sys.argv[1]).resolve()
LIMIT = "--sensors-only"


def run(*opts, code=0, commands=()):
    path.write_text(json.dumps(model))
    result = subprocess.run([KX, "robot", "run", path, *map(str, opts)], capture_output=True,
                            text=True, timeout=15, input="".join(json.dumps(c)+"\n" for c in commands))
    assert result.returncode == code, (opts, result.stdout[-400:], result.stderr)
    return [json.loads(line) for line in result.stdout.splitlines()]


step = {"op": "step", "ticks": 120}
with tempfile.TemporaryDirectory() as directory:
    path = Path(directory) / "scale.json"
    model = dict(name="scale", version=1, tactile=["table", "block"],
                 bodies=[dict(id="table", pos=[0, -.2, 0], half=[1, .2, 1]),
                         dict(id="block", pos=[0, .1, 0], half=[.1]*3, dynamic=True, density=125),
                         dict(id="hidden", pos=[0, 0, 3], half=[10, 10, .1])],
                 goal=dict(link="block", point=[0, .1, 0], hold=8))
    start, end = run(LIMIT, "--require-held", commands=[step])
    assert all(t == dict(contact=False, force=0) for t in start["touch"].values())
    assert all(t["contact"] and abs(t["force"]-9.81) < .01 for t in end["touch"].values())
    assert set(end) == {"v", "ok", "scene", "hz", "tick", "drives", "touch", "rays"}
    assert run(LIMIT, "--capture", path.with_suffix(".png"), code=2)[0]["error"] == "missing_camera"
    model["checkpoints"] = [dict(model["goal"], id="pinch", contact=["table", "hidden"])]
    assert run(LIMIT, "--require-held", code=3, commands=[step]) == [start, end]
    assert run(commands=[step])[-1]["passed"] == 0
    model["checkpoints"][0]["contact"] = ["table"]
    assert run("--require-held", commands=[step])[-1]["passed"] == 1
    for invalid in ([], ["table"]*2, ["table", "bogus"], ["block"], 0, "block", ["table", 2]):
        model["checkpoints"][0]["contact"] = invalid
        assert not run(code=2)[0]["ok"]
    del model["checkpoints"]
    for invalid in ([], ["table"]*2, ["bogus"], [4], "table"):
        model["tactile"] = invalid
        assert run(code=2)[0]["error"] == "bad_tactile"
    del model["tactile"]
    print("ok 1 kg static load, multiple contacts, hidden task state and sensor validation")

    model["rays"] = [dict(id="sensor", link="table", start=[0, .7, 1.1], axis=[0, 0, 1], range=10)]
    large = dict(op="scan", ray="sensor", width=63, height=45)
    small = dict(large, width=21, height=15)
    opts = [LIMIT, "--noise-mm", 2, "--dropout", .05, "--seed", 2147483647]
    frames = run(*opts, commands=[large, small, step, large])
    a, b = [r["scan"]["distances"] for r in frames[1:3]]
    assert [a[(y*3+1)*63+x*3+1] for y in range(15) for x in range(21)] == b
    assert all("hidden" not in json.dumps(r) for r in frames)
    assert .025 <= a.count(None)/len(a) <= .075
    assert frames[4] == run(*opts, commands=[{"op": "step", "ticks": 60}]*2+[large])[-1]
    assert frames[4]["scan"]["distances"] != a
    model["bodies"][2]["id"] = "different"
    assert run(*opts, commands=[large, small, step, large]) == frames
    lost = run(LIMIT, "--dropout", 1, commands=[small])[-1]
    assert lost["rays"]["sensor"] == {"distance": None} and lost["scan"]["distances"] == [None]*315
    model["rays"][0]["axis"] = [0, 0, -1]
    model["rays"][0]["range"] = .1
    assert run(LIMIT, "--noise-mm", 1000, commands=[small])[-1] == lost
    print("ok matching normalized beams, step grouping, renaming, complete dropout and missed returns")

    for flag, value in (("--seed", -1), ("--seed", 2**31), ("--noise-mm", -1),
                        ("--noise-mm", 1001), ("--dropout", -.01), ("--dropout", 1.001)):
        assert not run(LIMIT, flag, value, code=2)[0]["ok"]
        assert not run(LIMIT, flag, 0, flag, 0, code=2)[0]["ok"]
        assert run(flag, 0, code=2)[0]["error"] == "requires_sensors_only"
    print("ok noise and dropout option limits")
