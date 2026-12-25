"""Recognize an old camera setup and relearn a signed permutation of anonymous controls."""

from base64 import b64decode, b64encode
from hashlib import sha256
import json
import struct

import depth_control as depth
from pose_control import VIEWS

# Each image is a 128 x 96 plane of unsigned millimetres. 65535 means no hit.
PLANE = struct.Struct("<12288H")
PROBE = 0.19


def pack(views):
    def plane(scan):
        values = (65535 if d is None else min(round(d * 1000), 65534) for d in scan["distances"])
        return b64encode(PLANE.pack(*values)).decode("ascii")

    return {v: plane(views[v]) for v in VIEWS if v in views}


def unpack(views):
    def plane(s):
        if type(s) is not str or len(s) != 32768:
            raise ValueError("invalid_depth_memory")
        data = b64decode(s, validate=True)
        if len(data) != PLANE.size:
            raise ValueError("invalid_depth_memory")
        values = PLANE.unpack(data)
        if len(values) - values.count(65535) < 24:
            raise ValueError("empty_depth_memory")
        return dict(distances=[x / 1000 if x != 65535 else None for x in values])

    return {v: plane(s) for v, s in views.items()}


def fingerprint(memory):
    return sha256(
        json.dumps(memory, sort_keys=True, separators=(",", ":"), allow_nan=False).encode()
    ).hexdigest()


def validate(memory):
    if (
        not isinstance(memory, dict)
        or set(memory) != {"v", "home", "axes", "poses"}
        or type(memory["v"]) is not int
        or memory["v"] != 1
    ):
        raise ValueError("invalid_depth_memory")
    axes, poses = memory["axes"], memory["poses"]
    if (
        not isinstance(axes, list)
        or not 3 <= len(axes) <= 8
        or not isinstance(poses, list)
        or not 1 <= len(poses) <= 8
    ):
        raise ValueError("invalid_depth_memory")

    def image(frame, full=True):
        if (
            not isinstance(frame, dict)
            or not set(frame) <= set(VIEWS)
            or len(frame) < (3 if full else 2)
        ):
            raise ValueError("invalid_memory_frame")
        unpack(frame)

    image(memory["home"])
    for pair in axes:
        if not isinstance(pair, list) or len(pair) != 2:
            raise ValueError("invalid_memory_pair")
        for frame in pair:
            image(frame, False)
        if pair[0].keys() != pair[1].keys():
            raise ValueError("invalid_memory_pair")
    for pose in poses:
        if not isinstance(pose, dict) or pose.keys() != {"goal", "motors"}:
            raise ValueError("invalid_memory_pose")
        image(pose["goal"])
        x = pose["motors"]
        if (
            not isinstance(x, list)
            or len(x) != len(axes)
            or any(type(v) not in (int, float) or not -1 <= v <= 1 for v in x)
        ):
            raise ValueError("invalid_memory_motors")
    return memory


