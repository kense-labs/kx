"""Identify a two-joint planar chain from encoder readings and a visible stylus."""

from itertools import product
import math
from statistics import median

import panel_policy as motor


def marker(scan):
    """Position of the raised marker in camera coordinates, including optical depth."""
    w, h = scan["width"], scan["height"]
    sy = math.tan(scan["fov_y"] / 2)
    samples = []
    for i, (color, value) in enumerate(zip(scan["rgb"], scan["distances"])):
        if value is None or color != motor.TIP:
            continue
        x, y = i % w, i // w
        u = ((2 * x + 1) / w - 1) * sy * scan["aspect"]
        v = ((2 * y + 1) / h - 1) * sy
        depth = value / math.hypot(1, u, v)
        samples.append((depth, u * depth, v * depth, min(x, y, w - x - 1, h - y - 1)))
    if len(samples) < 10:
        raise RuntimeError("Tool marker outside view or occluded")
    near = min(samples)[0]
    face = [s for s in samples if s[0] - near < 0.020]
    if len(face) < 10 or any(s[-1] == 0 for s in face):
        raise RuntimeError("Insufficient marker coverage")
    return [sum(s[i] for s in face) / len(face) for i in (1, 2)] + [median(s[0] for s in face)]


def chains(axes):
    """Express candidate displacement vectors in the common motor feature basis.

    A complex number represents a vector in the camera plane. A prismatic
    joint translates along its own unknown vector. A revolute joint rotates
    its unknown link, and all links downstream, by either +q or -q.
    """
    types = [a["type"] for a in axes.values()]
    if len(types) != 2 or any(t not in ("hinge", "slide") for t in types):
        raise RuntimeError("Expected two prismatic or revolute axes")
    for signs in product(*[(-1, 1) if t == "hinge" else (0,) for t in types]):
        factors = [[1j * s, 1] if s else [1] for s in signs]
        total = sum(map(len, factors))
        start = (1, 1 + len(factors[0]))
        tail = [x * y for x in factors[0] for y in factors[1]]
        n = 1 + total + len(tail)
        # Columns: global offset and two independent displacement vectors.
        v = [[0j] * n for _ in range(3)]
        v[0][0] = 1
        for i, f in enumerate(factors):
            v[i + 1][start[i] : start[i] + len(f)] = f
        # A preceding rotation couples the two displacements. When both
        # joints translate there is just one additive hypothesis.
        for first in (0, 1) if any(signs) else (0,):
            cols = [x[:] for x in v]
            if signs[first]:
                cols[2 - first][1 + total :] = tail
            yield dict(first=first if any(signs) else None, signs=signs), cols


def fit(axes, samples):
    """Least squares over each chain, returning the model with lowest visual residual."""
    if len(samples) < 6:
        raise RuntimeError("Insufficient motion samples")
    matrix = [motor.values(axes, q) for q, _ in samples]
    target = [complex(*xy) for _, xy in samples]
    choices = []
    for hypothesis, basis in chains(axes):
        columns = [[motor.dot(v, row) for row in matrix] for v in basis]
        adjoint = [[u.conjugate() for u in v] for v in columns]
        gram = [[motor.dot(a, b) for b in columns] for a in adjoint]
        try:
            coeff = motor.solve(gram, [motor.dot(a, target) for a in adjoint])
        except ValueError:
            continue
        w = [motor.dot(coeff, col) for col in zip(*basis)]
        rms = math.sqrt(
            sum(abs(motor.dot(row, w) - t) ** 2 for row, t in zip(matrix, target)) / len(matrix)
        )
        if math.isfinite(rms):
            choices.append((rms, hypothesis, [[z.real for z in w], [z.imag for z in w]]))
    if not choices:
        raise RuntimeError("Degenerate calibration motions")
    return min(choices, key=lambda c: c[0])


def reading(joint):
    return joint["angle"] if joint["type"] == "hinge" else joint["position"]


