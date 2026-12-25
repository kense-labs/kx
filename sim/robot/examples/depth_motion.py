"""Fit motion from anonymous depth responses. Only images and normalized actions enter here."""

import depth_control as depth
import depth_memory as memory


def fit(call, report, channels, history, calibration):
    """Measure one direction when a unique match supplies the opposite observation.

    With no history, or after any ambiguity, acquire every direction from scratch.
    Never mix the two mappings or assume that an untested port is the remaining one.
    """
    n = len(channels)
    survey = memory.Survey(call, report, channels)

    def identify(home):
        if len(history["axes"]) != n:
            return "different_port_count"
        if memory.residual(memory.unpack(history["home"]), home) > 0.008:
            return "different_home_view"
        old = [[memory.unpack(frame) for frame in pair] for pair in history["axes"]]
        matched, pairs = [], []
        for i in range(n):
            live = survey.sample(survey.control(i, 1), 90, "identify")
            if depth.visible_motion(home, live) < 4:
                return "weak_response"
            ranked = (
                (memory.residual(ref, live), sign * j)
                for j, pair in enumerate(old, 1)
                for sign, ref in zip((1, -1), pair)
            )
            port = memory.unique(ranked, matched)
            if port is None:
                return "ambiguous_response"
            opposite = old[abs(port) - 1][int(port > 0)]
            if depth.visible_motion(live, opposite) < 4:
                return "weak_response"
            pairs.append((live, opposite))
            matched.append(port)
        return matched, pairs

    if history:
        report(
            dict(
                event="experience_check",
                tick=survey.tick,
                sha256=memory.fingerprint(history),
                poses=len(history["poses"]),
            )
        )
    home = survey.sample(survey.zero, 0)
    learned, pairs = [], []
    if history:
        decision = identify(home)
        if isinstance(decision, str):
            report(dict(event="discard", tick=survey.tick, reason=decision))
            if survey.tick:
                home = survey.sample(survey.zero, 210)
        else:
            mapping, pairs = decision
            report(dict(event="remap", tick=survey.tick, mapping=mapping))
            learned = memory.remap(history, mapping)
    if not pairs:
        pairs = [survey.pair(i) for i in range(n)]
    survey.remember(calibration, home, pairs)
    report(
        dict(
            event="fit_motion",
            tick=survey.tick,
            live=n if learned else 2 * n,
            historical=n if learned else 0,
        )
    )
    return learned, survey.tick
