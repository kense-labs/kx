"""Run a short work instruction on an unnamed KX workstation."""

import argparse
import json
import os
from pathlib import Path
import sys

import belt_policy
import identify
import instructions
import route_policy


def adapter(request, first, drive, alias):
    """Translate the measured interface into the names used by the task primitives."""
    eye = next(iter(first["rays"]))
    touch = next(iter(first.get("touch", {})), None)

    joint = first["drives"][drive]
    sign = -1 if alias == "tap" and -joint["min"] > joint["max"] else 1
    planar = sorted(k for k in first["drives"] if k != drive)
    # Keep the detected mapping even if an unrelated axis was named "tap".
    motors = {f"axis{i}": k for i, k in enumerate(planar)}
    motors[alias] = drive

    def operate(**cmd):
        if cmd.get("op") == "scan":
            cmd["ray"] = eye
        if "set" in cmd:
            cmd["set"] = {motors[k]: sign * v if k == alias else v for k, v in cmd["set"].items()}
        state = request(**cmd) if cmd else first
        row = dict(
            state,
            drives={name: state["drives"][k] for name, k in motors.items()},
            rays={"eye": state["rays"][eye]},
        )
        if touch is not None:
            row["touch"] = {"tip": state["touch"][touch]}
        return row

    return operate


def run(request, program, note, prior=None, *, depth=False):
    state = request()
    if len(state["rays"]) != 1:
        raise RuntimeError("Expected one overhead camera")
    if program[0]["op"] == "sort":
        if len(state["drives"]) != 1:
            raise RuntimeError("Need one conveyor pusher")
        drive, axis = next(iter(state["drives"].items()))
        if axis["type"] != "slide" or axis["max"] < 1.0 or axis["target"] != 0:
            raise RuntimeError("Incompatible pusher")
        result = belt_policy.sort(adapter(request, state, drive, "push"), program[0]["part"])
        note("intercept", result["fire_tick"], **result)
        return
    perception = None
    if depth:
        import depth_table as perception
    state, tap, learned, experience = identify.discover(
        request, state, note, prior, perception=perception
    )
    route_policy.run(
        adapter(request, state, tap, "tap"),
        program,
        learned,
        note,
        identified=True,
        perception=perception,
    )
    return experience


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("task", help="An instruction or JSON operation array")
    parser.add_argument("--load", type=Path)
    parser.add_argument("--save", type=Path)
    parser.add_argument("--depth", action="store_true")
    args = parser.parse_args()
    try:
        program = instructions.compile_task(args.task)
        if args.depth:
            instructions.spatial(program)
        if program[0]["op"] == "sort" and (args.load or args.save):
            parser.error("Conveyor timing is re-estimated each time")
        prior = identify.read_experience(args.load)[1] if args.load else None
        if args.save and (
            os.path.lexists(args.save)
            or not args.save.parent.is_dir()
            or not os.access(args.save.parent, os.W_OK | os.X_OK)
        ):
            parser.error("Expected a new experience file in a writable directory")
    except (ValueError, OSError) as exc:
        parser.error(str(exc))
    tick = 0

    def request(**cmd):
        nonlocal tick
        if cmd:
            print(json.dumps(cmd, separators=(",", ":")), flush=True)
        row = json.loads(input())
        tick = row["tick"]
        return row

    def note(event, tick, **info):
        print(json.dumps(dict(event=event, tick=tick, **info)), file=sys.stderr, flush=True)

    try:
        learned = run(request, program, note, prior, depth=args.depth)
        if args.save and learned:
            with args.save.open("x") as f:
                json.dump(learned, f, indent=2)
                f.write("\n")
    except (RuntimeError, OSError) as exc:
        note("stop", tick, reason=str(exc))
    print('{"op":"done"}', flush=True)


if __name__ == "__main__":
    main()
