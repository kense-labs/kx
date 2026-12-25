"""Induce spatial instructions from anonymous depth, encoder and contact traces."""

import hashlib
import json
import math
import os
from pathlib import Path
import re
import stat

import depth_table
import identify
import sensor_session
import instructions
import panel_policy
import route_policy

REFERENCES = set(instructions.POSITIONS)
OBJECT = {
    "键": "key",
    "按键": "key",
    "按钮": "key",
    "圆片": "puck",
    "目标区": "target",
    "目标": "target",
}
STEP = "一二三四五六七八"
ZH = re.compile(
    r"第([1-8一二三四五六七八])步(?:的)?(按键|按钮|键|圆片|目标区|目标)(?:(选错了|错了)|(?:改成|改为|应该选|换成|选)([^，。！？]+?)的?)[。！]?"
)
EN = re.compile(
    r"step ([1-8]) (key|puck|target) (?:is (wrong)|(?:should be|use) (?:the )?([a-z]+))[.!]?"
)
MAX_SIZE = 256 << 20


def options(positions, name):
    # With two objects, a single example supports both a horizontal and
    # a vertical reference. Keep both until another demonstration separates them.
    return sorted(k for k in REFERENCES if route_policy.identify(positions, k) == name)


def number(x):
    return type(x) in (int, float) and -1e12 < x < 1e12


def read_sensor(raw):
    frame = json.loads(raw, object_pairs_hook=instructions.unique_fields)
    fields = {"v", "hz", "ok", "scene", "tick", "touch", "rays", "drives"}
    if not isinstance(frame, dict) or set(frame) not in (fields, fields | {"scan"}):
        raise ValueError("Expected a sensor record")
    if (
        frame["scene"] != "episode"
        or frame["ok"] is not True
        or type(frame["v"]) is not int
        or frame["v"] != 1
        or type(frame["hz"]) is not int
        or frame["hz"] != 120
    ):
        raise ValueError("Expected an anonymous KX trace")
    touch = frame["touch"]
    rays = frame["rays"]
    if (
        set(touch) != {"tip"}
        or set(touch["tip"]) != {"contact", "force"}
        or type(touch["tip"]["contact"]) is not bool
        or not number(touch["tip"]["force"])
        or set(rays) != {"cam"}
        or set(rays["cam"]) != {"distance"}
    ):
        raise ValueError("Invalid tactile or range sample")
    distance = rays["cam"]["distance"]
    if distance is not None and not (number(distance) and 0 <= distance <= 1001):
        raise ValueError("Invalid range")
    if not isinstance(frame["drives"], dict) or set(frame["drives"]) != {"j0", "j1", "j2"}:
        raise ValueError("Expected anonymous table drives")
    for joint in frame["drives"].values():
        drive = joint["type"]
        measured = {"force", "position"} if drive == "slide" else {"torque", "angle"}
        if (
            drive not in ("slide", "hinge")
            or set(joint) != measured | {"type", "min", "max", "speed", "target"}
            or not all(number(v) for k, v in joint.items() if k != "type")
            or not joint["min"] <= joint["target"] <= joint["max"]
        ):
            raise ValueError("Invalid motor reading")
    if "scan" in frame:
        image = frame["scan"]
        spec = dict(width=128, height=96, ray="cam")
        if isinstance(image, dict) and "crop" in image:
            spec["crop"] = image["crop"]
        if (
            not sensor_session.valid_scan(image, spec)
            or image["fov_y"] != 0.96
            or image["aspect"] != 1.6
        ):
            raise ValueError("Need 128 by 96 depth-only observations")
    return frame


def frames(rows):
    previous = None
    signature = None
    for raw in rows:
        frame = read_sensor(raw)
        tick = frame["tick"]
        if type(tick) is not int or not 0 <= tick <= 24000:
            raise ValueError("Invalid clock")
        drives = frame["drives"]
        shape = {k: (v["type"], v["min"], v["max"]) for k, v in drives.items()}
        at_rest = all(
            d["target"] == 0 and abs(identify.reading(d)) < 0.003 and abs(d["speed"]) < 0.03
            for d in drives.values()
        )
        if previous is None:
            if tick != 0 or "scan" in frame or not at_rest:
                raise ValueError("Expected initial zero state")
            signature = shape
        elif shape != signature:
            raise ValueError("Drive definitions changed")
        elif "scan" in frame:
            if any(frame[k] != previous[k] for k in ("tick", "drives", "touch", "rays")):
                raise ValueError("Scan changed physical observations")
        elif not 0 < tick - previous["tick"] <= 2400:
            raise ValueError("Out-of-order demonstration")
        previous = frame
        yield frame, at_rest


