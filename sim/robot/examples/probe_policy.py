"""Identify planar mechanisms from their response to motor probes and noisy tag ranges."""

from itertools import product
from math import cos, sin
from statistics import median


def instrument(scene, task):
    """Mount paired ranging anchors around the requested destination, in the host only."""
    links = {"load": scene["goal"]["link"]}
    if task == "deliver":
        cups = [d["a"] for d in scene["drives"] if d["type"] == "suction"]
        if len(cups) != 1:
            raise ValueError("expected_one_cup")
        links["cup"] = cups[0]
    sensors = scene.setdefault("ranges", [])
    existing = {s["id"]: s for s in sensors}
    for prefix, link in links.items():
        for i in range(16):
            anchor = list(scene["goal"]["point"])
            anchor[(i // 2) % 2] += 2 if i % 2 else -2
            spec = dict(id=prefix + str(i), link=link, start=[0, 0, 0], anchor=anchor, range=12)
            supplied = existing.get(spec["id"])
            if supplied is None:
                sensors.append(spec)
            elif supplied != spec:
                raise ValueError("range_anchor_conflict")
    if len(sensors) > 32 or len({s["id"] for s in sensors}) != len(sensors):
        raise ValueError("range_slots_unavailable")


def choose(state, task):
    def mounted(name):
        return all(name + str(i) in state.get("ranges", {}) for i in range(16))

    kinds = sorted(d["type"] for d in state["drives"].values())
    if task == "reach" and kinds == ["hinge", "hinge"] and mounted("load"):
        return "learn_reach"
    if (
        task == "deliver"
        and kinds == ["slide", "slide", "suction"]
        and len(state.get("rays", {})) == 1
        and mounted("load")
        and mounted("cup")
    ):
        return "learn_lift"


def offset(frame, name):
    # Difference of squared ranges cancels both the out-of-plane offset
    # and the distance along the other axis. Ignore incomplete pairs.
    result = []
    for axis in (0, 2):
        samples = []
        for index in range(axis, 16, 4):
            a, b = (frame["ranges"][name + str(i)]["distance"] for i in (index, index + 1))
            if a is not None and b is not None:
                samples.append((a * a - b * b) / 8)
        if not samples:
            return None
        result.append(median(samples))
    return complex(*result)


def bound(value, drive):
    return max(drive["min"], min(drive["max"], value))


def sample(step, state, name):
    for _ in range(8):
        p = offset(state, name)
        if p is not None:
            return state, p
        state = step(1, {})
    raise ValueError("missing_ranges")


def basis(order, signs, q):
    a, b = (s * angle for s, angle in zip(signs, q))
    first = (a, b)[order]
    return complex(cos(first) - 1, sin(first)), complex(cos(a + b) - 1, sin(a + b))


def fit(samples):
    """Fit complex link vectors for both joint orders and all sign conventions."""
    winner = None
    for order, signs in product((0, 1), product((-1, 1), repeat=2)):
        rows = [(*basis(order, signs, q), complex(x, y)) for q, x, y in samples]
        aa = 1e-6 + sum(abs(a) ** 2 for a, b, p in rows)
        bb = 1e-6 + sum(abs(b) ** 2 for a, b, p in rows)
        ab = sum(a.conjugate() * b for a, b, p in rows)
        ap = sum(a.conjugate() * p for a, b, p in rows)
        bp = sum(b.conjugate() * p for a, b, p in rows)
        det = aa * bb - abs(ab) ** 2
        u, v = (bb * ap - ab * bp) / det, (aa * bp - ab.conjugate() * ap) / det
        loss = sum(abs(u * a + v * b - p) ** 2 for a, b, p in rows)
        if winner is None or loss < winner[0]:
            winner = loss, order, signs, u, v
    loss, order, signs, u, v = winner

    def predict(q):
        a, b = basis(order, signs, q)
        return a * u + b * v

    return predict, dict(order=order, signs=list(signs), rms=(loss / len(samples)) ** 0.5)


def inverse(predict, target, drives):
    """Search both elbow branches before refining a bounded joint pair."""

    def cost(q):
        return abs(predict(q) - target) ** 2 + 1e-6 * sum(x * x for x in q)

    delta = [(d["max"] - d["min"]) / 24 for d in drives]
    axes = [[d["min"] + i * w for i in range(25)] for d, w in zip(drives, delta)]
    best = min(product(*axes), key=cost)
    for _ in range(13):
        axes = [[bound(x + i * w, d) for i in (-1, 0, 1)] for x, w, d in zip(best, delta, drives)]
        best = min(product(*axes), key=cost)
        delta = [w / 2 for w in delta]
    return list(best)


def validate(data):
    def finite(x, limit):
        return type(x) in (int, float) and -limit <= x <= limit

    if not isinstance(data, list) or not 4 <= len(data) <= 16:
        raise ValueError("invalid_experience")
    for row in data:
        if not isinstance(row, list) or len(row) != 3:
            raise ValueError("invalid_experience")
        q, x, y = row
        if (
            not isinstance(q, list)
            or len(q) != 2
            or not all(finite(a, 10) for a in q)
            or not finite(x, 24)
            or not finite(y, 24)
        ):
            raise ValueError("invalid_experience")
    return data


def reach(initial, step, report, experience):
    names = sorted(initial["drives"])
    drives = [initial["drives"][name] for name in names]
    state, origin = sample(step, initial, "load")
    examples = []
    if experience is not None:
        examples = validate(experience)[-12:]

    def move(q, phase):
        nonlocal state
        state = step(200, dict(zip(names, q)))
        for _ in range(5):
            if all(abs(d["speed"]) < 0.01 for d in state["drives"].values()):
                break
            state = step(42, {})
        state, p = sample(step, state, "load")
        measured = [state["drives"][name]["angle"] for name in names]
        delta = p - origin
        report(dict(event=phase, tick=state["tick"], command=q, measured=measured, error=abs(p)))
        examples.append([measured, delta.real, delta.imag])
        return p

    if examples:
        predict, details = fit(examples)
        report(dict(event="recall", tick=state["tick"], **details))
        # Validate on a small, asymmetric motion before trusting a previous fit.
        check = [bound(q, d) for q, d in zip((0.19, 0.32), drives)]
        p = move(check, "check")
        mismatch = abs((p - origin) - predict(check))
        if mismatch <= 0.022:
            p = move(inverse(predict, -origin, drives), "attempt")
        if mismatch > 0.022 or abs(p) > 0.024:
            report(dict(event="discard", tick=state["tick"], prediction_error=mismatch, error=abs(p)))
            examples.clear()
    if not examples:
        for axis in (0, 1):
            for sign in (1, -1):
                q = [0.0, 0.0]
                q[axis] = bound(sign * 0.45, drives[axis])
                move(q, "probe")
        for _ in range(6):
            predict, details = fit(examples)
            report(dict(event="fit", tick=state["tick"], **details))
            p = move(inverse(predict, -origin, drives), "attempt")
            if abs(p) < 0.015:
                break
    report(dict(event="experience", tick=state["tick"], samples=examples))
    if abs(p) > 0.04:
        raise ValueError("out_of_reach")
    step(100, {})


def run(request, report, method, params):
    def step(ticks, targets):
        return request(op="step", ticks=ticks, set=targets) if targets else request(op="step", ticks=ticks)

    if method == "learn_reach":
        reach(request(), step, report, params)
    else:
        deliver(request(), step, report)


def deliver(initial, step, report):
    """Infer vertical and horizontal slide responses. Survey the empty path before lifting."""
    state = initial
    suction = next(k for k, d in state["drives"].items() if d["type"] == "suction")
    motors = sorted(k for k in state["drives"] if k != suction)
    ray = next(iter(state["rays"]))

    def wait(n, targets=None):
        nonlocal state
        state = step(n, targets or {})
        return state

    def read(name):
        nonlocal state
        state, p = sample(step, state, name)
        return p

    def depth():
        for _ in range(8):
            d = state["rays"][ray]["distance"]
            if d is not None:
                return d
            wait(1)
        raise ValueError("missing_depth")

    def note(event, **data):
        report(dict(event=event, tick=state["tick"], **data))

    def settle(targets):
        wait(24, targets)
        for _ in range(22):
            if all(
                abs(state["drives"][k]["speed"]) < 0.012 and abs(state["drives"][k]["position"] - v) < 0.008
                for k, v in targets.items()
                if k != suction
            ):
                return
            wait(16)
        raise ValueError("blocked_slide")

    def shift(axis, change, margin=0):
        d = state["drives"][axis]
        value = d["position"] + change / gains[axis]
        if abs(bound(value, d) - value) > 0.012 + margin:
            raise ValueError("outside_travel")
        return bound(value, d)

    home = read("cup")
    axes = {}
    gains = {}
    for name in motors:
        d = state["drives"][name]
        impulse = 0.18 if d["max"] >= 0.18 else -0.18
        settle({name: bound(impulse, d)})
        change = read("cup") - home
        travel = state["drives"][name]["position"]
        if abs(travel) < 0.1 or abs(change) < 0.1 or min(abs(change.real), abs(change.imag)) > 0.025:
            raise ValueError("ambiguous_slide")
        axis = "x" if abs(change.real) > abs(change.imag) else "y"
        axes[axis] = name
        gains[name] = (change.real if axis == "x" else change.imag) / travel
        note("probe", axis=axis, motor=name, gain=gains[name])
        settle({name: 0})
    if len(axes) != 2:
        raise ValueError("parallel_slides")
    x, y = axes["x"], axes["y"]
    source = read("load")
    settle({x: shift(x, source.real - read("cup").real)})
    start = state["drives"][x]["position"]
    gap = depth()
    top = read("cup").imag - gap
    # A vertical ray gives the height profile, up to a constant cup offset
    # that cancels in differences. Sample more densely than the standard stop.
    heights = [top]
    segments = int(abs(source.real) / 0.12) + 1
    for i in range(1, segments + 1):
        dest = source.real * (1 - i / segments)
        settle({x: shift(x, dest - read("cup").real)})
        heights.append(read("cup").imag - depth())
    rise = max(heights) - min(heights) + 0.13
    note("survey", samples=len(heights), rise=rise)
    if rise > gap + 0.14:
        raise ValueError("insufficient_clearance")
    settle({x: start})
    gap = depth()
    wait(24, {suction: 1, y: shift(y, -gap - 0.018, 0.025)})
    for _ in range(72):
        if state["drives"][suction]["attached"]:
            break
        wait(4)
    else:
        raise ValueError("no_contact")
    note("coupled", motor=suction)
    settle({y: shift(y, rise)})
    carried = read("load")
    if not state["drives"][suction]["attached"] or carried.imag - source.imag < rise - 0.055:
        raise ValueError("failed_lift")
    note("lift", height=carried.imag - source.imag)
    for _ in range(3):
        settle({x: shift(x, -carried.real)})
        carried = read("load")
        if abs(carried.real) < 0.018:
            break
    if abs(carried.real) > 0.035 or not state["drives"][suction]["attached"]:
        raise ValueError("payload_not_aligned")
    settle({y: shift(y, 0.033 - carried.imag)})
    note("release", error=abs(read("load")))
    wait(24, {suction: 0})
    settle({y: 0})
    wait(120)
    error = abs(read("load"))
    if state["drives"][suction]["attached"] or error > 0.05:
        raise ValueError("release_not_verified")
    note("delivered", error=error)
