"""Independent 120 Hz replay of trial lifts, loaded transfers and source returns.

This gate evaluates simulated contact and motion only. It does not infer the
policy's intent, trust its events, or treat commanded effort as measured load.
"""
from collections import deque
from hashlib import sha256
import json
import math
from pathlib import Path
import subprocess
import tempfile

import arrange_audit as table
from arrange_audit import (
    PARTS, PADS, STATIONS, FINGERS, GRIP, CLEARANCE_M, CENTER_M, IDLE_M,
    MIN_FORCE_N, HOLD, _extent, _opposed, _xz,
)
from landing_audit import _expand

WINDOW = 12
LIGHT_KG = .65
LIGHT_LIMIT_N = 12.
LIMIT_N = 25.
PROBE_MIN_M = .005
PROBE_MAX_M = .030
RETURN_M = .005
DWELL = 6
STILL_M_S = .04


def validate(scene):
    """Use the existing station contract. Derive material limits only from box mass."""
    layout = table.validate(scene)
    links = layout[0]
    for part in PARTS:
        density = links[part].get("density")
        if ("inertial" in links[part] or type(density) not in (float, int)
                or not 0 < density < math.inf):
            raise ValueError("expected free boxes of declared density")
    for index, finger in enumerate(FINGERS, 1):
        drives = [d for d in scene["drives"] if d.get("b") == finger]
        if (len(drives) != 1 or drives[0].get("id") != f"jaw{index}"
                or drives[0]["type"] != "slide" or drives[0].get("passive")
                or type(drives[0].get("effort")) not in (float, int)
                or not 22 <= drives[0]["effort"] < math.inf):
            raise ValueError("expected active jaw1 and jaw2 slides rated for at least 22 N")
    return layout


def _load(body):
    mass = 8 * math.prod(body["half"]) * body["density"]
    light = mass <= LIGHT_KG or math.isclose(mass, LIGHT_KG, rel_tol=1e-12)
    return dict(mass_kg=mass, limit_n=LIGHT_LIMIT_N if light else LIMIT_N,
                peak_force_n=0., max_mean_12_n=0., overload_tick=None,
                by_finger={k: dict(peak_force_n=0., max_mean_12_n=0.) for k in FINGERS})


def _peaks(record, peak, mean):
    record["peak_force_n"] = max(record["peak_force_n"], peak)
    record["max_mean_12_n"] = max(record["max_mean_12_n"], mean)


def _hand(bodies):
    left, right = (bodies[k]["p"] for k in FINGERS)
    return [(a + b) / 2 for a, b in zip(left, right)]


