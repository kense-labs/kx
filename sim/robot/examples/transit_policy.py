"""Short-range feedback controllers using only the KX restricted sensor interface."""

import math
from statistics import median


# Targets are in the sensor's frame, in metres.
TARGETS = {"park": (.96, .5, 2.), "hover": (1.55, .6, 3.), "transport": (1.08, .9, 1.12)}


def choose(state, task):
    drives = {name: d["type"] for name, d in state.get("drives", {}).items()}
    rays = state.get("rays", {})
    if task == "park" and "front" in rays and drives == {"left": "spin", "right": "spin"}:
        return task
    if task == "hover" and "altimeter" in rays and len(drives) == 4 and set(drives.values()) == {"thrust"}:
        return task
    if task == "transport" and "gate" in rays and drives == {"belt_speed": "belt", "push": "slide"}:
        return task
    return None


def clamp(x, lo, hi):
    return min(hi, max(lo, x))


def park(request, report, target):
    state = request()
    wheels = state["drives"]
    cap = min(min(d["max"], -d["min"]) for d in wheels.values())
    if cap <= 0:
        raise ValueError("bidirectional_wheels_required")

    def drive(speed, ticks=12):
        return request(op="step", ticks=ticks, set=dict(left=speed, right=speed))

    for _ in range(5):
        start = state["rays"]["front"]["distance"]
        if start is not None:
            break
        state = drive(0, 2)
    else:
        raise ValueError("no_wall_reading")
    # Learn signed travel per radian using the encoders and front range.
    # A short probe also distinguishes reversed wheel orientation.
    rotation = 0.
    rate = min(cap, 2.4)
    if abs(start-target) < .15:
        rate *= .35
    if start < target:
        rate = -rate
    gain = None
    settled = missing = 0
    for _ in range(120):
        prev = state
        state = drive(rate)
        rotation += sum(math.remainder(state["drives"][k]["angle"] - prev["drives"][k]["angle"], math.tau)
                        for k in wheels) / len(wheels)
        distance = state["rays"]["front"]["distance"]
        if distance is None:
            missing += 1
            settled = 0
            if missing > 4:
                drive(0)
                raise ValueError("wall_readings_lost")
            continue
        missing = 0
        if gain is None:
            if state["tick"] < 48:
                continue
            if abs(rotation) < .12 or abs(start-distance) < .012:
                drive(0)
                raise ValueError("wheel_probe_inconclusive")
            gain = (start-distance)/rotation
            report(dict(event="wheel_probe", tick=state["tick"], start=start, travel_per_rad=gain))
        error = distance-target
        # Bounded deceleration avoids tipping onto the nose and changing
        # the angle of the range beam. At rest, require repeated readings.
        limit = min(cap, 1.25/abs(gain), 6.)
        desired = 0. if abs(error) < .018 else clamp(1.05*error/gain, -limit, limit)
        delta = .54 if abs(desired) < abs(rate) or rate*desired < 0 else 1.
        rate = clamp(desired, rate-delta, rate+delta)
        speed = max(abs(d["speed"]) for d in state["drives"].values())
        settled = settled+1 if desired == rate == 0 and speed < .05 else 0
        if settled >= 4:
            report(dict(event="parked", tick=state["tick"], distance=distance, requested=target))
            return
    drive(0)
    raise ValueError("parking_timeout")


def hover(request, report, target):
    state = request()
    motors = sorted(state["drives"])
    ceiling = min(d["max"] for d in state["drives"].values())
    dt, gravity = .05, 9.81

    def thrust(value, ticks=6):
        return request(op="step", ticks=ticks, set=dict.fromkeys(motors, value))

    for _ in range(5):
        initial = state["rays"]["altimeter"]["distance"]
        if initial is not None:
            break
        state = thrust(0., 1)
    else:
        raise ValueError("no_height_reading")

    # Fit mass from the vertical displacement of a short common-mode
    # pulse, starting at rest. Four equal upward forces preserve attitude.
    probe = .84*ceiling
    estimates = []
    for i in range(1, 7):
        state = thrust(probe)
        height = state["rays"]["altimeter"]["distance"]
        if i >= 3 and height is not None:
            acceleration = 2*(height-initial)/(i*dt)**2
            if acceleration > -.5*gravity:
                estimates.append(4*probe/(gravity+acceleration))
            if i >= 4 and estimates:
                break
    if not estimates or height is None:
        thrust(0.)
        raise ValueError("lift_probe_inconclusive")
    mass = median(estimates)
    if not 0 < mass*gravity < 4*ceiling:
        thrust(0.)
        raise ValueError("insufficient_lift")
    speed = (4*probe/mass-gravity)*i*dt
    report(dict(event="lift_probe", tick=state["tick"], mass=mass, height=height, speed=speed))
    # Predict between readings using the last acceleration. The altitude
    # innovation corrects height, climb rate and residual thrust bias.
    bias = 0.
    missing = stable = 0
    for _ in range(220):
        error = target-height
        lift = clamp(mass*(gravity+8*error-5.4*speed-bias)/4, 0., ceiling)
        state = thrust(lift)
        a = 4*lift/mass-gravity+bias
        height += speed*dt + .5*a*dt*dt
        speed += a*dt
        reading = state["rays"]["altimeter"]["distance"]
        if reading is None:
            missing += 1
            if missing > 5:
                thrust(mass*gravity/4)
                raise ValueError("height_readings_lost")
        else:
            missing = 0
            residual = reading-height
            height += .55*residual
            speed += .16*residual/dt
            bias = clamp(bias+.01*residual/(dt*dt), -2., 2.)
        stable = stable+1 if abs(height-target) < .018 and abs(speed) < .023 and missing < 2 else 0
        if stable >= 27 and reading is not None:
            report(dict(event="hovering", tick=state["tick"], height=reading, speed=speed,
                        requested=target, thrust=lift))
            return
    raise ValueError("hover_timeout")


