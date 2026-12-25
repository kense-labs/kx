"""Replay physical commands at 120 Hz and audit a two-finger handoff to a static tray.

No policy events or state estimates are used. Times are KX end-of-step ticks.
Speeds at first contact use the immediately preceding frame, not the already
decelerated body after contact. An absent measurement is None, never a false zero.
"""

from collections import deque
import json
import math
from pathlib import Path
from statistics import median
import subprocess
import tempfile


FINGERS = ("finger1", "finger2")
GRIP = set(FINGERS)
SOURCE = {"plate", "stop"}
WITHDRAW_M = .05


def _lines(source):
    if isinstance(source, (str, Path)):
        with Path(source).open("rb") as stream:
            for line in stream:
                if len(line.rstrip(b"\r\n")) > 16384:
                    raise ValueError("oversized action")
                yield json.loads(line)
    else:
        yield from source


def _scan(cmd, rays):
    # Scans do not affect dynamics. Check them, but don't expand thousands of
    # unneeded depth images into the physics subprocess's output.
    w, h = cmd.get("width"), cmd.get("height")
    if (cmd.keys() - {"op", "ray", "width", "height", "rgb", "crop"}
            or cmd.get("ray") not in rays or type(cmd.get("rgb", False)) is not bool
            or type(w) is not int or not 1 <= w <= 128 or type(h) is not int or not 1 <= h <= 96):
        raise ValueError("invalid scan")
    rect = cmd.get("crop", [0, 0, w, h])
    if not isinstance(rect, list) or len(rect) != 4 or any(type(i) is not int for i in rect):
        raise ValueError("invalid crop")
    x, y, a, b = rect
    if not (0 <= x < x + a <= w and 0 <= y < y + b <= h):
        raise ValueError("invalid crop")


def _expand(actions, scene, path, *, max_ticks=24000, max_actions=4096):
    ticks = 0
    rays = {r["id"] for r in scene.get("rays", [])}
    with path.open("w") as out:
        for count, cmd in enumerate(_lines(actions), 1):
            if count > max_actions or not isinstance(cmd, dict):
                raise ValueError("invalid or excessive actions")
            if cmd.get("op") == "scan":
                _scan(cmd, rays)
                continue
            n = cmd.get("ticks")
            if cmd.get("op") != "step" or type(n) is not int or not 1 <= n <= 2400:
                raise ValueError("expected a bounded step or scan")
            ticks += n
            if ticks > max_ticks:
                raise ValueError("too many physics steps")
            # Apply each change exactly once, preserving the motor delay line,
            # effort caps, and warm starts during the rest of the step.
            line = json.dumps(dict(cmd, ticks=1), separators=(",", ":"), allow_nan=False)
            if len(line) > 16384:
                raise ValueError("oversized action")
            out.write(line + "\n")
            out.write('{"op":"step","ticks":1}\n' * (n - 1))
    return ticks


def _axes(q):
    """World directions of the local box axes in KX xyzw convention."""
    x, y, z, w = q
    return ((1-2*(y*y+z*z), 2*(x*y+z*w), 2*(x*z-y*w)),
            (2*(x*y-z*w), 1-2*(x*x+z*z), 2*(y*z+x*w)),
            (2*(x*z+y*w), 2*(y*z-x*w), 1-2*(x*x+y*y)))


def _dot(a, b):
    return a[0]*b[0] + a[1]*b[1] + a[2]*b[2]


def _clearance(piece, half, normal, top):
    # Signed distance of the lowest corner to the infinite tray top plane.
    radius = sum(h * abs(_dot(axis, normal)) for h, axis in zip(half, _axes(piece["q"])))
    return _dot(piece["p"], normal) - top - radius


def _parts(scene):
    parts = {b["id"]: b for b in scene["bodies"]}
    if (not (GRIP | {"tray", "piece"}) <= parts.keys()
            or not GRIP <= set(scene.get("tactile", []))
            or any(not parts[k].get("dynamic") for k in (*FINGERS, "piece"))
            or parts["tray"].get("dynamic") or scene.get("goal", {}).get("link") != "piece"
            or any("half" not in parts[k] or "shapes" in parts[k] for k in ("piece", "tray"))):
        raise ValueError("expected a free box, two tactile fingers and a static box tray")
    return parts["piece"]["half"], parts["tray"]["half"][1]


