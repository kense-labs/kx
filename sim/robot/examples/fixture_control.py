"""Learn three anonymous actuators and guide a passive joint by pin contact."""

import math
import fixture_vision as eye


def xy(z):
    return [round(z.real, 6), round(z.imag, 6)]


def dot(x, y):
    return (x.conjugate() * y).real


def cross(x, y):
    return (x.conjugate() * y).imag


def bound(x, maximum):
    return x * min(1, maximum / abs(x)) if x else x


def solve(columns, displacement):
    x, y = columns
    det = cross(x, y)
    if abs(det) < 0.08 * abs(x) * abs(y) or abs(det) < 0.002:
        raise RuntimeError("singular_response")
    return (cross(displacement, y) / det, cross(x, displacement) / det)


class Stage:
    def __init__(self, call, report):
        self.call, self.report = call, report
        self.u = [0.0] * 3
        self.tick = 0
        self.first_touch = None
        self.recheck = False

    def event(self, name, **data):
        self.report(dict(event=name, tick=self.tick, **data))

    def move(self, u, ticks):
        if any(abs(x) > 1 for x in u):
            raise RuntimeError("unreachable_stroke")
        self.u = [round(x, 7) for x in u]
        state = self.call(dict(op="step", ticks=ticks, set=dict(zip("abc", self.u))))
        self.tick = state["tick"]
        self.tip = state["tip"]
        if self.first_touch is None and self.tip["contact"]:
            self.first_touch = self.tick
        return state

    def see(self, command, *parts):
        return eye.frame(self.call(command)["scan"], *parts)

    def calibrate(self):
        (pin, z), (self.ring, self.depth), (self.goal, _) = self.see(
            eye.SCAN, "pin", "ring", "mark"
        )
        self.pin = pin
        self.event("locate", pin=xy(pin), handle=xy(self.ring), mark=xy(self.goal))
        self.move(self.u, 80)
        spacing = z - self.depth
        if (
            not 0.16 < spacing < 0.32
            or abs(pin - self.ring) < 0.28
            or abs(self.ring - self.goal) < 0.36
        ):
            raise RuntimeError("unclear_start")
        delta = 0.136
        columns = []
        self.horizontal = []
        self.vertical = None
        for i in range(3):
            u = [0.0] * 3
            u[i] = delta
            self.move(u, 92)
            ((p, h),) = self.see(eye.crop(pin, z, 48), "pin")
            motion = (p - pin) / delta
            lift = (z - h) / delta
            self.event("probe", control="abc"[i], motion=xy(motion), lift=lift)
            if abs(lift) > 0.09 and abs(p - pin) < 0.035:
                if self.vertical is not None:
                    raise RuntimeError("coupled_lift")
                self.vertical = i
                self.engage = (spacing - 0.023) / lift
            elif abs(motion) > 0.12 and abs(lift) < 0.06:
                self.horizontal.append(i)
                columns.append(motion)
            else:
                raise RuntimeError("unresolved_axis")
            self.move([0.0] * 3, 92)
        if self.vertical is None:
            raise RuntimeError("no_vertical_response")
        self.columns = columns
        self.raised = False
        self.event("learn", vertical="abc"[self.vertical], stroke=self.engage)
        for _ in range(10):
            d = self.ring - self.pin
            if abs(d) < 0.015:
                break
            # The pin can disappear under the rim before insertion.
            # Choose the last visible pre-insertion pose outside its outline.
            self.shift(d if abs(d) < 0.32 else bound(d, min(0.22, abs(d) - 0.294)))
        if abs(self.ring - self.pin) > 0.023:
            raise RuntimeError("alignment_failed")
        u = self.u.copy()
        u[self.vertical] = self.engage
        self.move(u, 105)
        self.raised = True
        # Verify the measured clearance without replacing the initial
        # reference until after the first physical probe.
        initial = self.ring
        self.observe()
        if (
            self.tip["contact"]
            or abs(self.ring - self.pin) > 0.035
            or not -0.014 < self.pin_depth - self.depth < 0.063
        ):
            raise RuntimeError("insertion_failed")
        self.event("insert", gap_m=abs(self.ring - self.pin))
        self.ring = initial

    def observe(self):
        if self.raised:
            (self.pin, self.pin_depth), (self.ring, self.depth) = self.see(
                eye.crop(self.ring, self.depth, 38), "pin", "ring"
            )
        else:
            ((self.pin, self.pin_depth),) = self.see(eye.SCAN, "pin")

    def shift(self, displacement, probing=False):
        change = solve(self.columns, displacement)
        start = self.u.copy()
        old = self.pin
        n = (
            max(1, math.ceil(abs(displacement) / (0.00024 if probing else 0.0045)))
            if self.raised
            else 1
        )
        for j in range(n):
            u = start.copy()
            for i, v in zip(self.horizontal, change):
                u[i] += (j + 1) * v / n
            self.move(u, (1 if probing else 3) if self.raised else 108)
            if self.raised and self.resisted(probing):
                return self.relieve(displacement)
        if self.raised:
            # A delayed motor may only reach the wall after the last
            # command. Keep monitoring the probe while its queue drains.
            for _ in range(12 if probing else 1):
                self.move(self.u, 1 if probing else 9)
                if self.resisted(probing, settling=True):
                    return self.relieve(displacement)
            self.move(self.u, 26 if probing else 29)
        self.observe()
        # Secant update of the visual Jacobian at the reached configuration.
        residual = self.pin - old - displacement
        q = sum(v * v for v in change)
        if abs(displacement) > 0.035 and q > 0.00004:
            self.columns = [
                v + 0.70 * residual * du / q for v, du in zip(self.columns, change)
            ]

    def resisted(self, probing, *, settling=False):
        limit = 6 if probing else (10 if settling else 12)
        if not self.tip["contact"] or self.tip["force"] <= limit:
            return False
        # Keep the setpoint fixed while the contact impulse decays. A
        # marginal reading needs a third sample before calling it a jam.
        self.move(self.u, 2 if probing else 4)
        if probing and 6 < self.tip["force"] < 9:
            self.move(self.u, 3)
        return self.tip["force"] > (6 if probing else 10)

    def relieve(self, displacement):
        # Contact on a curve can resist a straight push just as strongly
        # as a blocked guide. Unload first, then check for actual movement.
        before = self.ring
        # A first pulse can finish before a movable handle has travelled
        # enough to observe. Allow one low-speed check after unloading.
        first_pulse = (
            self.first_touch is not None
            and self.tick - self.first_touch <= 6
            and self.tip["force"] < 16
        )
        u = self.u.copy()
        retreat = -bound(displacement, 0.022)
        for i, v in zip(self.horizontal, solve(self.columns, retreat)):
            u[i] += v
        self.move(u, 54)
        self.observe()
        progress = abs(self.ring - before)
        self.event("relieve", motion_m=progress, handle=xy(self.ring))
        approach = abs(before - self.goal) - abs(self.ring - self.goal)
        if self.tip["contact"] or (
            not first_pulse and (approach < 0.003 or progress < 0.005)
        ):
            raise RuntimeError("obstructed_guide")
        if progress < 0.009 or approach < 0.003:
            # One cautious repeat when motion is comparable to the visual
            # uncertainty. Do not loop on a blocked mechanism.
            if self.recheck:
                raise RuntimeError("obstructed_guide")
            self.recheck = True
            self.event("recheck", motion_m=progress)

    def withdraw(self, abort=False):
        if abort:
            self.observe()
            # Take pressure off the wall immediately before lowering.
            u = self.u.copy()
            for i, v in zip(self.horizontal, solve(self.columns, self.ring - self.pin)):
                u[i] += v
            self.move(u, 80)
            self.observe()
        else:
            self.shift(self.ring - self.pin)
        if abs(self.ring - self.pin) > 0.038 or self.tip["contact"]:
            raise RuntimeError("cannot_clear_wall")
        u = self.u.copy()
        u[self.vertical] = 0
        self.move(u, 170)
        self.observe()
        if (
            self.tip["contact"]
            or self.pin_depth - self.depth < 0.174
            or (not abort and abs(self.ring - self.goal) > 0.033)
        ):
            raise RuntimeError("handle_not_settled")
        self.event(
            "unload" if abort else "withdraw",
            handle=xy(self.ring),
            error_m=abs(self.ring - self.goal),
        )


