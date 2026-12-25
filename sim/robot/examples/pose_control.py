"""Eye-to-hand servoing without motor or camera calibration.

Each residual is measured against the same bead in the same camera. Only
derivatives with respect to the common controls are combined across views.
"""

from math import dist, hypot
import pose_vision

VIEWS = ("v0", "v1", "v2")


def solve(matrix, rhs):
    """Positive ridge on the diagonal also bounds updates near a singular pose."""
    rows = [list(m) + [v] for m, v in zip(matrix, rhs)]
    n = len(rows)
    for i in range(n):
        pivot = max(range(i, n), key=lambda j: abs(rows[j][i]))
        rows[i], rows[pivot] = rows[pivot], rows[i]
        if abs(rows[i][i]) < 1e-12:
            raise ValueError("singular_model")
        rows[i] = [v / rows[i][i] for v in rows[i]]
        for k in range(n):
            if i != k:
                rows[k] = [a - rows[k][i] * b for a, b in zip(rows[k], rows[i])]
    return [row[-1] for row in rows]


def regress(rows, values, n, ridge):
    gram = [[sum(a[i] * a[j] for a in rows) + ridge * (i == j) for j in range(n)] for i in range(n)]
    return solve(gram, [sum(a[i] * b for a, b in zip(rows, values)) for i in range(n)])


def change(x, seen, history):
    """Local response from incomplete samples. Never subtract points in different camera frames."""
    rows = []
    targets = []
    n = len(x)
    for key, p in seen.items():
        inputs, outputs = [], []
        for q, prior in history:
            if key not in prior:
                continue
            d = dist(x, q)
            if d < 0.008:
                continue
            weight = 1 / (0.09 + d) ** 1.65
            inputs.append([(a - b) * weight for a, b in zip(q, x)])
            outputs.append([(a - b) * weight for a, b in zip(prior[key], p)])
        if not inputs:
            continue
        for e, v in zip(p, zip(*outputs)):
            rows.append(regress(inputs, v, n, 0.0002))
            targets.append(-e)
    if not rows:
        return None
    # Resolve the bounded image-space least-squares step. Refitting after
    # hitting a joint limit lets a redundant machine use its other axes.
    free = list(range(n))
    move = [0.0] * n
    while free:
        active = [[r[i] for i in free] for r in rows]
        rhs = [e - sum(a * b for a, b in zip(row, move)) for row, e in zip(rows, targets)]
        proposal = regress(active, rhs, len(free), 0.0003)
        violation, j = max((abs(x[k] + proposal[j]) - 1, j) for j, k in enumerate(free))
        if violation <= 0:
            for i, v in zip(free, proposal):
                move[i] = v
            break
        k = free.pop(j)
        move[k] = (1 if x[k] + proposal[j] > 0 else -1) - x[k]
    scale = max(1, max(map(abs, move)) / 0.54)
    return [max(-1.0, min(1.0, v + d / scale)) for v, d in zip(x, move)]


class Eyes:
    def __init__(self, call, report, reference, mode):
        self.call, self.report, self.mode = call, report, mode
        self.radii = pose_vision.identify(reference)
        self.goal = {v: pose_vision.observe(reference[v], self.radii) for v in VIEWS}
        self.previous = {}
        if set().union(*self.goal.values()) != self.radii.keys():
            raise ValueError("incomplete_reference")
        # Three collinear beads leave roll about their common line ambiguous.
        for points in self.goal.values():
            if len(points) == 3:
                a, b, c = points.values()
                sides = sorted([dist(a, b), dist(a, c), dist(b, c)])
                if sides[0] + sides[1] - sides[2] < 0.002:
                    raise ValueError("collinear_reference")
        report(
            dict(
                event="target",
                tick=0,
                colors=list(self.radii),
                coverage={v: list(b) for v, b in self.goal.items()},
            )
        )

    def measure(self, tick):
        remaining = [self.mode] if self.mode in VIEWS else list(VIEWS)
        missing = set(self.radii)
        error = {}
        while remaining and (missing or self.mode == "all"):

            def score(v):
                possible = missing.intersection(self.goal[v])
                known = possible.intersection(self.previous.get(v, possible))
                return (len(known), len(possible), v in self.previous)

            camera = max(remaining, key=score)
            remaining.remove(camera)
            if self.mode != "all" and not missing.intersection(self.goal[camera]) and error:
                continue
            state = self.call(dict(op="scan", ray=camera, width=128, height=96, rgb=True))
            cloud = pose_vision.observe(state["scan"], self.radii)
            matched = sorted(cloud.keys() & self.goal[camera].keys())
            self.previous[camera] = matched
            for c in matched:
                error[(camera, c)] = [a - b for a, b in zip(cloud[c], self.goal[camera][c])]
            self.report(dict(event="look", tick=tick, view=camera, wanted=sorted(missing), matched=matched))
            missing.difference_update(matched)
        return error


def run(call, report, channels, reference, mode):
    eye = Eyes(call, report, reference, mode)
    history = []
    tick = 0

    def sample(x, event, wait=160):
        nonlocal tick
        if wait:
            tick = call(dict(op="step", ticks=wait, set=dict(zip(channels, x))))["tick"]
        seen = eye.measure(tick)
        count = len({key[1] for key in seen})
        error = max((hypot(*e) for e in seen.values()), default=None)
        report(dict(event=event, tick=tick, motors=x, visible=count, error=error))
        history.append((x, seen))
        return seen, count, error

    x = [0.0] * len(channels)
    seen, count, error = sample(x, "start", 0)
    if not count:
        raise ValueError("no_landmarks")
    for epoch in range(4):
        # One-sided finite differences toward the interior of the travel.
        if error is None or count < 3 or error >= 0.006:
            size = (0.18, 0.118, 0.085, 0.062)[epoch]
            overlap = 0
            for i, z in enumerate(x):
                q = x[:]
                q[i] = z + (-size if z > 0 else size)
                measured, _, _ = sample(q, "probe")
                overlap += len({k[1] for k in seen.keys() & measured.keys()})
            # A complete set of three landmarks can still have *no* usable
            # difference if all probes were shot by a new camera. Return to
            # the anchor and photograph it with the now preferred view.
            if overlap < len(channels) * min(count, 2):
                baseline, found, _ = sample(x, "baseline")
                if not found:
                    raise ValueError("occluded")
                seen = seen | baseline
                count = len({k[1] for k in seen})
                error = max(hypot(*e) for e in seen.values())
        for _ in range(6):
            if count == 3 and error < 0.006:
                seen, count, error = sample(x, "confirm", 120)
                if count == 3 and error < 0.008:
                    return
            q = change(x, seen, history)
            if q is None or dist(x, q) < 0.004:
                break
            candidate, visible, loss = sample(q, "adjust")
            if not visible or (count == visible and loss > 1.4 * error):
                # A bad extrapolation is useful training data, but roll back
                # the actual machine before estimating a new direction.
                seen, count, error = sample(x, "recover")
                if not count:
                    raise ValueError("occluded")
                break
            x, seen, count, error = q, candidate, visible, loss
        if count < 3 and error is not None and error < 0.006:
            raise ValueError("incomplete_pose")
    raise ValueError("unaligned")
