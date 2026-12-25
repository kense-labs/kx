"""Matched load interventions on a five-pad KX rearrangement bench.

This generator is for the evaluator only. Start positions, target positions,
sensors, controller limits, dimensions and paint do not depend on the load case.
"""

from collections import deque
from colorsys import hsv_to_rgb
from itertools import permutations
from pathlib import Path
import random
import sys

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "examples"))
import arrange_cells


def variants():
    return ("light", "mixed", "first", "later")


def _sequence(start, goal):
    """Lexicographically first shortest sequence of single-vacancy transfers."""
    frontier = deque([(start, ())])
    visited = {start}
    while frontier:
        state, steps = frontier.popleft()
        if state == goal:
            return steps
        hole, = set(range(5)) - set(state)
        for i in range(4):
            nxt = state[:i] + (hole,) + state[i+1:]
            if nxt not in visited:
                visited.add(nxt)
                frontier.append((nxt, steps + (i,)))
    raise ValueError("invalid occupancy")


def _layout(seed):
    # Sample from the complete rank assignments on this empty-station choice.
    # Require at least one cycle and three different objects to manipulate.
    start = tuple(i for i in range(5) if i != (seed + 2) % 5)
    choices = []
    for target in permutations(range(4)):
        sequence = _sequence(start, target)
        if len(sequence) > len(set(sequence)) >= 3:
            choices.append((target, sequence))
    rng = random.Random(seed ^ 0x38CE54B)
    target, sequence = rng.choice(choices)
    model = arrange_cells.machine(seed, target)
    links = {b["id"]: b for b in model["bodies"]}
    # Independent sets of object and station colours. Colour does not encode
    # length, density or the required station.
    for prefix, size, value in (("part", 4, .94), ("pad", 5, .48)):
        rotation = rng.random()
        for i, rank in enumerate(rng.sample(range(size), size)):
            h = (rotation + rank/size) % 1.
            links[f"{prefix}{i}"]["rgb"] = [round(255*x) for x in hsv_to_rgb(h, .78, value)]
    for i, station in enumerate(start):
        obj = links[f"part{i}"]
        obj["half"][0] = arrange_cells.LENGTHS[target[i]]/2 + rng.uniform(-.003, .003)
        x, _, z = links[f"pad{station}"]["pos"]
        obj["pos"] = [x, .353, z]
    return model, sequence


def scene(seed, variant):
    """Create a scored model with no target or mass hints in the observation schema."""
    if type(seed) is not int or not 0 <= seed < 2**31 or variant not in variants():
        raise ValueError("expected a 31-bit seed and a known guard variant")
    model, order = _layout(seed)
    rng = random.Random(seed ^ 0x01C91E36)
    # A repeated part retains exactly the same load on every encounter.
    unique = list(dict.fromkeys(order))
    heavy = rng.sample(unique, 2)
    later = [i for index, i in enumerate(order[:4]) if index and i not in order[:index]]
    blocked = {"first": order[0], "later": rng.choice(later)}.get(variant)
    links = {b["id"]: b for b in model["bodies"]}
    for i in range(4):
        obj = links[f"part{i}"]
        a, b, c = obj["half"]
        light = rng.uniform(.27, .59)
        dense = rng.uniform(1.52, 2.24)
        obj["friction"] = rng.uniform(.87, 1.22)
        mass = dense if variant != "light" and i in heavy else light
        obj["density"] = 1600. if i == blocked else mass/(8*a*b*c)
    return model
