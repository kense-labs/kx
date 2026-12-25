"""Validate demonstrated depth paths and audit each claimed arrival independently of the policy."""

import hashlib
import math
import subprocess

import robot_agent as agent
import robot_pose as pose
from motion_policy import encode
import depth_control

# Per station: two fitting passes, up to 5 scales of 16 probes + 5 updates,
# one motion check per port, a confirmation and optional memory calibration.
POSE_ACTIONS = depth_control.MAX_ACTIONS
POSE_TICKS = depth_control.MAX_TICKS
MAX_FRAMES = depth_control.MAX_FRAMES
MAX_REFERENCE = MAX_FRAMES << 20
MAX_EXPERIENCE = 3 << 20
MAX_TICKS = POSE_TICKS * MAX_FRAMES
MAX_ACTIONS = POSE_ACTIONS * MAX_FRAMES
MAX_STREAM = 1 << 30


def same_pose(a, b):
    """Does b still lie inside the positional and angular tolerance of a?"""
    dot = sum(x * y for x, y in zip(pose.unit(a["quat"]), pose.unit(b["quat"])))
    return math.dist(a["point"], b["point"]) <= a.get("radius", 0.15) and 2 * math.acos(
        min(1, abs(dot))
    ) <= a.get("angle_tolerance", 0.1)


def validate(reference, scene=None):
    if (
        not isinstance(reference, dict)
        or reference.keys() != {"v", "frames"}
        or type(reference["v"]) is not int
        or reference["v"] != 1
        or not isinstance(reference["frames"], list)
        or not 2 <= len(reference["frames"]) <= MAX_FRAMES
    ):
        raise ValueError("invalid_path_reference")
    for frame in reference["frames"]:
        pose.validate(frame, depth_only=True)
        if any(sum(d is not None for d in s["distances"]) < 24 for s in frame.values()):
            raise ValueError("empty_depth_reference")
    if any(a == b for a, b in zip(reference["frames"], reference["frames"][1:])):
        raise ValueError("identical_adjacent_views")
    if scene is not None:
        goals = [*scene.get("checkpoints", []), scene["goal"]]
        if (
            len(goals) != len(reference["frames"])
            or "score" in scene
            or any(
                g["link"] != goals[0]["link"] or "quat" not in g or g.get("hold", 12) > 60 for g in goals
            )
        ):
            raise ValueError("path_goals_mismatch")
        if any(same_pose(a, b) for a, b in zip(goals, goals[1:])):
            raise ValueError("indistinct_waypoints")
    return reference


def plan(actions, arrivals):
    """Split only the settling tail of each confirmation. Preserve every motor write."""
    steps = []
    times = {}
    tick = 0
    i = 0
    for data in actions:
        original = agent.decode(data, "step")
        if original["op"] != "step":
            continue
        tick += original["ticks"]
        if i >= len(arrivals) or tick != arrivals[i]:
            steps.append(original)
            continue
        if original["ticks"] < 60:
            raise ValueError("short_confirmation")
        steps.append(dict(original, ticks=original["ticks"] - 59))
        steps.extend(dict(op="step", ticks=1) for _ in range(59))
        times[i] = len(steps)
        steps.extend(pose.scan(v, depth_only=True) for v in pose.VIEWS)
        i += 1
    if i != len(arrivals):
        raise ValueError("invalid_arrivals")
    return steps, times


def measure(scene, index, frames, reference):
    """The regular checkpoint counter can latch early. Require all final 60 ticks here too."""
    from depth_control import compare
    from depth_evidence import conflicts

    final = index == len(scene["checkpoints"])
    condition = scene["goal"] if final else scene["checkpoints"][index]
    end = frames[59]
    body = end["bodies"][condition["link"]]
    if final:
        target = end["goal"]
        held = min(60, target["held"])
    else:
        target = end["checkpoints"][index]
        held = 0
        for state in reversed(frames[:60]):
            if not state["checkpoints"][index]["satisfied"]:
                break
            held += 1
    # Overlapping tolerances must not let one stationary pose unlock a whole route.
    departed = index == 0 or not end["checkpoints"][index - 1]["satisfied"]
    result = dict(
        index=index + 1,
        departed=departed,
        tick=end["tick"],
        distance=math.dist(body["p"], condition["point"]),
        angle_error=target["angle_error"],
        held=held,
        completed_at=target["completed_at"],
        physical=departed and held == 60 and target["completed_at"] >= 0,
        matched=True,
        views={},
    )
    for v, state in zip(pose.VIEWS, frames[60:]):
        scan = state["scan"]
        if scan["ray"] != v or state["tick"] != end["tick"]:
            raise ValueError("invalid_audit_exposure")
        n, matched, error = compare(reference[v], scan)
        result["views"][v] = dict(expected=n, matched=matched, error=error)
        result["matched"] &= n >= 24 and matched >= 0.85 * n and 0 <= error <= 0.008
    result["matched"] &= not conflicts(reference, {s["scan"]["ray"]: s["scan"] for s in frames[60:]})
    return result


def audit(row, folder, kx, scene, job, events):
    reference = job["reference"]
    validate(reference, scene)
    visits = [e for e in events if e["event"] == "arrived"]
    times = [e["tick"] for e in visits]
    if len(visits) > len(reference["frames"]) or [e["index"] for e in visits] != list(
        range(1, len(visits) + 1)
    ):
        raise ValueError("invalid_arrival_order")
    row.update(
        arrivals=[],
        reference_sha256=hashlib.sha256((folder / "reference.json").read_bytes()).hexdigest(),
        route=[e["choice"] for e in events if e["event"] == "waypoint"],
        path_length=len(reference["frames"]),
    )
    if visits:
        with (folder / "actions.jsonl").open("rb") as f:
            steps, positions = plan(f, times)
        # Only a bounded set of inspections is required; the original rollout
        # with every sensor request has already been replayed independently.
        payload = "".join(encode(s) + "\n" for s in steps).encode()
        result = subprocess.run(
            [kx, "robot", "run", folder / "model.json"],
            input=payload,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            timeout=90,
        )
        lines = result.stdout.splitlines()
        if result.returncode or len(lines) != len(steps) + 1:
            raise ValueError("path_audit_failed")
        for index, pos in positions.items():
            states = [agent.decode(s, "frame") for s in lines[pos - 59 : pos + 4]]
            point = measure(scene, index, states, reference["frames"][index])
            if point["tick"] != times[index]:
                raise ValueError("wrong_arrival_tick")
            row["arrivals"].append(point)
    if not row["stop"]:
        if (
            len(visits) != row["path_length"]
            or times[-1] != row["ticks"]
            or not all(r["physical"] for r in row["arrivals"])
        ):
            row.update(success=False, error="path_hold_mismatch")
        elif not all(r["matched"] for r in row["arrivals"]):
            row.update(success=False, error="path_reference_mismatch")
