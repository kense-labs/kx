"""Host-side adapters for rigid pose tasks with fixed depth or RGB-D views."""

from copy import deepcopy
import math
import subprocess

import robot_agent as agent
from motion_policy import encode

VIEWS = ("v0", "v1", "v2")
TASKS = ("pose", "depthpose")


def ports(scene, *, depth_only=False):
    drives = [d for d in scene["drives"] if d["type"] != "weld" and not d.get("passive")]
    if depth_only and (
        any(d.get("passive") for d in scene["drives"])
        or len(set(d["id"] for d in drives)) != len(drives)
    ):
        raise ValueError("invalid_depth_drives")
    if not 3 <= len(drives) <= 8 or any(
        d["type"] not in ("hinge", "slide")
        or d.get("low", 0) != -d.get("high", 0)
        or d.get("high", 0) <= 0
        for d in drives
    ):
        raise ValueError("need_3_to_8_symmetric_servos")
    bodies = {b["id"]: b for b in scene["bodies"]}
    cams = {s["id"]: s["link"] for s in scene.get("rays", [])}
    if not all(c in cams and not bodies[cams[c]].get("dynamic") for c in VIEWS):
        raise ValueError("missing_fixed_views")
    if "quat" not in scene["goal"]:
        raise ValueError("missing_orientation_goal")
    return [[k] for k in sorted(d["id"] for d in drives)]


def scan(name, *, depth_only=False):
    command = dict(op="scan", ray=name, width=128, height=96)
    if not depth_only:
        command["rgb"] = True
    return command


def validate(ref, *, depth_only=False):
    if not isinstance(ref, dict) or ref.keys() != set(VIEWS):
        raise ValueError("invalid_pose_reference")
    for name, s in ref.items():
        if (
            not agent.valid_scan(dict(scan=s), scan(name, depth_only=depth_only))
            or s["fov_y"] != 0.96
            or s["aspect"] != 1.6
        ):
            raise ValueError("invalid_pose_view")
    return ref


def multiply(a, b):
    x, y, z, w = a
    u, v, t, s = b
    return [
        w * u + x * s + y * t - z * v,
        w * v + y * s + z * u - x * t,
        w * t + z * s + x * v - y * u,
        w * s - x * u - y * v - z * t,
    ]


def unit(q):
    n = math.hypot(*q)
    return [x / n for x in q]


def conjugate(q):
    x, y, z, w = q
    return [-x, -y, -z, w]


def reference_world(scene):
    """Move the entire welded tool including its beads, for a tick-zero exposure only."""
    scene = deepcopy(scene)
    goal = scene["goal"]
    group = {goal["link"]}
    while True:
        count = len(group)
        for drive in scene["drives"]:
            if drive["type"] == "weld" and (drive["a"] in group or drive["b"] in group):
                group.update((drive["a"], drive["b"]))
        if count == len(group):
            break
    origin = next(b for b in scene["bodies"] if b["id"] == goal["link"])
    start = origin["pos"]
    identity = [0, 0, 0, 1]
    rotation = multiply(unit(goal["quat"]), conjugate(unit(origin.get("quat", identity))))
    for b in scene["bodies"]:
        if b["id"] in group:
            if not b.get("dynamic"):
                raise ValueError("fixed_reference_tool")
            p = [x - y for x, y in zip(b["pos"], start)] + [0.0]
            offset = multiply(multiply(rotation, p), conjugate(rotation))
            b["pos"] = [a + b for a, b in zip(goal["point"], offset)]
            b["quat"] = unit(multiply(rotation, b.get("quat", identity)))
    return scene


def demo(raw):
    steps = []
    tick = 0
    for line in raw.splitlines():
        step = agent.decode(line, "demonstration")
        n = step.get("ticks")
        if (
            len(line) > 16384
            or step.get("op") != "step"
            or type(n) is not int
            or not 1 <= n <= 2400
            or len(steps) >= 128
            or tick + n > 24000
        ):
            raise ValueError("invalid_demonstration")
        steps.append(step)
        tick += n
    if not steps:
        raise ValueError("empty_demonstration")
    return steps