class _Attempt:
    """One uninterrupted grasp. A return to the pad can precede a stronger probe."""

    def __init__(self, part, source, destination, tick, bodies, load):
        self.part = part
        self.start = bodies[part]["p"]
        self.hand = _hand(bodies)
        self.probe = None
        self.dwell = self.ready = 0
        self.carry = False
        self.air = False
        self.row = dict(
            piece=part, source=source, destination=destination, touch_tick=tick,
            grip_tick=None, lift_tick=None, land_tick=None, release_tick=None, withdraw_tick=None,
            air_ticks=0, carry_ticks=0, min_carry_clearance_m=None, landing_speed_m_s=None,
            peak_clearance_m=0., max_lift_m=0., max_lateral_m=0., max_hand_lateral_m=0.,
            mass_kg=load["mass_kg"], limit_n=load["limit_n"], min_force_n=None,
            peak_force_n=0., max_mean_12_n=0., efforts_n=[], probes=[], outcome="incomplete",
        )

    def _probe(self, tick, lift, gap, lateral, still, held, effort, peak, mean, fail):
        row = self.row
        if lift > PROBE_MAX_M or gap > PROBE_MAX_M:
            # A single upward sweep must not pass as a completed test.
            if not self.probe or self.probe["ready_tick"] is None or not self.air:
                fail("unverified_lift")
            if self.probe:
                self.probe["end_tick"] = tick - 1
            self.carry = True
            return
        if lateral > IDLE_M:
            fail("probe_motion")
        if lift >= PROBE_MIN_M and self.probe is None:
            self.probe = dict(start_tick=tick, end_tick=None, returned_tick=None,
                              ready_tick=None, effort_n=effort, max_lift_m=0.,
                              peak_clearance_m=0., max_lateral_m=0., dwell_ticks=0,
                              peak_force_n=0., max_mean_12_n=0.)
            row["probes"].append(self.probe)
            self.dwell = self.ready = 0
        probe = self.probe
        if probe is None:
            return
        _peaks(probe, peak, mean)
        probe["max_lift_m"] = max(probe["max_lift_m"], lift)
        probe["peak_clearance_m"] = max(probe["peak_clearance_m"], gap)
        probe["max_lateral_m"] = max(probe["max_lateral_m"], lateral)
        if not self.air and lift < RETURN_M:
            probe["returned_tick"] = probe["end_tick"] = tick
            if probe["dwell_ticks"] < DWELL:
                fail("brief_probe")
            self.probe = None
            return
        if not held:
            fail("lost_probe")
        stable = held and still and lift >= PROBE_MIN_M
        self.dwell = self.dwell + 1 if stable else 0
        probe["dwell_ticks"] = max(probe["dwell_ticks"], self.dwell)
        if self.air and stable and gap >= PROBE_MIN_M:
            self.ready += 1
            if self.ready >= DWELL and probe["ready_tick"] is None:
                probe["ready_tick"] = tick
        else:
            self.ready = 0

    def observe(self, frame, previous, pads, fingers, effort, forces, mean, layout, fail):
        links, centers, _, _ = layout
        tick, bodies = frame["tick"], frame["bodies"]
        b, row = bodies[self.part], self.row
        source, dest = row["source"], row["destination"]
        pos, half = b["p"], links[self.part]["half"]
        gap = pos[1] - _extent(b, half) - (centers[source][1] - half[1])
        hand = _hand(bodies)
        lift = hand[1] - self.hand[1]
        drift, hand_drift = _xz(pos, self.start), _xz(hand, self.hand)
        row["peak_clearance_m"] = max(row["peak_clearance_m"], gap)
        row["max_lift_m"] = max(row["max_lift_m"], lift)
        row["max_lateral_m"] = max(row["max_lateral_m"], drift)
        row["max_hand_lateral_m"] = max(row["max_hand_lateral_m"], hand_drift)
        _peaks(row, max(forces), mean)
        if fingers and (not row["efforts_n"] or effort != row["efforts_n"][-1]):
            row["efforts_n"].append(effort)
        if pads - {source, dest}:
            fail("occupied_pad")
        near_source = _xz(pos, centers[source]) <= CENTER_M
        near_dest = _xz(pos, centers[dest]) <= CENTER_M
        if source in pads and not near_source:
            fail("dragged")
        both = fingers == GRIP
        opposed = both and _opposed(bodies, self.part, half)
        force = sum(forces)
        if opposed and source in pads and row["grip_tick"] is None:
            row["grip_tick"] = tick
        was_air, self.air = self.air, not pads
        if self.air:
            if row["lift_tick"] is None:
                row["lift_tick"] = tick
            if row["grip_tick"] is None:
                fail("no_supported_grip")
            if not both:
                fail("early_release")
            elif not opposed:
                fail("not_opposed")
            if force <= MIN_FORCE_N:
                fail("weak_grip")
            row["air_ticks"] += 1
            if row["min_force_n"] is None or force < row["min_force_n"]:
                row["min_force_n"] = force
            if not near_source and not near_dest:
                row["carry_ticks"] += 1
                current = row["min_carry_clearance_m"]
                if current is None or gap < current:
                    row["min_carry_clearance_m"] = gap
                if gap < CLEARANCE_M:
                    fail("dragged")
        if was_air and pads and not both:
            fail("early_release")
        if not self.carry:
            still = max(abs(b["v"][1]), *(abs(bodies[k]["v"][1]) for k in FINGERS)) <= STILL_M_S
            self._probe(tick, lift, gap, max(drift, hand_drift), still,
                        opposed and force > MIN_FORCE_N, effort, max(forces), mean, fail)
        if source in pads and self.carry:
            fail("high_return")
        if dest in pads and row["land_tick"] is None:
            row["land_tick"] = tick
            row["landing_speed_m_s"] = math.hypot(*previous[self.part]["v"])
            if not both:
                fail("early_release")
            if not self.carry or not row["carry_ticks"]:
                fail("no_carry")
        if row["land_tick"] is not None and (pads != {dest} or not near_dest):
            fail("unstable_landing")
        if fingers:
            return
        row["release_tick"] = tick
        if pads == {dest} and row["land_tick"] is not None:
            row["outcome"] = "transferred"
        elif pads == {source}:
            row["outcome"] = "returned"
            if (self.carry or row["max_lift_m"] > PROBE_MAX_M
                    or row["peak_clearance_m"] > PROBE_MAX_M):
                fail("high_return")
            if (row["grip_tick"] is None or not row["probes"]
                    or self.probe is not None or abs(lift) > RETURN_M):
                fail("unconfirmed_return")
        else:
            fail("incomplete_transfer")


