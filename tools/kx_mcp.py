#!/usr/bin/env python3
"""Serve KX Robot Use and Voyager V7 as a single local MCP stdio server."""

import argparse
from contextlib import ExitStack
import json
import os
from pathlib import Path
import re
import signal
import subprocess
import sys
import tempfile
import time

from robot_world import encode as encode_world
from robot_mcp import ROOT, MAX_LINE, Robots, agent, close_pipe, line, pipe, require

VERSIONS = ("2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05")
BUNDLED = ROOT / "games/voyager/scenes"


def local_name(value):
    require(
        isinstance(value, str)
        and re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9_.-]{0,118}", value),
        "use_a_local_filename",
    )
    return value


def check_world_fields(item):
    # Embedded meshes and materials may also contain filenames.
    if isinstance(item, list):
        for child in item:
            check_world_fields(child)
    if isinstance(item, dict):
        for key, value in item.items():
            if key in {"path", "albedo_tex", "normal_tex", "out", "out_dir"}:
                local_name(value)
            elif key in {
                "id",
                "group",
                "parent",
                "name",
                "mesh",
                "material",
                "target",
                "prefix",
            } and isinstance(value, str):
                require(len(value.encode()) <= 32, "world_name_over_32_bytes")
            else:
                check_world_fields(value)


class World:
    """Lazy native MCP client. Robot tools can run without a graphics device."""

    def __init__(self, binary, width, height):
        self.stack = ExitStack()
        self.channel = None
        self.serial = 0
        self.command = [binary, "--mcp", "--width", str(width), "--height", str(height)]
        self.tools = {}
        if binary:
            for t in json.loads((ROOT / "docs/llm_tool_schema.json").read_bytes())[
                "tools"
            ]:
                self.tools[t["name"]] = dict(
                    name=t["name"],
                    description=t["description"],
                    inputSchema=t["input_schema"],
                )

    def rpc(self, method, params):
        self.serial += 1
        req = dict(jsonrpc="2.0", id=self.serial, method=method, params=params)
        self.channel.deadline = time.monotonic() + 120
        self.channel.send(encode_world(req))
        reply = agent.decode(self.channel.receive(4 * MAX_LINE), "voyager")
        require(
            reply.get("id") == self.serial and "result" in reply,
            "invalid_world_response",
        )
        return reply["result"]

    def call(self, name, args):
        require(name in self.tools, "world_tools_disabled")
        check_world_fields(args)
        for key in ("out", "out_dir"):
            if key in args:
                require(not os.path.lexists(args[key]), "output_exists")
        if name in ("load_world", "instantiate_prefab"):
            key = args.get("path", "")
            require(key.endswith(".kxworld"), "expected_kxworld")
            path = Path(key)
            if (BUNDLED / key).is_file() and not os.path.lexists(key):
                with path.open("xb") as f:
                    f.write((BUNDLED / key).read_bytes())
            require(path.is_file() and not path.is_symlink(), "missing_local_world")
        try:
            if self.channel is None:
                self.channel = pipe(self.stack, self.command)
                self.rpc(
                    "initialize",
                    dict(
                        protocolVersion="2024-11-05",
                        capabilities={},
                        clientInfo=dict(name="kx-local", version="1"),
                    ),
                )
                self.channel.send(
                    line(dict(jsonrpc="2.0", method="notifications/initialized"))
                )
                names = {t["name"] for t in self.rpc("tools/list", {})["tools"]}
                require(names == self.tools.keys(), "world_tool_mismatch")
            result = self.rpc("tools/call", dict(name=name, arguments=args))
            data = agent.decode(result["content"][0]["text"].encode(), "world_result")
            if data.get("ok"):
                for key in ("out", "out_dir"):
                    if key in args:
                        data["artifact"] = str(Path(args[key]).absolute())
            return data
        except (agent.Failure, OSError, KeyError, ValueError, IndexError, TypeError):
            self.close()
            raise

    def close(self):
        try:
            if self.channel:
                close_pipe(self.channel)
        finally:
            self.channel = None
            self.stack.close()


def fault(code, message):
    return dict(error=dict(code=code, message=message))


