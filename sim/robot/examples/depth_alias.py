"""Disambiguate nearly identical tool silhouettes using only live range images."""

import depth_control as depth
from pose_control import VIEWS


def landmarks(goal, prior):
    """Pixels that distinguish the two candidate poses beyond the noise floor."""
    return [
        (v, i, a, b)
        for v in VIEWS
        for i, (a, b) in enumerate(zip(goal[v]["distances"], prior[v]["distances"]))
        if a is not None and b is not None and abs(a - b) > 0.005
    ]


def evidence(points, live):
    """Positive votes support the new pose. A dropout is never a positive vote."""
    weight = sum(min(0.08, abs(a - b)) for _, _, a, b in points)
    net = 0.0
    for view, i, goal, prior in points:
        z = live[view]["distances"][i]
        if z is not None:
            net += min(0.08, abs(z - prior)) - min(0.08, abs(z - goal))
    return net / weight


def seek(call, report, channels, target, anchor, points):
    """Search one port at a time around a visually similar pose, then refine.

    Keep the rest of the image in the objective so that exposing the feature
    by moving the whole arm cannot win solely on its distinguishing rays.
    """

    def measure(x, wait=135):
        tick = call(dict(op="step", ticks=wait, set=dict(zip(channels, x))))["tick"]
        live = {}
        gap = 0.0
        for view in VIEWS:
            scan = call(dict(op="scan", ray=view, width=128, height=96))["scan"]
            diff = depth.difference(target[view]["distances"], scan["distances"])
            report(dict(event="look", view=view, tick=tick, changed=len(diff)))
            live[view] = scan
            gap += sum(min(0.16, abs(d)) for _, d in diff) / len(VIEWS)
        vote = evidence(points, live)
        report(dict(event="contrast", tick=tick, motors=x, gap=gap, vote=vote))
        return gap - 8 * vote, vote, live, tick

    candidates = []
    for i in range(len(channels)):
        first = None
        for step in range(-9, 10):
            value = anchor[i] + step * 0.2
            if step and -1.0 <= value <= 1.0:
                x = anchor[:]
                x[i] = value
                cost, vote, live, tick = measure(x)
                if first is None:
                    first = x, live
                elif first:
                    q, last = first
                    first = ()
                    if depth.visible_motion(last, live) < 4:
                        port = channels[i]
                        report(dict(event="check_response", tick=tick, port=port))
                        _, _, a, _ = measure(q, 225)
                        cost, vote, b, tick = measure(x, 225)
                        changed = depth.visible_motion(a, b)
                        report(dict(event="response", tick=tick, port=port, changed=changed))
                        if changed < 4:
                            raise ValueError("no_visible_response")
                candidates.append((cost, i, value, vote))
    _, axis, center, _ = min(candidates)
    for stride in (0.04, 0.01):
        local = []
        for j in (-2, -1, 0, 1, 2):
            x = anchor[:]
            x[axis] = max(-1.0, min(1.0, center + j * stride))
            cost, vote, _, _ = measure(x)
            local.append((cost, x[axis], vote))
        _, center, vote = min(local)
    if vote <= 0.2:
        raise ValueError("ambiguous_depth_pose")
    x = anchor[:]
    x[axis] = center
    return x
