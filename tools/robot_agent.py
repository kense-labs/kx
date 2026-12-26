"""Evaluate a local JSON Lines policy using KX sensors and two fresh replays."""
import argparse
from contextlib import contextmanager, nullcontext, suppress
import hashlib
import json
import os
from pathlib import Path
import queue
import select
import signal
import subprocess
import sys
import threading
import time

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "sim/robot/examples"))
from switch_trace import FIELDS as SWITCH_FIELDS, valid_switches
sys.path.pop(0)


class Failure(Exception):
    """A failed episode still produces a machine-readable report."""


class Parser(argparse.ArgumentParser):
    def error(self, message):
        print(json.dumps(dict(v=1, success=False, error="usage", detail=message)))
        self.exit(2)


def arguments(argv):
    parser = Parser(description=__doc__, usage="%(prog)s MODEL [options] -- COMMAND [ARGS...]")
    parser.add_argument("model", metavar="MODEL")
    parser.add_argument("--kx", default="./build/kx", help="KX executable")
    parser.add_argument("--out", type=Path, required=True, help="New episode directory")
    parser.add_argument("--hide-scene-name", action="store_true", help="Set the scene label to episode")
    parser.add_argument("--seed", type=int, default=0)
    parser.add_argument("--noise-mm", type=float, default=0)
    parser.add_argument("--dropout", type=float, default=0)
    parser.add_argument("--max-actions", type=int, default=4096, help="Combined step and scan commands")
    parser.add_argument("--max-ticks", type=int, default=24000, help="Total simulated ticks")
    parser.add_argument("--max-line-bytes", type=int, default=16384, help="Policy reply bytes excluding LF or CRLF")
    parser.add_argument("--timeout", type=float, default=60, help="Wall seconds including replays")
    split = argv.index("--") if "--" in argv else len(argv)
    args = parser.parse_args(argv[:split])
    args.command = argv[split+1:]
    if not args.command:
        parser.error("Supply a policy command after --")
    for key, lo, hi in (("seed", 0, 2147483647), ("noise_mm", 0, 1000), ("dropout", 0, 1),
                        ("max_actions", 1, 100000), ("max_ticks", 1, 1000000),
                        ("max_line_bytes", 1, 16384), ("timeout", .01, 3600)):
        if not lo <= getattr(args, key) <= hi:
            parser.error(f"--{key.replace('_', '-')} must be in [{lo}, {hi}]")
    return args


def remaining(deadline):
    seconds = deadline - time.monotonic()
    if seconds <= 0:
        raise Failure("timeout")
    return seconds


@contextmanager
def child(command, err, *, output=subprocess.PIPE):
    # Each worker has its own process group. Terminate descendants even if
    # their parent exited and left the output pipe open.
    if os.name == "nt":
        p = subprocess.Popen(command, stdin=subprocess.PIPE, stdout=output, stderr=err,
                             creationflags=subprocess.CREATE_NEW_PROCESS_GROUP, bufsize=0)
    else:
        p = subprocess.Popen(command, stdin=subprocess.PIPE, stdout=output, stderr=err,
                             start_new_session=True, bufsize=0)
    try:
        yield p
    finally:
        if os.name == "nt":
            with suppress(OSError):
                p.stdin.close()
            if p.poll() is None:
                with suppress(subprocess.TimeoutExpired, OSError):
                    p.wait(timeout=0.5)
            if p.poll() is None:
                with suppress(OSError, subprocess.SubprocessError):
                    subprocess.run(["taskkill", "/F", "/T", "/PID", str(p.pid)],
                                   stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=5)
                if p.poll() is None:
                    with suppress(OSError):
                        p.kill()
        else:
            # macOS may report EPERM for a group containing only a zombie.
            with suppress(ProcessLookupError, PermissionError):
                os.killpg(p.pid, signal.SIGKILL)
            if p.poll() is None:
                p.kill()
        with suppress(OSError):
            p.stdin.close()
        if p.stdout:
            with suppress(OSError):
                p.stdout.close()
        if p.stderr:
            with suppress(OSError):
                p.stderr.close()
        with suppress(OSError):
            p.wait()


