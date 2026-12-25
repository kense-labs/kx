"""Check workshop geometry, scoring and a ground-truth fixture on real KX physics."""

import copy
import json
import math
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT / "sim/robot/examples"))
import instructions
import route
import workshop

KX = ROOT / "build/kx"


def pick(bodies, names, ref):
    axis = 0 if ref in ("leftmost", "rightmost") else 2
    choose = min if ref in ("leftmost", "farthest") else max
    return choose(names, key=lambda name: bodies[name]["pos"][axis])


def expected_scene(bodies, kind, seed, actions, rig, post):
    """Resolve references from the generated coordinates, not the generator's RNG."""
    explicit, points = [], []
    positions = {name: bodies[name]["pos"][::2] for name in workshop.PUCKS}
    for op in actions:
        if op["op"] == "press":
            key = pick(bodies, workshop.KEYS, op["key"])
            explicit.append(dict(op="press", key=key))
            points.extend([bodies[key]["pos"][::2]] * 2)
        else:
            item = pick(bodies, workshop.PUCKS, op["puck"])
            dest = pick(bodies, workshop.TARGETS, op["target"])
            explicit.append(dict(op="push", puck=item, target=dest[7:]))
            points.append(positions[item])
            positions[item] = bodies[dest]["pos"][::2]
            points.append(positions[item])
    scene = route.machine(kind, seed, explicit, rig, post)
    for gate, point in zip(scene["checkpoints"], points):
        gate["point"][::2] = point
    return scene


def fixture(scene, puck, target):
    # A plotter path with known world coordinates. No feedback or policy.
    bodies = {b["id"]: b for b in scene["bodies"]}
    sx, sz = sorted(scene["drives"][:2], key=lambda d: abs(d["axis"][2]))
    tape = []

    def step(n, values):
        tape.append(json.dumps(dict(op="step", ticks=n, set=values)) + "\n")

    def move(x, z, ticks=230):
        step(ticks, {sx["id"]: sx["axis"][0]*x, sz["id"]: sz["axis"][2]*(z-.875)})

    def press(ref):
        key = pick(bodies, workshop.KEYS, ref)
        move(*bodies[key]["pos"][::2])
        step(90, {"tap": .23})
        step(90, {"tap": 0})

    press("nearest")
    x, z = bodies[puck]["pos"][::2]
    dx, dz = bodies[target]["pos"][::2]
    move(x, z)
    step(90, {"tap": .23})
    # Ease in and out, allowing for the gap from the pin to the inner wall.
    for i in range(1, 71):
        t = i/70
        t = t*t*(3-2*t)
        move(x+(dx-x+math.copysign(.038, dx-x))*t, z+(dz-z)*t, 6)
    step(150, {"tap": 0})
    press("farthest")
    move(0, .875)
    return "".join(tape)