def _measure(stream, ticks, geometry, min_force):
    half, thickness = geometry
    report = dict(
        ticks=ticks, frames=ticks+1, pinch_tick=None, lift_tick=None, landing_tick=None,
        first_finger_loss_tick=None, release_tick=None, withdraw_tick=None,
        last_tray_loss_tick=None, free_ticks=0, early_loss_ticks=0, overlap_ticks=0,
        bounce_ticks=0, tray_ticks=0, regrasp_ticks=0, arm_contact_ticks=0,
        unexpected_contact_ticks=0, first_unexpected=None, weak_ticks=0,
        minimum_force_n=None, minimum_by_finger_n=dict.fromkeys(FINGERS),
        zero_force_ticks=dict.fromkeys(FINGERS, 0), impact_vy_m_s=None, impact_normal_m_s=None,
        impact_speed_m_s=None, clearance_m=None, drop_m=None, withdraw_m=None,
        tray_peak_n=None, tray_peak_tick=None, tray_handoff_n=None, tray_final_n=None,
        tray_peak_ratio=None, tray_handoff_ratio=None,
    )
    recent = deque(maxlen=6)
    previous = release_height = finger_heights = None
    count = 0
    for tick, line in enumerate(stream):
        frame = json.loads(line)
        if not frame.get("ok") or frame.get("tick") != tick or frame.get("hz") != 120:
            raise ValueError("invalid KX physics replay")
        count += 1
        bodies = frame["bodies"]
        part = bodies["piece"]
        contacts = set(part["contacts"])
        fingers = GRIP & contacts
        both = fingers == GRIP
        tray = "tray" in contacts
        if tick == 0:
            normal = _axes(bodies["tray"]["q"])[1]
            top = _dot(normal, bodies["tray"]["p"]) + thickness

        # Ignore initial settling on the source bed, including its stop. Once
        # pinched, loss of that support starts continuous monitoring even if
        # the workpiece immediately slips out of one or both fingers.
        if report["pinch_tick"] is None and both and contacts & SOURCE:
            report["pinch_tick"] = tick
        if (report["pinch_tick"] is not None and report["lift_tick"] is None
                and not contacts & SOURCE):
            report["lift_tick"] = tick
        lifted = report["lift_tick"] is not None
        if tray and report["landing_tick"] is None:
            report["landing_tick"] = tick
            if previous is not None:
                v = previous["v"]
                report["impact_vy_m_s"] = v[1]
                report["impact_normal_m_s"] = _dot(v, normal)
                report["impact_speed_m_s"] = math.hypot(*v)
                report["drop_m"] = (0.0 if release_height is None else
                                    max(0.0, release_height - _dot(part["p"], normal)))
        if tray:
            report["tray_ticks"] += 1
            if lifted and both:
                report["overlap_ticks"] += 1
            force = frame["touch"]["tray"]["force"]
            if report["tray_peak_n"] is None or force > report["tray_peak_n"]:
                report.update(tray_peak_n=force, tray_peak_tick=tick)
            recent.append(force)
            if both and report["first_finger_loss_tick"] is None and len(recent) == 6:
                report["tray_handoff_n"] = median(recent)
        elif report["landing_tick"] is not None:
            report["bounce_ticks"] += 1
            report["last_tray_loss_tick"] = tick
            recent.clear()

        if lifted:
            if not both and report["first_finger_loss_tick"] is None:
                report["first_finger_loss_tick"] = tick
            if report["landing_tick"] is None:
                report["free_ticks"] += int(not contacts)
                report["early_loss_ticks"] += int(not both)
                # A lateral acceleration can unload one finger. Require the
                # geometry of both contacts plus sufficient total normal load.
                total = 0.0
                for k in FINGERS:
                    touch = frame["touch"][k]
                    force = touch["force"] if k in fingers and touch["contact"] else 0.0
                    minimum = report["minimum_by_finger_n"][k]
                    if minimum is None or force < minimum:
                        report["minimum_by_finger_n"][k] = force
                    report["zero_force_ticks"][k] += int(force == 0)
                    total += force
                if report["minimum_force_n"] is None or total < report["minimum_force_n"]:
                    report["minimum_force_n"] = total
                report["weak_ticks"] += int(total <= min_force)
            if not fingers and report["release_tick"] is None:
                report["release_tick"] = tick
                report["clearance_m"] = _clearance(previous, half, normal, top)
                release_height = _dot(previous["p"], normal)
                finger_heights = [_dot(bodies[k]["p"], normal) for k in FINGERS]
            if finger_heights is not None:
                report["regrasp_ticks"] += int(bool(fingers))
                rise = min(_dot(bodies[k]["p"], normal) - h for k, h in zip(FINGERS, finger_heights))
                report["withdraw_m"] = rise
                if rise >= WITHDRAW_M and report["withdraw_tick"] is None:
                    report["withdraw_tick"] = tick

        # Check the whole motion, including travel before lifting and after
        # release. Do not rely on optional scene-level avoid_pairs alone.
        unexpected = []
        arm = False
        for link in ("observer", "boom", "palm", *FINGERS):
            for other in bodies.get(link, {}).get("contacts", ()):
                if link in GRIP and other == "piece":
                    continue
                unexpected.append([link, other])
                arm |= link in ("observer", "boom")
        for other in sorted(contacts - GRIP - {"tray"}):
            if lifted or other not in SOURCE:
                unexpected.append(["piece", other])
        report["arm_contact_ticks"] += int(arm)
        if unexpected:
            report["unexpected_contact_ticks"] += 1
            if report["first_unexpected"] is None:
                report["first_unexpected"] = dict(tick=tick, pair=unexpected[0])
        previous = part
    if count != ticks + 1:
        raise ValueError("incomplete KX replay")
    report["held"] = frame["goal"]["held"]
    report["passed"] = frame["passed"]
    report["on_tray"] = contacts == {"tray"}
    if len(recent) == 6 and report["on_tray"]:
        final = report["tray_final_n"] = median(recent)
        if final > 0:
            report["tray_peak_ratio"] = report["tray_peak_n"] / final
            if report["tray_handoff_n"] is not None:
                report["tray_handoff_ratio"] = report["tray_handoff_n"] / final
    return report