class Channel:
    """Bound both directions, including partial lines and blocked writes."""

    def __init__(self, process, deadline, source, log=None, stderr=None):
        self.p = process
        self.deadline = deadline
        self.source = source
        self.log = log
        self.stderr = stderr
        self._nt = (os.name == "nt")
        if self._nt:
            self._buf = bytearray()
            self._out_q = queue.Queue()
            self._stderr_done = threading.Event()
            threading.Thread(target=self._pump_stdout, daemon=True).start()
            if self.stderr is not None and process.stderr is not None:
                threading.Thread(target=self._pump_stderr, daemon=True).start()
            else:
                self._stderr_done.set()
        else:
            os.set_blocking(process.stdin.fileno(), False)

    def _pump_stdout(self):
        fd = self.p.stdout.fileno()
        try:
            while True:
                chunk = os.read(fd, 65536)
                self._out_q.put(chunk)
                if not chunk:
                    return
        except OSError:
            self._out_q.put(b"")

    def _pump_stderr(self):
        fd = self.p.stderr.fileno()
        try:
            while True:
                block = os.read(fd, 65536)
                if not block:
                    return
                if self.stderr is not None:
                    self.stderr.write(block[:max(0, 1048576 - self.stderr.tell())])
        except OSError:
            return
        finally:
            self._stderr_done.set()

    def ready(self, writing=False, diagnostics_only=False):
        # Check for a queued reply before writing each observation. A previous
        # read can end exactly at CRLF even with more data already in the pipe.
        reads = [] if diagnostics_only else [self.p.stdout]
        if self.stderr:
            reads.append(self.p.stderr)
        writes = [self.p.stdin] if writing else []
        ready, writable, _ = select.select(reads, writes, [], remaining(self.deadline))
        if not ready and not writable:
            raise Failure("timeout")
        if self.p.stderr in ready:
            block = os.read(self.p.stderr.fileno(), 65536)
            if not block:
                self.stderr = None
            else:
                self.stderr.write(block[:max(0, 1048576-self.stderr.tell())])
        if writing and self.p.stdout in ready:
            chunk = os.read(self.p.stdout.fileno(), 1)
            if self.log:
                self.log.write(chunk)
            raise Failure(self.source + ("_extra_output" if chunk else "_eof"))
        return bool(writable) if writing else self.p.stdout in ready

    def send(self, raw):
        if self._nt:
            remaining(self.deadline)
            if self._buf:
                raise Failure(self.source + "_extra_output")
            with suppress(queue.Empty):
                chunk = self._out_q.get_nowait()
                if self.log and chunk:
                    self.log.write(chunk[:1])
                raise Failure(self.source + ("_extra_output" if chunk else "_eof"))
            view = memoryview(raw)
            fd = self.p.stdin.fileno()
            while view:
                remaining(self.deadline)
                try:
                    n = os.write(fd, view)
                    if n <= 0:
                        raise Failure(self.source + "_closed")
                    view = view[n:]
                except OSError as exc:
                    raise Failure(self.source + "_closed") from exc
            return
        view = memoryview(raw)
        while view:
            if self.ready(writing=True):
                try:
                    view = view[os.write(self.p.stdin.fileno(), view):]
                except BlockingIOError:
                    continue
                except BrokenPipeError as exc:
                    raise Failure(self.source + "_closed") from exc

    def receive(self, limit=1048576, eof=False):
        if self._nt:
            raw = bytearray()
            while True:
                if self._buf:
                    chunk = bytes(self._buf)
                    self._buf.clear()
                else:
                    try:
                        chunk = self._out_q.get(timeout=remaining(self.deadline))
                    except queue.Empty as exc:
                        raise Failure("timeout") from exc
                if self.log and chunk:
                    self.log.write(chunk)
                if eof:
                    if chunk:
                        raise Failure(self.source + "_extra_output")
                    return
                if not chunk:
                    raise Failure(self.source + "_eof")
                nl = chunk.find(b"\n")
                if nl >= 0:
                    if nl + 1 < len(chunk):
                        self._buf.extend(chunk[nl + 1:])
                        if self.log:
                            raise Failure(self.source + "_extra_output")
                        chunk = chunk[:nl + 1]
                    raw.extend(chunk)
                    if len(raw) - (2 if raw.endswith(b"\r\n") else 1) <= limit:
                        if self.log and (self._buf or not self._out_q.empty()):
                            raise Failure(self.source + "_extra_output")
                        return bytes(raw)
                    raise Failure(self.source + "_line_too_long")
                raw.extend(chunk)
                if len(raw) > limit + int(raw.endswith(b"\r")):
                    raise Failure(self.source + "_line_too_long")
        raw = bytearray()
        while True:
            if not self.ready():
                continue
            chunk = os.read(self.p.stdout.fileno(), min(65536, limit + 2 - len(raw)))
            if self.log:
                self.log.write(chunk)
            if eof:
                if chunk:
                    raise Failure(self.source + "_extra_output")
                return
            if not chunk:
                raise Failure(self.source + "_eof")
            raw.extend(chunk)
            if b"\n" in chunk:
                if not chunk.endswith(b"\n") or chunk.count(b"\n") != 1:
                    raise Failure(self.source + "_extra_output")
                if len(raw) - (2 if raw.endswith(b"\r\n") else 1) <= limit:
                    if self.log and select.select([self.p.stdout], [], [], 0)[0]:
                        extra = os.read(self.p.stdout.fileno(), 1)
                        if extra:
                            self.log.write(extra)
                            raise Failure(self.source + "_extra_output")
                    return bytes(raw)
            if len(raw) > limit + int(raw.endswith(b"\r")):
                raise Failure(self.source + "_line_too_long")

    def finish(self):
        self.p.stdin.close()
        self.receive(eof=True)
        if self._nt:
            if not self._stderr_done.wait(timeout=remaining(self.deadline)):
                raise Failure("timeout")
        else:
            # Some programs close stdout before finishing their diagnostic output.
            while self.stderr:
                self.ready(diagnostics_only=True)
        if self.p.wait(timeout=remaining(self.deadline)):
            raise Failure(self.source + "_exit")