class Rejected(RuntimeError):
    """The measured response is inconsistent with a previously fitted map."""


def read_experience(path):
    raw, item = motor.load_calibration(path)
    check_experience(item)
    return raw, item


def check_experience(item):
    types = item.get("types")
    samples = item.get("samples")
    if (
        set(item) != {"version", "types", "samples"}
        or type(item["version"]) is not int
        or item["version"] != 1
        or not isinstance(types, list)
        or len(types) != 2
        or any(t not in ("hinge", "slide") for t in types)
        or not isinstance(samples, list)
        or not 6 <= len(samples) <= 32
    ):
        raise ValueError("Invalid discovery experience")
    for pair in samples:
        if (
            not isinstance(pair, list)
            or len(pair) != 2
            or any(
                not isinstance(v, list)
                or len(v) != 2
                or any(type(a) not in (int, float) or not -5 <= a <= 5 for a in v)
                for v in pair
            )
        ):
            raise ValueError("Invalid motor or image sample")


def remap(prior, axes, current):
    """Find the permutation and encoder polarities that explain three new observations."""
    choices = []
    for order in ((0, 1), (1, 0)):
        if [prior["types"][i] for i in order] != [a["type"] for a in axes.values()]:
            continue
        for signs in product((-1, 1), repeat=2):
            data = [([q[i] * s for i, s in zip(order, signs)], xy) for q, xy in prior["samples"]]
            try:
                rms, chain, weights = fit(axes, data)
            except RuntimeError:
                continue
            error = max(math.dist(motor.predict(axes, weights, q), xy) for q, xy in current)
            if rms <= 0.012 and error <= 0.022:
                choices.append((error, weights, order, signs))
    if not choices:
        raise Rejected("Prior does not explain current probes")
    return min(choices, key=lambda choice: choice[0])