class WorkshopTest(unittest.TestCase):
    def test_base(self):
        program = instructions.compile_task(workshop.DEFAULT)
        for kind in route.TABLES:
            for post in route.POSTS:
                original = route.machine(kind, 11, program, 3, post)
                for body in original["bodies"]:
                    if body["id"].startswith("target_"):
                        body["pos"][1] = .227
                    body["rgb"] = [148]*3
                self.assertEqual(workshop.machine(kind, 11, program, 3, post), original)
        for variant in (-1, True, .5, 2**31):
            with self.assertRaises(ValueError):
                workshop.machine("plotter", 0, variant=variant)
        for command in ("press red", "push blue puck to rightmost target", "sort the red block"):
            actions = instructions.compile_task(command)
            with self.assertRaises(ValueError):
                workshop.machine("plotter", 0, actions)

    def test_variants(self):
        programs = [
            [dict(op="press", key="nearest")]*2 + [
                dict(op="push", puck="leftmost", target="nearest"),
                dict(op="press", key="farthest"),
                dict(op="push", puck="leftmost", target="farthest")],
            [dict(op="press", key="leftmost"),
             dict(op="push", puck="nearest", target="leftmost"),
             dict(op="press", key="rightmost"),
             dict(op="push", puck="farthest", target="rightmost")],
        ]
        original = copy.deepcopy(programs)
        tool_colors, depths, rims, caps = set(), set(), set(), set()
        for v in range(1, 51):
            kind = route.TABLES[v % len(route.TABLES)]
            post = route.POSTS[(v // len(route.TABLES)) % len(route.POSTS)]
            args = kind, v//2, programs[v % 2], v+1, post
            scene = workshop.machine(*args, variant=v)
            self.assertEqual(programs, original)
            self.assertEqual(scene, workshop.machine(*args, variant=v))
            bodies = {b["id"]: b for b in scene["bodies"]}
            baseline = expected_scene(bodies, *args)
            for key in ("checkpoints", "goal", "touch_pairs", "avoid_pairs", "impulses", "drives"):
                self.assertEqual(scene.get(key), baseline.get(key), (v, key))
            tool_colors.add(tuple(bodies["tip"]["rgb"]))
            depths.add(pick(bodies, workshop.KEYS, "nearest") == pick(bodies, workshop.KEYS, "leftmost"))
            for name in workshop.KEYS + workshop.TARGETS:
                body = bodies[name]
                target = name.startswith("target_")
                self.assertEqual(body.get("visual_only", False), target)
                half = body["height"]/2 if "height" in body else body["half"][1]
                self.assertAlmostEqual(body["pos"][1]+half, .247 if target else .3)
                caps.add((target, "radius" in body))
            for name in workshop.PUCKS:
                body = bodies[name]
                base, *walls = body["shapes"]
                self.assertTrue(body["dynamic"])
                self.assertTrue(.147 <= base["radius"] <= .153)
                rims.add(len(walls))
                for wall in walls:
                    self.assertAlmostEqual(body["pos"][1]+wall["pos"][1]+wall["half"][1], .398)
                    clearance = math.hypot(*wall["pos"][::2])-wall["half"][0]
                    self.assertGreaterEqual(clearance, .098)
                    self.assertGreaterEqual(min(wall["half"]), .020)
            for first in workshop.KEYS + workshop.PUCKS + workshop.TARGETS:
                for second in workshop.PUCKS + workshop.TARGETS + ("post",):
                    if first != second:
                        sep = math.dist(bodies[first]["pos"][::2], bodies[second]["pos"][::2])
                        self.assertGreater(sep, .38 if first in workshop.KEYS or second == "post" else .50)
        self.assertGreater(len(tool_colors), 45)
        self.assertEqual(depths, {True, False})
        self.assertEqual(rims, {10, 11, 13, 14, 15})
        self.assertEqual(len(caps), 4)

    def test_physics(self):
        # Use the clear lane in each fixture to exercise both independent pucks.
        folder = ROOT / "build/variant-lab"
        folder.mkdir(exist_ok=True, parents=True)
        tested = set()
        with tempfile.TemporaryDirectory(dir=folder) as tmp:
            path = Path(tmp) / "table.json"
            for post in ("fixed", "loose"):
                for variant in range(18):
                    seed = variant if post == "fixed" else 31-variant
                    initial = workshop.machine("plotter", seed, post=post, variant=variant)
                    bodies = {b["id"]: b for b in initial["bodies"]}
                    ref = "nearest" if bodies["post"]["pos"][2] < 0 else "farthest"
                    puck = pick(bodies, workshop.PUCKS, ref)
                    target = pick(bodies, workshop.TARGETS, ref)
                    tested.add((puck, len(bodies[puck]["shapes"])-1))
                    program = [dict(op="press", key="nearest"), dict(op="push", puck=ref, target=ref),
                               dict(op="press", key="farthest")]
                    scene = workshop.machine("plotter", seed, program, post=post, variant=variant)
                    self.assertEqual(scene["bodies"], initial["bodies"])
                    path.write_text(json.dumps(scene))
                    run = subprocess.run([KX, "robot", "run", path, "--require-held"],
                                         input=fixture(scene, puck, target), text=True, capture_output=True, timeout=15)
                    self.assertEqual(run.returncode, 0, (post, variant, run.stderr, run.stdout[-1200:]))
                    last = json.loads(run.stdout.splitlines()[-1])
                    self.assertEqual(last["passed"], 6)
                    self.assertEqual(last["safety"]["violation_at"], -1)
                    touches = {item["pair"][1] for item in last["touch_pairs"] if item["ticks"]}
                    self.assertEqual(touches, {*workshop.KEYS, puck})
                    self.assertLess(math.dist(last["bodies"][puck]["p"][::2], bodies[target]["pos"][::2]), .065)
        self.assertEqual(tested, {(p, n) for p in workshop.PUCKS for n in range(10, 16)})


if __name__ == "__main__":
    if len(sys.argv) > 1:
        KX = Path(sys.argv.pop(1)).resolve()
    unittest.main()
