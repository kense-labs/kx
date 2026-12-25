"""Practice a timed sequence on an unfamiliar bank of physical actuators."""

from contextlib import redirect_stdout
import hashlib
import io
import json
from pathlib import Path
import random
import re
import sys
from tempfile import TemporaryDirectory

import robot_agent as agent
import robot_decisions as trace
import robot_practice as practice

EXAMPLES = Path(__file__).resolve().parents[1] / "sim/robot/examples"
sys.path.insert(0, str(EXAMPLES))
import chimes
import keyboard
import recital
import tempo
import rhythm_policy as policy
from switch_trace import Edges


def cycle(seed):
    """An independent, denser pattern for a production run."""
    rng = random.Random(seed)
    events = []
    for i in range(8):
        t = 60 + rng.randrange(0, 60, 12)
        for _ in range(7):
            duration = rng.choice((21, 25, 30, 35, 42, 59, 70))
            events.append(dict(key=f"k{i}", start=t, stop=t + duration))
            t += duration + rng.choice((24, 29, 38, 57, 80))
    events.sort(key=lambda e: e["start"])
    return dict(events=events, tolerance=2, end=max(e["stop"] for e in events) + 126)


def events_only(path):
    """Read timings, discarding motor settings and all model-specific data."""
    decoder = Edges()
    edges = []
    with trace.regular(path, trace.MAX_FRAME * 24001) as stream:
        for i in range(24002):
            raw = trace.line(stream, trace.MAX_FRAME)
            if not raw:
                break
            if i > 24000:
                raise ValueError("Too many observations")
            obs = agent.decode(raw, "example")
            if not obs.keys() <= agent.HEADER | agent.SENSORS.keys():
                raise ValueError("Use sensor-only observations from one performance")
            edges.extend(decoder.observe(obs))
            if len(edges) > 512:
                raise ValueError("Too many events")
    events = [
        dict(key=key, start=a, stop=b) for key, track in policy.pulses(edges).items() for a, b in track
    ]
    if any(e["stop"] is None for e in events):
        raise ValueError("The example ends with a key held down")
    events.sort(key=lambda e: (e["start"], e["key"]))
    return policy.check_score(dict(events=events, end=decoder.tick, tolerance=2))


def edit(score, feedback):
    """Apply each edit to its original 1-based event index, then sort once."""
    result = json.loads(json.dumps(score))
    for message in feedback:
        m = re.fullmatch(r"第(\d+)(?:个音|次|个动作)(提前|推迟|延长|缩短)(\d+)步", message)
        if m:
            index, verb, amount = m.groups()
            verb = {"提前": "earlier", "推迟": "later", "延长": "longer", "缩短": "shorter"}[verb]
        else:
            m = re.fullmatch(r"(?:note|event) (\d+) (earlier|later|longer|shorter) (\d+) ticks?", message)
            if not m:
                raise ValueError("Use '第3个音提前4步' or 'event 3 earlier 4 ticks'")
            index, verb, amount = m.groups()
        if not 1 <= int(index) <= len(result["events"]) or not 1 <= int(amount) <= result["end"]:
            raise ValueError("Invalid event index or time adjustment")
        ev = result["events"][int(index) - 1]
        delta = int(amount) * (-1 if verb in ("earlier", "shorter") else 1)
        if verb in ("earlier", "later"):
            ev["start"] += delta
        ev["stop"] += delta
    result["events"].sort(key=lambda e: e["start"])
    return policy.check_score(result)


def read_spec(path, name):
    return agent.decode(trace.read(path, 262144), name)


def respond(previous, feedback):
    if len(feedback) != 1 or feedback[0] not in tempo.DIRECTION:
        raise ValueError("Give one response, 整体太快 or 整体太慢")
    score = policy.check_score(read_spec(previous / "program.json", "program"))
    record = trace.read(previous / "tempo.json", 262144, optional=True)
    base, history = score, []
    if record is not None:
        progress = agent.decode(record, "tempo")
        base, history = progress["base"], progress["history"]
        earlier, expected = tempo.search(base, history)
        if expected != progress or earlier != score:
            raise ValueError("Tempo history does not match the performed program")
    rounds = sorted(previous.glob("round-*"))
    if not rounds or rounds[-1].is_symlink():
        raise ValueError("Missing last performance")
    observed = events_only(rounds[-1] / "observations.jsonl")
    edges = sorted(
        (e[part], e["key"], part == "start") for e in observed["events"] for part in ("start", "stop")
    )
    result, _ = policy.evaluate(score, edges, observed["end"])
    if not result["success"]:
        raise ValueError("Finish learning the previous program before adjusting its tempo")
    direction = "too fast" if tempo.DIRECTION[feedback[0]] > 0 else "too slow"
    return tempo.search(base, [*history, direction])


def prepare(a):
    built_in = a.machine in (*keyboard.KINDS, "chimes")
    if not built_in and (a.rig or a.wiring):
        raise ValueError("--rig and --wiring apply only to the supplied mechanisms")
    if a.machine == "chimes":
        scene = chimes.machine(a.rig, a.wiring)
    elif built_in:
        scene = keyboard.machine(a.machine, a.rig, a.wiring)
    else:
        scene = read_spec(Path(a.machine), "machine")
    coaching = None
    if a.respond:
        target, coaching = respond(a.respond, a.feedback)
        if not a.load:
            a.load = a.respond / "memory.json"
    elif a.score:
        target = policy.check_score(read_spec(a.score, "score"))
    elif a.imitate:
        target = events_only(a.imitate)
    elif a.pattern is not None:
        target = cycle(a.pattern)
    else:
        target = policy.check_score(scene["score"] if "score" in scene else recital.song())
    corrected = target if a.respond else edit(target, a.feedback)
    # This is a separate grading contract. Never hand it to the learner.
    expected = policy.check_score(read_spec(a.expect, "expect")) if a.expect else corrected
    motors = sorted(d["id"] for d in scene["drives"] if d["type"] != "weld" and not d.get("passive"))
    keys = sorted(s["id"] for s in scene["switches"])
    if not 1 <= len(motors) == len(keys) <= 12 or not all(e["key"] in keys for e in corrected["events"]):
        raise ValueError("Expected 1 to 12 paired motors and switches with matching event keys")
    if a.load:
        memory = policy.validate_memory(agent.decode(practice.memory(a.load), "prior"), motors, keys)
        if (
            memory["score"] == policy.score_id(corrected)
            and memory["offsets"]
            and len(memory["offsets"]) != len(corrected["events"])
        ):
            raise ValueError("Inconsistent number of event corrections")
    scene["score"] = expected
    return scene, target, corrected, coaching


