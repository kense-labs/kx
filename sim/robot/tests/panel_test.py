"""Black-box checks of one visual learner, motor calibration and ordered touch."""

import json
from pathlib import Path
import subprocess
import sys
import tempfile

import evaluate_panel as bench
from evaluate_panel import panel, POLICY, TOOLS, ROOT, MACHINES

KX = Path(sys.argv[1]).resolve()


def test_run(
    parent,
    name,
    model,
    order=panel.ORDER,
    load=None,
    extra=(),
    code=0,
    drop=0.10,
    practice=False,
    seed=0,
):
    out = parent / name
    if isinstance(model, dict):
        src = parent / (name + ".json")
        bench.save(src, model)
        model = src
    exe = TOOLS / ("robot_practice.py" if practice else "robot_agent.py")
    args = [
        sys.executable,
        exe,
        model,
        "--out",
        out,
        "--kx",
        KX,
        "--hide-scene-name",
        "--noise-mm",
        "5",
        "--dropout",
        str(drop),
        "--seed",
        str(seed),
    ]
    if practice:
        args += ["--rounds", "8"]
    args += ["--", sys.executable, POLICY, *order, *extra]
    if not practice:
        args += ["--save", out / "memory.json"]
    if load:
        args += ["--load", load]
    p = subprocess.run(args, capture_output=True, timeout=40)
    report = json.loads(p.stdout)
    assert p.returncode == code and report["success"] == (code == 0), (name, p.stdout[-800:], p.stderr)
    if practice:
        assert all(r["replay_identical"] and r["accepted"] for r in report["rounds"])
    elif code == 0:
        assert report["replay_identical"]
        bench.measure(out, order, report)
    return out, report


def demos(parent):
    for kind in MACHINES:
        out, result = test_run(parent, kind, kind)
        expected = json.loads((ROOT / "scenes" / (kind + ".json")).read_text())
        assert expected == panel.machine(kind)
        assert (out / "actions.jsonl").read_bytes() == (ROOT / "tasks" / (kind + ".jsonl")).read_bytes()
        assert (out / "replay.jsonl").read_bytes() == (out / "observations.jsonl").read_bytes()
        model = json.loads((out / "memory.json").read_text())
        assert set(model) == {"version", "axes", "weights", "inverse", "samples"}
        assert model["samples"] == result["scans"]
        assert result["passed"] == 8
        for raw in (out / "observations.jsonl").read_bytes().splitlines():
            s = json.loads(raw)
            assert s["scene"] == "episode" and "goal" not in s and "bodies" not in s
            if "scan" in s:
                image = s["scan"]
                assert len(image["rgb"]) == 128 * 96 == len(image["distances"])
                assert "eye" not in image and "ids" not in image and "labels" not in image
    print(
        "ok identical external policy reproduces all three tapes from limited RGB-D and tactile feedback"
    )


def practice(parent):
    once = ["--attempts", "1"]
    out, result = test_run(parent, "lessons", "polar", practice=True, extra=once)
    rounds = result["rounds"]
    assert len(rounds) > 1 and not rounds[0]["success"] and rounds[-1]["passed"] == 8
    for earlier, later in zip(rounds, rounds[1:]):
        assert earlier["memory_sha256"] == later["input_sha256"]
        assert earlier["model_sha256"] == later["model_sha256"]
    repeat, failed = test_run(parent, "repeat", "polar", extra=once, code=3)
    assert failed["error"] == "goal_not_held" and failed["passed"] == 0
    for file in ("actions.jsonl", "observations.jsonl"):
        assert (repeat / file).read_bytes() == (out / "round-01" / file).read_bytes()
    remembered, learned = test_run(
        parent, "recall", "polar", load=out / "memory.json", extra=["--fixed", *once]
    )
    assert (remembered / "memory.json").read_bytes() == (out / "memory.json").read_bytes()
    assert learned["scans"] == 1 + len(panel.ORDER)
    _, wrong = test_run(parent, "incompatible", "scara", load=out / "memory.json", code=3)
    assert wrong["error"] in ("policy_exit", "policy_eof")
    print(
        "ok practice carries only learned coefficients between fresh runs, forgetting reproduces failure"
    )


def controls(parent):
    order = ["blue", "red", "green", "gold"]
    out, r = test_run(parent, "wrong", "polar", order, code=3)
    assert r["replay_identical"] and r["passed"] == 0 and r["checkpoints"][0]["forbidden_contact_at"] > 0
    dark, r = test_run(parent, "blind", "plotter", code=3, drop=1)
    assert r["passed"] == 0 and r["replay_identical"]
    cmds = [json.loads(s) for s in (dark / "actions.jsonl").read_bytes().splitlines()]
    assert len(cmds) == 2 and all(not c.get("set") for c in cmds)
    order = ["violet", "gold", "gold", "blue", "red", "blue", "green", "red"]
    out, r = test_run(parent, "repeated", panel.machine("scara", 78, order, 37), order, seed=40)
    assert r["passed"] == 16
    print("ok wrong instruction, missing colour input and eight presses including a repeated note")


def serial_calibration(parent):
    # Identification should work for both joint orders and all four axis
    # sign combinations. Use a separate analytic fixture only in this test.
    import cmath
    import itertools
    import random
    from panel_policy import Calibration, predict, refine

    axes = {k: dict(min=-2, max=2, type="hinge") for k in ("a", "b")}
    for first, u, v in itertools.product((0, 1), (-1, 1), (-1, 1)):

        def position(q):
            near = (0.6 + 0.84j) * cmath.exp(1j * q[first] * (u, v)[first])
            far = (0.7 - 0.65j) * cmath.exp(1j * (q[0] * u + q[1] * v))
            return near + far + (0.23 + 0.17j)

        memory = {}
        model = Calibration(axes, memory)
        assert refine(memory) is None
        rng = random.Random(54)
        for _ in range(24):
            q = [rng.uniform(-1.4, 1.4), rng.uniform(-1.4, 1.4)]
            p = position(q)
            model.observe(q, [p.real, p.imag])
        weights = refine(memory)
        assert weights
        for q in ([0.91, 0.07], [-0.5, -1], [1.7, -1.3]):
            assert abs(complex(*predict(axes, weights, q)) - position(q)) < 0.0001
    seed = 10200
    order = bench.instruction(seed)
    scene = panel.machine("scara", seed, order, seed)
    _, report = test_run(
        parent, "scara-lessons", scene, order, seed=seed, practice=True, extra=["--attempts", "1"]
    )
    assert report["rounds"][0]["passed"] == 0 and report["rounds"][-1]["passed"] == 10
    print("ok eight learned serial-chain hypotheses, recovery after a stalled arm calibration")


def regression(parent):
    for seed in (7014, 7019, 7027, 7068):
        order = bench.instruction(seed)
        test_run(parent, f"turn-{seed}", panel.machine("scara", seed, order, seed), order, seed=seed)
    print("ok regression on four formerly out-of-frame arm poses")


if __name__ == "__main__":
    with tempfile.TemporaryDirectory() as folder:
        for check in (demos, practice, controls, regression, serial_calibration):
            check(Path(folder))
