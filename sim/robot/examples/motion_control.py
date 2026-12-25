"""Learn delayed planar dynamics from probes. All coordinates are in sensor space."""

import math

HZ = 120
STEP = 12
DT = STEP / HZ


def dot(a, b):
    return a.real * b.real + a.imag * b.imag


def point(z):
    return [z.real, z.imag]


def solve(matrix, vector):
    """Small real normal matrix, with two right-hand sides packed into complex numbers."""
    n = len(vector)
    rows = [[*r, v] for r, v in zip(matrix, vector)]
    for i in range(n):
        best = max(range(i, n), key=lambda j: abs(rows[j][i]))
        rows[i], rows[best] = rows[best], rows[i]
        scale = rows[i][i]
        if abs(scale) < 1e-13:
            raise ValueError("Unidentifiable responses")
        rows[i] = [x / scale for x in rows[i]]
        for j in range(n):
            if i != j:
                v = rows[j][i]
                rows[j] = [x - v * y for x, y in zip(rows[j], rows[i])]
    return [r[-1] for r in rows]


def excitation(lows):
    """A zero-moment pulse train, or palindromic pulses for one-way drives."""
    n = len(lows)
    quiet = [0.0] * n
    seq = [quiet] * 2
    if min(lows) >= 0:
        for i in [*range(n), *reversed(range(n))]:
            u = quiet.copy()
            u[i] = 0.28
            seq.extend([u] * 2 + [quiet])
    else:
        for i in range(n):
            for sign in (1, -1, -1, 1):
                u = quiet.copy()
                u[i] = max(lows[i], sign * 0.088)
                seq.extend([u] * 3)
    return seq + [quiet] * 5


def response(k, t):
    if t <= 0:
        return 0
    if not k:
        return t * t / 2
    return (1 - math.cos(math.sqrt(k) * t)) / k


def fit(inputs, positions):
    """Variable projection over restoring frequency and effective per-channel dead time."""
    n = len(inputs[0])
    size = len(inputs)
    displacements = [v - positions[0] for v in positions[1:]]
    changes = [
        [
            (j, x - (column[j - 1] if j else 0))
            for j, x in enumerate(column)
            if x != (column[j - 1] if j else 0)
        ]
        for column in zip(*inputs)
    ]
    cache = {}

    def column(i, k, delay):
        key = (i, k, delay)
        if key not in cache:
            curve = [response(k, (j * STEP - delay) / HZ) for j in range(1, size + 1)]
            cache[key] = [sum(v * curve[j - t] for t, v in changes[i] if t <= j) for j in range(size)]
        return cache[key]

    def estimate(k, delays):
        cols = [column(i, k, d) for i, d in enumerate(delays)]
        gram = [[sum(x * y for x, y in zip(a, b)) for b in cols] for a in cols]
        cross = [sum(x * y for x, y in zip(a, displacements)) for a in cols]
        gains = solve(gram, cross)
        mse = (
            sum(
                abs(y - sum(x * b for x, b in zip(row, gains))) ** 2
                for row, y in zip(zip(*cols), displacements)
            )
            / size
        )
        return math.sqrt(mse), k, delays, gains

    free = min((estimate(0, [d] * n) for d in range(43)), key=lambda r: r[0])
    best = min((estimate(k, [d] * n) for k in range(0, 23, 2) for d in range(0, 37, 4)), key=lambda r: r[0])
    for delta, count in ((0.5, 4), (0.125, 4), (0.025, 5), (0.025, 5)):
        _, k, delays, _ = best
        best = min(
            (estimate(k + i * delta, delays) for i in range(-count, count + 1) if k + i * delta >= 0),
            key=lambda r: r[0],
        )
        for i in range(n):
            _, k, ds, _ = best
            best = min(
                (
                    estimate(k, [*ds[:i], d, *ds[i + 1 :]])
                    for d in range(max(0, ds[i] - 6), min(42, ds[i] + 6) + 1)
                ),
                key=lambda r: r[0],
            )
    residual, k, ds, b = best
    # Prefer free motion unless a restoring term materially improves the fit.
    if free[0] < residual + 0.0015:
        residual, k, ds, b = free
    elif k < 0.4:
        residual, k, ds, b = estimate(0, ds)
    trace = sum(abs(z) ** 2 for z in b)
    det = sum((a.real * c.imag - a.imag * c.real) ** 2 for i, a in enumerate(b) for c in b[:i])
    if min(map(abs, b)) < 0.03 or det < 0.002 * trace**2 or residual > 0.04:
        raise ValueError("Insufficient independent motion")
    return dict(k=k, delay=ds, gains=list(map(point, b)), rmse=residual)


def propagate(k, x, v, force, dt):
    if k == 0:
        return x + v * dt + force * (dt * dt / 2), v + force * dt
    w = math.sqrt(k)
    c = math.cos(w * dt)
    s = math.sin(w * dt) / w
    return c * x + s * v + (1 - c) * force / k, c * v + s * (force - k * x)


def predict(model, commands, lo, hi, x, v):
    """Advance using all the command changes in flight, in physical ticks."""
    gains = [complex(*z) for z in model["gains"]]
    delays = model["delay"]
    t = lo
    while t < hi:
        stop = hi
        force = 0j
        for i, (g, d) in enumerate(zip(gains, delays)):
            j = (t - d) // STEP
            if j >= 0:
                force += g * commands[min(j, len(commands) - 1)][i]
            stop = min(stop, (j + 1) * STEP + d)
        x, v = propagate(model["k"], x, v, force, (stop - t) / HZ)
        t = stop
    return x, v


def allocate(gains, limits, wanted):
    """Bounded inverse with a small effort penalty and deterministic coordinate descent."""
    u = [0.0] * len(gains)
    left = wanted
    for _ in range(10):
        for i, g in enumerate(gains):
            left += g * u[i]
            u[i] = max(limits[i], min(1.0, dot(g, left) / (abs(g) ** 2 + 0.0001)))
            left -= g * u[i]
    return u


def control(model, commands, measurements, goal, limits, offset):
    t = len(commands) * STEP
    origin = measurements[0]
    x = measurements[-1] - origin
    target = goal - origin
    k = model["k"]
    gains = [complex(*z) for z in model["gains"]]
    # Reconstruct current velocity by propagating two earlier position readings.
    span = STEP * 2
    px, pv = predict(model, commands, t - span, t, measurements[-3] - origin, 0j)
    w = math.sqrt(k)
    v = pv + (x - px) * (w / math.tan(w * span / HZ) if w else HZ / span)
    lag = round(sum(model["delay"]) / len(gains))
    xp, vp = predict(model, commands, t, t + lag, x, v)
    elapsed = (len(measurements) - len(excitation(limits))) * DT
    error = target - xp
    if elapsed > 1.45:
        offset += min(1.0, 0.28 / max(abs(error), 1e-8)) * error * DT
    wanted = k * xp + 7.8 * error - 5 * vp + 4.7 * offset
    command = allocate(gains, limits, wanted)
    # Noisy position differences can repeatedly reverse a motor while settling.
    # Limit small-signal slew only. Preserve the full braking response to a new impact.
    if abs(target - x) < 0.02 and abs(v) < 0.025:
        previous = commands[-1]
        change = math.dist(command, previous)
        if change > 0.08:
            command = [a + (b - a) * (0.08 / change) for a, b in zip(previous, command)]
    return command, offset, dict(velocity=point(v), forecast=point(xp + origin))
