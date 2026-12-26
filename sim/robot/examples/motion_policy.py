"""Track a sensor-space reference with an unknown set of delayed actuators."""

import json
from pathlib import Path
import sys

import motion_control as dynamics
import motion_vision

SCAN = dict(op="scan", ray="cam", width=128, height=96, rgb=True)
STEPS = 130


def encode(value):
    return json.dumps(value, separators=(",", ":"), allow_nan=False)


def locate(ranges):
    """Project onto two unknown tag baselines. Each opposite pair cancels height."""
    position = []
    for start in (0, 16):
        estimates = []
        for i in range(start, start + 16, 2):
            a, b = (ranges[f"r{j}"]["distance"] for j in (i, i + 1))
            if None not in (a, b):
                estimates.append((a * a - b * b) / 8)
        if not estimates:
            raise ValueError("missing_range_pairs")
        position.append(sum(estimates) / len(estimates))
    return complex(*position)


def run(exchange, report, reference):
    state = exchange(None)
    names = sorted(state["drives"])
    scales = [state["drives"][n]["max"] for n in names]
    commands = []
    measurements = []
    rect = None
    vision = "scan" in reference

    def measure(observation):
        nonlocal rect
        if not vision:
            return locate(observation["ranges"])
        image = exchange(dict(SCAN, crop=rect) if rect else SCAN)["scan"]
        try:
            rect = motion_vision.crop(image)
        except ValueError:
            if rect is None:
                raise
            image = exchange(SCAN)["scan"]
            rect = motion_vision.crop(image)
        return complex(*motion_vision.observe(image))

    try:
        if not 2 <= len(names) <= 4 or min(scales) <= 0:
            raise ValueError("unsupported_drives")
        limits = [state["drives"][n]["min"] / g for n, g in zip(names, scales)]
        if not (all(a == 0 for a in limits) or all(a == -1 for a in limits)):
            raise ValueError("unsupported_limits")
        goal = complex(*motion_vision.observe(reference["scan"])) if vision else locate(reference["ranges"])
        report(dict(event="reference", position=dynamics.point(goal), motors=names))
        probes = dynamics.excitation(limits)
        offset = 0j
        for i in range(STEPS + 1):
            x = measure(state)
            measurements.append(x)
            obs = dict(tick=i * dynamics.STEP, position=dynamics.point(x), error=abs(x - goal))
            if i == STEPS:
                report(dict(event="stop", reason="horizon", **obs))
                return
            if i < len(probes):
                u = probes[i]
                report(dict(event="probe", **obs))
            else:
                if i == len(probes):
                    model = dynamics.fit(commands, measurements)
                    report(dict(event="identify", model=model, tick=obs["tick"]))
                u, offset, diagnostic = dynamics.control(
                    model, commands, measurements, goal, limits, offset
                )
                report(dict(event="track", **obs, **diagnostic))
            commands.append(u)
            state = exchange(
                dict(op="step", ticks=dynamics.STEP, set={n: q * g for n, g, q in zip(names, scales, u)})
            )
    except (ValueError, ArithmeticError) as exc:
        report(dict(event="stop", reason=str(exc), tick=len(commands) * dynamics.STEP))


def main():
    sys.stdout.reconfigure(newline="\n")
    sys.stderr.reconfigure(newline="\n")
    def send(action):
        print(encode(action), flush=True)

    def exchange(action):
        if action is not None:
            send(action)
        return json.loads(sys.stdin.buffer.readline())

    run(exchange, lambda e: print(encode(e), file=sys.stderr), json.loads(Path(sys.argv[1]).read_bytes()))
    send(dict(op="done"))


if __name__ == "__main__":
    main()
