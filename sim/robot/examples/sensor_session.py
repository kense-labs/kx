"""Run a local feedback controller and verify its sensor stream by replay."""
import json
import subprocess

from switch_trace import valid_switches


def valid_scan(scan, cmd):
    keys = {"ray", "width", "height", "fov_y", "aspect", "distances"}
    if cmd.get("rgb") is True:
        keys.add("rgb")
    if "crop" in cmd:
        keys.add("crop")
    if (not isinstance(scan, dict) or scan.keys() != keys
            or any(scan[k] != cmd.get(k) for k in ("ray", "width", "height"))
            or type(scan["width"]) is not int or type(scan["height"]) is not int
            or not isinstance(scan["distances"], list)):
        return False
    width, height = scan["width"], scan["height"]
    if "crop" in cmd:
        rect = scan["crop"]
        if (not isinstance(rect, list) or len(rect) != 4 or rect != cmd["crop"]
                or any(type(v) is not int for v in rect + cmd["crop"])):
            return False
        x, y, w, h = rect
        if not (0 <= x < x+w <= width and 0 <= y < y+h <= height):
            return False
        width, height = w, h
    if len(scan["distances"]) != width * height:
        return False
    # The largest permitted ray is 1000 m with up to 1 m of sensor noise.
    if any(d is not None and (type(d) not in (int, float) or not 0 <= d <= 1001)
           for d in scan["distances"]):
        return False
    if any(type(scan[k]) not in (int, float) or not 0 < scan[k] < float("inf")
           for k in ("fov_y", "aspect")):
        return False
    if "rgb" not in scan:
        return True
    colors = scan["rgb"]
    return (isinstance(colors, list) and len(colors) == len(scan["distances"])
            and all(c is None if d is None else type(c) is int and 0 <= c <= 0xFFFFFF
                    for c, d in zip(colors, scan["distances"])))


def valid_ranges(ranges):
    if not isinstance(ranges, dict) or len(ranges) > 32:
        return False
    for sample in ranges.values():
        if not isinstance(sample, dict) or sample.keys() != {"distance"}:
            return False
        value = sample["distance"]
        if value is not None and (type(value) not in (int, float) or not 0 <= value <= 1000):
            return False
    return True


def run_policy(cli, directory, policy, log_name="observations.jsonl", replay_name="replay.jsonl"):
    """Pass only the request function to the policy. Log each response verbatim."""
    allowed = {"v", "ok", "scene", "hz", "tick", "drives", "rays", "ranges", "switches", "touch", "scan", "imu", "wrench"}
    tape = directory / "actions.jsonl"
    sensors = directory / log_name
    if "--sensors-only" not in cli:
        raise ValueError("expected --sensors-only")
    with sensors.open("xb") as log, subprocess.Popen(
            [*cli, "--record", tape], stdin=subprocess.PIPE, stdout=subprocess.PIPE) as proc:
        state = None

        def request(**cmd):
            nonlocal state
            if cmd:
                if state is None:
                    raise RuntimeError("read the initial observation before acting")
                proc.stdin.write(json.dumps(cmd, separators=(",", ":")).encode() + b"\n")
                proc.stdin.flush()
            elif state is not None:
                return state
            line = proc.stdout.readline()
            if not line:
                raise RuntimeError("simulation closed without a response")
            log.write(line)
            state = json.loads(line)
            if (not state["ok"] or not state.keys() <= allowed
                    or any(set(ray) != {"distance"} for ray in state["rays"].values())
                    or ("switches" in state and not valid_switches(state["switches"], state.get("tick")))
                    or not valid_ranges(state.get("ranges", {}))
                    or any(set(t) != {"force", "contact"} for t in state.get("touch", {}).values())
                    or any(set(u) != {"valid", "gyro", "specific_force"} for u in state.get("imu", {}).values())
                    or any(set(w) != {"valid", "force", "torque"} for w in state.get("wrench", {}).values())
                    or ("scan" in state) != (cmd.get("op") == "scan")
                    or ("scan" in state and not valid_scan(state["scan"], cmd))):
                raise RuntimeError("expected a sensor-only observation")
            return state

        try:
            result = policy(request)
        finally:
            proc.stdin.close()
        if proc.wait(timeout=10):
            raise RuntimeError("simulation failed")
    replay = subprocess.check_output([*cli, "--script", tape], timeout=30)
    (directory / replay_name).write_bytes(replay)
    if replay != sensors.read_bytes():
        raise RuntimeError("sensor-only replay diverged")
    return result


def evaluate(kx, directory, scene, policy, seed, noise_mm, dropout, capture):
    """Score an action tape in a fresh world after the policy exits."""
    model = directory / "model.json"
    model.write_text(json.dumps(scene, indent=2) + "\n")
    run = [kx, "robot", "run", model]
    sensors = [*run, "--sensors-only", "--noise-mm", str(noise_mm),
               "--dropout", str(dropout), "--seed", str(seed or 0)]
    result = run_policy(sensors, directory, policy)
    audit = [*run, "--script", directory / "actions.jsonl", "--require-held"]
    if capture:
        audit.extend(["--capture", directory / "finish.png"])
    trial = subprocess.run(audit, stdout=subprocess.PIPE, timeout=30)
    (directory / "audit.jsonl").write_bytes(trial.stdout)
    trial.check_returncode()
    return result, [json.loads(line) for line in trial.stdout.splitlines()]
