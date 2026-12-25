"""Exercise raw and verified KX audit exports through the real V7 renderer."""
import argparse
import hashlib
import json
import math
from pathlib import Path
import struct
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT / "tools"))
import robot_world


def run(*command, code=0):
    p = subprocess.run(command, cwd=ROOT, input=b"", capture_output=True, timeout=90)
    assert p.returncode == code, (command, p.returncode, p.stdout[-600:], p.stderr[-600:])
    return p.stdout


def export(path, *options, code=0):
    result = json.loads(run(sys.executable, "-B", ROOT / "tools/robot_world.py",
                            *options, "--out", path, code=code))
    if code:
        assert result["ok"] is False, result
        return result
    assert result["ok"] and hashlib.sha256(path.read_bytes()).hexdigest() == result["sha256"]
    return result


def render(binary, path):
    out = path.with_suffix("")
    report, inspect = path.with_suffix(".report.json"), path.with_suffix(".inspect.json")
    run(binary, "--world", path, "--headless", "--camera", "0", "--width", "480",
        "--height", "270", "--warmup", "2", "--out-dir", out, "--report", report,
        "--inspect", inspect, "--aovs", "beauty")
    stats, nodes = json.loads(report.read_bytes()), json.loads(inspect.read_bytes())
    ids = {n["id"] for n in json.loads(path.read_bytes())["nodes"]}
    assert stats["valid"] and stats["rendered_images"] == 1 and stats["total_nodes"] == len(ids)
    assert nodes["ok"] and 0.01 < nodes["mean_luma"] < 0.99
    visible = {item["id"]: item["bbox"] for item in nodes["visible_nodes"]}
    assert ids == visible.keys()
    png = (out / "overview_beauty.png").read_bytes()
    assert png[:8] == b"\x89PNG\r\n\x1a\n" and struct.unpack(">II", png[16:24]) == (480, 270)
    return png, visible


def compound(kx, renderer, tmp):
    # qY * qX puts the first part at gimbal lock. qY * qZ exercises a
    # non-commutative local rotation. A numeral-like body ID must remain intact.
    root = math.sqrt(0.5)
    model = {
        "version": 1, "name": "shape", "eye": [3, 2, 3], "look": [0, 0.8, 0],
        "bodies": [dict(id="1e10", pos=[1e-8, 0.8, 0], quat=[0, root, 0, root],
                        rgb=[227, 131, 45], visual_only=True, shapes=[
                            dict(half=[0.1, 0.15, 0.3], pos=[0.5, 0, 0], quat=[root, 0, 0, root]),
                            dict(radius=0.15, height=0.6, quat=[0, 0, 0.5, math.sqrt(0.75)]),
                            dict(radius=0.18, pos=[-0.5, 0, 0]),
                        ])],
    }
    src, log, path = tmp / "shape.json", tmp / "shape.jsonl", tmp / "shape.kxworld"
    src.write_text(json.dumps(model))
    log.write_bytes(run(kx, "robot", "run", src))
    data = export(path, "--model", src, "--state", log)
    assert data["verified"] is False and data["nodes"] == 3
    raw = path.read_bytes()
    assert b"0.00000001" in raw and b"1e-08" not in raw
    state, world = json.loads(log.read_bytes()), json.loads(raw)
    assert world == robot_world.scene(model, state)
    assert world["cameras"][0]["pos"] == model["eye"] and world["cameras"][0]["target"] == model["look"]
    box, cyl, ball = world["nodes"]
    assert [box["mesh"], cyl["mesh"], ball["mesh"]] == ["box", "cylinder", "sphere"]
    assert all(n["physics"] == "none" and n["group"] == "1e10" for n in world["nodes"])
    assert box["scale"] == [0.1, 0.15, 0.3] and cyl["scale"] == [0.15, 0.3, 0.15]
    assert ball["scale"] == [0.18] * 3 and ball["tint"] == [227 / 255, 131 / 255, 45 / 255]
    assert math.dist(box["pos"], [1e-8, 0.8, -0.5]) < 1e-7
    assert math.dist(ball["pos"], [1e-8, 0.8, 0.5]) < 1e-7
    assert math.dist(box["rot"], [90, 90, 0]) < 1e-6
    assert math.dist(cyl["rot"], [0, 90, 60]) < 1e-6
    _, boxes = render(renderer, path)
    assert boxes[box["id"]][0] > boxes[ball["id"]][0]
    for malformed in ({}, {"bodies": {"other": {}}},
                      {"bodies": {"1e10": {"p": [0, 0, 0], "q": [0]*4}}},
                      {"bodies": {"1e10": {"p": [0, 0, math.nan], "q": [0, 0, 0, 1]}}}):
        try:
            robot_world.scene(model, malformed)
        except ValueError:
            continue
        raise AssertionError(malformed)
    export(path, "--model", src, "--state", log, code=2)
    assert path.read_bytes() == raw


