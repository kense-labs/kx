"""Generate a KX sorting table and score a task independently of the current policy."""

import math
import random

import instructions
import panel

DEFAULT = "先按红键，再把蓝色圆片推到绿色目标区，最后按金键"
PUCK_Y = 0.326
KINDS = ("plotter", "polar", "scara")
TABLES = (*KINDS, "skew", "compass")
POSTS = ("fixed", "loose", "bumped", "crossing", "returning")


def puck(name, x, z, rng):
    # Solid base and a 12-sided open rim. No joint joins this body to the tool.
    shapes = [dict(pos=[0, -0.090, 0], radius=0.152, height=0.04)]
    for i in range(12):
        a = math.tau * i / 12
        shapes.append(
            dict(
                pos=[0.126 * math.cos(a), 0, -0.126 * math.sin(a)],
                quat=[0, math.sin(a / 2), 0, math.cos(a / 2)],
                half=[0.024, 0.070, 0.034],
            )
        )
    return dict(
        id=name,
        pos=[x, PUCK_Y + 0.002, z],
        rgb=panel.PALETTE[name],
        dynamic=True,
        friction=rng.uniform(0.26, 0.54),
        density=rng.uniform(75, 130),
        shapes=shapes,
    )


def resolve(name, points):
    if name in points:
        return name
    if name in instructions.POSITIONS:
        axis = int(name in ("nearest", "farthest"))
        compare = max if name in ("nearest", "rightmost") else min
        return compare(points, key=lambda k: points[k][axis])
    raise ValueError("No such item on this table: " + name)


