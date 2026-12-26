"""Replay a KX action tape at every tick and verify all original observations."""
import argparse
from contextlib import nullcontext
import hashlib
import json
import os
from pathlib import Path
import select
import subprocess
import tempfile
import time

from robot_agent import Failure, check_observation, child, decode, remaining, valid_scan

MAX_ACTION = 16384
MAX_ROW = 1048576
ADVANCE = b'{"op":"step","ticks":1}\n'


def encode(obj):
    return json.dumps(obj, separators=(",", ":"), allow_nan=False).encode() + b"\n"


class Budget:
    """Cap the combined JSONL output, including the expanded action tape."""

    def __init__(self, args):
        self.left = args.max_bytes
        self.deadline = time.monotonic() + args.timeout

    def write(self, file, data):
        remaining(self.deadline)
        self.left -= len(data)
        if self.left < 0:
            raise Failure("byte_limit")
        file.write(data)


def commands(stream, budget):
    while True:
        remaining(budget.deadline)
        raw = stream.readline(MAX_ACTION + 3)
        if not raw:
            return
        line = raw.removesuffix(b"\n").removesuffix(b"\r")
        if len(line) > MAX_ACTION:
            raise Failure("command_too_large")
        if line:
            yield line, decode(line, "action")


def expand(args, folder, budget):
    tick = total = actions = dense = resets = scans = 0
    quit_seen = False
    with args.tape.open("rb") as tape, (folder / "source.jsonl").open("xb") as source, \
            (folder / "actions.jsonl").open("xb") as target, (folder / "boundaries.jsonl").open("xb") as index:
        budget.write(index, encode(dict(original=0, dense=0, tick=0, op="initial")))
        for line, command in commands(tape, budget):
            if quit_seen:
                raise Failure("actions_after_quit")
            op = command.get("op")
            if op not in ("step", "observe", "scan", "reset", "quit"):
                raise Failure("bad_op")
            budget.write(source, line + b"\n")
            if op == "quit":
                # KX exits without emitting an observation for this command.
                budget.write(target, line + b"\n")
                quit_seen = True
                continue
            actions += 1
            if actions > args.max_actions:
                raise Failure("action_limit")
            if op == "step":
                n = command.get("ticks")
                if type(n) is not int or not 1 <= n <= 2400:
                    raise Failure("bad_ticks")
                total += n
                if total > args.max_ticks:
                    raise Failure("tick_limit")
                tick += n
                dense += n
                # Both set and effort persist. Apply both on the first tick,
                # leaving the remaining ticks free of extra controller writes.
                budget.write(target, encode(dict(command, ticks=1)))
                budget.write(target, ADVANCE * (n - 1))
            else:
                scans += op == "scan"
                if op == "reset":
                    tick = 0
                    resets += 1
                dense += 1
                budget.write(target, line + b"\n")
            budget.write(index, encode(dict(original=actions, dense=dense, tick=tick, op=op)))
    return dict(actions=actions, dense_actions=dense, ticks=total, tick=tick, resets=resets,
                scans=scans, boundaries=actions+1)


def output_lines(process, deadline):
    """Read complete lines without waiting forever on a partial or oversized row."""
    pending = bytearray()
    fd = process.stdout.fileno()
    if os.name == "nt":
        import queue, threading
        q = queue.Queue()
        def _pump():
            try:
                while True:
                    b = os.read(fd, 65536)
                    q.put(b)
                    if not b:
                        return
            except OSError:
                q.put(b"")
        threading.Thread(target=_pump, daemon=True).start()
    while True:
        if os.name == "nt":
            try:
                block = q.get(timeout=remaining(deadline))
            except queue.Empty as exc:
                raise Failure("timeout") from exc
        else:
            if not select.select([fd], [], [], remaining(deadline))[0]:
                raise Failure("timeout")
            block = os.read(fd, 65536)
        if not block:
            if pending:
                raise Failure("incomplete_observation")
            return
        pending.extend(block)
        start = 0
        while True:
            end = pending.find(b"\n", start)
            if end < 0:
                break
            if end - start > MAX_ROW:
                raise Failure("observation_too_large")
            yield bytes(pending[start:end+1])
            start = end+1
        del pending[:start]
        if len(pending) > MAX_ROW:
            raise Failure("observation_too_large")


def schedule(tape, budget):
    tick = 0
    yield tick, {}
    for _, command in commands(tape, budget):
        op = command["op"]
        if op == "quit":
            return
        if op == "step":
            tick += command["ticks"]
        if op == "reset":
            tick = 0
        yield tick, command


def full_observation(state, action):
    if (state.get("v") != 1 or state.get("hz") != 120 or "goal" not in state
            or not all(isinstance(state.get(key), dict) for key in ("bodies", "drives", "rays"))):
        return False
    goal = state["goal"]
    if goal is not None and (not isinstance(goal, dict) or type(goal.get("held")) is not int
                             or type(goal.get("hold")) is not int):
        return False
    if action.get("op") != "scan":
        return "scan" not in state
    scan = state.get("scan")
    fields = {"eye", "forward", "up", "labels", "ids"}
    if not isinstance(scan, dict) or not fields <= scan.keys():
        return False
    sensor = {k: v for k, v in scan.items() if k not in fields}
    return (valid_scan({"scan": sensor}, action) and isinstance(scan["ids"], list)
            and len(scan["ids"]) == len(scan["distances"]))


