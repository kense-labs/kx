"""Run all documented V7 tools in a persistent KX MCP session and check export fidelity."""

import argparse
import json
import math
from pathlib import Path
import struct
import subprocess
import sys
import tempfile
import time

ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT / "tools"))
import robot_world
from robot_agent import Channel, child
from robot_mcp import matches


def fixture():
    return dict(
        title="工位",
        environment=dict(preset="studio", use_scene_probe=False),
        cameras=[dict(name="over", pos=[4, 4, 6], target=[0, 0.6, 0], fov=46)],
        materials=[dict(name="paint", base_color=[0.5, 0.6, 0.96])],
        meshes=[dict(name="unit", kind="bevel_box", size=[0.4] * 3, p0=0.025, p1=2)],
        nodes=[
            dict(id="box", mesh="unit", material="paint", pos=[0, 0.4, 0], group="G", physics="static"),
            dict(id="fall", mesh="unit", material="paint", pos=[1.2, 2, 0], group="G", physics="dynamic"),
        ],
    )


class Client:
    def __init__(self, channel, tmp):
        self.channel, self.tmp = channel, tmp
        self.serial = 0
        self.called = set()
        result = self.rpc("initialize", dict(protocolVersion="2025-06-18", capabilities={},
                                             clientInfo=dict(name="world-test", version="1")))
        assert result["protocolVersion"] == "2025-06-18"
        channel.send(b'{"jsonrpc":"2.0","method":"notifications/initialized"}\n')
        live = {t["name"]: t["inputSchema"] for t in self.rpc("tools/list", {})["tools"]}
        documented = json.loads((ROOT / "docs/llm_tool_schema.json").read_bytes())["tools"]
        self.schemas = {t["name"]: t["input_schema"] for t in documented}
        assert len(self.schemas) == 44
        for name, schema in self.schemas.items():
            assert live[name] == schema, name

    def rpc(self, method, params):
        self.serial += 1
        req = dict(jsonrpc="2.0", id=self.serial, method=method, params=params)
        self.channel.deadline = time.monotonic() + 90
        self.channel.send((json.dumps(req, ensure_ascii=False) + "\n").encode())
        r = json.loads(self.channel.receive(4 << 20))
        assert r["id"] == self.serial and r["jsonrpc"] == "2.0" and "result" in r, r
        return r["result"]

    def __call__(self, tool, *, error=None, **args):
        schema = self.schemas[tool]
        assert matches(args, schema), (tool, args)
        for key, value in args.items():
            assert matches(value, schema["properties"][key]), (tool, key)
        reply = self.rpc("tools/call", dict(name=tool, arguments=args))
        data = reply["structuredContent"]
        assert data == json.loads(reply["content"][0]["text"])
        if error:
            assert reply["isError"] and data["ok"] is False and error in data["error"], data
            return data
        assert not reply["isError"] and data["ok"] is True, (tool, data)
        self.called.add(tool)
        if "out" in args or "out_dir" in args:
            path = Path(data["artifact"])
            assert path.resolve().is_relative_to(self.tmp) and path.exists()
            assert path.name == args.get("out", args.get("out_dir"))
        return data


def png(path):
    data = path.read_bytes()
    assert data[:8] == b"\x89PNG\r\n\x1a\n" and struct.unpack(">II", data[16:24]) == (400, 240)
    assert data[-8:-4] == b"IEND"


