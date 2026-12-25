"""Project named machine interfaces into anonymous signed controls and sensors."""

import math
from robot_agent import Failure, decode, valid_scan
from motion_policy import encode


def ports(scene):
    controls = sorted(
        (d for d in scene["drives"] if d["type"] != "weld" and not d.get("passive")),
        key=lambda d: d["id"],
    )
    if len(controls) == 2:
        # Spin and belt declare a single speed cap. Check the actual min/max
        # endpoints of every channel again on the first and subsequent frames.
        if any(
            d["type"] not in ("spin", "belt")
            and (d.get("low", 0) != -d.get("high", 0) or d.get("high", 0) <= 0)
            for d in controls
        ):
            raise ValueError("Need two symmetric motor ranges")
        return [[d["id"]] for d in controls]
    if len(controls) != 4 or any(d["type"] != "thrust" for d in controls):
        raise ValueError("Expected two signed axes or two pairs of opposing thrusters")
    result = []
    while controls:
        d = controls.pop(0)

        def direction(axis):
            return [z / math.hypot(*axis) for z in axis]

        v = direction(d["axis"])
        match = next(
            (
                x
                for x in controls
                if x["a"] == d["a"]
                and x["anchor"] == d["anchor"]
                and x["high"] == d["high"]
                and math.dist(v, [-a for a in direction(x["axis"])]) < 1e-6
            ),
            None,
        )
        if match is None:
            raise ValueError("Unpaired thruster")
        controls.remove(match)
        result.append([d["id"], match["id"]])
    return result


def fixture_ports(scene):
    """Only drive the robot. A passive mechanism must be moved through contact."""
    import fixture_audit

    active = [d for d in scene["drives"] if d["type"] != "weld" and not d.get("passive")]
    cameras = [r for r in scene.get("rays", []) if r["id"] == "cam"]
    fixed = {b["id"] for b in scene["bodies"] if not b.get("dynamic")}
    if (
        len(active) != 3
        or any(d["type"] not in ("slide", "hinge") or d.get("high", 0) <= 0
               or d.get("low", 0) != -d["high"] for d in active)
        or len(cameras) != 1 or cameras[0]["link"] not in fixed
        or "tool" not in scene.get("tactile", [])
        or scene.get("goal", {}).get("link") != "handle"
        or not any(d.get("passive") and d.get("effort") == 0 for d in scene["drives"])
    ):
        raise ValueError("invalid_fixture_interface")
    fixture_audit.validate(scene)
    return [[key] for key in sorted(d["id"] for d in active)]


class Port:
    def __init__(self, pairs, *, depth_only=False, view=None, fixture=False):
        self.pairs = pairs
        self.scales = None
        self.depth_only = depth_only
        if depth_only and (
            not pairs
            or not 3 <= len(pairs) <= 8
            or any(len(p) != 1 for p in pairs)
            or len({p[0] for p in pairs}) != len(pairs)
            or view not in (None, "all", "v0", "v1", "v2")
        ):
            raise Failure("invalid_depth_ports")
        self.views = (view,) if depth_only and view in ("v0", "v1", "v2") else ("v0", "v1", "v2")
        self.fixture = fixture
        if fixture:
            if depth_only or view is not None or not pairs or len(pairs) != 3:
                raise Failure("invalid_fixture_ports")
            self.views = ("cam",)
        self.pose = bool(pairs and len(pairs) > 2)
        self.channels = list("abcdefgh"[: len(pairs)]) if self.pose else ["a", "b"]

    def observation(self, raw):
        if not self.pairs:
            return raw
        row = decode(raw, "port")
        if self.fixture:
            visible = "cam" in row["rays"]
        elif self.pose:
            visible = {"v0", "v1", "v2"} <= row["rays"].keys()
        else:
            visible = row["rays"].keys() == {"cam"}
        if not visible or row["drives"].keys() != {d for pair in self.pairs for d in pair}:
            raise Failure("invalid_ports")
        self.scales = {d: m["max"] for d, m in row["drives"].items()}
        for pair in self.pairs:
            for axis in pair:
                expected = -self.scales[axis] if len(pair) == 1 else 0.0
                if self.scales[axis] <= 0 or row["drives"][axis]["min"] != expected:
                    raise Failure("unbalanced_port")
        # No model, goal values, drive identity, travel, encoder or actuator type.
        state = dict(v=1, tick=row["tick"], hz=row["hz"], controls=self.channels)
        if self.fixture:
            # Tool contact and scalar load are the only non-image feedback.
            touch = row.get("touch", {}).get("tool")
            if not isinstance(touch, dict) or set(touch) != {"contact", "force"}:
                raise Failure("invalid_fixture_touch")
            state["tip"] = touch
        if "scan" in row:
            if self.fixture:
                scan = row["scan"]
                command = dict(op="scan", ray="cam", width=128, height=96, rgb=True)
                if isinstance(scan, dict) and "crop" in scan:
                    command["crop"] = scan["crop"]
                if (not valid_scan(row, command) or scan["fov_y"] != 0.96
                        or scan["aspect"] != 1.6):
                    raise Failure("invalid_fixture_observation")
            if self.depth_only:
                scan = row["scan"]
                if not isinstance(scan, dict):
                    raise Failure("invalid_depth_observation")
                command = dict(op="scan", ray=scan.get("ray"), width=128, height=96)
                if (
                    command["ray"] not in self.views
                    or not valid_scan(row, command)
                    or scan["fov_y"] != 0.96
                    or scan["aspect"] != 1.6
                ):
                    raise Failure("invalid_depth_observation")
            state["scan"] = row["scan"]
        return (encode(state) + "\n").encode()

    def command(self, raw):
        if not self.pairs:
            return raw
        request = decode(raw, "port")
        if request["op"] == "scan":
            if self.pose and request.get("ray") not in self.views:
                raise Failure("invalid_camera_port")
            if self.depth_only and (
                request != dict(op="scan", ray=request["ray"], width=128, height=96)
                or type(request["width"]) is not int
                or type(request["height"]) is not int
            ):
                raise Failure("invalid_depth_scan")
            return raw
        if (
            request.keys() != {"op", "ticks", "set"}
            or request["op"] != "step"
            or not isinstance(request["set"], dict)
            or request["set"].keys() != set(self.channels)
        ):
            raise Failure("invalid_port_command")
        motors = {}
        for output, pair in zip(self.channels, self.pairs):
            v = request["set"][output]
            if type(v) not in (float, int) or not -1 <= v <= 1:
                raise Failure("invalid_port_value")
            if len(pair) == 1:
                motors[pair[0]] = v * self.scales[pair[0]]
            else:
                motors[pair[0]] = max(0.0, v) * self.scales[pair[0]]
                motors[pair[1]] = max(0.0, -v) * self.scales[pair[1]]
        return (encode(dict(request, set=motors)) + "\n").encode()
