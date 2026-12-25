"""Learn motor-to-image motion from local RGB-D observations, without scene access."""

import argparse
import itertools
import json
import math
import os
import stat
from pathlib import Path
import sys

# The instruction vocabulary is independent of joint names and key locations.
COLORS = dict(red=0xE6333E, blue=0x365FF6, green=0x45CE61, gold=0xFFB718, violet=0xB044E8)
TIP = 0x0CE2E9


def load_calibration(path):
    """Read a bounded regular file once, retaining exact bytes for replay."""

    def unique(pairs):
        result = dict(pairs)
        if len(pairs) != len(result):
            raise ValueError("Duplicate calibration key")
        return result

    fd = os.open(path, os.O_RDONLY | os.O_NONBLOCK)
    with os.fdopen(fd, "rb") as src:
        if not stat.S_ISREG(os.fstat(fd).st_mode):
            raise ValueError("Expected a regular calibration file")
        data = src.read(65537)
    if len(data) > 65536:
        raise ValueError("Oversized calibration")
    try:
        memory = json.loads(data.decode("utf-8"), object_pairs_hook=unique)
        json.dumps(memory, allow_nan=False)
    except (ValueError, RecursionError) as exc:
        raise ValueError("Invalid calibration JSON") from exc
    if not isinstance(memory, dict) or not memory:
        raise ValueError("Expected a calibration object")
    return data, memory