def dispatch(req, robots, world):
    if (
        not isinstance(req, dict)
        or req.get("jsonrpc") != "2.0"
        or not isinstance(req.get("method"), str)
    ):
        return fault(-32600, "Invalid Request")
    method = req["method"]
    params = req.get("params", {})
    if not isinstance(params, dict):
        return fault(-32602, "Expected object params")
    if method == "initialize":
        version = params.get("protocolVersion")
        return dict(
            result=dict(
                protocolVersion=version if version in VERSIONS else VERSIONS[0],
                capabilities=dict(tools={}),
                serverInfo=dict(name="kx", version="7.0.0"),
                instructions="Local simulation only. Start with robot_list. World files use local filenames. "
                "Load a verified robot_snapshot with load=true before render_view.",
            )
        )
    if method == "ping":
        return dict(result={})
    if method == "tools/list":
        return dict(result=dict(tools=[*robots.tools.values(), *world.tools.values()]))
    if method != "tools/call":
        return fault(-32601, "Method not found")
    name = params.get("name")
    args = params.get("arguments", {})
    if not isinstance(name, str) or not isinstance(args, dict):
        return fault(-32602, "Expected tool name and object arguments")
    if name not in robots.tools and name not in world.tools:
        return fault(-32602, "Unknown tool")
    try:
        if name in robots.tools:
            result = robots.call(name, args, world.call)
        else:
            result = world.call(name, args)
        text = line(result).decode().strip()
    except (
        ValueError,
        TypeError,
        KeyError,
        OSError,
        RecursionError,
        ArithmeticError,
        subprocess.SubprocessError,
        agent.Failure,
    ) as exc:
        result = dict(ok=False, error=str(exc)[:400])
        text = line(result).decode().strip()
    return dict(
        result=dict(
            content=[dict(type="text", text=text)],
            structuredContent=result,
            isError=result.get("ok") is False,
        )
    )


def serve(robots, world):
    stream = sys.stdin.buffer
    while True:
        raw = stream.readline(MAX_LINE + 1)
        if not raw:
            return
        rid = None
        try:
            if len(raw) > MAX_LINE:
                while raw and not raw.endswith(b"\n"):
                    raw = stream.readline(MAX_LINE + 1)
                raise ValueError("oversize")
            req = json.loads(
                raw.decode(),
                object_pairs_hook=agent.unique,
                parse_constant=agent.invalid_number,
            )
            line(req)  # also reject overflowed floats and unpaired surrogates
        except (ValueError, RecursionError, OverflowError):
            reply = fault(-32700, "Parse error or oversized message")
        else:
            if (
                isinstance(req, dict)
                and req.get("jsonrpc") == "2.0"
                and isinstance(req.get("method"), str)
                and "id" not in req
            ):
                continue
            if isinstance(req, dict):
                rid = req.get("id")
            if type(rid) not in (int, str):
                rid = None
                reply = fault(-32600, "Invalid Request")
            else:
                reply = dispatch(req, robots, world)
        sys.stdout.buffer.write(line(dict(jsonrpc="2.0", id=rid, **reply)))
        sys.stdout.buffer.flush()


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("--robot-only", action="store_true", help="omit GPU world tools")
    p.add_argument("--kx", type=Path, default=ROOT / "build/kx")
    p.add_argument("--kx-world", type=Path, default=ROOT / "build/kx_world")
    p.add_argument(
        "--output",
        type=Path,
        default=ROOT / "build/mcp",
        help="parent for a new per-connection directory",
    )
    p.add_argument("--width", type=int, default=960)
    p.add_argument("--height", type=int, default=540)
    args = p.parse_args()
    if not (320 <= args.width <= 3840 and 180 <= args.height <= 2160):
        p.error("resolution outside engine limits")
    kx = args.kx.resolve()
    binary = None if args.robot_only else args.kx_world.resolve()
    for exe in (kx, binary):
        if exe and not (exe.is_file() and os.access(exe, os.X_OK)):
            p.error(f"missing executable {exe}, run make agent")
    args.output.mkdir(parents=True, exist_ok=True)
    work = Path(tempfile.mkdtemp(dir=args.output.resolve(), prefix="kx-"))
    os.chdir(work)
    signal.signal(signal.SIGTERM, lambda *_: sys.exit(0))
    with ExitStack() as stack:
        robots = Robots(kx, work)
        stack.callback(robots.close)
        world = World(binary, args.width, args.height)
        stack.callback(world.close)
        serve(robots, world)


if __name__ == "__main__":
    try:
        main()
    except (KeyboardInterrupt, BrokenPipeError):
        pass
