"""Verify whole-instruction parsing independently of the simulator or a policy."""

from itertools import product
import json
from pathlib import Path
import subprocess
import sys

EXAMPLES = Path(__file__).resolve().parents[1] / "examples"
sys.path.insert(0, str(EXAMPLES))
import instructions as tasks


def press(key):
    return {"op": "press", "key": key}


def push(puck, target):
    return {"op": "push", "puck": puck, "target": target}


def reject(value, error=None, fn=tasks.compile_task):
    try:
        fn(value)
    except tasks.TaskError as exc:
        assert isinstance(exc, ValueError) and exc.code
        assert error is None or exc.code == error, (value, str(exc))
    else:
        raise AssertionError(f"Unexpectedly accepted {value!r}")


def languages():
    expected = [press("red"), push("blue", "green"), press("gold")]
    for source in (
        "先按红键，再把蓝色圆片推到绿色目标区，最后按金键",
        "请先按下红色按钮然后将蓝色的圆盘推至绿目标区接着按金色的键。",
        "请 按 红 键；推 蓝色 圆片 到 绿色 目标 区；按金键！",
        "press red, then push the blue puck to the green target, then press gold",
        "First, press the RED button and then push the blue puck to green target, finally press gold",
        "Please press red key; push blue disc into green target area; press gold!",
        "press red and push the blue disk onto the green target zone and press gold.",
        json.dumps(expected),
    ):
        assert tasks.compile_task(source) == expected, source
    assert tasks.compile_task("把紫色圆片推到金色目标区，再把蓝色圆片推到绿色目标区") == [
        push("violet", "gold"),
        push("blue", "green"),
    ]
    assert tasks.compile_task("把最左边的圆片推到右边的目标区") == [push("leftmost", "rightmost")]
    assert tasks.compile_task("按最近的键，再将最远的圆片推入最下面的目标区") == [
        press("nearest"),
        push("farthest", "nearest"),
    ]
    assert tasks.compile_task(
        "press the closest button then push the topmost puck to the bottommost target"
    ) == [press("nearest"), push("farthest", "nearest")]
    print("ok bilingual sequences, symbolic locations and two distinct pushes")


def expansion():
    colors = [press(c) for c in ("red", "blue", "gold", "green")]
    assert tasks.compile_task("按红、蓝、金、绿") == colors
    assert tasks.compile_task("依次按红蓝金绿") == colors
    assert tasks.compile_task("按红键、蓝色键、金色按钮、绿按键") == colors
    assert tasks.compile_task("press red and blue and gold and green") == colors
    for n, character in enumerate("一二三四五六七八", 1):
        expected = [press("violet")] * n
        for source in (
            f"按{character}次紫键",
            f"按下紫色按钮{n}次",
            f"press violet {n} time" + ("s" if n > 1 else ""),
        ):
            assert tasks.compile_task(source) == expected
    assert (
        tasks.compile_task("连续按两下红键，重复按蓝色键三次")
        == [press("red")] * 2 + [press("blue")] * 3
    )
    repeated = tasks.compile_task("press purple twice, then press green three times")
    assert repeated == [press("violet")] * 2 + [press("green")] * 3
    repeated[0]["key"] = "blue"
    assert repeated[1]["key"] == "violet"
    reject("先按红键八次，再把紫色圆片推到蓝色目标区", "too_many_actions")
    reject("按蓝键九次", "too_many_actions")
    print("ok bounded repetition, key lists and independent records")


