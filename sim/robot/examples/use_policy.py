"""Interpret a bounded job, inspect the available sensors and choose a controller."""

import json
import re
from pathlib import Path
import sys

import grip_policy
import instructions
from motion_policy import encode
import response_control
import rhythm_policy
import transfer_policy
import weigh_policy
import work_policy


def extension(task):
    # Keep large, optional routines out of the visual controller's startup path.
    if task in ("reach", "deliver"):
        import probe_policy

        return probe_policy
    if task in ("unload", "orient", "inspect", "seat"):
        import handling_policy

        return handling_policy
    if task in ("park", "hover", "transport"):
        import transit_policy

        return transit_policy
    if task in ("walk", "stand"):
        import leg_policy

        return leg_policy


def intent(text):
    if not isinstance(text, str) or not 1 <= len(text) <= 4096:
        raise ValueError("invalid_instruction")
    phrase = " ".join(text.lower().split()).rstrip("。.").removeprefix("请").removeprefix("please ")
    if phrase in ("先试提再按示范摆放工件，超限则复原",
                  "test each grip and arrange the parts as demonstrated, restore on refusal"):
        return "guard", "restore"
    if phrase in ("按示范依次对齐工具", "follow the depth path"):
        return "depthpath", None
    if phrase in ("按深度图对齐工具", "align by depth"):
        return "depthpose", None
    if phrase in (
        "按照片对齐位姿",
        "按照片调整位置和朝向",
        "match the pose",
        "match position and orientation",
    ):
        return "pose", None
    if phrase in (
        "移到目标并停稳",
        "移到目标位置",
        "对齐目标照片",
        "move to target",
        "match the reference",
        "move to target and hold",
    ):
        return "match", None
    if phrase in ("按节奏操作", "演奏给定乐谱", "follow the score", "play the score"):
        return "timing", None
    if phrase in ("按重量分拣", "称重分拣", "sort by weight", "weigh and sort"):
        return "weigh", None
    for tray, label in (("near", "近"), ("far", "远")):
        if phrase in (
            f"放到{label}盘",
            f"把工件放到{label}盘",
            f"place in the {tray} tray",
            f"put it in the {tray} tray",
        ):
            return "place", tray
    for key, cn, en in (
        ("reach", "把末端移到目标", "reach the target"),
        ("deliver", "把工件放到目标", "deliver the parcel"),
        ("orient", "摆正工件", "orient the part"),
        ("unload", "取出工件并关门", "unload and close the door"),
        ("guard", "先试提再按示范摆放工件", "test each grip and arrange the parts as demonstrated"),
        ("arrange", "按示范重新摆放工件", "arrange the parts as demonstrated"),
        ("guide", "把手柄移到绿标并退销", "move the handle to green and retract the pin"),
        ("seat", "把工件摆正并轻放", "orient and gently place the part"),
        ("inspect", "换视角检查工件并取出关门", "inspect from another angle, unload and close the door"),
        ("stand", "站起来", "stand up"),
    ):
        if phrase in (cn, en):
            return key, None
    for key, cn in (
        ("park", "停到墙前"),
        ("hover", "起飞并悬停"),
        ("transport", "把包裹送到目标"),
        ("walk", "走到目标并停下"),
    ):
        if phrase in (key, cn):
            return key, None
        matched = re.fullmatch(
            rf"(?:{cn}\s*|{key}\s+)([0-9]{{1,2}}(?:\.[0-9]{{1,5}})?)\s*(?:米|m)", phrase
        )
        if matched:
            return key, float(matched[1])
    program = instructions.compile_task(text)
    return ("sort" if program[0]["op"] == "sort" else "table"), program


