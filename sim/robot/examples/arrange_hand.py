"""Single transfer under the calibrated KX gripper. Accept only observed XZ positions."""


def _step(call, ticks, **targets):
    return call(dict(op="step", ticks=ticks, set=targets))


def park(call):
    """Retract the empty gripper and clear the fixed top view."""
    _step(call, 218, lower=0, jaw1=0, jaw2=0)
    return _step(call, 260, x=0, z=-.59, yaw=0)


def transfer(call, src, dst):
    """Move one part from an observed centre to the sole unoccupied pad."""
    def carry(ticks, **targets):
        state = _step(call, ticks, **targets)
        for finger in ("finger1", "finger2"):
            sample = state["touch"][finger]
            if not sample["contact"] or sample["force"] < 2:
                raise RuntimeError("grip_lost")
        return state

    x, z = src
    u, v = dst
    if any(not (-1.26 < a < 1.26 and -.17 < b < .17) for a,b in (src, dst)) or abs(u-x) < .45:
        raise RuntimeError("invalid_transfer")
    state = _step(call, 352, x=x+.4, z=z, yaw=0)
    for _ in range(7):
        gap = state["rays"]["gap"]["distance"]
        if gap is not None:
            break
        state = _step(call, 1)
    if gap is None or abs(gap-.829) > .025:
        raise RuntimeError("missing_piece")
    _step(call, 212, lower=.724)
    carry(128, jaw1=.108, jaw2=.108)
    carry(194, lower=.22)
    # Smooth the motion of both horizontal drives while carrying a free body.
    count = 12 + int(17 * abs(u-x))
    for i in range(1, count+1):
        t = i / count
        a = t*t*(3-2*t)
        carry(12, x=x+.4+a*(u-x), z=z+a*(v-z))
    carry(70)
    carry(171, lower=.69)
    carry(52, lower=.729)
    released = _step(call, 123, jaw1=0, jaw2=0)
    if any(t["contact"] for t in released["touch"].values()):
        raise RuntimeError("release_failed")
    return _step(call, 212, lower=0)
