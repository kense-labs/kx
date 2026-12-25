"""Compile a bounded Chinese or English task into a complete KX action list."""

import json
import re
import sys


MAX_ACTIONS = 8
MAX_CHARS = 4096
COLORS = ("red", "blue", "gold", "green", "violet")
POSITIONS = ("leftmost", "rightmost", "nearest", "farthest")
REFERENCES = frozenset(COLORS + POSITIONS)
FIELDS = {"press": ("key",), "push": ("puck", "target"), "sort": ("part",)}
PARTS = ("red", "green", "blue", "leftmost", "middle", "rightmost")


class TaskError(ValueError):
    """An invalid program has no executable prefix."""

    def __init__(self, code, step=None):
        self.code = code
        self.step = step
        super().__init__(code if step is None else f"{code} at action {step}")


def validate(program):
    """Return fresh canonical records. References stay symbolic until sensing."""
    if not isinstance(program, list):
        raise TaskError("expected_array")
    if not program:
        raise TaskError("empty_task")
    if len(program) > MAX_ACTIONS:
        raise TaskError("too_many_actions")
    result = []
    for i, action in enumerate(program, 1):
        if not isinstance(action, dict):
            raise TaskError("invalid_action", i)
        op = action.get("op")
        if not isinstance(op, str) or op not in FIELDS:
            raise TaskError("unknown_operation", i)
        if action.keys() != {"op", *FIELDS[op]}:
            raise TaskError("invalid_fields", i)
        if op == "sort" and len(program) != 1:
            raise TaskError("one_sort_per_batch", i)
        allowed = PARTS if op == "sort" else REFERENCES
        row = {"op": op}
        for field in FIELDS[op]:
            value = action[field]
            if not isinstance(value, str) or value not in allowed:
                raise TaskError("invalid_reference", i)
            row[field] = value
        result.append(row)
    return result


def spatial(program):
    """Require references which a table with no colour channel can resolve."""
    result = validate(program)
    for i, action in enumerate(result, 1):
        op = action["op"]
        if op == "sort" or any(action[key] not in POSITIONS for key in FIELDS[op]):
            raise TaskError("depth_requires_table_positions", i)
    return result


def unique_fields(pairs):
    row = dict(pairs)
    if len(row) != len(pairs):
        raise TaskError("duplicate_field")
    return row


ZH = {c + ending: name for c, name in zip("红蓝金绿紫", COLORS) for ending in ("", "色")}
ZH.update(dict.fromkeys(("最左边", "最左侧", "最左", "左边", "左侧"), "leftmost"))
ZH.update(dict.fromkeys(("最右边", "最右侧", "最右", "右边", "右侧"), "rightmost"))
ZH.update(dict.fromkeys(("最近", "最下方", "最下面", "最靠下", "最下"), "nearest"))
ZH.update(dict.fromkeys(("最远", "最上方", "最上面", "最靠上", "最上"), "farthest"))
EN = {name: name for name in REFERENCES}
EN.update(
    left="leftmost",
    right="rightmost",
    bottommost="nearest",
    topmost="farthest",
    closest="nearest",
    furthest="farthest",
    purple="violet",
)


def options(names):
    return "(?:" + "|".join(re.escape(k) for k in sorted(names, key=len, reverse=True)) + ")"


Z, E = options(ZH), options(EN)
ZH_KEY = re.compile(rf"({Z})(?:的?(?:键|按键|按钮))?")
EN_KEY = re.compile(rf"(?:the )?({E})(?: key| button)?")
SOURCE = rf"({Z})的?(?:圆片|圆盘)"
DESTINATION = rf"({Z})的?目标(?:区域|区)?"
ZH_PUSH = re.compile(rf"(?:把|将)?{SOURCE}推(?:到|至|入){DESTINATION}")
ZH_MOVE = re.compile(rf"推{SOURCE}(?:到|至|入){DESTINATION}")
EN_PUSH = re.compile(
    rf"push (?:the )?({E}) (?:puck|disc|disk) (?:to|into|onto) "
    rf"(?:the )?({E}) target(?: area| zone)?"
)

ZH_PART = rf"({Z}|中间|中央)的?(?:方块|工件|积木|零件)"
ZH_SORT = re.compile(rf"(?:分拣|拣出|挑出)(?:传送带上的?)?{ZH_PART}")
ZH_DIVERT = re.compile(rf"(?:把|将)(?:传送带上的?)?{ZH_PART}(?:推入|推到|送入|送到)(?:侧盘|侧槽|收集槽)")
EN_SORT = re.compile(
    rf"(?:sort|divert) (?:the )?({E}|middle|center) (?:block|part|cube)"
    rf"(?: (?:to|into) (?:the )?side tray)?"
)