def guide(call, report):
    stage = Stage(call, report)
    stage.calibrate()
    try:
        follow(stage)
    except RuntimeError as exc:
        if str(exc) in ("obstructed_guide", "handle_stalled"):
            stage.withdraw(abort=True)
        raise


def follow(stage):
    origin = stage.ring
    chord = stage.goal - origin
    axis = chord / abs(chord)
    numer = denom = 0
    stalled = 0
    # Estimate the family of paths through the first observation and the
    # target. In chord coordinates x(L-x)-y² is proportional to y on a
    # circle and y vanishes on a straight guide.
    for i in range(30):
        distance = abs(stage.ring - stage.goal)
        if distance < 0.018:
            stage.withdraw()
            return
        p = stage.ring - origin
        x, y = dot(p, axis), cross(axis, p)
        g = x * (abs(chord) - x) - y * y
        numer += y * g
        denom += g * g
        bend = numer / (denom + 0.0002)
        along = axis * complex(1 + 2 * bend * y, bend * (abs(chord) - 2 * x))
        along /= abs(along)
        # Predict one point on the arc and the outward contact normal at
        # that point. The straight-line limit is well defined.
        step = min(0.021 if i == 0 else 0.045 if i == 1 else 0.063, distance * 0.86)
        if stage.recheck:
            step = min(step, 0.018)
        curvature = -2 * bend / math.hypot(1, bend * abs(chord))
        # A light handle can coast past the mark. Crossing the chord
        # endpoint reverses both the tangent and the signed curvature.
        if dot(stage.goal - stage.ring, along) < 0:
            if distance < 0.024:
                stage.event("coast", error_m=distance)
                stage.withdraw()
                return
            stage.event("reverse", error_m=distance)
            along = -along
            curvature = -curvature
            step = min(step, 0.026)
        angle = step * curvature
        travel = complex(math.cos(angle / 2), math.sin(angle / 2))
        point = stage.ring + along * travel * (step + 0.058 * travel)
        stage.event(
            "guide",
            handle=xy(stage.ring),
            pin=xy(stage.pin),
            bend=bend,
            aim=xy(point),
            error_m=distance,
            force_n=stage.tip["force"],
        )
        position = stage.ring
        recheck = stage.recheck
        stage.shift(bound(point - stage.pin, 0.105), probing=i < 2 or recheck)
        if stage.first_touch is None:
            # Before a measured touch, apparent motion of a passive part
            # can be depth noise or settling. Keep the initial reference.
            stage.ring = origin
        if recheck:
            if abs(stage.ring - position) < 0.005:
                raise RuntimeError("obstructed_guide")
            stage.recheck = False
        stalled = stalled + 1 if abs(stage.ring - position) < 0.006 else 0
        if stalled >= 3 and distance > 0.08:
            raise RuntimeError("handle_stalled")
    raise RuntimeError("guide_budget")
