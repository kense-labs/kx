"""Fit and invert a two-axis horizontal mechanism from range and motor observations."""

import cmath
from itertools import product
import json
import math
from statistics import mean
import sys

import grip_policy

AXES = ("m0", "m1")
BEACONS = tuple((x, y, z) for x in (-2.1, 2.1) for z in (-1.4, 1.4) for y in (0.1, 2.5))
TAGS = (-0.25, 0.25)


def solve(rows, values):
    """Small linear least-squares system with real or complex coefficients."""
    cols = list(zip(*rows))
    n = len(cols)
    matrix = [
        [sum(a.conjugate() * b for a, b in zip(col, other)) for other in cols + [values]] for col in cols
    ]
    for i in range(n):
        pivot = max(range(i, n), key=lambda j: abs(matrix[j][i]))
        matrix[i], matrix[pivot] = matrix[pivot], matrix[i]
        scale = matrix[i][i]
        if abs(scale) < 1e-9:
            raise RuntimeError("Insufficient independent measurements")
        matrix[i] = [v / scale for v in matrix[i]]
        for j in range(n):
            if j != i:
                matrix[j] = [a - matrix[j][i] * b for a, b in zip(matrix[j], matrix[i])]
    return [row[-1] for row in matrix]


def localize(samples):
    """Subtract the squared-distance equations, solving the common offset as well."""
    tags = []
    heights = []
    worst = 0
    for tag in range(2):
        rows, values, valid = [], [], []
        for i, base in enumerate(BEACONS):
            series = [s["ranges"][f"r{8 * tag + i}"]["distance"] for s in samples]
            data = [d for d in series if d is not None]
            if len(data) < 3:
                continue
            d = mean(data)
            valid.append((base, d))
            rows.append([1] + [-2 * v for v in base])
            values.append(d * d - sum(v * v for v in base))
        if len(rows) < 6:
            raise RuntimeError("Insufficient anchor visibility")
        _, x, y, z = solve(rows, values)
        worst = max(worst, max(abs(math.dist((x, y, z), a) - d) for a, d in valid))
        tags.append(complex(x, z))
        heights.append(y)
    delta = tags[1] - tags[0]
    if worst > 0.006 or abs(abs(delta) - 0.5) > 0.008:
        raise RuntimeError("Inconsistent range geometry")
    return sum(tags) / 2, math.atan2(delta.real, delta.imag), worst, mean(heights)


def parts(x):
    return [x.real, x.imag]


def matrix(q, spin, order):
    # Coordinates use x + i z. Positive Y rotation has a negative phase.
    # A hinge contributes (R-1) * (home-pivot), a slide q * unit direction.
    coeff = [1, 0, 0]
    rotation = 1
    for i in order:
        if spin[i]:
            r = cmath.exp(-1j * q[i] * spin[i])
            coeff[1 + i] = rotation * (r - 1)
            rotation *= r
        else:
            coeff[1 + i] = rotation * q[i]
    return coeff


def check_model(model):
    if not isinstance(model, dict) or set(model) != {"v", "spin", "order", "vectors", "angle"}:
        raise ValueError("Unexpected kinematic model")
    if type(model["v"]) is not int or model["v"] != 1:
        raise ValueError("Invalid model version")
    for key, items in (("spin", (-1, 0, 1)), ("order", (0, 1))):
        pair = model[key]
        if (
            type(pair) is not list
            or len(pair) != 2
            or any(type(i) is not int or i not in items for i in pair)
            or key == "order"
            and pair[0] == pair[1]
        ):
            raise ValueError("Invalid joint parameters")

    def valid(n):
        return type(n) in (int, float) and -8 <= n <= 8

    vec = model["vectors"]
    if (
        type(vec) is not list
        or len(vec) != 3
        or not valid(model["angle"])
        or any(not isinstance(v, list) or len(v) != 2 or not all(map(valid, v)) for v in vec)
    ):
        raise ValueError("Invalid geometry")
    for i, spin in enumerate(model["spin"]):
        length = math.hypot(*vec[1 + i])
        if not (0.05 < length < 5 if spin else 0.95 < length < 1.05):
            raise ValueError("Invalid actuator scale")
    return model


def predict(model, q):
    spin = model["spin"]
    p = sum(k * complex(*v) for k, v in zip(matrix(q, spin, model["order"]), model["vectors"]))
    return p, model["angle"] + sum(s * u for s, u in zip(spin, q))