def discover(request, state, note, prior=None, *, perception=None):
    """Probe an initially homed, three-motor machine with the tool clear of the work."""
    drives = {k: v for k, v in sorted(state["drives"].items())}
    if (
        len(drives) != 3
        or len(state.get("touch", {})) != 1
        or len(state["rays"]) != 1
        or any(
            a["type"] not in ("slide", "hinge") or abs(a["target"]) > 1e-6 for a in drives.values()
        )
    ):
        raise RuntimeError("Need three homed drives, a tool contact sensor and a camera")
    ray = next(iter(state["rays"]))
    touch = next(iter(state["touch"]))
    position = dict.fromkeys(drives, 0.0)

    def move(goals):
        nonlocal state, position
        delta = max(abs(goals.get(k, 0) - v) for k, v in position.items())
        position = {k: goals.get(k, 0.0) for k in drives}
        state = request(op="step", ticks=round(82 + 68 * delta), set=position)
        for _ in range(4):
            if state["touch"][touch]["contact"]:
                raise RuntimeError("Unexpected contact during identification")
            if all(
                abs(reading(d) - position[k]) < 0.003 and abs(d["speed"]) < 0.027
                for k, d in state["drives"].items()
            ):
                return
            state = request(op="step", ticks=30, set={})
        raise RuntimeError("Probe did not settle")

    def observe():
        if perception:
            return perception.marker(request(op="scan", ray=ray, width=128, height=96)["scan"])
        return marker(request(op="scan", ray=ray, width=128, height=96, rgb=True)["scan"])

    def side(a):
        return a["max"] if a["max"] >= -a["min"] else a["min"]

    move({})
    origin = observe()
    note("home", state["tick"], marker=origin)
    probes = {}
    for k, a in drives.items():
        delta = math.copysign(min(0.085, abs(side(a)) * 0.7), side(a))
        move({k: delta})
        seen = observe()
        shift = math.dist(seen[:2], origin[:2])
        drop = seen[2] - origin[2]
        note(
            "probe",
            state["tick"],
            drive=k,
            command=delta,
            marker=seen,
            travel=shift,
            depth_change=drop,
        )
        probes[k] = (state["drives"], seen, shift, drop)
    normal = [k for k, (_, _, shift, drop) in probes.items() if shift < 0.025 and drop > 0.045]
    if len(normal) != 1:
        raise RuntimeError("Ambiguous pressing axis")
    tap = normal[0]
    if drives[tap]["type"] != "slide" or abs(side(drives[tap])) < 0.23:
        raise RuntimeError("Incompatible pressing stroke")
    axes = {k: v for k, v in drives.items() if k != tap}
    samples = [([0.0, 0.0], origin[:2])]
    for k in axes:
        encoders, seen, shift, drop = probes[k]
        if shift < 0.025 or abs(drop) > 0.016:
            raise RuntimeError("Ambiguous or nonplanar positioning axis")
        samples.append(([reading(encoders[j]) for j in axes], seen[:2]))
    note("axes", state["tick"], tap=tap, planar=list(axes))

    def probe(target, verify=None):
        q = motor.bound(axes, target)
        for attempt in range(4):
            move(dict(zip(axes, q)))
            try:
                seen = observe()
                break
            except RuntimeError:
                note("lost", state["tick"], motors=q)
                if verify is not None:
                    raise Rejected("Validation marker unavailable")
                if attempt == 3:
                    raise
                q = motor.bound(axes, [v * 0.63 for v in q])
        if abs(seen[2] - origin[2]) > 0.018:
            raise RuntimeError("Tool moved out of the calibration plane")
        observed = [reading(state["drives"][k]) for k in axes]
        fields = dict(motors=q, encoders=observed, marker=seen)
        if verify is not None:
            prediction = motor.predict(axes, verify, observed)
            error = math.dist(prediction, seen[:2])
            note("validate", state["tick"], **fields, predicted=prediction, error=error)
            if error > 0.026:
                raise Rejected("Independent probe disagrees with model")
        else:
            note("sample", state["tick"], **fields)
            samples.append((observed, seen[:2]))

    def spans(a):
        long = side(a)
        short = a["min"] if long > 0 else a["max"]
        start = math.copysign(min(0.65, abs(long) * 0.52), long)
        stop = (
            math.copysign(0.64, short)
            if abs(short) > 0.65
            else math.copysign(min(1.12, abs(long) * 0.9), long)
        )
        return start, stop

    def validate(weights):
        for xy in ((-0.69, -0.34), (0.73, 0.33)):
            q = motor.inverse(axes, weights, [0, 0], motor.predict(axes, weights, [0, 0]), xy)
            if math.dist(motor.predict(axes, weights, q), xy) > 0.035:
                raise Rejected("Calibration failed workspace check")
            probe(q, weights)

    learned = None
    if prior is not None:
        try:
            error, weights, order, signs = remap(prior, axes, samples)
            note("candidate", state["tick"], error=error, order=order, signs=signs)
            validate(weights)
            learned = prior
            note("reuse", state["tick"], samples=len(prior["samples"]))
        except Rejected as exc:
            note("discard", state["tick"], reason=str(exc))
            move({})
    if learned is None:
        (a, b), (c, d) = map(spans, axes.values())
        for q in ((a, 0), (a, c), (0, c), (b, c), (b, 0), (b, d), (0, d), (a, d)):
            probe(q)
        rms, chain, weights = fit(axes, samples)
        note("fit", state["tick"], rms=rms, chain=chain, samples=len(samples), weights=weights)
        if rms > 0.012:
            raise RuntimeError("Excessive calibration residual")
        validate(weights)
        learned = dict(version=1, types=[a["type"] for a in axes.values()], samples=samples)
    move({})
    if math.dist(observe(), origin) > 0.021:
        raise RuntimeError("Unable to recover measured home pose")
    n = len(learned["samples"])
    note("ready", state["tick"], samples=n)
    return state, tap, dict(samples=n, weights=weights), learned
