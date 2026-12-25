"""Plan and execute press and push instructions using only the KX sensor stream."""

import argparse
import heapq
import json
import math
from pathlib import Path
import sys

from instructions import compile_task
import panel_policy as motor
from post_watch import Watch

KEYS = dict(red=motor.COLORS["red"], gold=motor.COLORS["gold"])
PUCKS = dict(blue=motor.COLORS["blue"], violet=motor.COLORS["violet"])
TARGETS = dict(green=0x28EB99, gold=0xFFDA57)
POST = 0xFC682A


def ring_center(scan, color):
    # Fit the visible rim instead of taking its centroid. Dropped pixels on
    # one side of a hollow disc can shift a centroid by almost one pixel.
    points = motor.top_surface(scan, color)
    cols = list(zip(*[(2 * x, 2 * z, 1) for x, z in points]))
    radii = [x * x + z * z for x, z in points]
    try:
        x, z, c = motor.solve(
            [[motor.dot(a, b) for a in cols] for b in cols], [motor.dot(a, radii) for a in cols]
        )
    except ValueError as e:
        raise RuntimeError("Insufficient rim coverage") from e
    if not 0.091**2 < c + x * x + z * z < 0.163**2:
        raise RuntimeError("Uncertain puck radius")
    return [x, z]


def mix(a, b, t):
    return tuple(x + (y - x) * t for x, y in zip(a, b))


def distance(center, a, b):
    u = [y - x for x, y in zip(a, b)]
    scale = motor.dot(u, u)
    t = motor.dot([c - x for c, x in zip(center, a)], u) / scale if scale else 0
    return math.dist(center, mix(a, b, min(1, max(0, t))))


def path(start, end, obstacles):
    """Shortest visible polyline through samples around inflated obstacle outlines."""

    def clear(a, b):
        return all(distance(p, a, b) >= radius for p, radius in obstacles)

    if clear(start, end):
        return [start, end]
    nodes = [start, end]
    for (x, z), r in obstacles:
        for i in range(20):
            theta = math.tau * i / 20
            p = x + (r + 0.009) * math.cos(theta), z + (r + 0.009) * math.sin(theta)
            if abs(p[0]) < 0.99 and abs(p[1]) < 0.618 and clear(p, p):
                nodes.append(p)
    heap = [(0.0, 0, [0])]
    best = {0: 0}
    while heap:
        cost, i, route = heapq.heappop(heap)
        if i == 1:
            return [nodes[j] for j in route]
        if cost > best[i]:
            continue
        for j, p in enumerate(nodes):
            new = cost + math.dist(nodes[i], p) + 0.025
            if new < best.get(j, math.inf) and clear(nodes[i], p):
                best[j] = new
                heapq.heappush(heap, (new, j, route + [j]))
    return None


def other_obstacles(item, pucks, keys):
    return [
        *((pt, 0.346) for pt in keys.values()),
        *((pt, 0.375) for name, pt in pucks.items() if name != item),
    ]


def retreat(here, post, item, pucks, keys):
    """Reach the enlarged post boundary without backing into another object."""
    gap = math.dist(here, post)
    if gap <= 0.19:
        raise RuntimeError("Obstacle too close to resume")
    radial = mix(post, here, 0.36 / gap)
    tangent = (-(here[1] - post[1]) / gap, (here[0] - post[0]) / gap)
    obstacles = other_obstacles(item, pucks, keys)
    for i in range(9):
        for offset in (i * 0.012, -i * 0.012) if i else (0,):
            start = tuple(a + offset * b for a, b in zip(radial, tangent))
            if abs(start[0]) > 0.99 or abs(start[1]) > 0.618:
                continue
            if all(distance(p, here, start) >= r for p, r in obstacles):
                return start
    raise RuntimeError("Insufficient space to back away")


def plan(item, target, pucks, keys, post, mode):
    if mode == "direct":
        return [pucks[item], target]
    # If the outer passage is tight, keep at least 46 mm of
    # nominal clearance to the post, allowing for lateral slip.
    for radius in (0.352, 0.332):
        obstacles = [(post, radius), *other_obstacles(item, pucks, keys)]
        candidate = path(pucks[item], target, obstacles)
        if candidate:
            return candidate
    raise RuntimeError("No safe route from measured positions")


def identify(items, ref):
    if ref in items:
        return ref
    if ref in ("rightmost", "leftmost", "nearest", "farthest"):
        index = int(ref in ("nearest", "farthest"))
        ranked = sorted(items, key=lambda k: items[k][index])
        if abs(items[ranked[0]][index] - items[ranked[1]][index]) < 0.045:
            raise RuntimeError("Position ambiguous")
        return ranked[-1 if ref in ("nearest", "rightmost") else 0]
    raise RuntimeError("Requested colour absent")


