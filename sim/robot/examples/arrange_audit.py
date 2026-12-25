"""Independent 120 Hz audit for four freely grasped parts and five static pads.

A transfer is identified by contact, not by a plan. At first touch there is
one empty pad. Only releasing onto that pad updates the occupancy map.
"""
from hashlib import sha256
import json
import math
from pathlib import Path
import subprocess
import tempfile

from landing_audit import FINGERS, GRIP, _axes, _dot, _expand

PARTS = tuple(f"part{i}" for i in range(4))
PADS = tuple(f"pad{i}" for i in range(5))
STATIONS = set(PADS)
CENTER_M = .04
IDLE_M = .01
CLEARANCE_M = .04
MIN_FORCE_N = 2.
HOLD = 60


def _xz(a, b):
    return math.hypot(a[0] - b[0], a[2] - b[2])


def _extent(body, half):
    return sum(abs(axis[1])*size for axis, size in zip(_axes(body["q"]), half))


def _opposed(bodies, part, half):
    # Two simultaneous contacts could also be a fork supporting the bottom.
    # Require the pad centres to straddle opposite side faces of the free box.
    # Either finger may occupy either side. A common yaw is immaterial.
    box = bodies[part]
    axes = _axes(box["q"])
    offsets = []
    for name in FINGERS:
        finger = bodies[name]
        delta = [a-b for a, b in zip(finger["p"], box["p"])]
        if (abs(_dot(delta, axes[1])) > half[1]
                or abs(_dot(_axes(finger["q"])[1], axes[1])) < .95):
            return False
        offsets.append(delta)
    for i in (0, 2):
        lo, hi = sorted(_dot(v, axes[i]) for v in offsets)
        if lo <= -half[i] and hi >= half[i]:
            return True
    return False


def _layout(scene):
    links = {b["id"]: b for b in scene["bodies"]}
    if (len(links) != len(scene["bodies"]) or scene.get("impulses")
            or not GRIP.issubset(scene.get("tactile", ()))
            or not math.isclose(scene.get("gravity", -9.81), -9.81, abs_tol=.01)
            or any(d["type"] not in ("slide", "hinge", "weld")
                   or d.get("a") in PARTS or d.get("b") in PARTS for d in scene["drives"])):
        raise ValueError("expected unactuated parts and two tactile fingers")
    for name in (*PADS, *PARTS, *FINGERS):
        body = links[name]
        if (body.get("dynamic", False) != (name not in STATIONS)
                or body.get("visual_only") or "surface_velocity" in body
                or "shapes" in body or "half" not in body):
            raise ValueError("expected solid boxes on static pads")
    if any(math.dist(links[k]["half"], [.128, .14, .03]) > 1e-5 for k in FINGERS):
        raise ValueError("invalid finger pads")
    centers, initial, targets = {}, {}, {}
    for pad in PADS:
        body = links[pad]
        x, y, z = body["pos"]
        if (math.dist(body["half"], [.258, .03, .190]) > 1e-5
                or abs(_axes(body.get("quat", [0, 0, 0, 1]))[1][1] - 1) > 1e-6
                or any(_xz(body["pos"], q) < .50 for q in centers.values())):
            raise ValueError("invalid pad geometry")
        centers[pad] = [x, y + body["half"][1] + .1, z]
    if max(q[1] for q in centers.values()) - min(q[1] for q in centers.values()) > 1e-5:
        raise ValueError("pads must be level")
    for part in PARTS:
        body = links[part]
        x, y, z = body["half"]
        pos = body["pos"]
        pad = min(PADS, key=lambda pad: math.dist(centers[pad], pos))
        if (not .09 <= x <= .23 or abs(y-.10) > 1e-5 or abs(z-.09) > 1e-5
                or math.dist(centers[pad], pos) > CENTER_M or pad in initial.values()):
            raise ValueError("invalid initial occupancy")
        initial[part] = pad
    for c in scene["checkpoints"]:
        part, pad = c["link"], c["contact"]
        if isinstance(pad, list) and len(pad) == 1:
            pad = pad[0]
        if (part not in PARTS or part in targets or pad not in STATIONS or pad in targets.values()
                or not c.get("maintain") or not c.get("exclusive")
                or math.dist(centers[pad], c["point"]) > 1e-5 or c["radius"] > CENTER_M
                or c["max_speed"] > .04 or c["max_angular_speed"] > .1
                or "quat" not in c or c["angle_tolerance"] > .08):
            raise ValueError("expected one maintained exclusive destination per part")
        targets[part] = pad
    goal = scene["goal"]
    if (len(targets) != 4 or goal["hold"] < HOLD
            or math.dist(goal["point"], centers[targets[goal["link"]]]) > 1e-5):
        raise ValueError("invalid final hold")
    return links, centers, initial, targets