def infer(rows):
    """Extract completed operations without reading a program, control tape or score."""
    rest_since = None
    samples = {}
    model = None
    previous = None
    tick = -1
    alignment = home = pending = down = None
    contacted = False
    initial = []
    current = {}
    steps = []
    evidence = []
    for frame, at_rest in frames(rows):
        tick = frame["tick"]
        if at_rest:
            if rest_since is None:
                rest_since = tick
        else:
            rest_since = None
        joints = frame["drives"]
        # The common stylus drive moves from home to its 230 mm endpoint.
        q = {k: v["target"] for k, v in joints.items()}
        at_home = all(t == 0 for t in q.values())
        taps = [
            k
            for k, d in joints.items()
            if d["type"] == "slide" and {d["min"], d["max"]} in ({0, 0.23}, {-0.23, 0})
        ]
        if len(taps) != 1:
            raise ValueError("Expected one 230 mm stylus")
        tap = taps[0]
        engaged = abs(q[tap]) == 0.23
        planar = {k: v for k, v in sorted(joints.items()) if k != tap}
        pose = tuple(identify.reading(d) for d in planar.values())
        scan = frame.get("scan")
        if scan and "crop" not in scan:
            if at_home:
                home = scan
            alignment = scan
            # Fit an independent kinematic check where the demonstration
            # includes enough full calibration moves. No calibration file is read.
            if not initial and q[tap] == 0:
                if at_home and len(samples) >= 6 and model is None:
                    rms, _, model = identify.fit(planar, list(samples.items()))
                    if rms > 0.015:
                        raise ValueError("Inconsistent demonstration geometry")
                if model is None:
                    try:
                        samples[pose] = depth_table.marker(scan)[:2]
                    except RuntimeError:
                        pass
        if engaged and down is None:
            if (
                pending
                or not home
                or not alignment
                or previous is None
                or previous.get("scan") is not alignment
                or previous["drives"][tap]["target"] != 0
                or any(previous["drives"][k]["target"] != q[k] for k in planar)
            ):
                raise ValueError("Missing before or after view")
            if not initial:
                keys, pucks, targets, _ = depth_table.survey(home)
                current = dict(pucks)
                initial = [keys, pucks, targets]
            point = depth_table.marker(alignment)[:2]
            encoders = [identify.reading(previous["drives"][k]) for k in planar]
            if model and math.dist(panel_policy.predict(planar, model, encoders), point) > 0.045:
                raise ValueError("Tool observation disagrees with calibration motions")
            distances = {name: math.dist(point, p) for name, p in {**keys, **current}.items()}
            matches = [k for k, d in distances.items() if d < 0.065]
            if len(matches) != 1:
                raise ValueError("Tool not aligned with a unique object")
            down = matches[0]
            first = tick
            contacted = False
        contact = frame["touch"]["tip"]
        if not engaged and contact["contact"]:
            raise ValueError("Unexpected contact outside stroke")
        if engaged:
            contacted |= contact["contact"] is True and contact["force"] > 0
        elif down is not None:
            if not contacted or contact["contact"] is not False:
                raise ValueError("Stroke missing contact or release")
            evidence.append(dict(stroke=first, release=tick))
            if down in keys:
                steps.append(dict(op="press", key=options(keys, down)))
            else:
                pending = down
            down = alignment = None
        if pending and at_home and scan is not None and "crop" not in scan:
            new = route_policy.associate(current, depth_table.pucks(scan), pending)
            matches = [id for id, p in targets.items() if math.dist(p, new[pending]) < 0.065]
            if len(matches) != 1 or math.dist(current[pending], new[pending]) < 0.12:
                raise ValueError("Need a distinct, visible delivery")
            steps.append(
                dict(op="push", puck=options(pucks, pending), target=options(targets, matches[0]))
            )
            evidence[-1]["inspect"] = tick
            current = new
            pending = None
        previous = frame
    if (
        not steps
        or len(steps) > instructions.MAX_ACTIONS
        or down
        or pending
        or rest_since is None
        or tick - rest_since < 24
        or "scan" in previous
        or tick < evidence[-1].get("inspect", evidence[-1]["release"]) + 24
    ):
        raise ValueError("Expected a complete, released demonstration ending at rest")
    return steps, evidence


def observe(path):
    path = Path(path)
    if path.is_dir():
        path = path / "observations.jsonl"
    digest = hashlib.sha256()

    def rows(stream):
        for i in range(4098):
            row = stream.readline((1 << 20) + 1)
            if not row:
                return
            if len(row) > 1 << 20 or not row.endswith(b"\n") or i >= 4097:
                raise ValueError("Invalid observation stream size")
            digest.update(row)
            yield row

    fd = os.open(path, os.O_RDONLY | os.O_NONBLOCK)
    with os.fdopen(fd, "rb") as stream:
        meta = os.fstat(stream.fileno())
        if not stat.S_ISREG(meta.st_mode) or not 0 < meta.st_size <= MAX_SIZE:
            raise ValueError("Expected a bounded observation file")
        try:
            steps, evidence = infer(rows(stream))
        except (ArithmeticError, KeyError, TypeError, IndexError, RecursionError) as exc:
            raise ValueError("Invalid teaching observations") from exc
    return steps, dict(observations_sha256=digest.hexdigest(), events=evidence)


