"""Independent 120 Hz physical replay of a pin driving a passive ring fixture."""

from collections import deque
from hashlib import sha256
import json
import math
from pathlib import Path
import subprocess
import tempfile

from landing_audit import _axes, _dot, _expand

MEAN_FORCE_LIMIT_N = 16.0
MIN_PROGRESS = .20
CLEARANCE_M = .04
RADIAL_TOLERANCE_M = .004


def _geometry(scene):
    """Check a complete 16-sided fixture before measuring its inscribed bore."""
    bodies = {b["id"]: b for b in scene["bodies"]}
    pin, ring = bodies["tool"], bodies["handle"]
    if (not pin.get("dynamic") or not ring.get("dynamic") or "shapes" in pin
            or not math.isclose(pin["height"], .40, abs_tol=1e-6)
            or not math.isclose(pin["radius"], .056, abs_tol=1e-6)
            or len(ring["shapes"]) != 16 or scene["goal"]["link"] != "handle"):
        raise ValueError("expected a cylindrical tool and a movable ring")
    guide = [d for d in scene["drives"] if "handle" in (d.get("a"), d.get("b"))]
    if (len(guide) != 1 or guide[0]["type"] not in ("slide", "hinge")
            or not guide[0].get("passive") or guide[0].get("effort") != 0
            or bodies[guide[0]["a"]].get("dynamic")
            or any(e["link"] == "handle" for e in scene.get("impulses", []))):
        raise ValueError("expected a passive guide fixed to the frame")
    sizes, angles = [], []
    for box in ring["shapes"]:
        x, y, z = box["pos"]
        r = math.hypot(x, z)
        q = box.get("quat", (0, 0, 0, 1))
        if (not math.isclose(r, .15, abs_tol=1e-6) or not math.isclose(y, 0, abs_tol=1e-6)
                or not math.dist(box["half"], (.03, .07, .03)) <= 1e-6
                or not math.isclose(math.hypot(*q), 1, abs_tol=1e-6)):
            raise ValueError("invalid rim")
        axes = _axes(q)
        extent = sum(abs(x*u + z*w) * h for (u, _, w), h in zip(axes, box["half"])) / r
        # Each square must have a face normal to the radius, not a corner.
        # This accepts equivalent quaternion signs and quarter turns.
        if (math.hypot(axes[1][0], axes[1][2]) > 1e-6
                or not math.isclose(extent, .03, abs_tol=1e-6)):
            raise ValueError("invalid rim orientation")
        sizes.append(r - extent)
        angles.append(math.atan2(x, z))
    # Count alone cannot rule out a missing sector replaced by a duplicate.
    # Check every seam, including the one across the angle discontinuity.
    angles.sort()
    angles.append(angles[0] + math.tau)
    if any(not math.isclose(b-a, math.tau/16, abs_tol=1e-5) for a, b in zip(angles, angles[1:])):
        raise ValueError("open or irregular rim")
    height = max(b["half"][1] - b["pos"][1] for b in ring["shapes"])
    if min(sizes) <= pin["radius"] or height <= .01:
        raise ValueError("no usable aperture")
    return pin["height"] / 2, pin["radius"], height, min(sizes)


def validate(scene):
    """Validate the physical fixture identically at admission and at replay."""
    try:
        return _geometry(scene)
    except (AttributeError, KeyError, TypeError, OverflowError) as exc:
        raise ValueError("invalid fixture geometry") from exc


def _insertion(tool, ring, geometry):
    # Work in the handle's instantaneous plane. The round cap can tilt with
    # joint compliance. Use its lowest edge for entry, highest for clearance.
    half, radius, thickness, bore = geometry
    up = _axes(ring["q"])[1]
    axis = _axes(tool["q"])[1]
    delta = [x + half*d - y for x, y, d in zip(tool["p"], ring["p"], axis)]
    height = _dot(delta, up)
    side = math.sqrt(max(0, _dot(delta, delta) - height * height))
    edge = radius * math.sqrt(max(0, 1 - _dot(up, axis)**2))
    # A 16-sided hole has about 1.3 mm more clearance between adjacent
    # facets. Leave another small margin for compliance and contact slop.
    inside = side + radius <= bore + RADIAL_TOLERANCE_M
    raised = height - edge >= -.01
    return raised, inside, side, -thickness - height - edge