def associate(previous, current, moved):
    """Identify the stationary puck first. The moving puck can switch sides."""
    (other,) = (k for k in previous if k != moved)
    nearest, remaining = sorted(current, key=lambda p: math.dist(p, previous[other]))
    if math.dist(nearest, previous[other]) > 0.041 or math.dist(remaining, previous[other]) < 0.24:
        raise RuntimeError("Uncertain puck identities after push")
    return {other: nearest, moved: remaining}


def run(request, program, memory, note, mode="watch", *, identified=False, perception=None):
    def step(ticks, **targets):
        return request(op="step", ticks=ticks, set=targets)

    def see():
        if perception:
            return request(op="scan", ray="eye", width=128, height=96)["scan"]
        return request(op="scan", ray="eye", width=128, height=96, rgb=True)["scan"]

    def watch_depth(**cmd):
        cmd.pop("rgb", None)
        row = request(**cmd)
        if "scan" in row:
            return dict(row, scan=perception.post_scan(row["scan"]))
        return row

    def detect(scan, table, locate=motor.locate):
        return {name: locate(scan, color) for name, color in table.items()}

    state = request()
    axes = {k: v for k, v in sorted(state["drives"].items()) if k != "tap"}
    if not identified:
        motor.Calibration(axes, memory)
    if len(axes) != 2 or memory["samples"] < 6:
        raise RuntimeError("Need a trained two-axis model")
    serial = (
        motor.refine(memory)
        if not identified and all(a["type"] == "hinge" for a in axes.values())
        else None
    )
    weights = serial or memory["weights"]

    def predict(q):
        return motor.predict(axes, weights, q)

    home = q = [v["target"] for v in axes.values()]
    state = step(72)
    scan = see()
    watch = None
    if perception:
        keys, pucks, targets, post = perception.survey(scan)
        watch = Watch(watch_depth, perception.post_scan(scan), 1, note)
    elif (all(action["op"] == "press" for action in program)
          and set(motor.COLORS.values()) <= set(scan["rgb"])
          and not set(TARGETS.values()).intersection(scan["rgb"])):
        # A standalone panel has five coloured keys and no delivery targets.
        # Do not interpret the two blue/violet key caps as hollow pucks.
        keys = detect(scan, motor.COLORS)
        pucks, targets, post = {}, {}, None
    else:
        keys = detect(scan, KEYS)
        pucks = detect(scan, PUCKS, ring_center)
        targets = detect(scan, TARGETS)
        post = motor.locate(scan, POST)
        if mode in ("watch", "full"):
            watch = Watch(request, scan, POST, note, mode == "full")
    selected = []
    for action in program:
        if action["op"] == "press":
            selected.append((identify(keys, action["key"]), None))
        else:
            selected.append((identify(pucks, action["puck"]), identify(targets, action["target"])))
    note(
        "survey",
        state["tick"],
        keys=keys,
        pucks=pucks,
        targets=targets,
        post=post,
        selected=selected,
        samples=memory["samples"],
    )

    def move(new):
        nonlocal q
        ticks = round(84 + 70 * max(abs(a - b) for a, b in zip(q, new)))
        q = new
        row = step(ticks, **dict(zip(axes, q)))
        if row["touch"]["tip"]["contact"]:
            raise RuntimeError("Contact during transit")
        return row

    def align(xz):
        new = motor.inverse(axes, weights, q, predict(q), xz)
        for _ in range(3):
            move(new)
            actual = perception.marker(see())[:2] if perception else motor.locate(see(), motor.TIP)
            if math.dist(actual, xz) < 0.026:
                return
            if math.dist(actual, predict(q)) > 0.075:
                raise RuntimeError("Inconsistent motor calibration")
            new = motor.inverse(axes, weights, q, actual, xz)
        raise RuntimeError("Alignment uncertain")

    def traverse(points):
        nonlocal q
        # Ease at corners. The last few cm take up the clearance between
        # the spherical tip and the inner rim before lifting the tool.
        a, b = points[-2:]
        points = points[:-1] + [mix(a, b, 1 + 0.044 / math.dist(a, b))]
        hits = 0
        for start, end in zip(points, points[1:]):
            n = max(6, math.ceil(math.dist(start, end) / 0.017))
            for i in range(1, n + 1):
                t = i / n
                p = mix(start, end, t * t * (3 - 2 * t))
                new = motor.inverse(axes, weights, q, predict(q), p)
                if math.dist(new, q) > 0.15 or math.dist(p, predict(new)) > 0.018:
                    raise RuntimeError("Path exceeds calibrated reach")
                q = new
                row = step(6, **dict(zip(axes, q)))
                hits += int(row["touch"]["tip"]["contact"])
                if watch:
                    changed = watch.monitor(row["tick"], post, predict(q))
                    if changed:
                        return hits, changed
        return hits, None

    def push(points, item, target):
        nonlocal post
        hits = 0
        for _ in range(5):
            contacts, changed = traverse(points)
            hits += contacts
            if not changed:
                row = step(55)
                note("sweep", row["tick"], samples_with_contact=hits)
                return
            post, tick = changed
            # The tool is inside the puck. Restart the trajectory at the
            # learned tool position, preserving contact and drive limits.
            here = predict(q)
            start = here
            gap = math.dist(here, post)
            if gap < 0.36:
                # A stopped stylus can be just inside the inflated radius,
                # with the actual puck trailing it. Move radially away before
                # turning. Do not reduce the obstacle's clearance to replan.
                start = retreat(here, post, item, pucks, keys)
                note("backoff", tick, tool=here, waypoint=start)
            points = plan(item, target, {**pucks, item: start}, keys, post, mode)
            if start is not here:
                points.insert(0, here)
            note("reroute", tick, puck=item, points=points, post=post)
        raise RuntimeError("Exceeded obstacle recovery budget")

    for item, dest in selected:
        if dest is None:
            align(keys[item])
            down = step(78, tap=0.23)
            tip = down["touch"]["tip"]
            if perception:
                note("press", down["tick"], key=item, force=tip["force"])
            else:
                note("press", down["tick"], color=item, force=tip["force"])
            if not tip["contact"] or tip["force"] < 2:
                raise RuntimeError("Strike missed")
            if step(100, tap=0)["touch"]["tip"]["contact"]:
                raise RuntimeError("Release failed")
            continue
        target = targets[dest]

        points = plan(item, target, pucks, keys, post, mode)
        # Recheck the post from home with the tool out of view of the table.
        # This prevents a static map from silently surviving a disturbance.
        row = move(home) if q != home else step(100)
        observed = (
            motor.locate(perception.post_scan(see()), 1)
            if perception
            else motor.locate(see(), POST)
        )
        if math.dist(post, observed) > 0.04:
            note("replan", row["tick"], previous=post, observed=observed, old_path=points)
            post = observed
            points = plan(item, target, pucks, keys, post, mode)
        for attempt in range(2):
            start = pucks[item]
            if math.dist(start, target) < 0.045:
                raise RuntimeError("No displacement requested")
            if attempt:
                points = plan(item, target, pucks, keys, post, mode)
            align(start)
            row = step(78, tap=0 if mode == "hover" else 0.23)
            note("route", row["tick"], puck=item, destination=dest, points=points, attempt=attempt)
            push(points, item, target)
            if step(110, tap=0)["touch"]["tip"]["contact"]:
                raise RuntimeError("Tool failed to release")
            row = move(home)
            if perception:
                pucks = associate(pucks, perception.pucks(see()), item)
            else:
                pucks = detect(see(), PUCKS, ring_center)
            error = math.dist(target, pucks[item])
            note("inspect", row["tick"], puck=item, position=pucks[item], error=error)
            if error < 0.056:
                break
        else:
            raise RuntimeError("Could not verify delivery visually")
    if q != home and post is not None:
        move(home)
    final = step(60)
    if watch:
        note("monitor", final["tick"], samples=watch.samples, rays=watch.readings)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("task")
    parser.add_argument("--load", required=True, type=Path)
    parser.add_argument(
        "--mode", default="watch", choices=("plan", "watch", "full", "direct", "hover")
    )
    args = parser.parse_args()
    program = compile_task(args.task)
    if program[0]["op"] == "sort":
        parser.error("Use belt_policy.py for a conveyor")
    try:
        _, memory = motor.load_calibration(args.load)
    except (ValueError, OSError) as exc:
        parser.error(str(exc))

    def request(**cmd):
        if cmd:
            print(json.dumps(cmd, separators=(",", ":")), flush=True)
        return json.loads(input())

    def note(event, tick, **info):
        print(json.dumps(dict(event=event, tick=tick, **info)), file=sys.stderr, flush=True)

    try:
        run(request, program, memory, note, args.mode)
    except ValueError as exc:
        parser.error(str(exc))
    except RuntimeError as e:
        print(json.dumps(dict(event="stop", reason=str(e))), file=sys.stderr, flush=True)
    print('{"op":"done"}', flush=True)


if __name__ == "__main__":
    main()
