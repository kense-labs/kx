"""Local, persistent 120 Hz simulations shared by the KX MCP tools."""

from contextlib import ExitStack
import hashlib
import json
import math
from pathlib import Path
import subprocess
import sys
import tempfile
import time

import robot_agent as agent

ROOT = Path(__file__).resolve().parents[1]
TOOLS = ROOT / "tools"
MAX_LINE = 1 << 20


def line(value):
    return (
        json.dumps(value, ensure_ascii=False, allow_nan=False, separators=(",", ":"))
        + "\n"
    ).encode()


def require(condition, error):
    if not condition:
        raise ValueError(error)


def execute(args, *, codes=(0,), timeout=30):
    p = subprocess.run(
        args, stdin=subprocess.DEVNULL, capture_output=True, timeout=timeout
    )
    if p.returncode not in codes:
        try:
            result = agent.decode(p.stdout, "cli")
        except agent.Failure:
            raise ValueError("cli_failed") from None
        raise ValueError(result.get("detail") or result.get("error", "cli_failed"))
    return agent.decode(p.stdout, "cli")


def pipe(stack, command):
    p = stack.enter_context(agent.child(command, subprocess.DEVNULL))
    return agent.Channel(p, time.monotonic() + 60, "engine")


def close_pipe(channel):
    if channel.p.poll() is None:
        channel.p.stdin.close()
        try:
            channel.p.wait(timeout=3)
        except subprocess.TimeoutExpired:
            pass  # The owning ExitStack reaps unresponsive children.


class Simulation:
    """Record only accepted commands, so validation errors never enter a replay."""

    def __init__(self, kx, folder, model, sensors, options):
        self.folder = folder
        self.model = model
        self.limited = sensors
        self.count = 0
        self.digest = hashlib.sha256()
        self.stack = ExitStack()
        self.args = [kx, "robot", "run", folder / "model.json", *options]
        self.tape = folder / "actions.jsonl"
        try:
            self.channel = pipe(self.stack, self.args + ["--record", self.tape])
            first = self.accept(self.channel.receive())
            require(first.get("ok"), first.get("error", "robot_init_failed"))
        except BaseException:
            self.stack.close()
            raise

    def accept(self, raw):
        state = agent.decode(raw, "robot")
        if state.get("ok"):
            self.state = state
            self.digest.update(raw)
            self.count += 1
        return state

    def apply(self, operation, args):
        expected = args.pop("expected_tick", self.state["tick"])
        require(expected == self.state["tick"], "stale_tick")
        raw = line(dict(op=operation, **args))
        require(len(raw) <= 16385, "command_too_large")
        self.channel.deadline = time.monotonic() + 30
        self.channel.send(raw)
        return self.accept(self.channel.receive())

    def verify(self):
        digest = hashlib.sha256()
        # Batch stdout can contain several frames in one read. Hash the
        # complete stream without buffering a long RGB-D tape in memory.
        with tempfile.TemporaryFile() as output:
            p = subprocess.run(
                self.args + ["--script", self.tape],
                stdin=subprocess.DEVNULL,
                stdout=output,
                stderr=subprocess.DEVNULL,
                timeout=120,
            )
            require(p.returncode == 0, "replay_failed")
            output.seek(0)
            for block in iter(lambda: output.read(MAX_LINE), b""):
                digest.update(block)
        require(digest.digest() == self.digest.digest(), "replay_mismatch")
        return dict(
            ok=True,
            frames=self.count,
            tick=self.state["tick"],
            replay_identical=True,
            sensors_only=self.limited,
            sha256=digest.hexdigest(),
        )

    def close(self):
        try:
            close_pipe(self.channel)
        finally:
            self.stack.close()


def integer(lo, hi):
    return dict(type="integer", minimum=lo, maximum=hi)


def tool(name, description, props, required=()):
    schema = dict(type="object", properties=props, additionalProperties=False)
    if required:
        schema["required"] = list(required)
    return dict(name=name, description=description, inputSchema=schema)


