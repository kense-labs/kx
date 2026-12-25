"""Probe frictional support at the source before committing to a transfer.

Only uses gap range, joint sensors, the two fingertip switches and paired
images. A trial and any retries are in the same running physics world.
"""

from math import ceil
from statistics import median

import arrange_control

FINGERS = ("finger1", "finger2")
LEVELS = (4.5, 8.0, 14.0, 22.0)
DEPTH = 0.724
TRIAL = 0.020


def move(call, report, src, dst, fixed=None):
    x, z = src
    u, v = dst
    if (
        any(not (-1.26 < a < 1.26 and -0.17 < b < 0.17) for a, b in (src, dst))
        or abs(u - x) < 0.45
    ):
        raise RuntimeError("invalid_transfer")
    levels = list(LEVELS) if fixed is None else [fixed]
    traction = []
    state = None

    def step(ticks, effort=None, **targets):
        nonlocal state
        cmd = dict(op="step", ticks=ticks, set=targets)
        if effort is not None:
            cmd["effort"] = dict(jaw1=effort, jaw2=effort)
        state = call(cmd)
        return state

    def note(event, **values):
        report(dict(event=event, tick=state["tick"], **values))

    def contact():
        return all(
            state["touch"][k]["contact"] and state["touch"][k]["force"] > 1
            for k in FINGERS
        )

    def sample():
        gaps, reactions = [], []
        for _ in range(12):
            step(2)
            gap = state["rays"]["gap"]["distance"]
            if gap is not None:
                gaps.append(gap)
                reactions.append(state["drives"]["lower"]["force"])
            if len(gaps) == 5:
                break
        return (median(gaps), median(reactions)) if len(gaps) >= 3 else (None, None)

    def release():
        step(142, jaw1=0, jaw2=0)
        if any(t["contact"] for t in state["touch"].values()):
            raise RuntimeError("release_failed")
        step(218, lower=0)

    def ramp(start, end, n, carrying=False):
        for i in range(1, n + 1):
            t = i / n
            step(
                1 if carrying else 5,
                lower=round(start + (end - start) * t * t * (3 - 2 * t), 7),
            )
            if carrying and not contact():
                raise RuntimeError("grip_lost")

    def stop(reason):
        # No horizontal command between the failed trial and withdrawal.
        step(96, lower=DEPTH)
        release()
        note("withdraw", reason=reason)
        raise RuntimeError(reason)

    step(352, x=x + 0.4, z=z, yaw=0)
    gap, tare = sample()
    if gap is None or abs(gap - 0.829) > 0.025:
        raise RuntimeError("missing_piece")
    step(212, lower=DEPTH)
    step(190, levels[0], jaw1=0.115, jaw2=0.115)
    # A shared target far beyond contact lets the opposed motors slide as
    # a pair. Limit each jaw's remaining travel from its own encoder.
    if not contact():
        stop("unconfirmed_grasp")
    hold = {k: round(state["drives"][k]["position"] + .0025, 7) for k in ("jaw1", "jaw2")}
    step(34, **hold)
    for attempt, effort in enumerate(levels, 1):
        if attempt > 1:
            step(46, effort)
        base, _ = sample()
        if not contact() or base is None or abs(base - 0.105) > 0.014:
            stop("unconfirmed_grasp")
        ramp(DEPTH, DEPTH - TRIAL, 10)
        step(48)
        raised, load = sample()
        if not contact() or raised is None:
            stop("unconfirmed_grasp")
        slip = raised - base
        weight = tare - load
        # During sliding this reaction is only a lower bound on weight.
        # Only a settled, supported probe can qualify for horizontal travel.
        stable = abs(slip) < 0.006 and weight > 0.6
        note(
            "probe",
            attempt=attempt,
            effort_n=effort,
            slip_m=slip,
            reaction_n=weight,
            follows=stable,
        )
        if stable:
            break
        if slip > 0.012 and weight > 0:
            traction.append(weight / effort)
        if attempt == len(levels):
            stop("lift_refused")
        # A small support reaction does not exclude a light, slippery
        # part. Try an intermediate force before exceeding the gentle range.
        if levels[attempt] > 10.5 and weight < 6.65:
            if effort >= 10.5:
                stop("lift_refused")
            levels.insert(attempt, 10.5)
        ramp(DEPTH - TRIAL, DEPTH, 10)
        step(45)
    # Reserve headroom for acceleration. A failed trial estimates vertical
    # traction per newton at each jaw. With no sliding observation, use
    # the force that held the load as an upper bound on the force needed.
    reserve = effort
    if fixed is None:
        required = weight / min(traction) if traction else effort
        reserve = max(effort, ceil(4 * 1.30 * required) / 4)
        if reserve > (10.5 if weight < 6.65 else 22.0):
            note("margin", required_n=reserve, reaction_n=weight)
            stop("lift_refused")
    step(44, reserve)
    if not contact():
        stop("unconfirmed_grasp")
    note("commit", effort_n=reserve, weight_n=weight)
    ramp(DEPTH - TRIAL, 0.22, 170, True)
    step(45)
    count = 12 + int(17 * abs(u - x))
    for i in range(1, count + 1):
        if not contact():
            raise RuntimeError("grip_lost")
        t = i / count
        a = t * t * (3 - 2 * t)
        step(12, x=x + 0.4 + a * (u - x), z=z + a * (v - z))
    step(64)
    if not contact():
        raise RuntimeError("grip_lost")
    ramp(0.22, 0.71, 170, True)
    step(65, lower=0.729)
    release()


def execute(call, report, reference, fixed=None, *, restore=False):
    """fixed is only for controlled experiments, never a field in an agent job."""
    arrange_control.execute(
        call,
        report,
        reference,
        restore=restore,
        transfer=lambda request, src, dst: move(request, report, src, dst, fixed),
    )
