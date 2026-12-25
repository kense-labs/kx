"""Carry visual and motor experience across a series of demonstrated poses."""

import depth_control as depth
import depth_alias
from pose_control import VIEWS


class Calibration:
    """Keep the original neutral exposure and at most one pair of probes per port."""

    def __init__(self, count):
        self.count = count
        self.origin = None
        self.probes = []
        self.done = False

    def remember(self, event, x, scans):
        if self.done:
            return
        if event == "start":
            self.origin = scans
        elif event == "probe":
            self.probes.append((x, scans))
        else:
            self.done = True
        self.done |= len(self.probes) == 2 * self.count

    def predict(self, reference):
        """Fit the new coarse residual to motion previously measured from rest."""
        if len(self.probes) != 2 * self.count:
            return None
        views = [v for v in VIEWS if all(v in s for x, s in self.probes)]

        def project(scans):
            result = []
            for v in views:
                delta = depth.difference(reference[v]["distances"], scans[v]["distances"])
                result.extend(depth.features(delta, 30, 3.0))
            return result

        if not views:
            return None
        jac = []
        for i in range(self.count):
            (x, plus), (y, minus) = self.probes[2 * i : 2 * i + 2]
            travel = x[i] - y[i]
            if travel <= 0 or any(x[j] or y[j] for j in range(self.count) if j != i):
                return None
            jac.append([(a - b) / travel for a, b in zip(project(plus), project(minus))])
        return depth.propose([0.0] * self.count, project(self.origin), jac, 0.012)


def distance(a, b):
    return max(depth.compare(a[v], b[v])[2] for v in VIEWS)


def run(call, report, channels, frames, reuse=True, experience=None, fit_motion=False):
    """One continuous episode. No encoder values, job labels or checkpoint feedback."""
    tick = 0
    previous = []
    calibration = Calibration(len(channels))

    def act(command):
        nonlocal tick
        result = call(command)
        tick = result["tick"]
        return result

    learned = []
    if fit_motion:
        import depth_motion

        learned, tick = depth_motion.fit(act, report, channels, experience, calibration)
    elif experience:
        import depth_memory

        learned, tick = depth_memory.survey(act, report, channels, experience, calibration)
        if not learned and tick:
            # Restore the same neutral boundary as a cold acquisition.
            act(dict(op="step", ticks=210, set=dict.fromkeys(channels, 0.0)))
            calibration = Calibration(len(channels))
    for i, target in enumerate(frames):
        choice = "start"
        initial = None
        source = None
        ambiguity = None
        if previous or learned or fit_motion:
            choice = "neutral"
            initial = [0.0] * len(channels)
            if reuse:
                # Prefer current experience when both sessions contain this pose.
                candidates = [
                    (j + 1, "recall", frames[j], previous[j]) for j in reversed(range(len(previous)))
                ]
                candidates.extend(
                    (j + 1, "transfer", *learned[j]) for j in reversed(range(len(learned)))
                )
                for index, method, goal, x in candidates:
                    if distance(target, goal) <= 0.004:
                        points = depth_alias.landmarks(target, goal)
                        if len(points) >= 4:
                            if ambiguity is None:
                                ambiguity = (index, x, points)
                            continue
                        source, choice, initial = index, method, x
                        ambiguity = None
                        break
                if ambiguity is not None:
                    source, initial, points = ambiguity
                    choice = "contrast"
                elif choice == "neutral":
                    estimate = calibration.predict(target)
                    if estimate is not None:
                        initial = estimate
                        choice = "predict"
        report(dict(event="waypoint", index=i + 1, tick=tick, choice=choice, source=source))

        def note(event):
            report(dict(event, index=i + 1))

        if ambiguity is not None:
            initial = depth_alias.seek(act, note, channels, target, initial, points)
        result = depth.run(
            act,
            note,
            channels,
            target,
            None,
            initial=initial,
            initial_tick=tick,
            contrast=points if ambiguity is not None else None,
            predicted=fit_motion and choice == "predict",
            observe=calibration.remember if i == 0 and reuse else None,
        )
        previous.append(result)
        report(dict(event="arrived", index=i + 1, tick=tick))
