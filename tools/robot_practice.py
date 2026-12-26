"""Run fresh KX episodes and carry a verified policy memory between them."""
from contextlib import redirect_stdout
import hashlib
import io
import json
import os
from pathlib import Path
import stat
import sys
import tempfile

import robot_agent as agent


MAX_MEMORY = 1024 * 1024


def arguments(argv):
    parser = agent.Parser(
        description=__doc__, allow_abbrev=False,
        usage="%(prog)s MODEL --out NEW [options] -- COMMAND [ARGS...]",
        epilog="Per-round options include --kx, --seed, --noise-mm, --dropout, "
               "--max-actions, --max-ticks, --max-line-bytes, --timeout. "
               "The runner supplies --save and optional --load to the policy.")
    parser.add_argument("--rounds", type=int, default=8, help="Attempt limit, 1 to 64")
    parser.add_argument("--load", type=Path, action="append", help="Initial policy memory")
    names = parser.add_mutually_exclusive_group()
    names.add_argument("--show-scene-name", action="store_true", help="Expose the original scene label")
    names.add_argument("--hide-scene-name", action="store_true", help="Use the label episode (default)")
    split = argv.index("--") if "--" in argv else len(argv)
    local, shared = parser.parse_known_args(argv[:split])
    if not 1 <= local.rounds <= 64:
        parser.error("--rounds must be in [1, 64]")
    if len(local.load or []) > 1:
        parser.error("Supply at most one initial --load")
    args = agent.arguments(shared + argv[split:])
    if any(arg.split("=", 1)[0] in ("--load", "--save") for arg in args.command):
        parser.error("The practice runner manages the policy's --load and --save paths")
    args.hide_scene_name = not local.show_scene_name
    args.load = local.load[0] if local.load else None
    args.rounds = local.rounds
    return args


def digest(data):
    return hashlib.sha256(data).hexdigest() if data is not None else None


def write_new(path, data):
    with path.open("xb") as dest:
        dest.write(data)


def memory(path):
    # A FIFO could block indefinitely on open. Only accept a regular file
    # and bound reads even if the file changes after the initial stat.
    try:
        flags = (os.O_RDONLY | getattr(os, "O_NOFOLLOW", 0) | getattr(os, "O_NONBLOCK", 0)
                 | getattr(os, "O_BINARY", 0))
        fd = os.open(path, flags)
        with os.fdopen(fd, "rb") as stream:
            info = os.fstat(fd)
            if not stat.S_ISREG(info.st_mode) or info.st_nlink != 1:
                raise agent.Failure("invalid_memory_file")
            raw = stream.read(MAX_MEMORY + 1)
        if len(raw) > MAX_MEMORY:
            raise agent.Failure("memory_too_large")
        obj = agent.decode(raw, "memory")
        if not obj:
            raise agent.Failure("empty_memory")
        # Reject non-finite values such as a decimal exponent overflowing float.
        json.dumps(obj, allow_nan=False)
        return raw
    except FileNotFoundError as exc:
        raise agent.Failure("missing_memory") from exc
    except OSError as exc:
        raise agent.Failure("invalid_memory_file") from exc
    except (ValueError, RecursionError) as exc:
        raise agent.Failure("memory_bad_json") from exc


def episode(args, model, folder, prior):
    options = [str(model), "--out", str(folder), "--kx", args.kx]
    for key in ("seed", "noise_mm", "dropout", "max_actions", "max_ticks", "max_line_bytes", "timeout"):
        options.extend(["--" + key.replace("_", "-"), str(getattr(args, key))])
    if args.hide_scene_name:
        options.append("--hide-scene-name")
    policy = [*args.command, "--save", str(folder.absolute() / "candidate.json")]
    # Never hand the policy a caller's original file or a previous result.
    with tempfile.TemporaryDirectory(dir=args.out, prefix=".input-") as temp:
        copy = Path(temp).absolute() / "memory.json"
        if prior is not None:
            write_new(copy, prior)
            policy.extend(["--load", str(copy)])
        captured = io.StringIO()
        with redirect_stdout(captured):
            code = agent.main([*options, "--", *policy])
        result = json.loads(captured.getvalue())
        if prior is not None and code != 2:
            write_new(folder / "input.json", prior)
            try:
                unchanged = memory(copy) == prior
            except agent.Failure:
                unchanged = False
            if not unchanged:
                result.update(error="input_changed", success=False)
                code = 3
    return code, result


def practice(args, report, prior):
    source = args.model
    report["error"] = None
    code = 3
    for index in range(1, args.rounds + 1):
        folder = args.out / f"round-{index:02d}"
        row = dict(round=index, directory=str(folder), success=False, accepted=False,
                   input_sha256=digest(prior), memory_sha256=None)
        report["rounds"].append(row)
        report["attempts"] = index
        try:
            status, result = episode(args, source, folder, prior)
            for key in ("error", "actions", "scans", "tick", "passed", "goal", "replay_identical",
                        "actions_sha256", "observations_sha256"):
                row[key] = result.get(key)
            if "score" in result:
                row["score"] = result["score"]
            if status == 2:
                code = 2
                raise agent.Failure(result["error"])
            # Pin subsequent rounds to the exact first model, even if a
            # caller edits the original path between attempts.
            snapshot = folder / "model.json"
            if result["phase"] != "model":
                row["model_sha256"] = digest(snapshot.read_bytes())
                if index == 1:
                    source = snapshot
                    report["model_sha256"] = row["model_sha256"]
                elif row["model_sha256"] != report["model_sha256"]:
                    raise agent.Failure("model_changed")
            eligible = (status == 0 and result["success"] and result["error"] is None
                        or status == 3 and not result["success"] and result["error"] == "goal_not_held")
            if not eligible or not result["replay_identical"]:
                raise agent.Failure(result["error"] or "unverified_episode")
            prior = memory(folder / "candidate.json")
            row.update(accepted=True, success=result["success"], memory_sha256=digest(prior))
            report["error"] = result["error"]
            if row["success"]:
                report["success"] = True
                code = 0
                break
        except (agent.Failure, OSError) as exc:
            row["error"] = report["error"] = str(exc)
            break
    if prior is not None:
        write_new(args.out / "memory.json", prior)
        report["memory_sha256"] = digest(prior)
    return code


def main(argv):
    args = arguments(argv)
    report = dict(v=1, directory=str(args.out), attempts=0, success=False, error=None,
                  seed=args.seed, noise_mm=args.noise_mm, dropout=args.dropout,
                  hide_scene_name=args.hide_scene_name, max_rounds=args.rounds,
                  max_actions=args.max_actions, max_ticks=args.max_ticks,
                  max_line_bytes=args.max_line_bytes, timeout=args.timeout,
                  memory_sha256=None, rounds=[])
    try:
        prior = memory(args.load) if args.load else None
        args.out.mkdir(parents=True, exist_ok=False)
    except (agent.Failure, OSError) as exc:
        print(json.dumps(dict(report, error=str(exc) if isinstance(exc, agent.Failure) else "output_unavailable")))
        return 2
    try:
        code = practice(args, report, prior)
        raw = json.dumps(report, separators=(",", ":")) + "\n"
        write_new(args.out / "summary.json", raw.encode())
        sys.stdout.write(raw)
        return code
    except OSError as exc:
        print(json.dumps(dict(report, success=False, error="output_unavailable", detail=str(exc))))
        return 3


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