def choose(state, task):
    axes = state.get("controls", [])
    if (
        task in ("depthpath", "depthpose")
        and 3 <= len(axes) <= 8
        and axes == list("abcdefgh"[: len(axes)])
    ):
        return "sequence" if task == "depthpath" else "geometry"
    if task == "guide" and axes == ["a", "b", "c"] and "tip" in state:
        return "guide"
    if task == "pose" and 3 <= len(state.get("controls", [])) <= 8:
        return "spatial"
    if task == "match" and state.get("controls") == ["a", "b"]:
        return "visual"
    if (
        task == "timing"
        and state.get("switches")
        and len(state.get("drives", {})) == len(state["switches"])
    ):
        return "timed"
    motors = set(state.get("drives", {}))
    eyes = set(state.get("rays", {}))
    touch = set(state.get("touch", {}))
    if (task in ("arrange", "guard") and motors == {"x", "z", "jaw1", "jaw2", "lower", "yaw"}
            and eyes == {"cam", "gap"} and touch == {"finger1", "finger2"}):
        return task
    if task == "table" and len(eyes) == 1 and len(motors) == 3 and len(touch) == 1:
        return "stylus"
    if task == "sort" and len(eyes) == 1 and len(motors) == 1 and not touch:
        return "intercept"
    wrist = {"jaw1", "jaw2", "lower", "yaw"}
    if (
        len(motors) == 6
        and wrist <= motors
        and {"gap", "top"} <= eyes
        and touch == {"finger1", "finger2"}
        and "wrist" in state.get("wrench", {})
    ):
        if task == "place" and len(state.get("ranges", {})) == 16:
            return "locate_and_grasp"
        if motors - wrist == {"x", "z"} and not state.get("ranges"):
            if task == "weigh":
                return "weigh"
            if task == "place":
                return "grasp"
    module = extension(task)
    if module:
        method = module.choose(state, task)
        if method is not None:
            return method
    raise ValueError("incompatible_interface")


def run(exchange, report, job):
    initial = exchange(None)
    tick = 0

    def call(action):
        nonlocal tick
        if action is None:
            return initial
        frame = exchange(action)
        tick = frame["tick"]
        return frame

    def request(**args):
        return call(args or None)

    def note(event, tick, **extra):
        report(dict(event=event, tick=tick, **extra))

    try:
        task, params = intent(job["instruction"])
        selected = choose(initial, task)
        report(dict(event="select", tick=0, task=task, method=selected))
        module = extension(task)
        if module:
            if task == "reach":
                params = job.get("experience")
            module.run(request, report, selected, params)
        elif selected == "sequence" or (
            selected == "geometry" and ("experience" in job or "fit_motion" in job)
        ):
            import path_control
            import depth_control

            path_control.run(
                depth_control.bounded(call, selected == "sequence"),
                report,
                initial["controls"],
                job["reference"]["frames"] if selected == "sequence" else [job["reference"]],
                not job.get("no_reuse"),
                job.get("experience"),
                job.get("fit_motion", False),
            )
        elif selected == "geometry":
            import depth_control

            depth_control.run(
                depth_control.bounded(call, False),
                report,
                initial["controls"],
                job["reference"],
                job.get("view"),
            )
        elif selected == "spatial":
            import pose_control

            pose_control.run(call, report, initial["controls"], job["reference"], job.get("view"))
        elif selected == "guard":
            import guard_control

            guard_control.execute(call, report, job["reference"], restore=params == "restore")
        elif selected == "arrange":
            import arrange_control

            arrange_control.execute(call, report, job["reference"])
        elif selected == "guide":
            import fixture_control

            fixture_control.guide(call, report)
        elif selected == "visual":
            response_control.track(call, report, job["reference"], job.get("override"))
        elif selected == "timed":
            score = rhythm_policy.check_score(job["score"])
            memory, result = rhythm_policy.conduct(score, job.get("prior"), call)
            report(dict(event="performance", tick=tick, **result))
            report(dict(event="memory", tick=tick, memory=memory))
        elif selected == "weigh":
            report(dict(event="weighed", parts=weigh_policy.sort(request)))
        elif selected == "grasp":
            grip_policy.transfer(request, params, report=report)
        elif selected == "locate_and_grasp":
            transfer_policy.run(request, report, params, "adapt", 40.0, None)
        else:
            experience = work_policy.run(request, params, note)
            if experience:
                report(dict(event="calibration", tick=tick, model=experience))
        report(dict(event="end", tick=tick))
    except (ValueError, ArithmeticError, RuntimeError, KeyError) as exc:
        report(dict(event="stop", reason=str(exc), tick=tick))


def main():
    sys.stdout.reconfigure(newline="\n")
    sys.stderr.reconfigure(newline="\n")
    def send(command):
        print(encode(command), flush=True)

    def exchange(action):
        if action is not None:
            send(action)
        return json.loads(sys.stdin.buffer.readline())

    run(
        exchange,
        lambda e: print(encode(e), file=sys.stderr, flush=True),
        json.loads(Path(sys.argv[1]).read_bytes()),
    )
    send(dict(op="done"))


if __name__ == "__main__":
    main()