COUNTS = dict(zip("一二三四五六七八九十", range(1, 11)), 两=2, once=1, twice=2, thrice=3)
COUNTS.update(zip("one two three four five six seven eight nine ten".split(), range(1, 11)))
ZH_COUNT = r"([一二两三四五六七八九十]|[1-9][0-9]?)(?:次|下)"
EN_COUNT = re.compile(
    r" (once|twice|thrice|(?:one|1) time|"
    r"(?:two|three|four|five|six|seven|eight|nine|ten|[2-9]|[1-9][0-9]) times)$"
)
PREFIX = re.compile(r"^(?:please (?:first(?:, | ))?|first(?:, | )|请(?:首先|先)?|首先|先)")
# A connector can stand alone or follow one punctuation mark.
NEXT = r"(?:然后|接着|再|最后|\b(?:and then|then|next|finally|and(?= (?:press|push)))\b)"
SEPARATOR = re.compile(rf"[，,；;。.] *(?:{NEXT})?|{NEXT}", re.ASCII)


def presses(clause, step):
    repeat = None
    if clause.startswith("press "):
        body = clause[6:]
        ending = EN_COUNT.search(body)
        if ending:
            repeat = ending[1].split()[0]
            body = body[: ending.start()]
        keys = body.split(" and ")
        pattern, names = EN_KEY, EN
    else:
        verb = re.match(r"(连续|重复|依次)?按下?", clause)
        if not verb:
            raise TaskError("unrecognized_action", step)
        body = clause[verb.end() :]
        before = re.match(ZH_COUNT, body)
        if before:
            repeat = before[1]
            body = body[before.end() :]
        ending = re.search(ZH_COUNT + "$", body)
        if ending:
            if repeat:
                raise TaskError("ambiguous_repeat", step)
            repeat = ending[1]
            body = body[: ending.start()]
        if verb[1] in ("连续", "重复") and not repeat:
            raise TaskError("missing_repeat", step)
        keys = body.split("、")
        if verb[1] == "依次" and re.fullmatch("[红蓝金绿紫]+", body):
            keys = list(body)
        pattern, names = ZH_KEY, ZH
    if repeat and len(keys) != 1:
        raise TaskError("ambiguous_repeat", step)
    count = 1 if not repeat else int(repeat) if repeat.isdecimal() else COUNTS[repeat]
    if step - 1 + count * len(keys) > MAX_ACTIONS:
        raise TaskError("too_many_actions", step)
    result = []
    for key in keys:
        match = pattern.fullmatch(key)
        if not match:
            raise TaskError("invalid_key", step + len(result))
        result.extend(dict(op="press", key=names[match[1]]) for _ in range(count))
    return result


def compile_task(text):
    """Parse one instruction or an explicit JSON array, without executing it."""
    if not isinstance(text, str):
        raise TaskError("expected_text")
    if len(text) > MAX_CHARS:
        raise TaskError("instruction_too_long")
    text = text.strip()
    if not text:
        raise TaskError("empty_task")
    if text[0] in "[{":
        try:
            return validate(json.loads(text, object_pairs_hook=unique_fields))
        except (json.JSONDecodeError, RecursionError) as exc:
            raise TaskError("bad_json") from exc

    text = re.sub(r"\s+", " ", text.lower())
    text = re.sub(r"(?<=[\u4e00-\u9fff0-9、]) (?=[\u4e00-\u9fff0-9、])", "", text)
    text = PREFIX.sub("", text, count=1)
    text = re.sub(r"[。.!！]$", "", text).strip()
    program = []
    start = 0
    final = False
    for separator in [*SEPARATOR.finditer(text), None]:
        step = len(program) + 1
        clause = text[start : separator.start() if separator else len(text)].strip()
        if not clause or (final and separator):
            raise TaskError("invalid_sequence", step)
        pair = ZH_PUSH.fullmatch(clause) or ZH_MOVE.fullmatch(clause)
        if pair:
            program.append(dict(op="push", puck=ZH[pair[1]], target=ZH[pair[2]]))
        elif pair := EN_PUSH.fullmatch(clause):
            program.append(dict(op="push", puck=EN[pair[1]], target=EN[pair[2]]))
        elif part := ZH_SORT.fullmatch(clause) or ZH_DIVERT.fullmatch(clause):
            program.append(dict(op="sort", part=ZH.get(part[1], "middle")))
        elif part := EN_SORT.fullmatch(clause):
            program.append(dict(op="sort", part=EN.get(part[1], "middle")))
        else:
            program.extend(presses(clause, step))
        if len(program) > MAX_ACTIONS:
            raise TaskError("too_many_actions", step)
        if separator:
            start = separator.end()
            final = separator[0].endswith(("最后", "finally"))
    return validate(program)


def main(argv):
    if argv in (["--help"], ["-h"]):
        print("python3 instructions.py [INSTRUCTION | JSON_ARRAY | -]")
        return 0
    try:
        text = sys.stdin.read(MAX_CHARS + 1) if not argv or argv == ["-"] else " ".join(argv)
        program = compile_task(text)
    except (TaskError, UnicodeError) as exc:
        reply = dict(ok=False, error=getattr(exc, "code", "invalid_text"))
        if getattr(exc, "step", None) is not None:
            reply["step"] = exc.step
        print(json.dumps(reply))
        return 2
    print(json.dumps(dict(ok=True, program=program)))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