def capture(kx, scene, tmp, steps=None, *, depth_only=False):
    if depth_only and not steps:
        raise ValueError("depth_reference_required")
    model = tmp / "pose-reference.json"
    model.write_text(encode(scene if steps else reference_world(scene)))
    lines = "".join(
        encode(step) + "\n"
        for step in [*(steps or []), *(scan(name, depth_only=depth_only) for name in VIEWS)]
    ).encode()
    p = subprocess.run(
        [kx, "robot", "run", model, "--sensors-only"], input=lines, capture_output=True, timeout=20
    )
    raw = p.stdout.splitlines()
    if (
        p.returncode
        or len(raw) != 4 + len(steps or [])
        or any(agent.decode(line, "demo").get("ok") is not True for line in raw)
    ):
        raise ValueError("pose_capture_failed")
    views = {k: agent.decode(line, "exposure")["scan"] for k, line in zip(VIEWS, raw[-3:])}
    return validate(views, depth_only=depth_only)


def reference(kx, scene, tmp, source, external=None, *, depth_only=False):
    if source == dict(mode="external"):
        return validate(external, depth_only=depth_only)
    if source == dict(mode="goal"):
        return capture(kx, scene, tmp, depth_only=depth_only)
    if (
        source.keys() != {"mode", "steps"}
        or source["mode"] != "demonstration"
        or not isinstance(source["steps"], list)
    ):
        raise ValueError("invalid_pose_source")
    steps = demo(("\n".join(map(encode, source["steps"]))).encode())
    return capture(kx, scene, tmp, steps, depth_only=depth_only)


def add_grade(summary, goal, events):
    seen = [e["view"] for e in events if e["event"] == "look"]
    summary.update(
        angle_error=goal["angle_error"],
        views=sorted(set(seen)),
        corrections=sum(e["event"] == "adjust" for e in events),
    )

    for e in events:
        if e["event"] == "experience_check":
            summary["experience"] = dict(sha256=e["sha256"], poses=e["poses"])
        if e["event"] == "remap":
            summary["experience"]["mapping"] = e["mapping"]
        if e["event"] == "discard" and "experience" in summary:
            summary["experience"]["discard"] = e["reason"]
        if e["event"] == "fit_motion":
            summary["motion_fit"] = {k: e[k] for k in ("tick", "live", "historical")}
        if e["event"] == "response":
            summary.setdefault("responses", []).append(e)


def check_source(row, source, ep, kx, tmp, scene, reference, *, depth_only=False):
    """Bind provenance and check all supplied exposures, even views skipped by the policy."""
    import hashlib

    row["source"] = source["mode"]
    row["source_sha256"] = hashlib.sha256((ep / "pose-source.json").read_bytes()).hexdigest()
    if row["stop"] or (source["mode"] != "external" and not depth_only):
        return
    # Scans do not advance time. Re-run only steps in a clean simulation,
    # then take three noiseless, independent terminal exposures. No audit
    # image or verdict enters the controller or the live scan accounting.
    steps = []
    for raw in (ep / "actions.jsonl").read_bytes().splitlines():
        action = agent.decode(raw, "step")
        if action["op"] == "step":
            steps.append(action)
    if not steps:
        raise ValueError("missing_pose_actions")
    observed = capture(kx, scene, tmp, steps, depth_only=depth_only)
    if depth_only:
        import depth_control

        from depth_evidence import conflicts

        check = {}
        if source["mode"] == "external":
            row["reference_check"] = check
        for view in VIEWS:
            expected, matched, error = depth_control.compare(reference[view], observed[view])
            if error is not None and not math.isfinite(error):
                error = None
            check[view] = dict(expected=expected, matched=matched, error=error)
            if expected < 24 or matched < 0.85 * expected or error is None or not 0 <= error <= 0.008:
                row.update(success=False, error="reference_mismatch")
        if conflicts(reference, observed):
            row.update(success=False, error="reference_mismatch")
        return
    import pose_vision

    radii = pose_vision.identify(reference)
    coverage = {}
    verified = True
    for view in VIEWS:
        expected = pose_vision.observe(reference[view], radii)
        measured = pose_vision.observe(observed[view], radii)
        shared = expected.keys() & measured.keys()
        error = max((math.dist(expected[c], measured[c]) for c in shared), default=None)
        coverage[view] = dict(expected=len(expected), matched=len(shared), error=error)
        if len(shared) != len(expected) or (error is not None and error > 0.018):
            verified = False
    row["reference_check"] = coverage
    if not verified:
        row.update(success=False, error="reference_mismatch")
