"""Reconstruct timing, every action and the memory chain without the simulator."""

import argparse
from contextlib import ExitStack
import hashlib
import json
from pathlib import Path
import sys

import robot_agent as agent
import robot_decisions as trace
import robot_rhythm as rhythm

policy = rhythm.policy


def replay(directory, program, previous):
    raw = trace.read(directory / "input.json", trace.MAX_MODEL, optional=True)
    if previous is not None and previous != raw:
        raise trace.Mismatch("broken_memory_chain")
    prior = agent.decode(raw, "prior") if raw is not None else None
    tick = count = 0
    with ExitStack() as stack:
        actions, states = [
            stack.enter_context(trace.regular(directory / (name + ".jsonl"), n))
            for name, n in (("actions", trace.MAX_COMMAND * 4096), ("observations", trace.MAX_FRAME * 4097))
        ]

        def read(action):
            nonlocal tick, count
            if action is not None:
                if trace.line(actions, trace.MAX_COMMAND) != (policy.encode(action) + "\n").encode():
                    raise trace.Mismatch("action_mismatch")
                tick += action["ticks"]
                count += 1
            sample = trace.line(states, trace.MAX_FRAME)
            state = agent.decode(sample, "observation")
            if state.get("ok") is not True or state.get("scene") != "episode":
                raise trace.Invalid("invalid_observation")
            agent.check_observation(sample, tick, None, action)
            if (
                "switches" not in state
                or type(state["tick"]) is not int
                or any(
                    not trace.number(v)
                    for d in state["drives"].values()
                    for k, v in d.items()
                    if k != "type"
                )
            ):
                raise trace.Invalid("invalid_measurement")
            return state

        learned, feedback = policy.conduct(program, prior, read)
        if actions.read(1) or states.read(1):
            raise trace.Mismatch("trailing_data")
    if trace.read(directory / "policy.stderr", trace.MAX_LOG) != (policy.encode(feedback) + "\n").encode():
        raise trace.Mismatch("feedback_mismatch")
    expected = (policy.encode(learned) + "\n").encode()
    if trace.read(directory / "candidate.json", trace.MAX_MODEL) != expected:
        raise trace.Mismatch("memory_mismatch")
    return expected, dict(
        mode=feedback["mode"],
        tick=tick,
        actions=count,
        judged_against_program=feedback["score"],
        memory_sha256=hashlib.sha256(expected).hexdigest(),
    )


def verify(directory):
    program = policy.check_score(rhythm.read_spec(directory / "program.json", "program"))
    prev = None
    trials = []
    folders = sorted(directory.glob("round-*"))
    if not 1 <= len(folders) <= 64:
        raise trace.Invalid("missing_rounds")
    for i, d in enumerate(folders, 1):
        if d.name != f"round-{i:02d}" or d.is_symlink() or not d.is_dir():
            raise trace.Invalid("invalid_round")
        prev, row = replay(d, program, prev)
        trials.append(row)
    if trace.read(directory / "memory.json", trace.MAX_MODEL) != prev:
        raise trace.Mismatch("final_memory_mismatch")
    return dict(ok=True, rounds=trials, program_sha256=policy.score_id(program))


def main(argv=None):
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("directory", type=Path)
    a = p.parse_args(argv)
    try:
        report = verify(a.directory)
    except (agent.Failure, trace.Invalid, trace.Mismatch, KeyError, TypeError, ValueError, OSError) as exc:
        print(json.dumps(dict(ok=False, error=str(exc))))
        return 3
    print(json.dumps(report))
    return 0


if __name__ == "__main__":
    sys.exit(main())