def error(model, data):
    def residual(q, p, yaw):
        actual, angle = predict(model, q)
        return abs(actual - p) + 0.25 * abs(math.remainder(angle - yaw, 2 * math.pi))

    return max(residual(*row) for row in data)


def identify(data, kinds):
    candidates = []
    for spin in product(*[(-1, 1) if h else (0,) for h in kinds]):
        angle = mean(a - sum(s * u for s, u in zip(spin, q)) for q, p, a in data)
        for order in ((0, 1), (1, 0)):
            rows = [matrix(q, spin, order) for q, p, a in data]
            vectors = solve(rows, [p for q, p, a in data])
            model = dict(
                v=1, spin=list(spin), order=list(order), vectors=list(map(parts, vectors)), angle=angle
            )
            candidates.append((error(model, data), model))
    e, model = min(candidates, key=lambda pair: pair[0])
    if e > 0.005:
        raise RuntimeError("Cannot identify the planar mechanism")
    try:
        return check_model(model)
    except ValueError as exc:
        raise RuntimeError("Unusable calibration") from exc


def mappings(model, kinds):
    """Test a learned arm with its drives plugged into a different order or direction."""
    for perm in [(0, 1), (1, 0)]:
        if [bool(model["spin"][i]) for i in perm] != kinds:
            continue
        for signs in product((1, -1), repeat=2):
            v = [model["vectors"][0]]
            spin = []
            for i, s in zip(perm, signs):
                spin.append(model["spin"][i] * s)
                v.append([a if model["spin"][i] else s * a for a in model["vectors"][1 + i]])
            yield dict(
                v=1,
                spin=spin,
                order=[perm.index(i) for i in model["order"]],
                vectors=v,
                angle=model["angle"],
            )


def joints(state, measured=True):
    def key(d):
        return ("position" if d["type"] == "slide" else "angle") if measured else "target"

    return [state["drives"][k][key(state["drives"][k])] for k in AXES]


def inverse(model, q, goal):
    """Track the nearest inverse branch by bounded Newton steps."""
    for _ in range(32):
        p, angle = predict(model, q)
        diff = goal - p
        if abs(diff) < 1e-7:
            return q
        a, b = [
            (predict(model, [q[j] + (1e-5 if i == j else 0) for j in range(2)])[0] - p) * 1e5
            for i in range(2)
        ]
        det = (a.conjugate() * b).imag
        if abs(det) < 0.02:
            raise RuntimeError("Near singular configuration")
        move = [(diff.conjugate() * b).imag / det, (a.conjugate() * diff).imag / det]
        q = [x + y / max(1, max(map(abs, move)) / 0.20) for x, y in zip(q, move)]
    raise RuntimeError("Target unreachable")


def targets(state, q, yaw):
    out = dict(m0=round(q[0], 6), m1=round(q[1], 6), yaw=round(yaw, 6))
    for k, v in out.items():
        d = state["drives"][k]
        if not d["min"] <= v <= d["max"]:
            raise RuntimeError("Horizontal motion outside actuator range")
    return out