def unique(pairs):
    values = dict(pairs)
    if len(values) != len(pairs):
        raise ValueError("duplicate key")
    return values


def invalid_number(token):
    raise ValueError(token)


def decode(line, source):
    try:
        item = json.loads(line.decode("utf-8"), object_pairs_hook=unique, parse_constant=invalid_number)
        if isinstance(item, dict):
            return item
    except (ValueError, RecursionError):
        pass
    raise Failure(source + "_bad_json")


SENSORS = {"switches": SWITCH_FIELDS, "rays": {"distance"}, "ranges": {"distance"}, "touch": {"contact", "force"},
           "imu": {"valid", "gyro", "specific_force"}, "wrench": {"valid", "force", "torque"}}
HEADER = {"v", "ok", "scene", "hz", "tick", "drives", "rays"}
DRIVE = {"type", "min", "max", "target", "position", "speed", "force", "torque", "angle", "attached", "effort"}
SCAN = {"ray", "width", "height", "fov_y", "aspect", "distances"}


def valid_scan(state, action):
    if action is None or action.get("op") != "scan":
        return "scan" not in state
    scan = state.get("scan")
    rgb = action.get("rgb") is True
    keys = SCAN | {"rgb"} if rgb else SCAN
    if "crop" in action:
        keys = keys | {"crop"}
    if (not isinstance(scan, dict) or scan.keys() != keys
            or any(scan[k] != action.get(k) for k in ("ray", "width", "height"))
            or type(scan["width"]) is not int or type(scan["height"]) is not int
            or not isinstance(scan["distances"], list)):
        return False
    width, height = scan["width"], scan["height"]
    if "crop" in action:
        rect = scan["crop"]
        if (not isinstance(rect, list) or len(rect) != 4 or rect != action["crop"]
                or any(type(v) is not int for v in rect + action["crop"])):
            return False
        x, y, w, h = rect
        if not (0 <= x < x+w <= width and 0 <= y < y+h <= height):
            return False
        width, height = w, h
    if len(scan["distances"]) != width * height:
        return False
    # The largest permitted ray is 1000 m with up to 1 m of sensor noise.
    if any(d is not None and (type(d) not in (int, float) or not 0 <= d <= 1001)
           for d in scan["distances"]):
        return False
    if any(type(scan[k]) not in (int, float) or not 0 < scan[k] < float("inf")
           for k in ("fov_y", "aspect")):
        return False
    if not rgb:
        return True
    colors = scan["rgb"]
    return (isinstance(colors, list) and len(colors) == len(scan["distances"])
            and all(c is None if d is None else type(c) is int and 0 <= c <= 0xFFFFFF
                    for c, d in zip(colors, scan["distances"])))


