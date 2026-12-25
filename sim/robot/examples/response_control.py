"""Choose a feedback law from the response of two anonymous controls."""

import math

import motion_control as dyn


def features(mode, t, rate):
    if t <= 0:
        return 0.0
    fraction = 1 - math.exp(-rate * t) if rate else 1.0
    if mode == "position":
        return fraction
    return t - fraction / rate if rate else t


def candidates(inputs, observed):
    """Fit a position or rate servo with a dead time, and a second-order plant."""
    n = len(inputs)
    y = [x - observed[0] for x in observed[1:]]
    scale = math.sqrt(sum(abs(z) ** 2 for z in y) / n)
    if scale < 0.0025:
        raise ValueError("no_measurable_motion")
    changes = [
        [(i, v - (c[i - 1] if i else 0)) for i, v in enumerate(c) if v != (c[i - 1] if i else 0)]
        for c in zip(*inputs)
    ]

    def test(mode, rate, d):
        curve = [features(mode, ((i + 1) * dyn.STEP - d) / dyn.HZ, rate) for i in range(n)]
        design = [
            [sum(du * curve[j - i] for i, du in steps if i <= j) for j in range(n)] for steps in changes
        ]
        gram = [[sum(a * b for a, b in zip(p, q)) for p in design] for q in design]
        gains = dyn.solve(gram, [sum(x * z for x, z in zip(p, y)) for p in design])
        loss = sum(abs(z - a * gains[0] - b * gains[1]) ** 2 for (a, b), z in zip(zip(*design), y))
        return dict(rmse=math.sqrt(loss / n), gains=list(map(dyn.point, gains)), rate=rate, delay=[d, d])

    models = {}
    for mode in ("position", "velocity"):
        models[mode] = min(
            (test(mode, r, d) for r in (0, 3, 5, 8, 12, 18, 30, 60) for d in range(0, 38, 2)),
            key=lambda m: m["rmse"],
        )
    try:
        models["acceleration"] = dyn.fit(inputs, observed)
    except ValueError:
        pass
    error = {mode: m["rmse"] / scale for mode, m in models.items()}
    return models, error


def move_near(matrix, delta, limit):
    a, b = matrix
    det = a.real * b.imag - a.imag * b.real
    if abs(det) < 0.04 * (abs(a) ** 2 + abs(b) ** 2) or min(abs(a), abs(b)) < 0.012:
        raise ValueError("independent_axes_required")
    u = [
        (delta.real * b.imag - delta.imag * b.real) / det,
        (delta.imag * a.real - delta.real * a.imag) / det,
    ]
    scale = max(1, max(map(abs, u)) / limit)
    return [k / scale for k in u]


class Tracker:
    def __init__(self, model, mode):
        self.model = model
        self.mode = mode
        self.matrix = [complex(*z) for z in model["gains"]]
        self.offset = 0j
        self.previous = None
        self.next_step = 0

    def correct(self, commands, positions, goal):
        x = positions[-1]
        if self.mode == "acceleration":
            u, self.offset, info = dyn.control(
                self.model, commands, positions, goal, [-1.0, -1.0], self.offset
            )
            return u, info
        if self.mode == "velocity":
            v = (positions[-1] - positions[-3]) / (2 * dyn.DT)
            lag = sum(self.model["delay"]) / (2 * dyn.HZ)
            prediction = x + min(0.45, lag + 0.07) * v
            return move_near(self.matrix, 1.65 * (goal - prediction), 0.82), dict(velocity=dyn.point(v))
        if len(commands) < self.next_step:
            return commands[-1], {}
        # Estimate local changes after the previous command has had time to settle.
        u = commands[-1]
        if self.previous is not None:
            before, origin = self.previous
            step = [p - q for p, q in zip(u, before)]
            norm = sum(s * s for s in step)
            if norm > 0.001:
                expected = sum(g * s for g, s in zip(self.matrix, step))
                residual = x - origin - expected
                if abs(residual) < 0.8 * abs(expected):
                    self.matrix = [g + 0.72 * s * residual / norm for g, s in zip(self.matrix, step)]
        self.previous = u, x
        self.next_step = len(commands) + 6 + round(self.model["delay"][0] / dyn.STEP)
        if abs(goal - x) < 0.003:
            return u, {}
        du = move_near(self.matrix, 0.86 * (goal - x), 0.235)
        return [max(-1.0, min(1.0, q + d)) for q, d in zip(u, du)], dict(
            jacobian=list(map(dyn.point, self.matrix))
        )


def track(exchange, report, reference, override=None):
    """The only input to the learner is measured planar displacement over time."""
    import motion_vision as camera
    from motion_policy import SCAN, STEPS

    goal = complex(*camera.observe(reference["scan"]))
    report(dict(event="reference", position=dyn.point(goal)))
    crop = None
    positions = []
    commands = []
    probes = dyn.excitation([-1.0, -1.0])
    for i in range(STEPS + 1):
        frame = exchange(dict(SCAN, crop=crop) if crop else SCAN)["scan"]
        try:
            crop = camera.crop(frame)
        except ValueError:
            if crop is None:
                raise
            frame = exchange(SCAN)["scan"]
            crop = camera.crop(frame)
        x = complex(*camera.observe(frame))
        positions.append(x)
        sample = dict(tick=i * dyn.STEP, position=dyn.point(x), error=abs(goal - x))
        if i == STEPS:
            report(dict(event="finish", **sample))
            return
        if i < len(probes):
            u = probes[i]
            report(dict(event="probe", **sample))
        else:
            if i == len(probes):
                models, errors = candidates(commands, positions)
                choice = min(errors, key=errors.get)
                # Small motions can have high relative residuals even within a few
                # millimetres. Require both low absolute loss and a clear margin there.
                gap = sorted(errors.values())[1] - errors[choice]
                if errors[choice] > 0.42 and (models[choice]["rmse"] > 0.004 or gap < 0.08):
                    raise ValueError("response_uncertain")
                law = override or choice
                report(
                    dict(
                        event="identify",
                        tick=i * dyn.STEP,
                        loss=errors,
                        choice=choice,
                        applied=law,
                        model=models[choice],
                    )
                )
                if law not in models:
                    raise ValueError("invalid_counterfactual")
                controller = Tracker(models[law], law)
            u, extra = controller.correct(commands, positions, goal)
            report(dict(event="track", **sample, **extra))
        commands.append(u)
        exchange(dict(op="step", ticks=dyn.STEP, set=dict(a=u[0], b=u[1])))