def validate(scene):
    """Check the physical task independently of colour, drive names and route."""
    try:
        return _layout(scene)
    except (KeyError, TypeError, AttributeError, IndexError, OverflowError) as exc:
        raise ValueError("invalid arrangement model") from exc


def _measure(stream, ticks, layout):
    links, centers, initial, targets = layout
    occupancy = initial.copy()
    resting = {p: links[p]["pos"] for p in PARTS}
    top = centers[PADS[0]][1] - .1
    settled = set()
    transfers, first = [], {}
    active = previous = None
    independent = count = 0
    worst_idle = 0.
    digest = sha256()

    def fail(reason):
        first.setdefault(reason, tick)

    for tick, line in enumerate(stream):
        digest.update(line)
        frame = json.loads(line)
        if not frame.get("ok") or frame.get("tick") != tick or frame.get("hz") != 120:
            raise ValueError("invalid KX arrangement replay")
        count += 1
        bodies = frame["bodies"]
        touched = [p for p in PARTS if GRIP.intersection(bodies[p]["contacts"])]
        for name, b in bodies.items():
            if name in STATIONS or name in PARTS:
                continue
            if any(name not in GRIP or obj not in PARTS for obj in b.get("contacts", ())):
                fail("unexpected_contact")
        if len(touched) > 1 or (touched and active and touched[0] != active["piece"]):
            fail("multiple_parts")
        if touched and active is None:
            part = touched[0]
            if initial[part] == targets[part]:
                fail("disturbed_fixed")
            vacant = next((p for p in PADS if p not in occupancy.values()), None)
            if vacant is None:
                raise ValueError("invalid occupancy")
            active = dict(piece=part, source=occupancy[part], destination=vacant,
                          touch_tick=tick, grip_tick=None, lift_tick=None, land_tick=None,
                          release_tick=None, air_ticks=0, carry_ticks=0, peak_clearance_m=0.,
                          min_carry_clearance_m=None, min_force_n=None, landing_speed_m_s=None)
            transfers.append(active)

        all_seated = True
        for part in PARTS:
            body = bodies[part]
            pos, contacts = body["p"], body["contacts"]
            pads = STATIONS.intersection(contacts)
            fingers = GRIP.intersection(contacts)
            if len(pads) > 1 or len(fingers) + len(pads) != len(contacts):
                fail("unexpected_contact")
            if fingers or pads != {targets[part]}:
                all_seated = False
            if not active or part != active["piece"]:
                drift = _xz(pos, resting[part])
                worst_idle = max(worst_idle, drift)
                if drift > IDLE_M:
                    fail("idle_motion")
                # Tick zero has no contact queries. Permit initial settling,
                # then keep the piece on exactly its original support.
                if pads == {occupancy[part]}:
                    settled.add(part)
                elif pads or part in settled or tick >= 30:
                    fail("idle_support")
                continue

            source, dest = active["source"], active["destination"]
            both = fingers == GRIP
            clearance = pos[1] - _extent(body, links[part]["half"]) - top
            near_source = _xz(pos, centers[source]) <= CENTER_M
            near_dest = _xz(pos, centers[dest]) <= CENTER_M
            if pads and not pads.issubset({source, dest}):
                fail("occupied_pad")
            if active["lift_tick"] is None:
                if both and source in pads and active["grip_tick"] is None:
                    active["grip_tick"] = tick
                if source not in pads:
                    active["lift_tick"] = tick
                    if active["grip_tick"] is None or part not in settled:
                        fail("no_supported_grip")
                elif not near_source:
                    fail("dragged")
            if active["lift_tick"] is not None:
                if dest in pads and active["land_tick"] is None:
                    active["land_tick"] = tick
                    active["landing_speed_m_s"] = math.hypot(*previous[part]["v"])
                    if not both:
                        fail("early_release")
                    if not active["carry_ticks"]:
                        fail("no_carry")
                if active["land_tick"] is None:
                    active["air_ticks"] += 1
                    if not both:
                        fail("early_release")
                    elif not _opposed(bodies, part, links[part]["half"]):
                        fail("not_opposed")
                    force = sum(frame["touch"][k]["force"] for k in FINGERS if k in fingers)
                    if active["min_force_n"] is None or force < active["min_force_n"]:
                        active["min_force_n"] = force
                    if force <= MIN_FORCE_N:
                        fail("weak_grip")
                    active["peak_clearance_m"] = max(active["peak_clearance_m"], clearance)
                    if not near_source and not near_dest:
                        active["carry_ticks"] += 1
                        current = active["min_carry_clearance_m"]
                        if current is None or clearance < current:
                            active["min_carry_clearance_m"] = clearance
                        if clearance < CLEARANCE_M:
                            fail("dragged")
                elif dest not in pads or not near_dest:
                    fail("unstable_landing")
            if not fingers:
                active["release_tick"] = tick
                if active["land_tick"] is None or pads != {dest}:
                    fail("incomplete_transfer")
                else:
                    occupancy[part] = dest
                    resting[part] = pos
                active = None

        stable = all_seated and all(c["satisfied"] for c in frame["checkpoints"])
        independent = independent + 1 if stable else 0
        previous = bodies

    if count != ticks + 1:
        raise ValueError("incomplete arrangement replay")
    bottom = min(bodies[k]["p"][1] - _extent(bodies[k], links[k]["half"]) for k in FINGERS)
    highest = max(bodies[p]["p"][1] + _extent(bodies[p], links[p]["half"]) for p in PARTS)
    if active:
        fail("unreleased")
    if occupancy != targets:
        fail("wrong_stations")
    if independent < HOLD:
        fail("not_independent")
    if bottom - highest < CLEARANCE_M:
        fail("not_withdrawn")
    return dict(ticks=ticks, frames=count, frames_sha256=digest.hexdigest(), passed=frame["passed"],
                held=frame["goal"]["held"], initial=initial, targets=targets, occupancy=occupancy,
                transfers=transfers, max_idle_drift_m=worst_idle, withdraw_m=bottom-highest,
                independent_ticks=independent, first_violation=first)