def check_observation(raw, tick, out, action=None):
    state = decode(raw, "kx")
    if state.get("ok") is not True:
        (out / "rejection.json").write_bytes(raw)
        raise Failure("kx_rejected")
    if (not HEADER <= state.keys() <= HEADER | SENSORS.keys() | {"scan"}
            or state["v"] != 1 or state["tick"] != tick or state["hz"] != 120
            or not isinstance(state["drives"], dict)
            or any(not isinstance(d, dict) or not d.keys() <= DRIVE for d in state["drives"].values())
            or any(not isinstance(state.get(key, {}), dict)
                   or any(not isinstance(s, dict) or s.keys() != fields for s in state.get(key, {}).values())
                   for key, fields in SENSORS.items())
            or ("switches" in state and not valid_switches(state["switches"], tick))
            or len(state.get("ranges", {})) > 32
            or any(d is not None and (type(d) not in (int, float) or not 0 <= d <= 1000)
                   for d in (r["distance"] for r in state.get("ranges", {}).values()))
            or not valid_scan(state, action)):
        raise Failure("unexpected_observation")


@contextmanager
def transcript(out, name, report):
    """Remember the exact stream accepted during control, including on failure."""
    digest = hashlib.sha256()
    with (out / (name + ".jsonl")).open("xb") as stream:
        def write(raw):
            stream.write(raw)
            digest.update(raw)

        try:
            yield write
        finally:
            report[name + "_sha256"] = digest.hexdigest()


def check_transcripts(out, report, deadline):
    for name in ("actions", "observations", "input"):
        if name + "_sha256" not in report:
            continue
        digest = hashlib.sha256()
        with (out / (name + ".jsonl")).open("rb") as stream:
            for block in iter(lambda: stream.read(65536), b""):
                remaining(deadline)
                digest.update(block)
        if digest.hexdigest() != report[name + "_sha256"]:
            raise Failure(name + "_changed")


def control(args, command, report, deadline, errors):
    out = args.out
    channel = transcript(out, "input", report) if args.port else nullcontext()
    with channel as forward, transcript(out, "observations", report) as observe, transcript(out, "actions", report) as record, \
            (out / "policy.log").open("xb") as log, (out / "policy.stderr").open("xb") as stderr, \
            child(command, errors) as sim, child(args.command, subprocess.PIPE) as agent:
        robot = Channel(sim, deadline, "kx")
        policy = Channel(agent, deadline, "policy", log, stderr)
        raw = robot.receive()
        check_observation(raw, 0, out)
        while True:
            observe(raw)
            # Record exactly what an optional port adapter exposes to the policy.
            packet = args.port.observation(raw) if args.port else raw
            if forward:
                forward(packet)
            policy.send(packet)
            reply = policy.receive(args.max_line_bytes)
            action = decode(reply, "policy")
            if action == {"op": "done"}:
                policy.finish()
                robot.finish()
                return
            op = action.get("op")
            if op not in ("scan", "step"):
                raise Failure("forbidden_op")
            ticks = action.get("ticks") if op == "step" else 0
            if op == "step" and (type(ticks) is not int or not 1 <= ticks <= 2400):
                raise Failure("bad_ticks")
            if report["actions"] >= args.max_actions:
                raise Failure("action_limit")
            if report["tick"] + ticks > args.max_ticks:
                raise Failure("tick_limit")
            if args.port:
                reply = args.port.command(reply)
                action = decode(reply, "adapter")
                if action.get("op") != op or action.get("ticks", 0) != ticks:
                    raise Failure("adapter_changed_time")
            robot.send(reply)
            raw = robot.receive()
            check_observation(raw, report["tick"] + ticks, out, action)
            record(reply)
            report["actions"] += 1
            report["tick"] += ticks
            report["scans"] += op == "scan"


