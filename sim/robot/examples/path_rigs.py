"""Closed physical inspection routes for three unmarked KX workstations."""

import argparse
import json
import math
from pathlib import Path

import bare_tools
import blind_tool


RIGS = {
    "bench": (bare_tools.machine, bare_tools.angles),
    "lathe": (bare_tools.elbow, bare_tools.elbow_angles),
    "mill": (blind_tool.machine, blind_tool.angles),
}


def machine(kind, seed=0):
    """Return the original station without any task coordinates or grading fields."""
    if kind not in RIGS:
        raise ValueError("Unknown station")
    scene = RIGS[kind][0](seed)
    del scene["goal"]
    return scene


def steps(kind, seed=0, *, stops=3, durations=None):
    """Simultaneous physical servo requests. The last stop repeats the first."""
    if type(stops) is not int or stops not in (3, 5):
        raise ValueError("Expected 3 or 5 stops")
    if durations is None:
        durations = [360] * stops
    if (not isinstance(durations, (list, tuple)) or len(durations) != stops
            or any(type(n) is not int or not 240 <= n <= 2400 for n in durations)):
        raise ValueError("Specify 240 to 2400 integer ticks per stop")

    model = machine(kind, seed)
    joints = {d["b"]: d["id"] for d in model["drives"] if d["type"] != "weld"}
    a = RIGS[kind][1](seed)
    # Carry the tool across the stroke or sweep the base, turning the
    # spindle for the reverse inspection. Wiring and axis signs vary by seed.
    b = a.copy()
    b[joints["bridge" if kind == "bench" else "turret"]] *= -.8
    b[joints["tool"]] *= -.7
    route = [a, b]
    if stops == 5:
        # Visit the second inspection row, first from B and then from A.
        # Opposite shoulder and elbow bends keep the arm extended.
        for source in (b, a):
            other = source.copy()
            if kind == "bench":
                other[joints["carriage"]] *= -.8
                other[joints["trunnion"]] *= -1
            else:
                for link in ("upper", "forearm"):
                    other[joints[link]] *= -1
                pitch = joints["wrist"]
                other[pitch] = -math.copysign(max(.22, abs(other[pitch])), other[pitch])
            route.append(other)
    route.append(a.copy())
    return [dict(op="step", ticks=n, set=target) for n, target in zip(durations, route)]


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("kind", choices=RIGS)
    p.add_argument("--seed", type=int, default=0)
    p.add_argument("--stops", type=int, choices=(3, 5), default=3)
    p.add_argument("--durations", type=int, nargs="+", metavar="TICKS")
    p.add_argument("--out", required=True, type=Path)
    args = p.parse_args()
    try:
        model = machine(args.kind, args.seed)
        commands = steps(args.kind, args.seed, stops=args.stops, durations=args.durations)
        args.out.mkdir(parents=True, exist_ok=False)
        (args.out / "model.json").write_text(json.dumps(model, indent=2, allow_nan=False)+"\n")
        (args.out / "show.jsonl").write_text("".join(json.dumps(c, allow_nan=False)+"\n" for c in commands))
    except (OSError, ValueError) as exc:
        p.error(str(exc))


if __name__ == "__main__":
    main()