def verified(kx, renderer, tmp):
    session = tmp / "session"
    result = run(sys.executable, "-B", ROOT / "tools/robot_use.py", "arm", "reach the target",
                 "--seed", "71", "--out", session, "--kx", kx)
    assert json.loads(result)["success"]
    folder = session / "round-01"
    audit = folder / "audit.jsonl"
    frames = [json.loads(line) for line in audit.read_bytes().splitlines()]
    opts = ["--session", session, "--kx", kx]
    start, end = tmp / "start.kxworld", tmp / "end.kxworld"
    assert export(start, *opts, "--round", "1", "--tick", "0")["tick"] == 0
    proof = export(end, *opts)
    assert proof["tick"] == frames[-1]["tick"] > 0 and proof["verified"]
    assert all(proof["verification"][key] for key in
               ("decisions_identical", "replay_identical", "audit_identical"))
    for source, state in ((start, frames[0]), (end, frames[-1])):
        world = json.loads(source.read_bytes())
        assert set(world) == {"title", "cameras", "nodes", "environment", "materials", "meshes"}
        assert len(world["nodes"]) == len(state["bodies"])
        for node in world["nodes"]:
            body = state["bodies"][node["id"]]
            assert node["pos"] == body["p"] and node["physics"] == "none"
            # This mechanism rotates about Z only.
            z, w = body["q"][2:]
            expected = math.degrees(2 * math.atan2(z, w))
            assert abs(math.remainder(node["rot"][2] - expected, 360)) < 1e-4
    image0, boxes0 = render(renderer, start)
    image1, boxes1 = render(renderer, end)
    assert image0 != image1 and boxes1["tool"][0] > boxes0["tool"][0] + 0.05
    bad = tmp / "bad.kxworld"
    export(bad, *opts, "--tick", str(proof["tick"] + 1), code=2)
    export(bad, *opts, "--round", "2", code=2)
    export(bad, "--model", folder / "model.json", "--state", folder / "observations.jsonl", code=2)
    assert not bad.exists()
    # Tamper only with a later frame. Verification also protects earlier exports.
    frames[-1]["bodies"]["tool"]["p"][0] += 0.5
    lines = audit.read_bytes().splitlines(keepends=True)
    audit.write_bytes(b"".join(lines[:-1]) + json.dumps(frames[-1]).encode() + b"\n")
    err = export(bad, *opts, "--tick", "0", code=2)
    assert "different_audit.jsonl" in err["error"] and not bad.exists(), err


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("kx", nargs="?", type=Path, default=ROOT / "build/kx")
    parser.add_argument("renderer", nargs="?", type=Path, default=ROOT / "build/kx_world")
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(dir=ROOT / "build") as tmp:
        for test in (compound, verified):
            test(args.kx.resolve(strict=True), args.renderer.resolve(strict=True), Path(tmp))
    print("ok robot_world: compound poses, verified arm motion, 3 V7 PNGs, corrupt audit rejected")


if __name__ == "__main__":
    main()