def top_surface(scan, color):
    """Project the nearest surface into the camera transverse plane in metres."""
    w, h = scan["width"], scan["height"]
    x0, y0, stride, _ = scan.get("crop", (0, 0, w, h))
    sy = math.tan(scan["fov_y"] / 2)
    pixels = []
    for k, value in enumerate(scan["rgb"]):
        distance = scan["distances"][k]
        if value != color or distance is None:
            continue
        u = ((2 * (x0 + k % stride) + 1) / w - 1) * sy * scan["aspect"]
        v = ((2 * (y0 + k // stride) + 1) / h - 1) * sy
        depth = distance / math.hypot(1, u, v)
        pixels.append((u * depth, v * depth, depth))
    if len(pixels) < 10:
        raise RuntimeError("Missing colour or insufficient image coverage")
    depth = min(p[2] for p in pixels)
    points = [(x, z) for x, z, d in pixels if d - depth < 0.020]
    if len(points) < 9:
        raise RuntimeError("Cannot resolve a flat surface")
    return points


def locate(scan, color):
    """Centroid of the visible top disc."""
    points = top_surface(scan, color)
    return [sum(a) / len(a) for a in zip(*points)]


def values(axes, q):
    # Generic position features. Products allow one joint to rotate the
    # direction of another. No arm lengths, joint axes or home pose are given.
    terms = [
        [math.sin(v), math.cos(v) - 1] if a["type"] == "hinge" else [v] for a, v in zip(axes.values(), q)
    ]
    linear = [v for part in terms for v in part]
    pairs = [x * y for first, second in itertools.combinations(terms, 2) for x in first for y in second]
    return [1.0] + linear + pairs


def dot(a, b):
    return sum(x * y for x, y in zip(a, b))


class Calibration:
    """Online recursive least squares. Keep only sufficient statistics, never the panel."""

    def __init__(self, axes, memory):
        self.axes = axes
        layout = [[k, a["type"], a["min"], a["max"]] for k, a in axes.items()]
        n = len(values(axes, [0] * len(axes)))
        if isinstance(memory, dict) and not memory:
            memory.update(
                version=1,
                axes=layout,
                samples=0,
                weights=[[0.0] * n for _ in range(2)],
                inverse=[[500.0 if i == j else 0.0 for j in range(n)] for i in range(n)],
            )

        def matrix(a, rows):
            return (
                isinstance(a, list)
                and len(a) == rows
                and all(
                    isinstance(row, list)
                    and len(row) == n
                    and all(type(t) in (int, float) and -10000 <= t <= 10000 for t in row)
                    for row in a
                )
            )

        if (
            not isinstance(memory, dict)
            or set(memory) != {"version", "axes", "samples", "weights", "inverse"}
            or type(memory["version"]) is not int
            or memory["version"] != 1
            or memory["axes"] != layout
            or any(type(x) not in (int, float) for row in memory["axes"] for x in row[2:])
            or type(memory["samples"]) != int
            or not 0 <= memory["samples"] <= 10**9
            or not matrix(memory["weights"], 2)
            or not matrix(memory["inverse"], n)
        ):
            raise ValueError("Calibration has invalid data or belongs to a different actuator interface")
        self.memory = memory

    def observe(self, q, xy):
        row = values(self.axes, q)
        inv = self.memory["inverse"]
        v = [dot(p, row) for p in inv]
        norm = 1 + dot(v, row)
        if norm < 0.99999:
            raise ValueError("Invalid inverse covariance")
        for w, actual in zip(self.memory["weights"], xy):
            gain = (actual - dot(w, row)) / norm
            for j in range(len(row)):
                w[j] += gain * v[j]
        self.memory["inverse"] = [[p - x * y / norm for p, y in zip(line, v)] for line, x in zip(inv, v)]
        self.memory["samples"] += 1


def solve(matrix, vector):
    """Solve a small positive definite normal system, real or complex."""
    rows = [r + [v] for r, v in zip(matrix, vector)]
    for i, row in enumerate(rows):
        if abs(row[i]) < 1e-12:
            raise ValueError("Invalid normal matrix")
        row[:] = [x / row[i] for x in row]
        for j, other in enumerate(rows):
            if i != j:
                other[:] = [x - other[i] * y for x, y in zip(other, row)]
    return [row[-1] for row in rows]


def refine(memory):
    """Project a saved two-rotary fit onto candidate planar serial chains."""
    # Use sufficient statistics only. Undo the ridge that initialised RLS
    # so that all eight joint permutations and axis signs get the same data.
    inv = memory["inverse"]
    n = len(inv)
    # Column order must match values(): 1, sin(q0), cos(q0)-1, sin(q1),
    # cos(q1)-1, then the four pairwise products in that order.
    gram = list(zip(*(solve(inv, [float(j == i) for i in range(n)]) for j in range(n))))
    target = [solve(inv, w) for w in memory["weights"]]
    cross = [complex(x, z) for x, z in zip(*target)]
    gram = [[x - (0.002 if i == j else 0) for j, x in enumerate(row)] for i, row in enumerate(gram)]

    def conjugate(v):
        return [x.conjugate() for x in v]

    candidates = []
    for first, u, v in itertools.product((0, 1), (-1, 1), (-1, 1)):
        # Each learned complex vector is a 2D offset. The first rotates
        # with its joint, the distal one with both, in unknown directions.
        base = [1] + [0] * 8
        near = [1] + [0] * 8
        near[2 * first + 1 : 2 * first + 3] = [1j * (u, v)[first], 1]
        far = [1, 1j * u, 1, 1j * v, 1, -u * v, 1j * u, 1j * v, 1]
        basis = [base, near, far]
        projected = [[dot(row, vec) for row in gram] for vec in basis]
        normal = [
            [dot(conjugate(a), b) + (0.00002 if i == j else 0) for j, b in enumerate(projected)]
            for i, a in enumerate(basis)
        ]
        rhs = [dot(conjugate(a), cross) for a in basis]
        params = solve(normal, rhs)
        score = dot(conjugate(params), rhs).real
        w = [dot(params, row) for row in zip(*basis)]
        candidates.append((score, [[x.real for x in w], [x.imag for x in w]]))
    best, runner = sorted(candidates, reverse=True)[:2]
    return best[1] if best[0] - runner[0] > 0.0005 else None


def predict(axes, weights, q):
    row = values(axes, q)
    return [dot(w, row) for w in weights]


def bound(axes, q):
    return [round(min(a["max"], max(a["min"], v)), 6) for a, v in zip(axes.values(), q)]


def inverse(axes, weights, q, position, goal):
    """Damped least squares in the fitted forward model with visual error feedback."""

    def project(v):
        return predict(axes, weights, v)

    start = project(q)
    target = [p + g - x for p, g, x in zip(start, goal, position)]

    def loss(v):
        return math.dist(project(v), target) ** 2 + 0.00005 * math.dist(v, q) ** 2

    # A coarse search also gives alternatives when a joint reaches a stop.
    grids = [[a["min"] + (a["max"] - a["min"]) * i / 4 for i in range(5)] for a in axes.values()]
    anchor = min(itertools.product(*grids), key=loss)

    def descend(v):
        for _ in range(16):
            p = project(v)
            x, z = (t - pi for t, pi in zip(target, p))
            if math.hypot(x, z) < 0.001:
                break
            columns = []
            for i in range(len(v)):
                w = list(v)
                w[i] += 0.0001
                columns.append([(b - a) * 10000 for b, a in zip(project(w), p)])
            r, s = zip(*columns)
            a, b, c = dot(r, r) + 0.004, dot(r, s), dot(s, s) + 0.004
            det = a * c - b * b
            dx, dz = (c * x - b * z) / det, (a * z - b * x) / det
            change = [u * dx + t * dz for u, t in columns]
            best = min(
                [v]
                + [bound(axes, [t + u * scale for t, u in zip(v, change)]) for scale in (1, 0.5, 0.25)],
                key=loss,
            )
            if best == v:
                break
            v = best
        return v

    return bound(axes, min(descend(q), descend(anchor), key=loss))


def run(request, order, memory=None, update=True, attempts=9, note=None):
    def step(ticks, **targets):
        return request(op="step", ticks=ticks, set=targets)

    def see():
        return request(op="scan", ray="eye", width=128, height=96, rgb=True)["scan"]

    state = request()
    axes = {k: v for k, v in sorted(state["drives"].items()) if k != "tap"}
    if (
        "eye" not in state["rays"]
        or "tip" not in state.get("touch", {})
        or state["drives"].get("tap", {}).get("type") != "slide"
        or state["drives"]["tap"]["max"] < 0.23
    ):
        raise RuntimeError("Missing panel camera, stylus sensor or tap drive")
    if not 2 <= len(axes) <= 3 or any(a["type"] not in ("slide", "hinge") for a in axes.values()):
        raise RuntimeError("Expected two or three positioning drives")
    if memory is None:
        memory = {}
    calibration = Calibration(axes, memory)
    q = [v["target"] for v in axes.values()]
    state = step(72)
    image = see()
    goals = {c: locate(image, COLORS[c]) for c in sorted(set(order))}
    position = locate(image, TIP)
    if note:
        note("survey", state["tick"], goals=goals, position=position, samples=memory["samples"])
    prior = memory["samples"]
    if update:
        calibration.observe(q, position)

    def move(new, why):
        nonlocal q, position
        new = bound(axes, new)
        ticks = round(70 + max(abs(a - b) for a, b in zip(new, q)) * 70)
        state = step(ticks, **dict(zip(axes, new)))
        if state["touch"]["tip"]["contact"]:
            raise RuntimeError("Unexpected contact in transit")
        # If the tip leaves the view, retract toward its last observed
        # position. Do not fit a model to a truncated marker.
        for retry in range(4):
            try:
                position = locate(see(), TIP)
                break
            except RuntimeError:
                if retry == 3:
                    raise
                if note:
                    note("lost", state["tick"], motors=new)
                new = bound(axes, [(a + b) / 2 for a, b in zip(q, new)])
                state = step(ticks, **dict(zip(axes, new)))
                if state["touch"]["tip"]["contact"]:
                    raise RuntimeError("Unexpected contact during recovery")
        q = new
        if update:
            calibration.observe(q, position)
        if note:
            note(why, state["tick"], motors=q, position=position, samples=memory["samples"])

    if prior < len(axes) + 1:
        if not update:
            raise RuntimeError("No prior experience")
        for i, a in enumerate(axes.values()):
            target = [0.0] * len(axes)
            target[i] = (
                min(0.38, a["max"] * 0.75) if a["max"] >= -a["min"] else max(-0.38, a["min"] * 0.75)
            )
            move(target, "probe")
    for color in order:
        target = goals[color]
        for _ in range(attempts):
            if math.dist(target, position) < 0.031:
                break
            weights = memory["weights"]
            serial = None
            # Use the serial-chain prior for saved two-hinge experience.
            # Unknown layouts and cold starts always use the general fit.
            if prior and len(axes) == 2 and all(a["type"] == "hinge" for a in axes.values()):
                serial = refine(memory)
            new = inverse(axes, serial or weights, q, position, target)
            # Bound rotation when the destination extrapolates well beyond
            # the measured poses. The learned covariance shrinks on visits.
            features = values(axes, new)
            variance = dot(features, [dot(row, features) for row in memory["inverse"]])
            turn = max(
                (abs(a - b) for a, b, drive in zip(q, new, axes.values()) if drive["type"] == "hinge"),
                default=0,
            )
            if serial is None and variance > 32 and turn > 0.58:
                # A retry starts from home. Let it pass earlier calibration
                # points instead of stopping at the same rotation forever.
                distance = 0.58
                while distance < turn:
                    middle = [a + (b - a) * distance / turn for a, b in zip(q, new)]
                    row = values(axes, middle)
                    if dot(row, [dot(v, row) for v in memory["inverse"]]) > 2.0:
                        new = middle
                        break
                    distance += 0.58
            move(new, "align")
        error = math.dist(target, position)
        if error >= 0.031:
            raise RuntimeError(f"Alignment uncertain at {color} ({error:.4f} m)")
        down = step(78, tap=0.23)
        hit = down["touch"]["tip"]
        if note:
            note("press", down["tick"], color=color, error=error, force=hit["force"])
        if not hit["contact"] or hit["force"] < 2:
            raise RuntimeError("Strike missed")
        up = step(100, tap=0)
        if up["touch"]["tip"]["contact"]:
            raise RuntimeError("Release failed")
    return memory


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("order", nargs="+", choices=COLORS)
    parser.add_argument("--load", type=Path)
    parser.add_argument("--save", type=Path)
    parser.add_argument("--fixed", action="store_true")
    parser.add_argument(
        "--attempts",
        type=int,
        choices=range(1, 17),
        default=9,
        help="Maximum alignment moves per key, excluding initial motor probes",
    )
    args = parser.parse_args()

    def request(**cmd):
        if cmd:
            print(json.dumps(cmd, separators=(",", ":")), flush=True)
        return json.loads(input())

    def note(event, tick, **info):
        print(json.dumps(dict(event=event, tick=tick, **info)), file=sys.stderr, flush=True)

    if len(args.order) > 8:
        parser.error("Expected at most eight colours")
    if args.fixed and not args.load:
        parser.error("Fixed evaluation needs a saved calibration")
    memory = {}
    if args.load:
        try:
            _, memory = load_calibration(args.load)
        except (OSError, ValueError) as exc:
            parser.error(str(exc))
    try:
        memory = run(request, args.order, memory, not args.fixed, args.attempts, note)
    except ValueError as exc:
        parser.error(str(exc))
    except RuntimeError as e:
        print(json.dumps(dict(event="stop", reason=str(e))), file=sys.stderr, flush=True)
    if args.save and memory:
        with args.save.open("x") as f:
            json.dump(memory, f, indent=2)
    print('{"op":"done"}', flush=True)


if __name__ == "__main__":
    main()
