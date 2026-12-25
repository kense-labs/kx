"""Infer a placement relation from paired RGB-D frames, then plan in observed space."""

from collections import deque
from colorsys import rgb_to_hsv
from itertools import product
import math

import arrange_hand
import arrange_vision

# These are observation orderings, not task names. A mapping between ranks
# is measured in the first demonstration and must explain every later one.
ITEM_KEYS = ("length", "x", "z", "hue", "base_hue")
PAD_KEYS = ("x", "z", "hue", "matched")


def hue(item):
    return rgb_to_hsv(*item["rgb"])[0]


def color(item):
    return tuple(item["rgb"])


def position(item):
    return item["x"], item["z"]


def ordered(view, key, pads=False):
    blocks, bases = view["pieces"], view["stations"]
    if key == "matched":
        # Corresponding colours come first in hue order, unmatched pads last.
        chosen = []
        for obj in sorted(blocks, key=hue):
            matches = [p["station"] for p in bases if arrange_vision.compatible(obj, p)]
            if len(matches) != 1 or matches[0] in chosen:
                raise RuntimeError("uncertain_color_match")
            chosen.append(matches[0])
        return chosen + [p["station"] for p in bases if p["station"] not in chosen]

    def value(x):
        if key == "base_hue":
            return hue(bases[x["station"]])
        if key == "hue":
            return hue(x)
        return x[key]

    items = bases if pads else blocks
    return sorted(range(len(items)), key=lambda i: value(items[i]))


def placement(before, after):
    """Correspondence is local to one episode. No cross-world colour IDs."""
    locations = {color(o): o for o in after["pieces"]}
    if len(locations) != 4 or {color(o) for o in before["pieces"]} != set(locations):
        raise RuntimeError("changed_objects")
    for a, b in zip(before["stations"], after["stations"]):
        if color(a) != color(b) or math.dist(position(a), position(b)) > 0.03:
            raise RuntimeError("changed_table")
    for obj in before["pieces"]:
        if abs(locations[color(obj)]["length"] - obj["length"]) > 0.055:
            raise RuntimeError("changed_geometry")
    return tuple(locations[color(o)]["station"] for o in before["pieces"])


def hypotheses(start, end):
    observed = placement(start, end)
    for key, axis in product(ITEM_KEYS, PAD_KEYS):
        order = ordered(start, key)
        try:
            stations = ordered(start, axis, pads=True)
        except RuntimeError:
            continue
        yield key, axis, tuple(stations.index(observed[i]) for i in order)


def predict(rule, view):
    key, axis, permutation = rule
    pieces = ordered(view, key)
    pads = ordered(view, axis, pads=True)
    destinations = [None] * len(pieces)
    for piece, idx in zip(pieces, permutation):
        destinations[piece] = pads[idx]
    return tuple(destinations)


def learn(examples, report):
    rules = None
    for number, pair in enumerate(examples, 1):
        before, after = (arrange_vision.observe(pair[k]) for k in ("before", "after"))
        possible = set(hypotheses(before, after))
        rules = possible if rules is None else rules & possible
        report(dict(event="example", tick=0, index=number, remaining=len(rules)))
        if not rules:
            raise RuntimeError("inconsistent_examples")
    if not rules:
        raise RuntimeError("missing_examples")
    return sorted(rules)


def plan(start, goal):
    """Shortest sequence of single lifts into a vacancy, including permutation cycles."""
    if any(
        len(t) != 4 or len(set(t)) != 4 or not set(t) <= set(range(5))
        for t in (start, goal)
    ):
        raise RuntimeError("invalid_occupancy")
    queue = deque([(start, [])])
    seen = {start}
    while queue:
        state, path = queue.popleft()
        if state == goal:
            return path
        vacant = next(iter(set(range(5)) - set(state)))
        for i, source in enumerate(state):
            if goal[i] == source:
                continue
            nxt = state[:i] + (vacant,) + state[i + 1 :]
            if nxt not in seen:
                queue.append((nxt, path + [(i, source, vacant)]))
                seen.add(nxt)
    raise RuntimeError("no_transfer_path")


def execute(call, report, reference, *, transfer=arrange_hand.transfer, restore=False):
    rules = learn(reference["examples"], report)

    def inspect():
        arrange_hand.park(call)
        frame = call(arrange_vision.SCAN)
        return frame["tick"], arrange_vision.observe(frame["scan"])

    tick, first = inspect()
    predictions = {predict(rule, first) for rule in rules}
    report(
        dict(
            event="infer",
            tick=tick,
            alternatives=len(predictions),
            rules=[
                dict(by=key, into=axis, ranks=list(ranks)) for key, axis, ranks in rules
            ],
        )
    )
    if len(predictions) != 1:
        raise RuntimeError("ambiguous_examples")
    target = next(iter(predictions))
    current = first
    state = placement(first, current)
    budget = len(plan(state, target))
    report(
        dict(event="plan", tick=tick, initial=state, destinations=target, lifts=budget)
    )

    def relocate(index, i, src, dst, returning=False):
        nonlocal tick, current, state
        piece = next(o for o in current["pieces"] if o["station"] == src)
        pad = current["stations"][dst]
        if pad["piece"] is not None or color(piece) != color(first["pieces"][i]):
            raise RuntimeError("obstructed_destination")
        report(
            dict(
                event="restore_transfer" if returning else "transfer",
                tick=tick,
                index=index,
                piece=i,
                source=src,
                destination=dst,
            )
        )
        transfer(call, position(piece), position(pad))
        tick, current = inspect()
        measured = placement(first, current)
        report(
            dict(
                event="restore_confirm" if returning else "confirm",
                tick=tick,
                stations=measured,
            )
        )
        if measured != state[:i] + (dst,) + state[i + 1 :]:
            raise RuntimeError("unexpected_transfer")
        state = measured

    initial = state
    history = []
    for index in range(budget):
        action = plan(state, target)[0]
        try:
            relocate(index, *action)
        except RuntimeError as error:
            # Only an explicit source return may trigger compensating moves.
            # Keep the original task failed even if every part is put back.
            if not restore or str(error) != "lift_refused" or not history:
                raise
            tick, current = inspect()
            if placement(first, current) != state:
                raise RuntimeError("changed_before_restore") from error
            report(
                dict(event="restoring", tick=tick, stations=state, lifts=len(history))
            )
            for j, (item, original, moved) in enumerate(reversed(history)):
                relocate(j, item, moved, original, returning=True)
            if state != initial:
                raise RuntimeError("incomplete_restore") from error
            report(dict(event="restored", tick=tick, stations=state))
            raise
        history.append(action)
    if state != target:
        raise RuntimeError("arrangement_incomplete")
    report(dict(event="arranged", tick=tick, stations=state))
