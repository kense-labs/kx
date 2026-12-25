"""Dispatch calibrated handling routines using only the live sensor interface."""

import blind_unload
import dual_arm
import grasp
import printer_cell
import righting

METHODS = frozenset(
    (
        "vacuum_unload",
        "square",
        "upright",
        "gated_upright",
        "inspected_upright",
        "active_upright",
        "gentle",
    )
)


def choose(state, task):
    """Select by job, joint types and measurement channels, independent of the scene label."""
    if task == "seat":
        return "gentle" if placement_method(state) else None
    if task not in ("orient", "unload", "inspect") or state.get("wrench") or state.get("ranges"):
        return None
    drives = {name: drive["type"] for name, drive in state.get("drives", {}).items()}
    eyes = set(state.get("rays", {}))
    touch = set(state.get("touch", {}))
    slides = dict.fromkeys(("open", "inspect", "rail_x", "rail_z", "lower"), "slide")
    if (
        task == "unload"
        and drives == dict(slides, grip="suction")
        and {"portal", "profile", "gap"} <= eyes
        and touch <= {"cup"}
    ):
        return "vacuum_unload"
    if touch != {"finger1", "finger2"} or not {"top", "gap"} <= eyes:
        return None
    fingers = dict.fromkeys(("x", "z", "lower", "jaw1", "jaw2"), "slide")
    if task == "orient":
        if drives == dict(fingers, yaw="hinge"):
            return "square"
        if drives == dict(fingers, tilt="hinge"):
            return "upright"
    elif "clearance" in eyes:
        gate = dict(fingers, tilt="hinge", open="slide")
        if drives == gate and task == "unload":
            return "gated_upright"
        if (
            drives == dict(gate, shoulder="hinge", elbow="hinge")
            and {"left_gap", "right_gap", "side"} <= eyes
        ):
            return "active_upright" if task == "inspect" else "inspected_upright"
    return None


def placement_method(state):
    method = choose(state, "orient") or choose(state, "inspect") or choose(state, "unload")
    return method if method in ("square", "upright", "active_upright", "gated_upright") else None


def run(request, report, method, params):
    """Adapt an initial-frame request API to the routines' most-recent-frame API."""
    state = request()
    side_scans = 0
    task = "orient" if method in ("square", "upright") else "unload"
    if method == "active_upright":
        task = "inspect"
    if method == "gentle":
        task = "seat"
    if method not in METHODS or params is not None or choose(state, task) != method:
        raise ValueError("incompatible_interface")

    def feedback(**command):
        nonlocal state, side_scans
        if command:
            state = request(**command)
            if command.get("ray") == "side":
                side_scans += 1
        return state

    place = None
    if method == "gentle":
        import landing_control

        place = landing_control.Placement(report)
        method = placement_method(state)
    if method == "vacuum_unload":
        try:
            evidence = blind_unload.unload(feedback, use_touch="cup" in state.get("touch", {}))
        except blind_unload.Stop as exc:
            raise RuntimeError(str(exc)) from exc
    elif method == "square":
        (x, z, yaw), forces = grasp.grasp(feedback, place)
        evidence = {"measured_xz": [x, z], "yaw_rad": yaw, "grip_force_n": forces}
    else:
        handle = {
            "upright": righting.right,
            "gated_upright": printer_cell.operate,
            "inspected_upright": dual_arm.policy,
        }
        if method == "active_upright":
            import active_view

            inspect = active_view.inspector(place.observe if place else report)
            result = printer_cell.operate(feedback, inspect, place)
        else:
            result = handle[method](feedback, place=place) if place else handle[method](feedback)
        (tilt, z, x), forces = result
        evidence = {
            "measured_base_xz": [x, z],
            "tilt_rad": tilt,
            "grip_force_n": forces,
            "side_scans": side_scans,
        }
    report(dict(event="handled", tick=state["tick"], **evidence))