def run(args):
    scene, target, corrected, coaching = prepare(args)
    with TemporaryDirectory() as tmp:
        model = Path(tmp) / "model.json"
        program = Path(tmp) / "program.json"
        model.write_text(json.dumps(scene, separators=(",", ":")))
        program.write_text(policy.encode(corrected) + "\n")
        command = [
            str(model),
            "--kx",
            args.kx,
            "--out",
            str(args.out),
            "--rounds",
            str(args.rounds),
            "--noise-mm",
            "0",
            "--dropout",
            "0",
        ]
        if args.load:
            command.extend(["--load", str(args.load)])
        command.extend(["--", sys.executable, str(EXAMPLES / "rhythm_policy.py"), str(program)])
        with redirect_stdout(io.StringIO()) as out:
            status = practice.main(command)
        report = json.loads(out.getvalue())
    if not report.get("rounds"):
        return status, report
    session = args.out
    practice.write_new(session / "program.json", (policy.encode(corrected) + "\n").encode())
    practice.write_new(session / "source.json", (policy.encode(target) + "\n").encode())
    task = dict(
        machine=args.machine,
        rig=args.rig,
        wiring=args.wiring,
        feedback=args.feedback,
        source="tempo"
        if args.respond
        else "switches"
        if args.imitate
        else "cycle"
        if args.pattern is not None
        else "score"
        if args.score
        else "default",
        pattern=args.pattern,
        independent_grading=bool(args.expect),
    )
    if coaching:
        practice.write_new(session / "tempo.json", (policy.encode(coaching) + "\n").encode())
        report["tempo"] = dict(
            step=coaching["step"], remaining=coaching["remaining"], history=coaching["history"]
        )
    practice.write_new(session / "task.json", (policy.encode(task) + "\n").encode())
    report.update(program_sha256=policy.score_id(corrected), target_sha256=policy.score_id(scene["score"]))
    for row in report["rounds"]:
        if not row["accepted"]:
            continue
        folder = session / f"round-{row['round']:02d}"
        log = agent.decode(trace.read(folder / "policy.stderr", trace.MAX_LOG), "feedback")
        row["mode"] = log["mode"]
        row["audit_sha256"] = hashlib.sha256((folder / "audit.jsonl").read_bytes()).hexdigest()
        # The simulator derives timing inside every physics step. Independently
        # score a reconstruction from the sparse, restricted sensor samples.
        decoder = Edges()
        events = []
        with (folder / "observations.jsonl").open("rb") as stream:
            for raw in stream:
                events.extend(decoder.observe(json.loads(raw)))
        score, errors = policy.evaluate(scene["score"], events, decoder.tick)
        if (
            score != row.get("score")
            or events != [tuple(x) for x in log["edges"]]
            or (not args.expect and (errors != log["errors"] or score != log["score"]))
        ):
            raise ValueError("Switch reconstruction disagrees with the physics audit")
        row["verified_timing"] = True
        row["played"] = len(events) // 2
        practice.write_new(
            folder / "timing.json", (policy.encode(dict(errors=errors, score=score)) + "\n").encode()
        )
    (session / "summary.json").write_text(json.dumps(report, separators=(",", ":")) + "\n")
    return status, report


def main(argv=None):
    p = agent.Parser(description=__doc__, allow_abbrev=False)
    p.add_argument("machine", help="keys, press, chimes, or a compatible JSON model")
    p.add_argument("--rig", type=int, default=0)
    p.add_argument("--wiring", type=int, default=0)
    p.add_argument("--out", required=True, type=Path)
    p.add_argument("--kx", default="./build/kx")
    p.add_argument("--rounds", type=int, default=6)
    source = p.add_mutually_exclusive_group()
    source.add_argument("--respond", type=Path, help="Adjust a prior performance with 整体太快 or 整体太慢")
    source.add_argument("--score", type=Path, help="Target times in 120 Hz ticks")
    source.add_argument("--pattern", type=int, help="Generate a machine cycle with this seed")
    source.add_argument("--imitate", type=Path, help="Learn timings from a sensor-only example")
    p.add_argument("--feedback", action="append", default=[], help="For example, 第3个音提前4步")
    p.add_argument("--expect", type=Path, help="Independent evaluator schedule, unseen by the policy")
    p.add_argument("--load", type=Path, help="Previous memory.json")
    a = p.parse_args(argv)
    if not 1 <= a.rounds <= 64 or (a.pattern is not None and not 0 <= a.pattern < 2**31):
        p.error("Invalid round limit or pattern seed")
    try:
        status, report = run(a)
    except (agent.Failure, trace.Invalid, KeyError, TypeError, ValueError, OSError) as exc:
        p.error(str(exc))
    print(json.dumps(report, separators=(",", ":")))
    return status


if __name__ == "__main__":
    sys.exit(main())