def replay(args, folder, budget, dense):
    tape = folder / ("actions.jsonl" if dense else "source.jsonl")
    output = folder / ("observations.jsonl" if dense else "original.jsonl")
    reference = folder / "original.jsonl" if dense else args.reference
    command = [args.kx, "robot", "run", args.model, "--script", tape]
    if args.sensors_only:
        command += ["--sensors-only", "--seed", str(args.seed), "--noise-mm", str(args.noise_mm),
                    "--dropout", str(args.dropout)]
    if args.require_held:
        command.append("--require-held")
    digest = hashlib.sha256()
    with tape.open("rb") as source, output.open("xb") as target, \
            (reference.open("rb") if reference else nullcontext()) as expected, \
            (folder / "boundaries.jsonl").open("rb") as index, child(command, subprocess.DEVNULL) as process:
        process.stdin.close()
        observations = output_lines(process, budget.deadline)
        boundaries = map(json.loads, index)
        boundary = next(boundaries)
        for i, (tick, action) in enumerate(schedule(source, budget)):
            raw = next(observations, None)
            if raw is None:
                raise Failure(f"missing_observation_{i}")
            state = decode(raw, "kx")
            if state.get("ok") is not True:
                raise Failure(f"kx_rejected_{i}_{state.get('error', 'unknown')}")
            if type(state.get("tick")) is not int or state["tick"] != tick:
                raise Failure(f"unexpected_tick_{i}")
            if args.sensors_only:
                check_observation(raw, tick, folder, action)
            elif not full_observation(state, action):
                raise Failure(f"unexpected_observation_{i}")
            if boundary is not None and i == boundary["dense" if dense else "original"]:
                if tick != boundary["tick"] or (expected and expected.readline(MAX_ROW + 2) != raw):
                    kind = "boundary" if dense else "reference"
                    raise Failure(f"{kind}_mismatch_{boundary['original']}")
                boundary = next(boundaries, None)
            digest.update(raw)
            budget.write(target, raw)
        if next(observations, None) is not None:
            raise Failure("extra_observation")
        if boundary is not None or (expected and expected.read(1)):
            raise Failure("boundary_count_mismatch")
        status = process.wait(timeout=remaining(budget.deadline))
        if status != 0 and not (args.require_held and status == 3):
            raise Failure(f"kx_exit_{status}")
    return status, digest.hexdigest(), state


def run(args):
    if not args.tape.is_file() or (args.reference and not args.reference.is_file()):
        raise Failure("expected_regular_input")
    if os.path.lexists(args.out):
        raise Failure("output_unavailable")
    budget = Budget(args)
    args.out.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=args.out.parent) as temp:
        folder = Path(temp)
        report = expand(args, folder, budget)
        status, original, _ = replay(args, folder, budget, False)
        other, dense, final = replay(args, folder, budget, True)
        if status != other:
            raise Failure("exit_mismatch")
        goal = final.get("goal")
        held = goal["held"] >= goal["hold"] if isinstance(goal, dict) else None
        if args.require_held and held is not None and held != (status == 0):
            raise Failure("goal_status_mismatch")
        report.update(verified=True, sensors_only=args.sensors_only, goal_held=held, kx_exit=status,
                      reference_checked=args.reference is not None, original_sha256=original,
                      observations_sha256=dense, jsonl_bytes=args.max_bytes-budget.left)
        # Publish only verified files. Exclusive creation protects an output
        # directory that appeared while the simulations were running.
        args.out.mkdir()
        for path in folder.iterdir():
            os.link(path, args.out / path.name)
        with (args.out / "summary.json").open("xb") as summary:
            summary.write(encode(report))
        print(encode(report).decode(), end="")
        return status


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("model", help="KX preset or model file")
    p.add_argument("tape", type=Path, help="finite JSONL actions")
    p.add_argument("--kx", default="./build/kx")
    p.add_argument("--out", type=Path, required=True, help="new directory")
    p.add_argument("--reference", type=Path, help="also check an existing observation log")
    p.add_argument("--sensors-only", action="store_true")
    p.add_argument("--seed", type=int)
    p.add_argument("--dropout", type=float)
    p.add_argument("--noise-mm", type=float)
    p.add_argument("--require-held", action="store_true", help="exit 3 on a verified unheld goal")
    p.add_argument("--max-actions", type=int, default=4096)
    p.add_argument("--max-ticks", type=int, default=24000)
    p.add_argument("--max-bytes", type=int, default=256*1024*1024, help="combined JSONL byte limit")
    p.add_argument("--timeout", type=float, default=60, help="seconds for expansion and both replays")
    args = p.parse_args()
    if not args.sensors_only and any(x is not None for x in [args.seed, args.dropout, args.noise_mm]):
        p.error("noise settings require --sensors-only")
    for k, v in (("seed", 0), ("dropout", 0.0), ("noise_mm", 0.0)):
        if getattr(args, k) is None:
            setattr(args, k, v)
    if min(args.max_ticks, args.max_actions, args.max_bytes) < 1 or not 0 < args.timeout <= 3600:
        p.error("limits must be positive, timeout at most 3600 seconds")
    try:
        return run(args)
    except (Failure, OSError, ValueError, subprocess.TimeoutExpired) as exc:
        p.error(str(exc))


if __name__ == "__main__":
    raise SystemExit(main())