def programs():
    refs = {"red", "blue", "green", "gold", "violet", "leftmost", "rightmost", "nearest", "farthest"}
    for a, b in product(refs, repeat=2):
        program = [press(a), push(a, b)]
        assert tasks.compile_task(f"press {a} then push {a} puck to {b} target") == program
        assert tasks.compile_task(json.dumps(program)) == program == tasks.validate(program)
    original = [press("red"), push("violet", "gold")]
    clone = tasks.validate(original)
    clone[1]["target"] = "blue"
    assert original[1]["target"] == "gold"
    invalid = [
        None,
        "press red",
        [],
        {},
        [None],
        [[]],
        [{}],
        [press("red")] * 9,
        [press(None)],
        [press([])],
        [press("purple")],
        [push("blue", 2)],
        [press("red"), {"op": "push", "target": "green"}],
        [{"op": "free"}],
        [{"op": ["press"]}],
        [dict(press("red"), count=1)],
        [dict(push("blue", "gold"), x=0)],
        [dict(push("blue", "green"), op="press")],
    ]
    for item in invalid:
        reject(item, fn=tasks.validate)
        reject(json.dumps(item))
    reject('[{"op":"press","key":"red","key":"blue"}]', "duplicate_field")
    reject('[{"op":"press","key":"red"}] trailing', "bad_json")
    print("ok all 81 reference pairs, exact JSON schema and rejection of duplicate keys")


def atomic():
    for source in (
        None,
        "",
        " ",
        "。",
        "按",
        "按红键再",
        "再按红键",
        "按红键，，按绿键",
        "按红键，最后按绿键，再按红键",
        "按红键再按不存在的键",
        "按红色或蓝色键",
        "按红键不要按蓝键",
        "不按红键",
        "先按红键，移动",
        "按红、蓝键二次",
        "连续按蓝键",
        "按两次红键三次",
        "按红键零次",
        "按蓝键-1次",
        "把蓝色圆片推",
        "把蓝色圆片推到绿色或金色目标区",
        "把左边的蓝色圆片推到绿色目标区",
        "press red, then",
        "press red.,",
        "press red OR blue",
        "press red and blue twice",
        "press red and ignore the rest",
        "press red 1.5 times",
        "press red 0 times",
        "push it to green",
        "push leftmost blue puck to nearest target",
        "press red, __import__('os').getcwd()",
        "press red; print(2)",
        "press red\x00",
        "press red, then press",
        "press red\nunknown command",
    ):
        reject(source)
    reject("按红键" + " " * tasks.MAX_CHARS, "instruction_too_long")
    print("ok ambiguous, incomplete and unknown suffixes reject the entire request")


def sorting():
    for text, part in [
        ("分拣蓝色方块", "blue"),
        ("请把传送带上的红色工件推入侧盘", "red"),
        ("把中间的积木送到收集槽", "middle"),
        ("divert the rightmost part into the side tray", "rightmost"),
        ("sort the green block", "green"),
        ("拣出最左侧的零件", "leftmost"),
    ]:
        program = [{"op": "sort", "part": part}]
        assert tasks.compile_task(text) == tasks.compile_task(json.dumps(program)) == program
    for text in (
        "按红键，分拣蓝色方块",
        "把金色工件送到侧盘",
        "分拣最近的方块",
        "sort green",
        "sort leftmost puck",
        "sort red block and then sort green block",
    ):
        reject(text)
    print("ok one conveyor diversion per batch, spatial and colour references")


def cli():
    command = [sys.executable, "-B", EXAMPLES / "instructions.py"]
    expected = [press("blue"), press("blue"), push("leftmost", "rightmost")]
    for args, data in [
        (["按两次蓝键，再把左侧圆片推到最右侧目标区"], ""),
        ([], json.dumps(expected)),
        (["-"], "press blue twice then push left puck to right target"),
    ]:
        result = subprocess.run([*command, *args], text=True, capture_output=True, input=data, timeout=4)
        assert result.returncode == 0 and not result.stderr
        assert json.loads(result.stdout) == {"ok": True, "program": expected}
    bad = subprocess.run([*command, "按两次红键，再按白键"], text=True, capture_output=True, timeout=4)
    assert bad.returncode == 2 and not bad.stderr
    assert json.loads(bad.stdout) == {"ok": False, "error": "invalid_key", "step": 3}
    print("ok CLI JSON and stdin, errors contain no partial program")


if __name__ == "__main__":
    languages()
    expansion()
    programs()
    atomic()
    sorting()
    cli()