def smoke(call):
    assert call("catalog")["engine"] == "kx-voyager"
    assert call("load_world", path="bite_size_town.kxworld")["nodes"] > 100
    assert call("load_world_inline", world=fixture(), physics=1)["nodes"] == 2
    start = call("physics_state")["bodies"][0]
    assert start["id"] == "fall" and call("step_physics", frames=9, dt=0.016)["bodies"] == 1
    assert call("physics_state")["bodies"][0]["pos"][1] < start["pos"][1]
    call("patch_world", patch=dict(environment=dict(wetness=0.15)))
    call("set_environment", preset="studio", fog_density=0.005)
    call("create_texture", name="plate", title="装配台", preset="eu_plate", bg_color=[240, 220, 200, 128])
    call("set_material", name="orange", base_color=[0.95, 0.37, 0.1], roughness=0.42, albedo_tex="plate")
    call("add_node", id="label", mesh="unit", material="orange", group="G", pos=[-1, 0.5, 0])
    call("update_node", id="label", pos=[-1.5, 0.5, 0])
    assert call("undo")["pos"] == [-1, 0.5, 0]
    assert call("redo")["pos"] == [-1.5, 0.5, 0]
    assert call("scene_tree")["live_nodes"] == 4
    assert set(call("query_group", group="G")["nodes"]) == {"box", "label", "fall"}
    assert call("emit_signal", emitter="box", signal="go", connect_target="label", handler=1)["delivered"]
    assert call("set_pause", paused=True)["paused"] and not call("set_pause", paused=False)["paused"]
    call("frame_nodes", id="box", camera=0)
    assert call("capture_probe", pos=[2, 1.5, -2])["captured"]
    assert call("raycast", origin=[0, 4, 0], dir=[0, -1, 0], max_dist=20)["id"] == "box"
    assert call("check_overlaps")["overlaps"] == 0
    assert call("query_overlap_sphere", center=[0, 0.4, 0], radius=0.8)["nodes"] == ["box"]
    assert call("snap_to_ground", id="label")["snapped"] == 1
    assert call("inspect_camera", camera=0)["total_nodes"] == 3
    call("set_animation", target="box", kind="spin", axis=[0, 1, 0], speed=1)
    call("add_tween", target="label", to=[-1, 1, 0], prop="pos", duration=1.2, trans="sine")
    call("set_state_machine", target="fall", to_pos=[1, 1, 0], duration=1.2)
    png(Path(call("render_view", camera=0, aov="beauty", warmup=2, out="beauty.png")["artifact"]))
    seq = call("render_sequence", camera=0, frames=3, physics=True, step_dt=0.15, out_dir="seq")
    turn = call("render_turntable", target=[0, 0.4, 0], radius=5, height=2, views=3, out_dir="turn")
    assert seq["frames"] == len(seq["files"]) == turn["views"] == 3
    for result in (seq, turn):
        images = sorted(Path(result["artifact"]).glob("*.png"))
        assert len(images) == 3
        for image in images:
            png(image)
    assert call("bake_navmesh", cell_size=0.3, agent_radius=0.25, half_extent=10)["walkable_cells"] > 0
    call("add_nav_obstacle", center=[2, 0, 2], radius=0.5)
    call("add_nav_link", **{"from": [1, 0, 3], "to": [3, 0, 3], "from_layer": 0, "to_layer": 0})
    route = dict(start=[-4, 0, -2], goal=[4, 0, 3])
    assert call("find_path", **route)["found"]
    call("spawn_agent", target="label", **route, speed=1.5, radius=0.2)
    assert call("step_agents", steps=10, dt=0.02)["moves"] > 0
    assert call("set_audio_bus", bus="SFX", volume_db=-1, reverb_wet=0.35)["send_ok"]
    copy = call("export_world", out="copy.kxworld")
    raw = Path(copy["artifact"]).read_bytes()
    assert len(raw) == copy["bytes"]
    scene = json.loads(raw)
    assert scene["title"] == "工位" and scene["textures"][0]["title"] == "装配台"
    assert scene["textures"][0]["bg_color"] == [240, 220, 200, 128]
    assert call("instantiate_prefab", path="copy.kxworld", prefix="clone", pos=[0, 0, 5])["added"] == 3
    assert call("delete_node", id="label")["nodes"] == 5
    assert call("pipe_spec")["ok"]
    assert call("eval_pipe", script="cyl(0.5, 0.4, segs=6)")["ok"]
    exported = call("export_model", script="cyl(0.5, 0.4, segs=6)", out="pipe.glb")
    assert exported["ok"] and exported["exported"]
    assert call("inspect_model", path="pipe.glb")["ok"]
    assert call.called == call.schemas.keys(), call.schemas.keys() - call.called


