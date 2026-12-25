"""Measure KX planning on witnessed arm and rover targets and 15 straight stops.

An unsolved goal counts as a miss. A replay disagreement fails the evaluation.
Each group gets its own seeded generator, so increasing --episodes preserves
earlier cases. Run from the repository root with a built KX robot CLI.
"""
import argparse
import json
import math
from pathlib import Path
import random
import statistics
import subprocess
import tempfile


def step(ticks, **targets):
    return {"op": "step", "ticks": ticks, "set": targets}


def tape(actions):
    return "".join(json.dumps(row) + "\n" for row in actions).encode()


def run(cli, model, point=None, actions=None, record=None):
    cmd = [*cli, "run", model]
    if point is not None:
        cmd.extend(["--goal", *map(str, point)])
    if record:
        cmd.extend(["--script", record, "--require-success"])
    return subprocess.check_output(cmd, input=tape(actions or []), timeout=30)


def final(trace):
    state = json.loads(trace.splitlines()[-1])
    if not state["ok"]:
        raise RuntimeError(state["error"])
    return state


def targets(cli, model, group, seed, episodes):
    if group == "straight":
        for z in range(-9, 6):
            yield [0, 0.36, z / 4], None
        return
    spec = json.loads(model.read_bytes())
    drives = {d["id"]: d for d in spec["drives"]}
    goal = spec["goal"]
    rng = random.Random(seed)
    # Keep witness timing independent of the planner's current default horizon.
    settle = 180 + goal["hold"]
    accepted = 0
    for _ in range(episodes * 10):
        if group == "arm":
            angles = {k: rng.uniform(drives[k]["low"], drives[k]["high"])
                      for k in ("shoulder", "elbow")}
            witness = [step(180, **angles), step(settle)]
        else:
            mean, turn = rng.uniform(1, 11), rng.uniform(-2.5, 2.5)
            witness = [step(180, left=mean + turn, right=mean - turn), step(settle, left=0, right=0)]
        state = final(run(cli, model, actions=witness))
        point = [round(x, 6) for x in state["bodies"][goal["link"]]["p"]]
        proof = final(run(cli, model, point, actions=witness))["goal"]
        if proof["success"] and proof["held"] >= proof["hold"]:
            yield point, witness
            accepted += 1
            if accepted == episodes:
                return
    raise RuntimeError(f"{group} produced only {accepted} settled targets")


def evaluate(cli, model, point, witness, budget, out):
    out.mkdir()
    (out / "goal.json").write_text(json.dumps(point) + "\n")
    if witness:
        (out / "witness.jsonl").write_bytes(tape(witness))
    record = out / "actions.jsonl"
    # The solver sees only the model and requested point, never the witness tape.
    result = subprocess.run([*cli, "plan", model, "--goal", *map(str, point),
                             "--budget", str(budget), "--record", record],
                            stdout=subprocess.PIPE, timeout=60)
    (out / "plan.json").write_bytes(result.stdout)
    plan = json.loads(result.stdout)
    if (not plan["ok"] or not plan["verified"] or not 1 <= plan["rollouts"] <= budget
            or result.returncode != (0 if plan["success"] else 3)
            or record.exists() != plan["success"]):
        raise RuntimeError(f"unexpected planner response in {out}")
    if plan["success"]:
        if [json.loads(row) for row in record.read_bytes().splitlines()] != plan["actions"]:
            raise RuntimeError(f"recorded controls differ from plan in {out}")
        trace = run(cli, model, point, record=record)
    else:
        trace = run(cli, model, point, actions=plan["actions"])
    (out / "replay.jsonl").write_bytes(trace)
    end = final(trace)
    goal, best = end["goal"], plan["best"]
    speed = math.hypot(*end["bodies"][goal["link"]]["v"])
    held = goal["held"] >= goal["hold"]
    if (end["tick"] != plan["ticks"] or goal["held"] != best["held"]
            or held != plan["success"] or (held and not goal["success"])
            or math.dist(goal["point"], point) > 1e-6 or math.dist(plan["point"], point) > 1e-6
            or abs(goal["distance"] - best["distance"]) > 1e-6
            or not math.isclose(speed, best["speed"], rel_tol=1e-6, abs_tol=1e-6)):
        raise RuntimeError(f"terminal state differs from plan in {out}")
    return dict(case=out.name, point=point, success=held, rollouts=plan["rollouts"],
                error_m=goal["distance"], speed_mps=speed, held=goal["held"], tick=end["tick"])


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--kx", default="./build/kx")
    parser.add_argument("--seed", type=int, default=20261222)
    parser.add_argument("--episodes", type=int, default=8, choices=range(1, 257), metavar="1..256",
                        help="Reachable targets per random group")
    parser.add_argument("--budget", type=int, default=96, choices=range(1, 513), metavar="1..512")
    args = parser.parse_args()
    cli = [args.kx, "robot"]
    Path("build").mkdir(exist_ok=True)
    out = Path(tempfile.mkdtemp(prefix="plan.", dir="build"))
    summary = dict(directory=str(out), kx=args.kx, seed=args.seed, episodes=args.episodes,
                   budget=args.budget, groups={})
    try:
        for name in ("arm", "rover"):
            source = subprocess.check_output([*cli, "describe", name], timeout=10)
            (out / (name + ".json")).write_bytes(source)
        with (out / "results.jsonl").open("w") as log:
            for group in ("arm", "rover", "straight"):
                model = out / ("arm.json" if group == "arm" else "rover.json")
                results = []
                for i, (point, witness) in enumerate(targets(cli, model, group, args.seed, args.episodes)):
                    folder = out / f"{group}-{i:03d}"
                    row = evaluate(cli, model, point, witness, args.budget, folder)
                    log.write(json.dumps(row) + "\n")
                    results.append(row)
                errors = [r["error_m"] for r in results if r["success"]]
                summary["groups"][group] = dict(
                    solved=len(errors), trials=len(results), replayed=len(results),
                    median_rollouts=statistics.median(r["rollouts"] for r in results),
                    median_solved_error_m=statistics.median(errors) if errors else None)
    except (OSError, subprocess.SubprocessError, ValueError, RuntimeError) as exc:
        parser.exit(1, f"evaluation failed ({out}): {exc}\n")
    (out / "summary.json").write_text(json.dumps(summary, indent=2) + "\n")
    print(json.dumps(summary))


if __name__ == "__main__":
    main()