def schemas(names):
    model = dict(
        oneOf=[dict(type="string", enum=names), dict(type="object")],
        description="Built-in preset or inline KX robot model JSON. No paths.",
    )
    seed = integer(0, 2147483647)
    sensor = dict(
        seed=seed,
        noise_mm=dict(type="number", minimum=0, maximum=1000),
        dropout=dict(type="number", minimum=0, maximum=1),
    )
    ref = dict(session=dict(type="string", minLength=1, maxLength=80))
    tick = dict(expected_tick=integer(0, 2**63 - 1))
    values = dict(type="object", additionalProperties=dict(type="number"))
    return [
        tool(
            "robot_list",
            "List simulated presets and Chinese/English instructions for robot_use.",
            {},
        ),
        tool(
            "robot_describe",
            "Inspect a robot model including drives, rays, limits and goal.",
            dict(model=model),
            ["model"],
        ),
        tool(
            "robot_open",
            "Start an independent KX physics world at tick 0. Use sensors_only for blind control. "
            "Noise, dropout and seed require sensors_only. Up to four live sessions.",
            dict(model=model, sensors_only=dict(type="boolean"), **sensor),
            ["model"],
        ),
        tool(
            "robot_step",
            "Set drive targets and optional effort limits, then integrate 1-2400 ticks at 120 Hz. "
            "Supply expected_tick to reject a stale update. Unspecified targets persist.",
            dict(**ref, ticks=integer(1, 2400), set=values, effort=values, **tick),
            ["session", "ticks"],
        ),
        tool(
            "robot_observe",
            "Read the current frame without advancing time.",
            ref,
            ["session"],
        ),
        tool(
            "robot_scan",
            "Request depth and optional RGB on a named onboard ray without advancing time.",
            dict(
                **ref,
                ray=dict(type="string"),
                width=integer(1, 128),
                height=integer(1, 96),
                rgb=dict(type="boolean"),
                crop=dict(type="array", items=integer(0, 128), minItems=4, maxItems=4),
            ),
            ["session", "ray", "width", "height"],
        ),
        tool(
            "robot_reset",
            "Return a live simulation to its initial state. Preserve the recorded commands.",
            ref,
            ["session"],
        ),
        tool(
            "robot_close",
            "Release a live physics world. Keep the model and command tape.",
            ref,
            ["session"],
        ),
        tool(
            "robot_use",
            "Run the local sensor policy on a task from robot_list. Check success separately "
            "from replay agreement. Returns a recorded session for robot_verify and robot_snapshot.",
            dict(
                model=model,
                instruction=dict(type="string", minLength=1, maxLength=500),
                rounds=integer(1, 12),
                **sensor,
            ),
            ["model", "instruction"],
        ),
        tool(
            "robot_verify",
            "Replay a live tape or a robot_use session. For a policy also verify decisions and grading.",
            ref,
            ["session"],
        ),
        tool(
            "robot_snapshot",
            "Save a visual .kxworld from the audited state. Set load=true to replace the active "
            "V7 scene with that snapshot. No robot time advances. Unavailable for sensors_only.",
            dict(**ref, load=dict(type="boolean")),
            ["session"],
        ),
    ]


def matches(value, schema):
    if "oneOf" in schema:
        return any(matches(value, s) for s in schema["oneOf"])
    if "enum" in schema:
        return value in schema["enum"]
    kind = schema["type"]
    if kind == "string":
        return isinstance(value, str) and schema.get("minLength", 0) <= len(
            value
        ) <= schema.get("maxLength", 1024)
    if kind == "boolean":
        return type(value) is bool
    if kind == "array":
        return (
            isinstance(value, list)
            and schema["minItems"] <= len(value) <= schema["maxItems"]
            and all(matches(x, schema["items"]) for x in value)
        )
    if kind == "object":
        if (
            not isinstance(value, dict)
            or not set(schema.get("required", ())) <= value.keys()
        ):
            return False
        if "additionalProperties" not in schema:
            return True  # KX validates the complete inline model.
        for k, v in value.items():
            spec = schema.get("properties", {}).get(k, schema["additionalProperties"])
            if not spec or not matches(v, spec):
                return False
        return True
    return (
        type(value) in ((int,) if kind == "integer" else (int, float))
        and math.isfinite(value)
        and schema.get("minimum", -math.inf) <= value <= schema.get("maximum", math.inf)
    )