def machine(kind="scara", seed=0, program=None, rig=0, post="fixed"):
    actions = instructions.compile_task(DEFAULT) if program is None else instructions.validate(program)
    if actions[0]["op"] == "sort":
        raise ValueError("Use belt_cell to sort conveyor parts")
    scene = panel.machine(kind, seed, ["red"], rig)
    scene.update(
        name="watch" if post in ("crossing", "returning") else "route",
        eye=[1.60, 3.55, 2.69],
        look=[0, 0.36, 0.22],
    )
    bodies = scene["bodies"] = [
        b
        for b in scene["bodies"]
        if b["id"] not in panel.PALETTE
        and not b["id"].startswith("seat")
        and b["id"] not in ("case", "deck")
    ]
    bodies.extend(
        [
            dict(id="case", pos=[0, 0.085, 0], half=[1.32, 0.085, 0.82], rgb=[31, 47, 67]),
            dict(
                id="deck", pos=[0, 0.193, 0], half=[1.27, 0.023, 0.78], rgb=[93, 114, 131], friction=0.43
            ),
        ]
    )
    rng = random.Random(seed)
    sign = rng.choice([-1, 1])
    lane = rng.choice([-1, 1])

    def coord(x, z):
        return x * sign + rng.uniform(-0.037, 0.037), z * lane + rng.uniform(-0.036, 0.036)

    starts = dict(blue=coord(-0.717, -0.28), violet=coord(-0.515, 0.28))
    targets = dict(green=coord(0.528, -0.28), gold=coord(0.718, 0.28))
    keys = dict(red=coord(-0.954, 0.50), gold=coord(0.954, -0.50))
    for name, (x, z) in keys.items():
        bodies.append(
            dict(id=name, pos=[x, 0.258, z], radius=0.124, height=0.084, rgb=panel.PALETTE[name])
        )
    for name, (x, z) in starts.items():
        bodies.append(puck(name, x, z, rng))
    for name, (x, z) in targets.items():
        rgb = [40, 235, 153] if name == "green" else [255, 218, 87]
        bodies.append(
            dict(
                id="target_" + name,
                pos=[x, 0.197, z],
                radius=0.230,
                height=0.04,
                rgb=rgb,
                visual_only=True,
            )
        )
    bodies.append(
        dict(
            id="post",
            pos=[rng.uniform(-0.072, 0.072), 0.322, lane * rng.uniform(-0.26, -0.135)],
            radius=0.132,
            height=0.212,
            rgb=[252, 104, 42],
        )
    )
    if post in POSTS[1:]:
        # Both worlds start identically. The external impulse comes after
        # the survey. The policy never sees this schedule or the body state.
        post_body = bodies[-1]
        post_body.update(dynamic=True, friction=0.43, density=100)
        post_body["pos"][2] = lane * rng.uniform(0.13, 0.21)
        if post == "bumped":
            scene["impulses"] = [
                dict(tick=84, link="post", impulse=[0, 0, -lane * rng.uniform(1.93, 2.15)])
            ]
    elif post != "fixed":
        raise ValueError("Unknown post type")
    scene["avoid_pairs"] = [["tip", "post"], ["blue", "violet"]] + [
        [a, b] for a in starts for b in (*keys, "post")
    ]
    scene["touch_pairs"] = [["tip", b] for b in (*starts, *keys)]
    items = [*starts, *keys]
    selected = []
    for op in actions:
        if op["op"] == "press":
            selected.append((resolve(op["key"], keys), None))
        else:
            selected.append((resolve(op["puck"], starts), resolve(op["target"], targets)))
    if post in ("crossing", "returning"):
        # Rest on the opposite side of the lane until physical engagement.
        # The delay is measured from contact rather than from reset.
        first = next((item for item, dest in selected if dest is not None), None)
        if not first:
            raise ValueError("A contact-triggered scenario needs a push")
        side = 1 if first == "blue" else -1
        post_body["pos"][2] *= side
        delay = rng.randint(22, 76) if first == "blue" else rng.randint(12, 31)
        impact = -side * lane * rng.uniform(1.93, 2.15)
        cue = dict(after_contact=["tip", first], link="post")
        scene["impulses"] = [dict(cue, delay=delay, impulse=[0, 0, impact])]
        if post == "returning":
            scene["impulses"].append(
                dict(cue, delay=delay + rng.randint(122, 147), impulse=[0, 0, -impact])
            )
    checks = scene["checkpoints"] = []
    positions = dict(starts)
    occupied = {}
    for i, (item, dest) in enumerate(selected):
        avoid = [name for name in items if name != item]
        if dest is None:
            x, z = keys[item]
            checks.extend(
                [
                    dict(
                        id=f"press{i}",
                        link="tip",
                        point=[x, 0.355, z],
                        radius=0.067,
                        max_speed=0.05,
                        hold=6,
                        contact=item,
                        exclusive=True,
                        avoid_contact=avoid,
                    ),
                    dict(
                        id=f"lift{i}",
                        link="tip",
                        point=[x, 0.56, z],
                        radius=0.067,
                        max_speed=0.05,
                        hold=6,
                        avoid_contact=avoid,
                    ),
                ]
            )
        else:
            if dest in occupied.values():
                raise ValueError("Destination already occupied: " + dest)
            occupied[item] = dest
            x, z = positions[item]
            checks.append(
                dict(
                    id=f"engage{i}",
                    link="tip",
                    point=[x, 0.33, z],
                    radius=0.145,
                    max_speed=1.5,
                    hold=1,
                    contact=item,
                    exclusive=True,
                    avoid_contact=avoid,
                )
            )
            x, z = positions[item] = targets[dest]
            checks.append(
                dict(
                    id=f"dock{i}",
                    link=item,
                    point=[x, PUCK_Y, z],
                    radius=0.065,
                    max_speed=0.04,
                    contact="deck",
                    exclusive=True,
                    up=[0, 1, 0],
                    angle_tolerance=0.08,
                    max_angular_speed=0.15,
                    hold=84,
                    maintain=all(a != item for a, _ in selected[i + 1 :]),
                )
            )
    # Contacts outside an item's own operation (including the return
    # home and after the last checkpoint) invalidate the whole episode.
    for name in items:
        allowed = [c["id"] for j, c in enumerate(checks) if selected[j // 2][0] == name]
        pair = ["tip", name]
        if not allowed:
            scene["avoid_pairs"].append(pair)
            continue
        window = {"pair": pair, "except": allowed}
        if name in keys:
            window["max_touches"] = selected.count((name, None))
        scene["avoid_pairs"].append(window)
    scene["goal"] = dict(link="tip", point=[0, 0.56, panel.HOME], radius=0.046, max_speed=0.05, hold=24)
    return scene