class Motion:
    def __init__(self, report, prior=None):
        self.prior = prior
        self.report = report
        self.seat = None

    def inspect(self, state):
        import socket_tray

        self.seat = socket_tray.locate(state["scan"])
        x, z, yaw = self.seat
        self.report(dict(event="seat", tick=state["tick"], xz=[x, z], angle=yaw))

    def measure(self, step, normal=None):
        states = []
        for _ in range(10):
            s = step(2)
            if normal:
                normal(s)
            states.append(s)
        p, a, e, self.height = localize(states)
        q = joints(s)
        self.report(
            dict(
                event="measure", tick=s["tick"], q=q, xz=parts(p), angle=a, residual_m=e, height=self.height
            )
        )
        return s, (q, p, a)

    def approach(self, step, x, z, yaw):
        data = []

        def probe(u, v):
            if u or v:
                step(166, m0=u, m1=v)
            state, point = self.measure(step)
            data.append(point)
            return state

        state = probe(0.0, 0.0)
        kinds = [state["drives"][k]["type"] == "hinge" for k in AXES]
        # Crossed probes distinguish non-commuting axes and wiring.
        probe(0.19, -0.12)
        state = probe(0.13, 0.21)
        if self.prior:
            pool = list(mappings(self.prior, kinds))
            self.model = min(pool, key=lambda m: error(m, data)) if pool else None
        else:
            self.model = None
        reused = self.model is not None and error(self.model, data) < 0.002
        if not reused:
            for a, b in ((0.21, 0.0), (-0.21, 0.0), (0.0, 0.21), (0.0, -0.21)):
                state = probe(a, b)
            self.model = identify(data, kinds)
        self.report(
            dict(
                event="identify",
                tick=state["tick"],
                reused=reused,
                discarded=bool(self.prior and not reused),
                samples=len(data),
                error_m=error(self.model, data),
                model=self.model,
            )
        )
        self.yaw = yaw
        q = inverse(self.model, joints(state), complex(x, z))
        angle = yaw - predict(self.model, q)[1]
        state = step(350, **targets(state, q, angle))
        self.refine(step, complex(x, z))

    def refine(self, step, goal, normal=None):
        for i in range(3):
            state, (q, p, angle) = self.measure(step, normal)
            # With asymmetric finger travel, aiming the wrist itself at
            # a tight socket misses by half the difference in travel.
            if normal and self.seat:
                j1, j2 = [state["drives"][j]["position"] for j in ("jaw1", "jaw2")]
                shift = (j1 - j2) / 2
                if abs(shift) > 0.005:
                    if i == 2:
                        raise RuntimeError("Cannot centre part in jaws")
                    self.report(dict(event="offset", tick=state["tick"], shift_m=shift))
                    # Reduce the overtravel so the displaced finger can
                    # back-drive its mate and restore a symmetric grasp.
                    centre = round(min(0.15, (j1 + j2) * 0.5 + 0.002), 6)
                    start = state["drives"]["jaw1"]["target"]
                    for n in range(1, 25):
                        amount = round(start + (centre - start) * n / 24, 6)
                        state = step(3, jaw1=amount, jaw2=amount)
                        normal(state)
                    state = step(48)
                    normal(state)
                    continue
            dyaw = math.remainder(self.yaw - angle, 2 * math.pi)
            if abs(goal - p) < 0.0017 and abs(dyaw) < 0.0045:
                self.report(
                    dict(
                        event="aligned",
                        tick=state["tick"],
                        xz=parts(p),
                        angle=angle,
                        corrections=i,
                        error_m=abs(goal - p),
                        loaded=bool(normal),
                    )
                )
                return state
            if abs(goal - p) > 0.035 or abs(dyaw) > 0.09 or i == 2:
                raise RuntimeError("Unverified end effector pose")
            old, offset = predict(self.model, q)
            new = inverse(self.model, q, old + (goal - p))
            yaw = state["drives"]["yaw"]["angle"] + dyaw + offset - predict(self.model, new)[1]
            fix = targets(state, new, yaw)
            state = step(95, **fix)
            if normal:
                normal(state)

    def carry(self, step, normal, state, x, z, delicate):
        turn = 0.0
        if self.seat:
            x, z, yaw = self.seat
            if yaw is not None:
                turn = abs(self.yaw - yaw)
                self.yaw = yaw
        start = {k: state["drives"][k]["target"] for k in (*AXES, "yaw")}
        q = inverse(self.model, joints(state), complex(x, z))
        target = targets(state, q, self.yaw - predict(self.model, q)[1])
        ticks = 864 if delicate else 624
        if turn:
            ticks = max(ticks, 840, 2 * math.ceil(turn * 365))
        inc = 1 if delicate or turn else 2
        for i in range(inc, ticks + 1, inc):
            t = i / ticks
            k = t**3 * (10 - 15 * t + 6 * t * t)
            state = step(inc, **{a: round(start[a] + k * (target[a] - start[a]), 6) for a in target})
            normal(state)
        state = step(85)
        normal(state)
        return self.refine(step, complex(x, z), normal)


def run(request, report, dest, mode, limit, prior):
    motion = Motion(report, prior)
    grip_policy.transfer(request, dest, mode, limit, report=report, motion=motion)


def main():
    def request(**cmd):
        if cmd:
            print(json.dumps(cmd, separators=(",", ":")), flush=True)
        state = json.loads(input())
        if not state["ok"]:
            raise RuntimeError("Invalid simulator response")
        return state

    def report(event):
        print(json.dumps(event), file=sys.stderr, flush=True)

    prior = check_model(json.loads(sys.argv[4])) if len(sys.argv) > 4 else None
    try:
        run(request, report, *sys.argv[1:4], prior)
    except RuntimeError as exc:
        report(dict(event="stop", reason=str(exc)))
    print('{"op":"done"}', flush=True)


if __name__ == "__main__":
    main()