class Robots:
    def __init__(self, kx, work):
        self.kx = kx
        self.work = work
        self.live = {}
        self.runs = {}
        self.names = execute([kx, "robot", "list"])["models"]
        self.tools = {t["name"]: t for t in schemas(self.names)}
        self.catalog = execute([sys.executable, "-B", TOOLS / "robot_use.py", "--list"])
        require(
            sorted(self.names) == sorted(x["model"] for x in self.catalog["tasks"]),
            "catalog_mismatch",
        )

    def model(self, source):
        if isinstance(source, dict):
            return source
        return execute([self.kx, "robot", "describe", source])

    def start(self, name, args):
        source = args.pop("model")
        model = self.model(source)
        data = line(model)
        require(len(data) <= 262144, "model_too_large")
        folder = Path(tempfile.mkdtemp(dir=self.work, prefix="robot-"))
        path = folder / "model.json"
        path.write_bytes(data)
        sid = folder.name
        if name == "robot_use":
            out = folder / "run"
            instruction = args.pop("instruction")
            options = [
                v
                for key, value in args.items()
                for v in ("--" + key.replace("_", "-"), str(value))
            ]
            result = execute(
                [
                    sys.executable,
                    "-B",
                    TOOLS / "robot_use.py",
                    "--kx",
                    self.kx,
                    "--out",
                    out,
                    *options,
                    "--",
                    path,
                    instruction,
                ],
                codes=(0, 3),
                timeout=240,
            )
            self.runs[sid] = out
            return dict(ok=True, session=sid, directory=str(out), **result)
        require(len(self.live) < 4, "live_session_limit")
        limited = args.pop("sensors_only", False)
        require(limited or not args, "requires_sensors_only")
        options = ["--sensors-only"] if limited else []
        for key, value in args.items():
            options.extend(["--" + key.replace("_", "-"), str(value)])
        sim = Simulation(self.kx, folder, model, limited, options)
        self.live[sid] = sim
        return dict(session=sid, directory=str(folder), **sim.state)

    def policy_verify(self, sid):
        return execute(
            [
                sys.executable,
                "-B",
                TOOLS / "robot_use_verify.py",
                self.runs[sid],
                "--kx",
                self.kx,
            ],
            timeout=240,
        )

    def snapshot(self, sid, load, world):
        from robot_world import scene, encode

        path = self.work / f"{sid}-{time.monotonic_ns()}.kxworld"
        if sid in self.live:
            sim = self.live[sid]
            require(not sim.limited, "sensors_only")
            sim.verify()
            doc = scene(sim.model, sim.state)
            with path.open("xb") as f:
                f.write(encode(doc))
            tick, nodes = sim.state["tick"], len(doc["nodes"])
        else:
            report = execute(
                [
                    sys.executable,
                    "-B",
                    TOOLS / "robot_world.py",
                    "--session",
                    self.runs[sid],
                    "--kx",
                    self.kx,
                    "--out",
                    path,
                ],
                timeout=240,
            )
            require(report["verified"], "unverified_snapshot")
            tick, nodes = report["tick"], report["nodes"]
        result = dict(
            ok=True,
            session=sid,
            tick=tick,
            path=str(path),
            nodes=nodes,
            visual_only=True,
            loaded=False,
            verified=True,
        )
        if load:
            reply = world("load_world", dict(path=path.name, physics=False))
            require(
                reply.get("ok") and reply.get("nodes") == result["nodes"],
                "snapshot_load_failed",
            )
            result.update(loaded=True, world=reply)
        return result

    def call(self, name, args, world):
        require(matches(args, self.tools[name]["inputSchema"]), "invalid_arguments")
        args = args.copy()
        if name == "robot_list":
            return dict(ok=True, hz=120, models=self.names, tasks=self.catalog["tasks"])
        if name == "robot_describe":
            model = args["model"]
            if isinstance(model, dict):
                with tempfile.TemporaryDirectory(dir=self.work) as tmp:
                    path = Path(tmp) / "model.json"
                    path.write_bytes(line(model))
                    model = execute([self.kx, "robot", "describe", path])
            return dict(ok=True, model=self.model(model))
        if name in ("robot_open", "robot_use"):
            return self.start(name, args)
        sid = args.pop("session")
        require(sid in self.live or sid in self.runs, "unknown_session")
        if name == "robot_snapshot":
            return self.snapshot(sid, args.get("load", False), world)
        if sid in self.runs:
            require(name == "robot_verify", "recorded_session")
            return dict(session=sid, **self.policy_verify(sid))
        sim = self.live[sid]
        if name == "robot_close":
            self.live.pop(sid).close()
            return dict(ok=True, session=sid, closed=True)
        if name == "robot_verify":
            return dict(session=sid, **sim.verify())
        try:
            return dict(session=sid, **sim.apply(name[6:], args))
        except (agent.Failure, OSError):
            self.live.pop(sid).close()
            raise

    def close(self):
        for sim in self.live.values():
            sim.close()
        self.live.clear()
