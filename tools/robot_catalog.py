"""Machine-readable examples for a caller. The policy never loads this catalog."""

# Group machines by a pair of semantically equivalent commands, without encoding
# a controller choice. The receiver still has to inspect each live interface.
EXAMPLES = (
    ("xy fivebar spherical roller plate crane air", "移到目标并停稳", "move to target and hold"),
    ("grip transfer fit", "放到近盘", "place in the near tray"),
    ("weigh", "按重量分拣", "sort by weight"),
    ("keys chimes press", "按节奏操作", "follow the score"),
    (
        "plotter polar scara",
        "依次按红蓝金绿",
        "press red, then press blue, then press gold, then press green",
    ),
    (
        "route watch skew compass",
        "先按红键，再把蓝色圆片推到绿色目标区，最后按金键",
        "press red, then push the blue puck to the green target, then press gold",
    ),
    ("belt_cell", "请把传送带上的红色工件推入侧盘", "sort the red part"),
    ("arm", "把末端移到目标", "reach the target"),
    ("gantry", "把工件放到目标", "deliver the parcel"),
    ("printer printer_cell dual_arm", "取出工件并关门", "unload and close the door"),
    ("gripper righting", "摆正工件", "orient the part"),
    ("quadruped", "站起来", "stand up"),
    ("walker", "走到目标并停下", "walk"),
    ("rover", "停到墙前", "park"),
    ("drone", "起飞并悬停", "hover"),
    ("conveyor", "把包裹送到目标", "transport"),
)


def listing():
    from transit_policy import TARGETS

    targets = dict(TARGETS, walk=(1.5, 0.4, 2.0))
    measures = {
        "walk": "forward_travel",
        "park": "front_range",
        "hover": "altimeter",
        "transport": "push_displacement",
    }
    tasks = []
    for group, zh, en in EXAMPLES:
        for name in group.split():
            task = dict(model=name, zh=zh, en=en)
            if en in targets:
                default, lo, hi = targets[en]
                task["optional_metres"] = dict(
                    measure=measures[en],
                    default=default,
                    min=lo,
                    max=hi,
                    zh=f"{zh} {default} 米",
                    en=f"{en} {default} m",
                )
            if name == "arm":
                task["accepts_experience"] = True
            if name == "dual_arm":
                task["active_view"] = dict(
                    zh="换视角检查工件并取出关门",
                    en="inspect from another angle, unload and close the door",
                    generator="sim/robot/examples/view_cells.py",
                )
            if name in ("gripper", "righting", "printer_cell", "dual_arm"):
                task["gentle_place"] = dict(
                    zh="把工件摆正并轻放",
                    en="orient and gently place the part",
                    generator="sim/robot/examples/landing_cells.py",
                )
            tasks.append(task)
    # Generated workstations require an explicit output path. Keep them
    # separate from the directly loadable built-in preset names.
    from robot_station import DEPTH_STATIONS, STATIONS, PATH_KINDS, VARIABLE_KINDS, VARIANTS

    return dict(
        v=1,
        simulation=True,
        grading="model_goal",
        tasks=sorted(tasks, key=lambda t: t["model"]),
        arrange=dict(
            generator="tools/robot_teach_arrange.py",
            select="tools/robot_ask_arrange.py",
            zh="按示范重新摆放工件",
            en="arrange the parts as demonstrated",
            reference="paired RGB-D scans",
            max_examples=8,
            grading="physical_rearrangement",
            guard=dict(
                zh="先试提再按示范摆放工件",
                en="test each grip and arrange the parts as demonstrated",
                trial_efforts_n=[4.5, 8, 10.5, 14, 22],
                trial_m=0.020,
                calibrate="tools/robot_tune_guard.py",
                audit="guard",
                recovery=dict(
                    zh="先试提再按示范摆放工件，超限则复原",
                    en="test each grip and arrange the parts as demonstrated, restore on refusal",
                ),
            ),
        ),
        fixture=dict(
            generator="sim/robot/examples/fixture_cells.py",
            rigs=["cart", "skew", "arm"],
            guides=["slide", "left", "right"],
            zh="把手柄移到绿标并退销",
            en="move the handle to green and retract the pin",
            controls=["a", "b", "c"],
            sensors=["cam", "tip"],
            grading="handle_and_withdrawal",
        ),
        trajectory=dict(
            generator="tools/robot_station.py",
            path_flag="--path",
            preset_stops={
                k: [3, 5] if k in DEPTH_STATIONS else [3] for k in (*PATH_KINDS, *VARIABLE_KINDS)
            },
            teacher="tools/robot_teach_path.py",
            kinds=[*PATH_KINDS, *VARIABLE_KINDS],
            variants={k: list(VARIANTS) for k in VARIABLE_KINDS},
            servos=[3, 4, 5, 6, 7, 8],
            accepts_experience=True,
            wiring="sim/robot/examples/rewire.py",
            min_frames=2,
            max_frames=8,
            zh="按示范依次对齐工具",
            en="follow the depth path",
            reference_required=True,
            options=["--reference", "--no-reuse", "--learn-from", "--fit-motion"],
        ),
        generated=[
            dict(
                kind=kind,
                generator="tools/robot_station.py",
                file="model.json",
                zh="按深度图对齐工具" if kind in DEPTH_STATIONS else "按照片对齐位姿",
                en="align by depth" if kind in DEPTH_STATIONS else "match the pose",
                optional_views=["v0", "v1", "v2", "all"],
                reference_options=["--reference", "--demonstration"],
                **(
                    {
                        "reference_required": True,
                        "demo_flag": "--demo",
                        "accepts_experience": True,
                        "fit_motion": "--fit-motion",
                    }
                    if kind in DEPTH_STATIONS
                    else {}
                ),
            )
            for kind in STATIONS
        ],
    )
