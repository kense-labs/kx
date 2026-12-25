"""Exercise depth-only tasks at the station, reference, policy and offline boundaries."""

import json
from pathlib import Path
import subprocess
import sys
from tempfile import TemporaryDirectory

ROOT = Path(__file__).resolve().parents[3]
TOOLS = ROOT / "tools"
sys.path.insert(0, str(TOOLS))
sys.path.insert(0, str(ROOT / "sim/robot/examples"))
import robot_agent
import robot_pose as pose
import robot_use_decisions as decisions
from robot_port import Port
import use_policy


def raw(item):
    return (json.dumps(item, allow_nan=False) + "\n").encode()


def reject(error, fn, *args, **kwargs):
    try:
        fn(*args, **kwargs)
    except error:
        return
    raise AssertionError(f"unexpected acceptance by {fn.__name__}")


def exercise(kx, folder, kind, phrase):
    subprocess.run(
        [sys.executable, TOOLS / "robot_station.py", kind, "--seed", "3", "--demo", "--out", folder],
        check=True,
        stdout=subprocess.PIPE,
    )
    model = folder / "model.json"
    scene = json.loads(model.read_bytes())
    pairs = pose.ports(scene, depth_only=True)
    assert len(pairs) == 6
    for count in range(3, 9):
        axes = [dict(scene["drives"][0], id=f"p{i}") for i in range(count)]
        channels = pose.ports(dict(scene, drives=axes), depth_only=True)
        assert Port(channels, depth_only=True).channels == list("abcdefgh"[:count])
    for bad in (
        axes[:2],
        axes + [dict(axes[0], id="p8")],
        [*axes[1:], axes[1]],
        [*axes[1:], dict(axes[0], passive=True)],
    ):
        reject(ValueError, pose.ports, dict(scene, drives=bad), depth_only=True)
    for bad in (pairs[:2], pairs + [["x1"], ["x2"], ["x3"]], pairs + pairs[:1]):
        reject(robot_agent.Failure, Port, bad, depth_only=True)
    reject(ValueError, pose.ports, dict(scene, rays=scene["rays"][:2]), depth_only=True)
    reject(ValueError, pose.reference, kx, scene, folder, dict(mode="goal"), depth_only=True)
    demo = (folder / "show.jsonl").read_bytes()
    source = dict(mode="demonstration", steps=pose.demo(demo))
    subprocess.run(
        [kx, "robot", "run", model, "--require-held"], input=demo, check=True, stdout=subprocess.PIPE
    )
    ref = pose.reference(kx, scene, folder, source, depth_only=True)
    assert pose.reference(kx, scene, folder, dict(mode="external"), ref, depth_only=True) == ref
    assert all("rgb" not in scan and len(scan["distances"]) == 128 * 96 for scan in ref.values())
    reject(ValueError, pose.validate, ref)
    reject(ValueError, pose.validate, dict(v0=ref["v0"]), depth_only=True)
    job = dict(instruction=phrase, reference=ref, view="v0")
    (folder / "ports.json").write_bytes(raw(dict(pairs=pairs)))
    (folder / "job.json").write_bytes(raw(job))
    assert decisions.configuration(folder) == (job, pairs)

    request = pose.scan("v0", depth_only=True)
    port = Port(pairs, depth_only=True, view="v0")
    assert port.command(raw(request)) == raw(request)
    initial, image = subprocess.check_output(
        [kx, "robot", "run", model, "--sensors-only"], input=raw(request)
    ).splitlines()
    first = json.loads(port.observation(initial))
    assert first.keys() == {"v", "hz", "tick", "controls"} and first["controls"] == list("abcdef")
    task, params = use_policy.intent(phrase)
    assert (task, params) == ("depthpose", None) and use_policy.choose(first, task) == "geometry"
    frame = json.loads(port.observation(image))
    assert frame.keys() == first.keys() | {"scan"} and "rgb" not in frame["scan"]
    command = dict(op="step", ticks=10, set=dict.fromkeys(first["controls"], -1))
    converted = json.loads(port.command(raw(command)))
    assert converted["set"] == {k: spec["min"] for k, spec in json.loads(initial)["drives"].items()}
    for changes in (
        dict(rgb=True),
        dict(rgb=False),
        dict(crop=[0, 0, 128, 96]),
        dict(ray="v1"),
        dict(width=128.0),
        dict(height=48),
        dict(ids=True),
    ):
        reject(robot_agent.Failure, port.command, raw(dict(request, **changes)))
    for extra in (dict(rgb=[0] * (128 * 96)), dict(eye=[0, 0, 0]), dict(ray="v1"), dict(aspect=1.5)):
        altered = dict(ref, v0=dict(ref["v0"], **extra))
        (folder / "job.json").write_bytes(raw(dict(job, reference=altered)))
        reject(ValueError, decisions.configuration, folder)
        packet = dict(json.loads(image), scan=dict(frame["scan"], **extra))
        reject(robot_agent.Failure, port.observation, raw(packet))

    bad_ref = folder / "bad.json"
    bad_ref.write_bytes(raw(dict(ref, v1=dict(ref["v1"], rgb=[0] * (128 * 96)))))
    for flags in (
        [],
        ["--reference", bad_ref],
        ["--reference", bad_ref, "--demonstration", folder / "show.jsonl"],
    ):
        out = folder / "should-not-run"
        result = subprocess.run(
            [sys.executable, TOOLS / "robot_use.py", model, phrase, "--kx", kx, "--out", out, *flags],
            stdout=subprocess.PIPE,
        )
        assert result.returncode == 2 and json.loads(result.stdout)["error"] == "invalid_input"
        assert not out.exists()
    print("ok", kind, "physical demo, anonymous depth-only views, rejected mixed inputs")


if __name__ == "__main__":
    kx = Path(sys.argv[1]).resolve(strict=True)
    with TemporaryDirectory() as tmp:
        exercise(kx, Path(tmp) / "bench", "bench", "按深度图对齐工具")
        exercise(kx, Path(tmp) / "lathe", "lathe", "align by depth")