def audit(kx, model, actions, *, speed_limit=.10, min_force=2.0):
    """Return path-independent JSON data. Incomplete rolls fail without inventing measurements.

    model is a scene dict or a JSON path. actions is a sequence or a JSONL
    path. Only the explicit kx argument selects an executable. Input scripts
    are bounded before launch and never provide paths to KX.
    """
    if any(type(v) not in (float, int) or not math.isfinite(v) or v < 0
           for v in (speed_limit, min_force)):
        raise ValueError("invalid physical limit")
    scene = model if isinstance(model, dict) else json.loads(Path(model).read_bytes())
    geometry = _parts(scene)
    # Only the private replay receives this additional read-only load channel.
    # Its total normal load includes every contact on the tray. Compare the
    # last six simultaneous finger/tray samples with the last six tray ticks.
    # These diagnostics do not affect the grade.
    if "tray" not in scene["tactile"]:
        scene = dict(scene, tactile=[*scene["tactile"], "tray"])
    with tempfile.TemporaryDirectory() as temp:
        root = Path(temp)
        local, tape = root / "model.json", root / "expanded.jsonl"
        local.write_text(json.dumps(scene, allow_nan=False, separators=(",", ":")))
        ticks = _expand(actions, scene, tape)
        cli = [Path(kx).resolve(strict=True), "robot", "run", local, "--script", tape, "--require-held"]
        with subprocess.Popen(cli, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE) as proc:
            result = _measure(proc.stdout, ticks, geometry, min_force)
            code = proc.wait()
        if code not in (0, 3):
            raise ValueError("KX rejected landing replay")

    checks = {
        "no_lift": result["lift_tick"] is None,
        "no_landing": result["landing_tick"] is None,
        "no_release": result["release_tick"] is None,
        "no_overlap": (not result["overlap_ticks"]
                       or (result["first_finger_loss_tick"] is not None
                           and result["first_finger_loss_tick"] <= result["landing_tick"])),
        "early_loss": result["early_loss_ticks"] > 0,
        "weak_grip": result["weak_ticks"] > 0,
        "too_fast": result["impact_speed_m_s"] is not None and result["impact_speed_m_s"] > speed_limit,
        "bounce": result["bounce_ticks"] > 0,
        "regrasp": result["regrasp_ticks"] > 0,
        "unexpected_contact": result["unexpected_contact_ticks"] > 0,
        "not_withdrawn": result["withdraw_m"] is None or result["withdraw_m"] < WITHDRAW_M,
        "not_on_tray": not result["on_tray"],
    }
    reasons = [reason for reason, failed in checks.items() if failed]
    gentle = not reasons
    if code:
        reasons.append("native_goal")
    return dict(result, speed_limit_m_s=speed_limit, min_force_n=min_force, physical=code == 0,
                gentle=gentle, success=gentle and code == 0, reasons=reasons)


def grade(row, kx, folder):
    """Apply the extra gate to gentle sessions only. Never promote an existing failure."""
    if row.get("method") == "gentle":
        root = Path(folder)
        row["landing"] = audit(kx, root / "model.json", root / "actions.jsonl")
        if row["success"] and not row["landing"]["success"]:
            row.update(success=False, error="landing_failed")
    return row
