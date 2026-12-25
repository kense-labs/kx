"""Depth-only multi-view image servo. No calibrated camera poses or model of the machine."""

from math import dist
from functools import lru_cache
from pose_control import solve, VIEWS


# Shared with the CLI and the replay verifier. End the policy explicitly if
# active observation exhausts its budget, so that a failure remains replayable.
MAX_TICKS = 32000
MAX_ACTIONS = 1100
MAX_FRAMES = 8


def bounded(call, path):
    ticks = actions = 0
    factor = MAX_FRAMES if path else 1

    def send(command):
        nonlocal ticks, actions
        steps = command.get("ticks", 0)
        if actions >= MAX_ACTIONS * factor or ticks + steps > MAX_TICKS * factor:
            raise ValueError("depth_budget")
        frame = call(command)
        ticks += steps
        actions += 1
        return frame

    return send


@lru_cache(None)
def weights(size):
    """Tent interpolation into a coarser plane, including a one-bin border."""
    stride = 128 // size + 3
    table = []
    for i in range(128 * 96):
        x, y = (i % 128 + 0.5) / size + 0.5, (i // 128 + 0.5) / size + 0.5
        index = int(x) + stride * int(y)
        a, b = x % 1, y % 1
        table.append((index, (1 - a) * (1 - b), a * (1 - b), (1 - a) * b, a * b))
    return stride * (96 // size + 3), stride, table


def features(samples, size, cap):
    """Accumulate signed range differences in overlapping tiles.

    A range discontinuity should bring silhouettes together at low resolution.
    Close to the solution, cap it so that a few edge rays cannot swamp small
    errors across a rotating surface.
    """
    n, stride, wt = weights(size)
    out = [0.0] * n
    for i, value in samples:
        j, a, b, c, d = wt[i]
        if abs(value) > cap:
            value = cap if value > 0 else -cap
        out[j] += value * a
        out[j + 1] += value * b
        out[j + stride] += value * c
        out[j + stride + 1] += value * d
    return out


def difference(goal, live):
    """Ignore the 2 mm noise band. Fill an interior hole only with local support.

    Missing returns can be real background, not merely sensor dropout. A hole
    next to at least two samples may be ignored when one agrees with the goal.
    All cameras use the same 3 m working range and have fixed intrinsics.
    """
    out = []
    valid = 0
    for i, (a, b) in enumerate(zip(goal, live)):
        if b is None:
            if a is None:
                continue
            if 128 <= i < 12160 and i % 128 not in (0, 127):
                near = [
                    v for v in (live[i - 128], live[i + 128], live[i - 1], live[i + 1]) if v is not None
                ]
                if len(near) >= 2:
                    if any(abs(a - v) < 0.04 for v in near):
                        continue
                    if len(near) >= 3:
                        b = sorted(near)[1]
        else:
            valid += 1
            if a is not None and abs(a - b) <= 0.0021:
                continue
        x = min(b if b is not None else 3.0, 3.0) - min(a if a is not None else 3.0, 3.0)
        if abs(x) > 0.0021:
            out.append((i, x))
    if valid < 24:
        raise ValueError("no_depth")
    return out


def compare(expected, observed):
    """Compare clean exposures in metres; account for the *union* of hits.

    Use the worst 512 rays, clipping at 8 cm per ray. A large static backdrop
    must not dilute disagreement on a smaller moving link. This is a consistency
    test, separate from grading the tool in 3D.
    """
    a = expected["distances"]
    b = observed["distances"]
    expected_count = matched = 0
    differences = []
    for p, q in zip(a, b):
        if p is None and q is None:
            continue
        expected_count += 1
        error = 0.08 if p is None or q is None else abs(p - q)
        if error <= 0.025:
            matched += 1
        differences.append(min(error, 0.08))
    worst = sorted(differences, reverse=True)[:512]
    return expected_count, matched, sum(worst) / max(1, len(worst))


def dot(a, b):
    return sum(x * y for x, y in zip(a, b))


def propose(x, error, jac, damping):
    """Damped least squares. Prefer the centre of travel on coarse levels."""
    matrix = [[dot(c, d) for c in jac] for d in jac]
    penalty = max(row[i] for i, row in enumerate(matrix)) * damping
    for i, row in enumerate(matrix):
        row[i] += 0.004 * row[i] + 0.01 + penalty
    move = solve(matrix, [-dot(error, c) - 0.4 * penalty * z for c, z in zip(jac, x)])
    scale = max(1, max(map(abs, move)) / 0.51)
    return [max(-1.0, min(1.0, a + b / scale)) for a, b in zip(x, move)]


def visible_motion(plus, minus):
    """Count common range samples that change by more than the nominal noise floor.

    A missing return alone is not motion. This can establish a lack of visible
    response, not a mechanical diagnosis. Never infer an axis label or limit.
    """
    return sum(
        a is not None and b is not None and abs(a - b) > 0.005
        for view in plus.keys() & minus.keys()
        for a, b in zip(plus[view]["distances"], minus[view]["distances"])
    )


def run(
    call,
    report,
    channels,
    reference,
    mode,
    *,
    initial=None,
    initial_tick=0,
    observe=None,
    predicted=False,
    contrast=None,
):
    """Align observed geometry to a physically demonstrated pose, coarse to fine."""
    if any(sum(d is not None for d in reference[v]["distances"]) < 24 for v in VIEWS):
        raise ValueError("empty_depth_reference")
    views = [mode] if mode in VIEWS else list(VIEWS)
    tick = initial_tick
    n = len(channels)

    exposure = None
    checked = set()

    def sample(x, event, wait=90):
        nonlocal exposure, tick
        if wait:
            tick = call(dict(op="step", ticks=wait, set=dict(zip(channels, x))))["tick"]
        images = {}
        scans = {}
        for v in views:
            frame = call(dict(op="scan", ray=v, width=128, height=96))["scan"]
            scans[v] = frame
            diff = difference(reference[v]["distances"], frame["distances"])
            images[v] = diff
            report(dict(event="look", view=v, tick=tick, changed=len(diff)))
        score = sum(sum(min(abs(d), 0.16) for i, d in r) for r in images.values()) / len(views)
        report(dict(event=event, motors=x, tick=tick, gap=score))
        if observe is not None:
            observe(event, x, scans)
        exposure = scans
        return images, score

    def vector(images):
        return [z for v in views for z in features(images[v], size, cap)]

    x = [0.0] * n if initial is None else list(initial)
    seen, score = sample(x, "start", 0 if initial is None else 210)

    def select():
        if mode is not None:
            return views

        # Use the two largest remaining differences. Re-evaluate all three
        # before changing scale, and once more after settling.
        def cost(v):
            return sum(min(abs(d), 0.16) for i, d in seen[v])

        active = sorted(VIEWS, key=cost, reverse=True)[:2]
        report(dict(event="select_views", tick=tick, views=active))
        return active

    # Bin width (pixels), normalized motor perturbation, damping, range cap (m).
    levels = [
        (30, 0.19, 0.012, 3.0),
        (16, 0.145, 0.0025, 0.5),
        (9, 0.09, 0.0005, 0.22),
        (5, 0.048, 0.00004, 0.09),
        (3, 0.026, 0.0, 0.035),
    ]
    for recovering in (False, True):
        if recovering:
            # A large mismatch after the final review suggests that the local
            # image Jacobian may have found a poor local minimum. Start from the
            # neutral command and fit again using all three views. For small
            # residuals, keep the pose and refine it in place instead.
            if score > 16:
                x = [0.0] * n
                seen, score = sample(x, "recenter", 160)
            else:
                levels = levels[-3:]
            report(dict(event="recover", tick=tick, levels=len(levels), gap=score))
        # Replace the coarse pass with the fitted motion estimate. On a
        # large error keep every scale. Recovery always gets the full budget.
        start = 0 if recovering or not predicted or score > 100 else 1 + (score < 60)
        if predicted:
            report(dict(event="refine", tick=tick, size=levels[start][0], gap=score))
        for size, h, ridge, cap in levels[start:]:
            if not mode and not recovering and size < 30:
                views = list(VIEWS)
                seen, score = sample(x, "review")
            if score < 2.6:
                break
            views = list(VIEWS) if recovering else select()
            jac = []
            error = vector(seen)
            # Probe both ways. Every measurement in this linearization uses
            # the same cameras at the same resolution.
            for i in range(n):
                p, m = x[:], x[:]
                p[i] = min(1.0, x[i] + h)
                m[i] = max(-1.0, x[i] - h)
                plus = vector(sample(p, "probe")[0])
                positive = exposure
                minus = vector(sample(m, "probe")[0])
                if (
                    (size == 30 or (predicted and size == levels[start][0]))
                    and mode not in VIEWS
                    and i not in checked
                    and visible_motion(positive, exposure) < 4
                ):
                    # Ambiguous views or a stationary drive. Repeat at the same
                    # local commands with longer settling times and every view.
                    checked.add(i)
                    report(dict(event="check_response", tick=tick, port=channels[i]))
                    active = views
                    views = list(VIEWS)
                    left = sample(p, "recheck", 225)[0]
                    positive = exposure
                    right = sample(m, "recheck", 225)[0]
                    changed = visible_motion(positive, exposure)
                    report(dict(event="response", tick=tick, port=channels[i], changed=changed))
                    if changed < 4:
                        raise ValueError("no_visible_response")
                    views = active
                    plus, minus = vector(left), vector(right)
                jac.append([(a - b) / (p[i] - m[i]) for a, b in zip(plus, minus)])
            for _ in range(5):
                q = propose(x, error, jac, ridge)
                if dist(q, x) < 0.003:
                    break
                current, loss = sample(q, "adjust")
                value = vector(current)
                if dot(value, value) > dot(error, error) * 1.04:
                    break
                # Broyden update between measurements. On a bad prediction
                # the next level re-measures the last accepted motor setting.
                delta = [a - b for a, b in zip(q, x)]
                denom = dot(delta, delta)
                gap = [a - b - dot(c, delta) for a, b, c in zip(value, error, zip(*jac))]
                for i in range(n):
                    gain = 0.7 * delta[i] / denom
                    jac[i] = [c + gain * r for c, r in zip(jac[i], gap)]
                x, seen, score, error = q, current, loss, value
                if score < 2.6:
                    break
        if not mode:
            views = list(VIEWS)
        seen, score = sample(x, "confirm", 144)
        if score <= 6.0:
            if contrast is not None:
                from depth_alias import evidence

                vote = evidence(contrast, exposure)
                report(dict(event="distinguish", tick=tick, vote=vote))
                if vote <= 0.2:
                    raise ValueError("ambiguous_depth_pose")
            elif mode not in VIEWS:
                # A small moving feature can disappear in the global score.
                # Use this exposure as the competing hypothesis even without
                # an old session. Search at most once per waypoint.
                from depth_evidence import conflicts

                if conflicts(reference, exposure, live=True):
                    import depth_alias

                    points = depth_alias.landmarks(reference, exposure)
                    if len(points) < 4:
                        raise ValueError("ambiguous_depth_pose")
                    report(dict(event="inspect", tick=tick, points=len(points)))
                    x = depth_alias.seek(call, report, channels, reference, x, points)
                    return run(call, report, channels, reference, mode, initial=x, contrast=points)
            return x
        if mode:
            break
    raise ValueError("unaligned_depth")
