"""Find a global tempo from qualitative feedback on complete performances."""

from rhythm_policy import check_score

DIRECTION = {"整体太快": 1, "整体太慢": -1, "too fast": 1, "too slow": -1}


def grid(base):
    """Keep endpoint timing bands disjoint for all candidates."""
    check_score(base)
    start = base["events"][0]["start"]
    span = max(e["stop"] for e in base["events"]) - start
    unit = max(2 * base["tolerance"] + 1, (span + 255) // 256)
    limit = min(31, span // (8 * unit))
    if not limit:
        raise ValueError("Performance too short for tempo feedback")
    return start, span, unit, limit


def scaled(base, step):
    start, span, unit, limit = grid(base)
    if type(step) is not int or abs(step) > limit:
        raise ValueError("Tempo outside the initial search range")

    def retime(t):
        return start + ((t - start) * (span + step * unit) + span // 2) // span

    # Leave the final rest unchanged. Scale from the original to avoid
    # accumulating rounding error as feedback changes direction.
    notes = [dict(key=e["key"], start=retime(e["start"]), stop=retime(e["stop"])) for e in base["events"]]
    return check_score(dict(events=notes, end=base["end"] + step * unit, tolerance=base["tolerance"]))


def search(base, history):
    if not isinstance(history, list) or len(history) > 6:
        raise ValueError("Invalid tempo history")
    limit = grid(base)[3]
    lo, hi = -limit, limit
    for direction in history:
        mid = (lo + hi) // 2
        if direction == "too fast":
            lo = mid + 1
        elif direction == "too slow":
            hi = mid - 1
        else:
            raise ValueError("Unknown tempo feedback")
        if lo > hi:
            raise ValueError("No remaining tempo fits this feedback")
    step = (lo + hi) // 2
    return scaled(base, step), dict(base=base, history=history, step=step, remaining=hi - lo + 1)