def check_name(name):
    if (
        not isinstance(name, str)
        or not 1 <= len(name) <= 128
        or not name.isprintable()
        or name != name.strip()
    ):
        raise ValueError("Use a short, printable instruction name")


def validate(data):
    if (
        set(data) != {"version", "name", "steps", "history"}
        or type(data["version"]) is not int
        or data["version"] != 1
        or not isinstance(data["steps"], list)
        or not 1 <= len(data["steps"]) <= instructions.MAX_ACTIONS
        or not isinstance(data["history"], list)
        or not 1 <= len(data["history"]) <= 64
    ):
        raise ValueError("Invalid lesson")
    check_name(data["name"])
    for step in data["steps"]:
        if not isinstance(step, dict) or step.get("op") not in ("press", "push"):
            raise ValueError("Expected a table operation")
        fields = instructions.FIELDS[step["op"]]
        if set(step) != {"op", *fields}:
            raise ValueError("Invalid lesson fields")
        for field in fields:
            values = step[field]
            if not (
                isinstance(values, list)
                and 1 <= len(values) <= 2
                and all(isinstance(v, str) and v in REFERENCES for v in values)
                and values == sorted(set(values))
            ):
                raise ValueError("Invalid spatial candidates")


def questions(data):
    return [
        dict(step=i, field=k, choices=v)
        for i, row in enumerate(data["steps"], 1)
        for k, v in row.items()
        if k != "op" and len(v) != 1
    ]


def load(path, name):
    raw, data = panel_policy.load_calibration(path)
    validate(data)
    if name != data["name"]:
        raise ValueError("Instruction does not match the lesson name")
    return raw, data


def program(data):
    validate(data)
    if questions(data):
        raise ValueError("Ambiguous lesson. Provide a contrasting demonstration or feedback")
    return instructions.spatial(
        [{k: v if k == "op" else v[0] for k, v in row.items()} for row in data["steps"]]
    )


def correction(text):
    match = ZH.fullmatch(re.sub(r"\s+", "", text))
    if match:
        number, subject, _, choice = match.groups()
        index = int(number) - 1 if number.isdigit() else STEP.index(number)
        field = OBJECT[subject]
        direction = instructions.ZH.get(choice) if choice else None
    else:
        match = EN.fullmatch(" ".join(text.lower().split()))
        if not match:
            raise ValueError(
                "Expected feedback like 第2步目标区改成最近的 or step 2 target is wrong"
            )
        number, field, _, choice = match.groups()
        index, direction = int(number) - 1, instructions.EN.get(choice) if choice else None
    if choice and direction not in REFERENCES:
        raise ValueError("Unknown spatial correction")
    return index, field, direction


def update(name, previous, examples, feedback, attempt=None):
    check_name(name)
    if not examples and not feedback:
        raise ValueError("Provide a demonstration or feedback")
    data = load(previous, name)[1] if previous else dict(version=1, name=name, steps=[], history=[])
    for sample in examples:
        learned, item = observe(sample)
        if not data["steps"]:
            data["steps"] = learned
        elif [s["op"] for s in learned] != [s["op"] for s in data["steps"]]:
            raise ValueError("Different sequence of operations")
        else:
            for step, e in zip(data["steps"], learned):
                for field in instructions.FIELDS[e["op"]]:
                    step[field] = sorted(set(step[field]).intersection(e[field]))
                    if not step[field]:
                        raise ValueError("Conflicting demonstrations")
        data["history"].append(dict(kind="example", **item))
    rejected = observe(attempt) if attempt else None
    used = set()
    used_attempt = False
    for message in feedback:
        index, field, direction = correction(message)
        if (
            index >= len(data["steps"])
            or field not in data["steps"][index]
            or (index, field) in used
        ):
            raise ValueError("Feedback does not identify one unique field")
        used.add((index, field))
        step = data["steps"][index]
        record = dict(
            kind="feedback", message=message, step=index + 1, field=field, previous=step[field]
        )
        if direction:
            step[field] = [direction]
        else:
            if not rejected:
                raise ValueError("A negative correction needs --attempt")
            observed, proof = rejected
            if [s["op"] for s in observed] != [s["op"] for s in data["steps"]]:
                raise ValueError("Different failed sequence")
            wrong = set(observed[index][field])
            # If the teacher changed the desired behaviour, all old options
            # can be wrong. Reopen both references for the other object.
            step[field] = sorted(set(step[field]) - wrong or REFERENCES - wrong)
            record.update(proof)
            used_attempt = True
        data["history"].append(record)
    if attempt and not used_attempt:
        raise ValueError("Use --attempt with a negative correction")
    validate(data)
    return data