def _observe(stream, ticks, geometry):
    """Use only native physical state. A contact log or controller report is not evidence."""
    result = dict(
        frames=ticks+1, ticks=ticks, insert_tick=None, first_contact_tick=None,
        last_contact_tick=None, goal_tick=None, withdraw_tick=None, independent_ticks=0,
        insert_offset_m=None, first_unexpected=None, unexpected_contact_ticks=0, outside_contact_ticks=0,
        shallow_contact_ticks=0, contact_ticks=0, loaded_ticks=0, contact_starts=0,
        peak_force_n=0., peak_force_tick=None, max_mean_12_n=0., max_mean_24_n=0.,
        path_m=0., contact_path_m=0., contact_progress_m=0., precontact_motion_m=0.,
        preinsert_motion_m=0., force_limit_n=MEAN_FORCE_LIMIT_N, min_progress=MIN_PROGRESS,
        overload_tick=None, max_mean_24_tick=None,
        max_contact_offset_m=0., max_offset_tick=None, distance_at_last_contact_m=None,
        max_allowed_offset_m=geometry[3] - geometry[1] + RADIAL_TOLERANCE_M,
        distance_at_withdrawal_m=None, max_drift_after_withdrawal_m=0.,
        early_exit_ticks=0, reentry_ticks=0, post_withdrawal_loss_ticks=0,
    )
    previous = withdrawn = None
    prev_distance = 0.0
    before = False
    digest = sha256()
    windows = (deque(maxlen=12), deque(maxlen=24))
    frames = 0
    for t, raw in enumerate(stream):
        digest.update(raw)
        f = json.loads(raw)
        if not f.get("ok") or f.get("tick") != t or f.get("hz") != 120:
            raise ValueError("invalid KX fixture replay")
        frames += 1
        bodies = f["bodies"]
        tool, ring = bodies["tool"], bodies["handle"]
        raised, inside, offset, clearance = _insertion(tool, ring, geometry)
        pos = ring["p"]
        goal = f["goal"]
        distance = math.dist(pos, goal["point"])
        near = distance <= goal["radius"]
        if t == 0:
            origin = pos
            result.update(initial_distance_m=distance, initial_clearance_m=clearance)
        if near and result["goal_tick"] is None:
            result["goal_tick"] = t

        # Native pairs are symmetric. Check every dynamic link, including a
        # carriage hitting the frame and a rim touched by a different link.
        touching = "handle" in tool["contacts"] and "tool" in ring["contacts"]
        unexpected = next(
            ([name, other] for name, body in bodies.items()
             for other in body.get("contacts", ()) if {name, other} != {"tool", "handle"}), None)
        if unexpected:
            result["unexpected_contact_ticks"] += 1
            if result["first_unexpected"] is None:
                result["first_unexpected"] = dict(tick=t, pair=unexpected)
        if result["insert_tick"] is None:
            result["preinsert_motion_m"] = max(result["preinsert_motion_m"], math.dist(origin, pos))
            if raised and inside:
                result["insert_tick"] = t
                result["insert_offset_m"] = offset
        if result["first_contact_tick"] is None:
            # The first impulse can already have moved the handle by the
            # end of this tick. Compare the preceding frame to the origin.
            prior = previous if touching and previous is not None else pos
            result["precontact_motion_m"] = max(result["precontact_motion_m"], math.dist(origin, prior))
        force = f["touch"]["tool"]["force"] if touching else 0.
        if touching:
            if result["first_contact_tick"] is None:
                result["first_contact_tick"] = t
            result["last_contact_tick"] = t
            result["contact_ticks"] += 1
            result["loaded_ticks"] += int(force > 0)
            result["contact_starts"] += int(not before)
            result["distance_at_last_contact_m"] = distance
            result["outside_contact_ticks"] += int(not inside)
            result["shallow_contact_ticks"] += int(not raised)
            if offset > result["max_contact_offset_m"]:
                result.update(max_contact_offset_m=offset, max_offset_tick=t)
        if force > result["peak_force_n"]:
            result.update(peak_force_n=force, peak_force_tick=t)
        for window in windows:
            window.append(force)
            key = f"max_mean_{window.maxlen}_n"
            mean = sum(window) / window.maxlen
            if mean > result[key]:
                result[key] = mean
                if window.maxlen == 24:
                    result["max_mean_24_tick"] = t
                    if mean > MEAN_FORCE_LIMIT_N and result["overload_tick"] is None:
                        result["overload_tick"] = t
        if previous is not None:
            travel = math.dist(pos, previous)
            result["path_m"] += travel
            if touching:
                result["contact_path_m"] += travel
                result["contact_progress_m"] += prev_distance - distance
        if result["first_contact_tick"] is not None:
            if withdrawn is None and clearance >= CLEARANCE_M:
                withdrawn = pos
                result.update(withdraw_tick=t, distance_at_withdrawal_m=distance)
            if withdrawn is None:
                if not raised and not near:
                    result["early_exit_ticks"] += 1
            else:
                result["reentry_ticks"] += int(clearance < 0 or touching)
                result["post_withdrawal_loss_ticks"] += int(not near)
                result["max_drift_after_withdrawal_m"] = max(
                    result["max_drift_after_withdrawal_m"], math.dist(withdrawn, pos))
            if (clearance >= CLEARANCE_M and not touching and near and not ring["contacts"]
                    and math.hypot(*ring["v"]) <= goal["max_speed"]):
                result["independent_ticks"] += 1
            else:
                result["independent_ticks"] = 0
        previous, prev_distance, before = pos, distance, touching
    if frames != ticks + 1:
        raise ValueError("incomplete fixture replay")
    result.update(frames_sha256=digest.hexdigest(), final_distance_m=distance, final_clearance_m=clearance,
                  radius_m=goal["radius"], held=goal["held"], hold=goal["hold"],
                  required_independent_ticks=max(60, goal["hold"]))
    needed = result["initial_distance_m"] - result["radius_m"]
    result["contact_progress_ratio"] = result["contact_progress_m"] / needed if needed > 0 else 0.
    return result


