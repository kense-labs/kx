"""Black-box stdio checks. Run this with --world for the native V7 bridge."""

import argparse
from contextlib import contextmanager
import json
from pathlib import Path
import subprocess
import sys
import tempfile
import time

ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT / "tools"))
from robot_agent import Channel, child


class Client:
    def __init__(self, stream):
        self.c = stream
        self.i = 0

    def rpc(self, method, params=None, code=None):
        self.i += 1
        rid = self.i if self.i % 2 else f"call-{self.i}"
        self.c.deadline = time.monotonic() + 180
        data = dict(jsonrpc="2.0", id=rid, method=method, params=params or {})
        self.c.send((json.dumps(data, ensure_ascii=False) + "\n").encode())
        response = json.loads(self.c.receive(4 << 20))
        assert response["id"] == rid and response["jsonrpc"] == "2.0", response
        if code:
            assert response["error"]["code"] == code, response
        else:
            return response["result"]

    def call(self, name, expected_error=None, **kwargs):
        r = self.rpc("tools/call", dict(name=name, arguments=kwargs))
        out = r["structuredContent"]
        assert json.loads(r["content"][0]["text"]) == out
        if expected_error:
            assert r["isError"] and not out["ok"] and expected_error in out["error"], (
                out
            )
        else:
            assert not r["isError"] and out["ok"], (name, str(out)[:500])
        return out


@contextmanager
def connect(args, tmp):
    cmd = [
        sys.executable,
        "-B",
        ROOT / "tools/kx_mcp.py",
        "--kx",
        args.kx,
        "--output",
        tmp,
    ]
    if args.world:
        cmd += ["--kx-world", args.world, "--width", "480", "--height", "270"]
    else:
        cmd.append("--robot-only")
    with child(cmd, None) as proc:
        c = Channel(proc, time.monotonic() + 60, "mcp")
        client = Client(c)
        init = client.rpc(
            "initialize",
            dict(
                protocolVersion="2025-06-18",
                capabilities={},
                clientInfo={"name": "test", "version": "1"},
            ),
        )
        assert (
            init["protocolVersion"] == "2025-06-18" and "tools" in init["capabilities"]
        )
        c.send(b'{"jsonrpc":"2.0","method":"notifications/initialized"}\n')
        assert client.rpc("ping") == {}
        tools = client.rpc("tools/list")["tools"]
        assert (
            len(tools)
            == len(set(t["name"] for t in tools))
            == (51 if args.world else 11)
        )
        yield client
        c.deadline = time.monotonic() + 12
        c.finish()


def manual(client):
    call = client.call
    client.rpc("bogus", code=-32601)
    client.rpc("tools/call", dict(name="unknown"), code=-32602)
    for raw in [b"{", b'{"id":1,"id":2}', b'{"id":1e999}', b"X" * (1048576 + 50)]:
        client.c.send(raw + b"\n")
        assert json.loads(client.c.receive())["error"]["code"] == -32700
    call("robot_open", "invalid_arguments", model="/tmp/unknown")
    call("robot_open", "bad_", model={"version": 0})
    call("robot_open", "requires_sensors_only", model="rover", seed=99)
    model = call("robot_describe", model="rover")["model"]
    model["name"] = "custom_rover"
    start = call("robot_open", model=model)
    sid = start["session"]
    assert (
        start["tick"] == 0 and start["hz"] == 120 and start["scene"] == "custom_rover"
    )
    blind = call(
        "robot_open",
        model="rover",
        sensors_only=True,
        seed=123,
        noise_mm=2,
        dropout=0.05,
    )
    alt = blind["session"]
    assert "bodies" not in blind and "goal" not in blind and alt != sid
    call("robot_snapshot", "sensors_only", session=alt)
    call("robot_step", "invalid_arguments", session=sid, ticks=True)
    call("robot_step", "invalid_arguments", session=sid, ticks=2401)
    call(
        "robot_step",
        "bad_target",
        session=sid,
        ticks=1,
        set={"left": 10, "right": 9999},
    )
    assert call("robot_observe", session=sid)["drives"] == start["drives"]
    first = call(
        "robot_step",
        session=sid,
        ticks=190,
        set={"left": 10, "right": 10},
        expected_tick=0,
    )
    assert first["tick"] == 190
    call("robot_step", "stale_tick", session=sid, ticks=190, expected_tick=0)
    last = call(
        "robot_step",
        session=sid,
        ticks=320,
        set={"left": 0, "right": 0},
        expected_tick=190,
    )
    assert last["goal"]["success"] and last["tick"] == 510
    view = call(
        "robot_scan",
        session=alt,
        ray="front",
        width=12,
        height=8,
        rgb=True,
        crop=[0, 0, 6, 6],
    )
    assert view["tick"] == 0 and "bodies" not in view and "scan" in view
    call(
        "robot_scan",
        "bad_crop",
        session=alt,
        ray="front",
        width=12,
        height=8,
        crop=[0, 0, 6, 9],
    )
    assert call("robot_verify", session=alt)["replay_identical"]
    assert call("robot_verify", session=sid)["frames"] == 4
    assert call("robot_reset", session=sid)["bodies"] == start["bodies"]
    assert call("robot_verify", session=sid)["frames"] == 5
    path = Path(start["directory"]) / "actions.jsonl"
    tape = path.read_bytes()
    path.write_bytes(tape.replace(b"190", b"189"))
    call("robot_verify", "replay_mismatch", session=sid)
    path.write_bytes(tape)
    shot = call("robot_snapshot", session=sid)
    assert shot["verified"] and not shot["loaded"] and Path(shot["path"]).is_file()
    call("robot_close", session=sid)
    call("robot_step", "unknown_session", session=sid, ticks=1)
    call("robot_close", session=alt)
    failure = call("robot_use", model="arm", instruction="reach the target", dropout=1)
    assert not failure["success"]
    proof = call("robot_verify", session=failure["session"])
    assert not proof["success"] and proof["decisions_identical"] and proof["audit_identical"]
    print(
        "ok MCP framing, validation, isolation, stale state, sensors, tampered replay and reset",
        flush=True,
    )