def profile(request):
    # Just above the horizon only the parcel face should be present.
    # Local +Z points down the push direction, so image right is -X.
    scan = request(op="scan", ray="gate", width=96, height=12)["scan"]
    w, h = scan["width"], scan["height"]
    if sum(d is not None for d in scan["distances"][w*h//2:]) < 8:
        raise ValueError("gate_camera_unavailable")
    slope = math.tan(scan["fov_y"]/2)
    samples = []
    for j in (h//2-1, h//2-2):
        v = (1-2*(j+.5)/h)*slope
        for i, distance in enumerate(scan["distances"][w*j:w*(j+1)]):
            if distance is None:
                continue
            u = (1-2*(i+.5)/w)*slope*scan["aspect"]
            depth = distance/math.hypot(1, u, v)
            samples.append((depth, u*depth))
    if len(samples) < 8:
        return None
    face = median(z for z, x in samples)
    edges = [x for z, x in samples if abs(z-face) < .035]
    if len(edges) < 8:
        return None
    return (min(edges)+max(edges))/2, face


def transport(request, report, target):
    state = request()
    speed = min(.65, state["drives"]["belt_speed"]["max"])
    stroke = state["drives"]["push"]["max"]

    def feed(rate, ticks):
        return request(op="step", ticks=ticks, set=dict(belt_speed=rate))

    for i in range(120):
        # Check for returns from the belt and for a parcel near the ray
        # even on dropped gate samples. Stop the belt on camera failure.
        if i % 6 == 0:
            try:
                seen = profile(request)
            except ValueError:
                feed(0., 24)
                raise
            if seen is not None and abs(seen[0]) < .12:
                break
        if state["rays"]["gate"]["distance"] is not None:
            break
        state = feed(speed, 8)
    else:
        feed(0., 24)
        raise ValueError("gate_timeout")
    report(dict(event="gate", tick=state["tick"], range=state["rays"]["gate"]["distance"]))
    state = feed(0., 24)
    for _ in range(15):
        face = profile(request)
        if face is None:
            raise ValueError("missing_package")
        center, depth = face
        if abs(center) < .014:
            break
        state = feed(clamp(-4*center, -speed, speed), 18)
        state = feed(0., 18)
    else:
        raise ValueError("alignment_timeout")
    travel = depth+target
    if not 0 < travel <= stroke:
        raise ValueError("insufficient_stroke")
    report(dict(event="align", tick=state["tick"], offset=center, depth=depth, stroke=travel))
    # Apply a position target, but retract only after the measured ram
    # has reached it and stopped, regardless of rate or parcel mass.
    for position in (travel, 0.):
        stalled = retries = 0
        for _ in range(85):
            state = request(op="step", ticks=12, set=dict(push=position))
            ram = state["drives"]["push"]
            error = abs(ram["position"]-position)
            if error < .004 and abs(ram["speed"]) < .02:
                break
            stalled = stalled+1 if error > .03 and abs(ram["speed"]) < .005 else 0
            if stalled >= 3:
                if retries == 3 or position == 0.:
                    request(op="step", ticks=12, set=dict(push=ram["position"]))
                    raise ValueError("ram_blocked")
                report(dict(event="ram_retry", tick=state["tick"], position=ram["position"]))
                # A high-friction parcel can jam at the belt/bay seam.
                # Unload it briefly before trying again with the belt off.
                request(op="step", ticks=52, set=dict(push=max(0., ram["position"]-.13)))
                retries += 1
                stalled = 0
        else:
            request(op="step", ticks=12, set=dict(push=ram["position"]))
            raise ValueError("ram_timeout")
    state = feed(0., 32)
    result = profile(request)
    if result is None or abs(result[1]-depth-target) > .075 or abs(result[0]) > .08:
        raise ValueError("delivery_unconfirmed")
    report(dict(event="delivered", tick=state["tick"], shift=result[1]-depth, requested=target))


def run(request, report, method, params=None):
    if method not in TARGETS or choose(request(), method) != method:
        raise ValueError("incompatible_interface")
    default, low, high = TARGETS[method]
    target = default if params is None else params
    if type(target) not in (float, int) or not low <= target <= high:
        raise ValueError("invalid_transit_target")
    {"park": park, "hover": hover, "transport": transport}[method](request, report, target)
