"""Admission and evidence checks for teaching a multi-object placement rule."""

from hashlib import sha256
from pathlib import Path
import json
import robot_agent as agent
import arrange_vision

# A failed last lift can require undoing five earlier moves.
RECOVERY_ACTIONS = 8192
RECOVERY_TICKS = 48000
MAX_EXAMPLES = 8
MAX_LESSON = 8 << 20


def validate(reference):
    if (
        not isinstance(reference, dict)
        or set(reference) != {"examples"}
        or not isinstance(reference["examples"], list)
        or not 1 <= len(reference["examples"]) <= MAX_EXAMPLES
    ):
        raise ValueError("invalid_arrange_examples")
    for pair in reference["examples"]:
        if not isinstance(pair, dict) or set(pair) != {"before", "after"}:
            raise ValueError("invalid_arrange_pair")
        for image in pair.values():
            if (
                not agent.valid_scan(dict(scan=image), arrange_vision.SCAN)
                or image["fov_y"] != 0.96
                or image["aspect"] != 1.6
            ):
                raise ValueError("invalid_arrange_frame")
    return reference


def validate_scene(scene, task):
    if task == "guard":
        import guard_audit

        guard_audit.validate(scene)
    else:
        import arrange_audit

        arrange_audit.validate(scene)


def grade(row, kx, folder, events):
    if row["method"] not in ("arrange", "guard"):
        raise ValueError("invalid_arrange_method")
    infer = next((e for e in events if e["event"] == "infer"), {})
    plan = next((e for e in events if e["event"] == "plan"), {})
    raw = (Path(folder) / "reference.json").read_bytes()
    row["lesson"] = dict(
        sha256=sha256(raw).hexdigest(),
        examples=len(json.loads(raw)["examples"]),
        alternatives=infer.get("alternatives"),
        rules=infer.get("rules", []),
        destinations=plan.get("destinations"),
        planned_lifts=plan.get("lifts"),
        confirmed=sum(e["event"] == "confirm" for e in events),
    )
    if row["method"] == "arrange":
        import arrange_audit

        arrange_audit.grade(row, kx, folder)
        return

    import guard_audit

    root = Path(folder)
    audit = guard_audit.audit(kx, root / "model.json", root / "actions.jsonl")
    row["guard"] = audit
    row["probes"] = [
        e for e in events if e["event"] in {"probe", "commit", "withdraw", "margin"}
    ]
    recovery = next((e for e in events if e["event"] == "restoring"), None)
    if recovery is not None:
        confirmations = sum(e["event"] == "restore_confirm" for e in events)
        complete = any(e["event"] == "restored" for e in events)
        count = recovery["lifts"]
        path = [(t["piece"], t["source"], t["destination"]) for t in audit["transfers"]]
        outcomes = [a["outcome"] for a in audit["attempts"]]
        reversed_path = [(p, dst, src) for p, src, dst in reversed(path[:count])]
        row["recovery"] = dict(
            planned=count,
            confirmed=confirmations,
            restored=bool(
                complete
                and confirmations == count
                and audit["clean_stop"]
                and audit["initial"] == audit["occupancy"]
                and outcomes
                == ["transferred"] * count + ["returned"] + ["transferred"] * count
                and path[count:] == reversed_path
            ),
        )
    if row["success"] and not audit["success"]:
        row.update(success=False, error="guard_failed")