def run(command, output, deadline, errors):
    with output.open("xb") as dest, child(command, errors, output=dest) as proc:
        proc.stdin.close()
        return proc.wait(timeout=remaining(deadline))


def verify(args, command, options, report, deadline, errors):
    out = args.out
    replay, audit = out / "replay.jsonl", out / "audit.jsonl"
    script = [*command, "--script", out / "actions.jsonl"]
    check_transcripts(out, report, deadline)
    if run([*script, *options], replay, deadline, errors):
        raise Failure("replay_failed")
    with replay.open("rb") as actual, (out / "observations.jsonl").open("rb") as original:
        while True:
            remaining(deadline)
            block = original.read(65536)
            if block != actual.read(65536):
                raise Failure("replay_mismatch")
            if not block:
                break
    report["replay_identical"] = True
    code = run([*script, "--require-held"], audit, deadline, errors)
    check_transcripts(out, report, deadline)
    if code not in (0, 3):
        raise Failure("audit_failed")
    count = 0
    with audit.open("rb") as trace:
        for count, line in enumerate(trace, 1):
            remaining(deadline)
    if count != report["actions"] + 1:
        raise Failure("audit_length")
    final = decode(line, "audit")
    goal = final.get("goal")
    if final.get("ok") is not True or final.get("tick") != report["tick"] or not isinstance(goal, dict):
        raise Failure("audit_invalid")
    report.update(goal=goal, passed=final.get("passed", 0), checkpoints=final.get("checkpoints", []))
    for field in ("safety", "touch_pairs", "contact_impulses", "loads", "score"):
        if field in final:
            report[field] = final[field]
    if code or goal.get("success") is not True or goal.get("held", 0) < goal.get("hold", 1):
        raise Failure("goal_not_held")


def evaluate(args, report):
    deadline = time.monotonic() + args.timeout
    model = args.out / "model.json"
    options = ["--sensors-only", "--seed", str(args.seed), "--noise-mm", str(args.noise_mm),
               "--dropout", str(args.dropout)]
    with (args.out / "kx.stderr").open("xb") as errors:
        report["phase"] = "model"
        if run([args.kx, "robot", "describe", args.model], model, deadline, errors):
            raise Failure("invalid_model")
        # describe adds a newline even for a file at the 256 KiB limit.
        original = model.read_bytes().removesuffix(b"\n")
        spec = decode(original, "model")
        if not isinstance(spec.get("goal"), dict):
            raise Failure("missing_goal")
        source = original.rstrip(b"\r\n")
        if args.hide_scene_name:
            (args.out / "original-model.json").write_bytes(original)
            spec["name"] = "episode"
            source = json.dumps(spec, separators=(",", ":")).encode()
        model.write_bytes(source)
        command = [args.kx, "robot", "run", model]
        report["phase"] = "control"
        control(args, [*command, *options], report, deadline, errors)
        report["phase"] = "verify"
        with model.open("rb") as snapshot:
            if snapshot.read(len(source) + 1) != source:
                raise Failure("model_changed")
        verify(args, command, options, report, deadline, errors)
        report.update(phase="complete", success=True)


def main(argv, *, port=None):
    args = arguments(argv)
    args.port = port
    report = dict(v=1, success=False, directory=str(args.out), phase="setup", error=None,
                  hide_scene_name=args.hide_scene_name,
                  seed=args.seed, noise_mm=args.noise_mm, dropout=args.dropout,
                  actions=0, scans=0, tick=0, replay_identical=False, goal=None)
    try:
        args.out.mkdir(parents=True, exist_ok=False)
    except OSError as exc:
        print(json.dumps(dict(report, error="output_unavailable", detail=str(exc))))
        return 2
    try:
        evaluate(args, report)
    except Failure as exc:
        report["error"] = str(exc)
    except subprocess.TimeoutExpired:
        report["error"] = "timeout"
    except KeyboardInterrupt:
        report["error"] = "interrupted"
    except OSError as exc:
        report.update(error="process_or_io_error", detail=str(exc))
    summary = json.dumps(report, separators=(",", ":"))
    (args.out / "summary.json").write_text(summary + "\n", encoding="utf-8")
    print(summary)
    if report["success"]:
        return 0
    return 2 if report["phase"] == "model" and report["error"] != "timeout" else 3


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