def presets(client, kx):
    catalog = client.call("robot_list")
    native = json.loads(subprocess.check_output([kx, "robot", "list"]))
    assert catalog["models"] == native["models"] and len(catalog["tasks"]) == 34
    for i, task in enumerate(catalog["tasks"]):
        model = task["model"]
        cmd = task["zh" if i % 2 else "en"]
        start = client.call("robot_open", model=model)
        sid = start["session"]
        for row in (
            (ROOT / "sim/robot/tasks" / (model + ".jsonl")).read_text().splitlines()
        ):
            if not row.strip():
                continue
            args = json.loads(row)
            op = args.pop("op")
            state = client.call("robot_" + op, session=sid, **args)
        assert state["goal"]["success"], (model, state.get("goal"))
        replay = client.call("robot_verify", session=sid)
        assert replay["tick"] == state["tick"] and replay["replay_identical"]
        client.call("robot_close", session=sid)
        result = client.call("robot_use", model=model, instruction=cmd, seed=71)
        assert result["success"], (model, str(result)[:450])
        proof = client.call("robot_verify", session=result["session"])
        assert (
            proof["success"]
            and proof["decisions_identical"]
            and proof["audit_identical"]
            and proof["replay_identical"]
        )
        snap = client.call("robot_snapshot", session=result["session"])
        assert snap["tick"] == result["rounds"][-1]["ticks"] and snap["nodes"] >= 1
        print(
            f"ok MCP {model} manual={state['tick']} policy={snap['tick']} actions={proof['actions']} nodes={snap['nodes']}",
            flush=True,
        )


def world(client):
    call = client.call
    call("render_view", "use_a_local_filename", out="../image.png")
    call(
        "load_world_inline",
        "use_a_local_filename",
        world={"meshes": [{"path": "../model.glb"}]},
    )
    assert call("load_world", path="bite_size_town.kxworld")["nodes"] == 200
    start = call("robot_open", model="rover")
    sid = start["session"]
    images = []
    for n, ticks in enumerate((0, 190)):
        if n:
            call("robot_step", session=sid, ticks=ticks, set={"left": 10, "right": 10})
        info = call("robot_snapshot", session=sid, load=True)
        assert (
            info["tick"] == ticks
            and info["verified"]
            and info["loaded"]
            and info["visual_only"]
        )
        tree = call("scene_tree")
        assert tree["live_nodes"] == info["nodes"] + 1
        bodies = call("robot_observe", session=sid)["bodies"]
        for node in tree["nodes"][1:]:
            assert (
                max(abs(a - b) for a, b in zip(node["pos"], bodies[node["name"]]["p"]))
                < 0.002
            ), (node, bodies[node["name"]]["p"])
        output = call("render_view", camera=0, warmup=3, out=f"view-{n}.png")
        png = Path(output["artifact"]).read_bytes()
        assert png[:8] == b"\x89PNG\r\n\x1a\n"
        images.append(png)
    assert images[0] != images[1]
    call("render_view", "output_exists", out="view-0.png")
    call("step_physics", frames=4)
    assert call("robot_observe", session=sid)["tick"] == 190
    policy = call("robot_use", model="arm", instruction="把末端移到目标")
    info = call("robot_snapshot", session=policy["session"], load=True)
    assert info["nodes"] == len(call("scene_tree")["nodes"]) - 1
    # Node slot indices can be reused by the next loaded world. A previous
    # undo/redo command must never be applied to the new model.
    node = call("scene_tree")["nodes"][1]["name"]
    call("update_node", id=node, pos=[1, 2, 3])
    again = call("robot_snapshot", session=sid, load=True)
    assert again["tick"] == 190
    call("undo", "nothing_to_undo")
    call("redo", "nothing_to_redo")
    call("update_node", id="base", pos=[1e-8, 2, 3])
    changed = call("scene_tree")["nodes"]
    assert next(n["pos"] for n in changed if n["name"] == "base") == [0, 2, 3]
    call("delete_node", id="base")
    call("undo", "nothing_to_undo")
    call("update_node", "unknown_node", id="base", pos=[1, 2, 3])
    call(
        "add_node", "world_name_over_32_bytes", id="工业生产线左手抓取工具", mesh="unit"
    )
    call("render_view", "invalid_camera", camera=7, out="bad.png")
    call("inspect_camera", "invalid_camera", camera=7)
    call("render_view", "invalid_aov", aov="no-such-pass", out="bad.png")
    assert call("scene_tree")["live_nodes"] == again["nodes"]
    print("ok 51 MCP tools, native world, two views and independent robot time")


def main():
    cli = argparse.ArgumentParser()
    cli.add_argument("--kx", type=Path, default=ROOT / "build/kx")
    cli.add_argument("--world", type=Path)
    args = cli.parse_args()
    with tempfile.TemporaryDirectory() as tmp, connect(args, tmp) as client:
        if args.world:
            world(client)
        else:
            manual(client)
            presets(client, args.kx)


if __name__ == "__main__":
    main()