def _measure(stream, ticks, scene, layout):
    links, centers, initial, targets = layout
    jaws = [next(d for d in scene["drives"] if d.get("b") == k) for k in FINGERS]
    loads = {p: _load(links[p]) for p in PARTS}
    windows = {p: [deque(maxlen=WINDOW) for _ in FINGERS] for p in PARTS}
    occupancy = initial.copy()
    resting = {p: links[p]["pos"] for p in PARTS}
    first, attempts, transfers = {}, [], []
    settled = set()
    active = pending = previous = None
    independent = count = 0
    worst_idle = 0.
    digest = sha256()

    def fail(reason):
        first.setdefault(reason, tick)

    for tick, line in enumerate(stream):
        digest.update(line)
        frame = json.loads(line)
        if not frame.get("ok") or frame.get("tick") != tick or frame.get("hz") != 120:
            raise ValueError("invalid KX guarded replay")
        count += 1
        bodies = frame["bodies"]
        touched = [p for p in PARTS if GRIP.intersection(bodies[p]["contacts"])]
        for name, body in bodies.items():
            if name in STATIONS or name in PARTS:
                continue
            if any(name not in GRIP or obj not in PARTS for obj in body.get("contacts", ())):
                fail("unexpected_contact")
        if len(touched) > 1 or (touched and active and touched[0] != active.part):
            fail("multiple_parts")
        if touched and active is None:
            p = touched[0]
            # After a source return the hand must clear the table before it
            # can undo an earlier transfer. No immediate retry of the same box.
            if pending or (attempts and attempts[-1]["outcome"] == "returned"
                           and attempts[-1]["piece"] == p):
                fail("regrasp")
            if p not in settled:
                fail("unsettled_grip")
            if initial[p] == targets[p]:
                fail("disturbed_fixed")
            vacant = next(k for k in PADS if k not in occupancy.values())
            active = _Attempt(p, occupancy[p], vacant, tick, bodies, loads[p])
            attempts.append(active.row)

        stable = True
        for p in PARTS:
            body = bodies[p]
            pos, contacts = body["p"], body["contacts"]
            pads, fingers = STATIONS.intersection(contacts), GRIP.intersection(contacts)
            if len(pads) > 1 or len(pads) + len(fingers) != len(contacts):
                fail("unexpected_contact")
            # Keep each part's rolling history across releases and retries.
            # A short pulse is averaged with zeroes, never with a shorter divisor.
            force = [frame["touch"][k]["force"] if k in fingers else 0. for k in FINGERS]
            load, mean = loads[p], 0.
            for k, w, value in zip(FINGERS, windows[p], force):
                w.append(value)
                if value:
                    avg = sum(w) / WINDOW
                    mean = max(mean, avg)
                    _peaks(load["by_finger"][k], value, avg)
                    _peaks(load, value, avg)
                    if avg > load["limit_n"] and load["overload_tick"] is None:
                        load["overload_tick"] = tick
                        fail("overload")
            if active and p == active.part:
                effort = max(frame["drives"][j["id"]].get("effort", j["effort"]) for j in jaws)
                active.observe(frame, previous, pads, fingers, effort, force, mean, layout, fail)
                if not fingers:
                    row = active.row
                    if row["outcome"] == "transferred":
                        occupancy[p] = row["destination"]
                        resting[p] = pos
                        transfers.append(row)
                    pending, active = active, None
            else:
                drift = _xz(pos, resting[p])
                worst_idle = max(worst_idle, drift)
                if drift > IDLE_M:
                    fail("idle_motion")
                if pads == {occupancy[p]}:
                    settled.add(p)
                elif pads or p in settled or tick >= 30:
                    fail("idle_support")
            # A clean stop may be at a partially completed permutation.
            # Check each current station, not just the final task targets.
            if (fingers or pads != {occupancy[p]} or math.dist(pos, centers[occupancy[p]]) > CENTER_M
                    or math.hypot(*body["v"]) > STILL_M_S or math.hypot(*body["omega"]) > .1
                    or abs(body["q"][3]) < math.cos(.08 / 2)):
                stable = False

        if pending or tick == ticks:
            span = _xz(*(bodies[k]["p"] for k in FINGERS))
            bottom = min(bodies[k]["p"][1] - _extent(bodies[k], links[k]["half"]) for k in FINGERS)
            highest = max(bodies[p]["p"][1] + _extent(bodies[p], links[p]["half"]) for p in PARTS)
            if pending:
                if pending.row["outcome"] == "returned" and _xz(_hand(bodies), pending.hand) > IDLE_M:
                    fail("return_motion")
                if bottom - highest >= CLEARANCE_M:
                    if span < .26:  # 18 cm part + two 3 cm half-pads + 2 cm of opening
                        fail("closed_withdrawal")
                    pending.row["withdraw_tick"] = tick
                    pending = None
        independent = independent + 1 if stable else 0
        previous = bodies
    if count != ticks + 1:
        raise ValueError("incomplete guarded replay")
    if active:
        fail("unreleased")
    if pending or bottom - highest < CLEARANCE_M:
        fail("not_withdrawn")
    if span < .26:
        fail("closed_jaws")
    if independent < HOLD:
        fail("not_independent")
    return dict(ticks=ticks, frames=count, frames_sha256=digest.hexdigest(), passed=frame["passed"],
                held=frame["goal"]["held"], initial=initial, targets=targets, occupancy=occupancy,
                attempts=attempts, transfers=transfers, loads=loads, independent_ticks=independent,
                max_idle_drift_m=worst_idle, withdraw_m=bottom-highest, finger_span_m=span,
                peak_force_n=max(x["peak_force_n"] for x in loads.values()),
                max_mean_12_n=max(x["max_mean_12_n"] for x in loads.values()), first_violation=first)


def audit(kx, model, actions):
    """Replay a bounded script in a new world. Score physical outcomes, not policy labels."""
    scene = model if isinstance(model, dict) else json.loads(Path(model).read_bytes())
    layout = validate(scene)
    with tempfile.TemporaryDirectory() as tmp:
        model, tape = Path(tmp) / "model.json", Path(tmp) / "actions.jsonl"
        model.write_text(json.dumps(scene, allow_nan=False, separators=(",", ":")))
        ticks = _expand(actions, scene, tape, max_ticks=48000, max_actions=8192)
        cli = [Path(kx).resolve(strict=True), "robot", "run", model, "--script", tape, "--require-held"]
        with subprocess.Popen(cli, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE) as proc:
            result = _measure(proc.stdout, ticks, scene, layout)
            code = proc.wait()
        if code not in (0, 3):
            raise ValueError("KX rejected guarded replay")
    reasons = list(result["first_violation"])
    arranged = result["occupancy"] == result["targets"]
    success = not reasons and arranged and code == 0
    clean_stop = not reasons and not success
    status = "success" if success else "clean_stop" if clean_stop else "violation"
    return dict(result, physical=code == 0, arranged=arranged, success=success, clean_stop=clean_stop,
                status=status, reasons=reasons)