def audit(kx, model, actions):
    """Replay actual physics every tick. No policy messages or recorded poses are used."""
    scene = model if isinstance(model, dict) else json.loads(Path(model).read_bytes())
    layout = validate(scene)
    with tempfile.TemporaryDirectory() as temp:
        local, tape = Path(temp)/"scene.json", Path(temp)/"actions.jsonl"
        local.write_text(json.dumps(scene, allow_nan=False, separators=(",", ":")))
        ticks = _expand(actions, scene, tape)
        cmd = [Path(kx).resolve(strict=True), "robot", "run", local, "--script", tape, "--require-held"]
        with subprocess.Popen(cmd, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE) as proc:
            result = _measure(proc.stdout, ticks, layout)
            code = proc.wait()
        if code not in (0, 3):
            raise ValueError("KX rejected arrangement replay")
    reasons = list(result["first_violation"])
    arranged = not reasons
    if code:
        reasons.append("native_goal")
    return dict(result, physical=code == 0, arranged=arranged, success=arranged and code == 0,
                reasons=reasons)


def grade(row, kx, folder):
    """Append physical evidence without promoting an already failed policy."""
    if row.get("method") == "arrange":
        root = Path(folder)
        row["arrange"] = audit(kx, root / "model.json", root / "actions.jsonl")
        if row["success"] and not row["arrange"]["success"]:
            row.update(success=False, error="arrange_failed")
    return row