def boundaries(call, kx):
    call("undo", error="nothing_to_undo")
    call("update_node", id="box", pos=[1, 2, 3])
    call("load_world", path="copy.kxworld")
    call("undo", error="nothing_to_undo")
    call("add_node", id="工" * 11, mesh="unit", material="paint", error="world_name_over_32_bytes")
    assert call("scene_tree")["live_nodes"] == 4
    call("render_view", camera=7, out="invalid.png", error="invalid_camera")

    # Use an actual post-motion arm audit. Exercise an edit, export and reload
    # through the same MCP process with enough precision to catch millimetre rounding.
    model = ROOT / "sim/robot/scenes/arm.json"
    tape = b'{"op":"step","ticks":100,"set":{"shoulder":-0.7,"elbow":-0.3}}\n'
    run = subprocess.run([kx, "robot", "run", model], input=tape, capture_output=True, check=True, timeout=30)
    state = json.loads(run.stdout.splitlines()[-1])
    assert state["tick"] == 100
    original = robot_world.scene(json.loads(model.read_bytes()), state)
    call("load_world_inline", world=original)
    path = Path(call("export_world", out="arm.kxworld")["artifact"])
    saved = json.loads(path.read_bytes())
    assert saved["environment"]["use_scene_probe"] is False
    assert saved["cameras"][0]["pos"] == original["cameras"][0]["pos"]
    assert len(saved["nodes"]) == len(original["nodes"])
    for before, after in zip(original["nodes"], saved["nodes"]):
        for key in ("id", "group", "mesh", "material", "physics"):
            assert before[key] == after[key]
        for key in ("pos", "rot", "scale"):
            assert all(math.isclose(a, b, rel_tol=1e-6, abs_tol=1e-13) for a, b in zip(before[key], after[key]))
        assert after["tint"] == [round(v * 255) for v in before["tint"]] + [255]
    assert call("load_world", path=path.name)["nodes"] == len(saved["nodes"])
    png(Path(call("render_view", out="arm.png", warmup=3)["artifact"]))


def native_codec(binary, tmp):
    # Send wire JSON directly so neither gateway size checks nor fixed-point
    # encoding can mask regressions in the native scanner.
    world = fixture()
    world["title"] = "台" * 22
    first, second = world["nodes"]
    first.update(id="工" * 11, pos=[1e-8, 2, 3])
    second.update(id="A" * 26 + "😅")
    world["nodes"].append(dict(first, id="trailing\\"))
    requests = [
        dict(name="load_world_inline", arguments=dict(world=world)),
        dict(name="export_world", arguments=dict(out="raw.kxworld")),
    ]
    wire = "".join(json.dumps(dict(jsonrpc="2.0", id=i, method="tools/call", params=p),
                              ensure_ascii=False) + "\n" for i, p in enumerate(requests, 1))
    wire = wire.replace("😅", r"\ud83d\ude05")
    proc = subprocess.run([binary, "--mcp", "--width", "400", "--height", "240"], cwd=tmp,
                          input=wire.encode(), capture_output=True, timeout=60, check=True)
    replies = [json.loads(s)["result"]["content"][0]["text"] for s in proc.stdout.splitlines()]
    assert len(replies) == 2 and all(json.loads(s)["ok"] for s in replies), replies
    saved = json.loads((tmp / "raw.kxworld").read_bytes())
    assert saved["title"] == "台" * 21
    assert [node["id"] for node in saved["nodes"]] == ["工" * 10, "A" * 26, "trailing\\"]
    assert saved["nodes"][0]["pos"] == [1e-8, 2, 3]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--kx", type=Path, default=ROOT / "build/kx")
    parser.add_argument("--world", type=Path, default=ROOT / "build/kx_world")
    args = parser.parse_args()
    kx, world = args.kx.resolve(strict=True), args.world.resolve(strict=True)
    with tempfile.TemporaryDirectory() as work:
        tmp = Path(work).resolve()
        cmd = [sys.executable, "-B", ROOT / "tools/kx_mcp.py", "--kx", kx, "--kx-world", world,
               "--width", "400", "--height", "240", "--output", tmp]
        with child(cmd, None) as proc:
            stream = Channel(proc, time.monotonic() + 90, "world-mcp")
            call = Client(stream, tmp)
            smoke(call)
            boundaries(call, kx)
            assert call.rpc("ping", {}) == {}
            stream.finish()
        native_codec(world, tmp)
    print("ok world MCP: 44 tools, 8 PNGs, arm export, history, UTF-8 and native JSON numbers")


if __name__ == "__main__":
    main()
