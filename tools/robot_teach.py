"""Learn an instruction from demonstrations and corrections, using only sensor logs."""

import argparse
import json
from pathlib import Path
import sys

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "sim/robot/examples"))
import lesson


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("name", help="Short instruction name to teach")
    parser.add_argument(
        "--example",
        type=Path,
        action="append",
        default=[],
        help="Positive demonstration directory or observations.jsonl",
    )
    parser.add_argument("--load", type=Path, help="Previous lesson to refine")
    parser.add_argument(
        "--feedback",
        action="append",
        default=[],
        help="For example, 第2步圆片改为最远的 or step 2 target is wrong",
    )
    parser.add_argument(
        "--attempt", type=Path, help="Observed incorrect attempt for negative feedback"
    )
    parser.add_argument("--out", type=Path, required=True, help="New JSON lesson file")
    args = parser.parse_args()
    try:
        data = lesson.update(args.name, args.load, args.example, args.feedback, args.attempt)
        raw = (json.dumps(data, ensure_ascii=False, indent=2) + "\n").encode()
        if len(raw) > 65536:
            raise ValueError("Lesson exceeds the file size limit")
        questions = lesson.questions(data)
        reply = dict(
            ok=True,
            name=args.name,
            ready=not questions,
            questions=questions,
            program=lesson.program(data) if not questions else None,
        )
        with args.out.open("xb") as file:
            file.write(raw)
    except (ValueError, OSError, RuntimeError) as exc:
        print(json.dumps(dict(ok=False, error=str(exc)), ensure_ascii=False))
        return 2
    print(json.dumps(reply, ensure_ascii=False))
    return 0


if __name__ == "__main__":
    sys.exit(main())