def audit(kx, model, actions):
    """Accept model/action paths or a model dictionary and a sequence of commands."""
    scene = model if isinstance(model, dict) else json.loads(Path(model).read_bytes())
    geometry = validate(scene)
    if "tool" not in scene.get("tactile", []):
        scene = dict(scene, tactile=[*scene.get("tactile", []), "tool"])
    with tempfile.TemporaryDirectory() as tmp:
        local, tape = Path(tmp) / "scene.json", Path(tmp) / "expanded.jsonl"
        local.write_text(json.dumps(scene, allow_nan=False, separators=(",", ":")))
        ticks = _expand(actions, scene, tape)
        cli = [Path(kx).resolve(strict=True), "robot", "run", local, "--script", tape, "--require-held"]
        with subprocess.Popen(cli, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE) as proc:
            report = _observe(proc.stdout, ticks, geometry)
            code = proc.wait()
        if code not in (0, 3):
            raise ValueError("KX rejected fixture replay")

    checks = {
        "not_below": report["initial_clearance_m"] < CLEARANCE_M,
        "no_insertion": report["insert_tick"] is None,
        "no_contact": not report["loaded_ticks"],
        "outside_contact": report["outside_contact_ticks"] > 0,
        "shallow_contact": report["shallow_contact_ticks"] > 0,
        "unexpected_contact": report["unexpected_contact_ticks"] > 0,
        # A short impulse may already have ended between two sampled frames.
        # Reject drift before insertion and require substantial measured travel
        # during actual contact. Coasting alone cannot earn the transfer.
        "preinsert_motion": report["preinsert_motion_m"] > .01,
        "insufficient_push": report["contact_progress_ratio"] < MIN_PROGRESS,
        "overload": report["overload_tick"] is not None,
        "no_transfer": report["goal_tick"] is None,
        "early_exit": report["early_exit_ticks"] > 0 or report["post_withdrawal_loss_ticks"] > 0,
        "not_withdrawn": report["withdraw_tick"] is None,
        "reentry": report["reentry_ticks"] > 0,
        "not_independent": report["independent_ticks"] < report["required_independent_ticks"],
    }
    reasons = [name for name, failed in checks.items() if failed]
    guided = not reasons
    if code:
        reasons.append("native_goal")
    return dict(report, physical=code == 0, guided=guided, success=guided and code == 0, reasons=reasons)


def grade(row, kx, folder):
    """Gate only the guide method. A previous failure cannot be promoted by replay."""
    if row.get("method") == "guide":
        root = Path(folder)
        row["fixture"] = audit(kx, root / "model.json", root / "actions.jsonl")
        if row["success"] and not row["fixture"]["success"]:
            row.update(success=False, error="fixture_failed")
    return row