def collect(job, events, stream):
    """Read only verified policy inputs and decisions, never physical state or actuator IDs."""
    if any(e["event"] == "fit_motion" and e["historical"] for e in events):
        # A synthesized observation is not an independent physical measurement.
        raise ValueError("missing_motion_samples")
    initial = json.loads(next(stream))
    n = len(initial["controls"])
    # A prior transfer uses a new survey. Otherwise use the original two-sided
    # probes, before the first update. Reject data without a neutral origin.
    home = next(
        (
            e
            for e in events
            if e["event"] in ("start", "survey") and not e["tick"] and not any(e["motors"])
        ),
        None,
    )
    if not home:
        raise ValueError("missing_neutral_observation")
    samples = [home]
    for event in events:
        name = event["event"]
        if name not in ("start", "probe", "survey", "recheck"):
            continue
        # A route can start at home and make its first probes only at
        # the second waypoint. A new neutral start begins a new candidate.
        if name == "start" or (name == "survey" and not any(event["motors"])):
            if len(samples) == 1 + 2 * n:
                break
            samples = [home] if not any(event["motors"]) else []
            continue
        if not samples:
            continue
        # A second observation of the same port supersedes the first pair.
        if (
            len(samples) >= 3
            and len(samples) % 2 == 1
            and name in ("recheck", "survey")
            and event["motors"] == samples[-2]["motors"]
        ):
            del samples[-2:]
        if len(samples) == 1 + 2 * n:
            break
        i = len(samples) - 1
        x = [0.0] * n
        x[i // 2] = (-1 if i % 2 else 1) * PROBE
        if event["motors"] != x:
            samples = []
            continue
        samples.append(event)
    if len(samples) != 1 + 2 * n:
        raise ValueError("missing_motion_samples")
    shots = {e["tick"]: {} for e in samples}
    for raw in stream:
        state = json.loads(raw)
        if state["tick"] > samples[-1]["tick"]:
            break
        if state["tick"] in shots and "scan" in state:
            shot = state["scan"]
            shots[state["tick"]][shot["ray"]] = shot
    frames = [pack(shots[e["tick"]]) for e in samples]
    targets = job["reference"].get("frames", [job["reference"]])
    poses = []
    for i, target in enumerate(targets, 1):
        # Use the last command actually confirmed for this waypoint.
        finish = next(e for e in reversed(events) if e["event"] == "confirm" and e.get("index", 1) == i)
        poses.append(dict(goal=pack(target), motors=finish["motors"]))
    return validate(
        dict(
            v=1, home=frames[0], axes=[frames[i : i + 2] for i in range(1, len(frames), 2)], poses=poses
        )
    )


def residual(a, b):
    """Noisy live vs noisy historical exposure. Compare common surfaces.

    Penalize loss of overlap, allow random dropout, and cap individual edge errors.
    """
    worst = 0
    for v in a:
        left, right = a[v]["distances"], b[v]["distances"]
        errors = [min(0.08, abs(p - q)) for p, q in zip(left, right) if p is not None and q is not None]
        coverage = max(len(left) - left.count(None), len(right) - right.count(None))
        if len(errors) < 24 or len(errors) < 0.78 * coverage:
            return 1.0
        worst = max(worst, sum(sorted(errors, reverse=True)[:256]) / min(len(errors), 256))
    return worst


def match(history, observed):
    """Require a unique old port and polarity for every live port, or abstain."""
    result = []
    for live in observed:
        candidates = []
        for j, pair in enumerate(history, 1):
            for sign, old in ((1, pair), (-1, pair[::-1])):
                loss = max(residual(a, b) for a, b in zip(old, live))
                candidates.append((loss, sign * j))
        index = unique(candidates, result)
        if index is None:
            return None
        result.append(index)
    return result


def unique(candidates, used):
    (best, index), (second, _) = sorted(candidates)[:2]
    if best > 0.011 or second - best < 0.001 or abs(index) in map(abs, used):
        return None
    return index


class Survey:
    """Acquire a live exposure only after the requested number of physics steps."""

    def __init__(self, call, report, channels):
        self.call, self.report, self.channels = call, report, channels
        self.tick = 0
        self.zero = [0.0] * len(channels)

    def control(self, i, sign):
        x = self.zero[:]
        x[i] = PROBE * sign
        return x

    def sample(self, x, wait, event="survey"):
        if wait:
            cmd = dict(op="step", ticks=wait, set=dict(zip(self.channels, x)))
            self.tick = self.call(cmd)["tick"]
        scans = {}
        for v in VIEWS:
            scan = self.call(dict(op="scan", ray=v, width=128, height=96))["scan"]
            if sum(d is not None for d in scan["distances"]) < 24:
                raise ValueError("no_depth")
            self.report(dict(event="look", view=v, tick=self.tick))
            scans[v] = scan
        self.report(dict(event=event, tick=self.tick, motors=x))
        return scans

    def pair(self, i):
        plus, minus = self.control(i, 1), self.control(i, -1)
        a, b = self.sample(plus, 90), self.sample(minus, 90)
        if depth.visible_motion(a, b) < 4:
            port = self.channels[i]
            self.report(dict(event="check_response", tick=self.tick, port=port))
            a, b = self.sample(plus, 225), self.sample(minus, 225)
            changed = depth.visible_motion(a, b)
            self.report(dict(event="response", tick=self.tick, port=port, changed=changed))
            if changed < 4:
                raise ValueError("no_visible_response")
        return a, b

    def remember(self, calibration, home, pairs):
        calibration.origin = home
        for i, (a, b) in enumerate(pairs):
            calibration.remember("probe", self.control(i, 1), a)
            calibration.remember("probe", self.control(i, -1), b)


def survey(call, report, channels, memory, calibration):
    """Test both directions before reusing a previously confirmed command."""
    camera = Survey(call, report, channels)
    report(
        dict(event="experience_check", tick=0, sha256=fingerprint(memory), poses=len(memory["poses"]))
    )

    def reject(reason):
        report(dict(event="discard", tick=camera.tick, reason=reason))
        return [], camera.tick

    if len(channels) != len(memory["axes"]):
        return reject("different_port_count")
    home = camera.sample(camera.zero, 0)
    if residual(unpack(memory["home"]), home) > 0.008:
        return reject("different_home_view")
    observed = [camera.pair(i) for i in range(len(channels))]
    previous = [[unpack(f) for f in pair] for pair in memory["axes"]]
    mapping = match(previous, observed)
    if mapping is None:
        return reject("ambiguous_response")
    camera.remember(calibration, home, observed)
    report(dict(event="remap", tick=camera.tick, mapping=mapping))
    return remap(memory, mapping), camera.tick


def remap(memory, mapping):
    poses = []
    for old in memory["poses"]:
        x = old["motors"]
        poses.append((unpack(old["goal"]), [x[abs(j) - 1] * (1 if j > 0 else -1) for j in mapping]))
    return poses
