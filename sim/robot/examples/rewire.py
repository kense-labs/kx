"""Create a simulator-only copy with the same goals but reassigned and reversed servo ports."""

import argparse
from copy import deepcopy
import json
from pathlib import Path
from random import Random


def change(scene, seed, *, hold=None):
    """Return a copy and a signed, one-based new-to-old key for the evaluator."""
    model = deepcopy(scene)
    if type(seed) is not int or not 0 <= seed < 2**31:
        raise ValueError("invalid_seed")
    drives = sorted((d for d in model["drives"] if d["type"] != "weld"), key=lambda d: d["id"])
    names = [d["id"] for d in drives]
    if (
        not 3 <= len(names) <= 8
        or len(set(names)) != len(names)
        or any(
            d["type"] not in ("hinge", "slide")
            or d.get("passive")
            or d["high"] <= 0
            or d["low"] != -d["high"]
            or "command_hold" in d
            or "zero_shift" in d
            for d in drives
        )
    ):
        raise ValueError("expected_symmetric_position_servos")
    rng = Random(seed)
    perm = list(range(len(drives)))
    while perm == list(range(len(drives))):
        rng.shuffle(perm)
    signs = [rng.choice((-1, 1)) for _ in perm]
    if -1 not in signs:
        signs[rng.randrange(len(signs))] = -1
    key = []
    for i, (j, sign) in enumerate(zip(perm, signs)):
        drive = drives[j]
        drive["id"] = names[i]
        drive["axis"] = [sign * x for x in drive["axis"]]
        key.append(sign * (j + 1))
    if hold is not None:
        port, tick, duration = hold
        if (
            any(type(v) is not int for v in hold)
            or not 1 <= port <= len(names)
            or not 0 <= tick <= 10**9
            or not 1 <= duration <= 10**9
        ):
            raise ValueError("invalid_hold")
        drives[perm[port - 1]]["command_hold"] = dict(tick=tick, ticks=duration)
    return model, key


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("model", type=Path)
    p.add_argument("--seed", type=int, required=True)
    p.add_argument(
        "--hold",
        nargs=3,
        type=int,
        metavar=("PORT", "TICK", "DURATION"),
        help="One-based live port, zero-based trigger, frozen steps",
    )
    p.add_argument("--out", type=Path, required=True)
    args = p.parse_args()
    try:
        with args.model.open("rb") as stream:
            raw = stream.read(262145)
        if len(raw) > 262144:
            raise ValueError("model_too_large")
        model, key = change(json.loads(raw), args.seed, hold=args.hold)
        data = (json.dumps(model, separators=(",", ":"), allow_nan=False) + "\n").encode()
        if len(data) > 262144:
            raise ValueError("model_too_large")
        with args.out.open("xb") as out:
            out.write(data)
    except (
        KeyError,
        AttributeError,
        IndexError,
        OverflowError,
        OSError,
        TypeError,
        ValueError,
        RecursionError,
    ) as exc:
        p.error(str(exc))
    print(json.dumps(dict(ok=True, model=str(args.out), new_to_old=key)))


if __name__ == "__main__":
    main()
