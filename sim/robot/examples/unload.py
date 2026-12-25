"""Locate and unload a simulated print with the KX side scanner and vacuum gantry."""
import argparse
import json
import math
from pathlib import Path
import subprocess
import tempfile

MODEL = Path(__file__).resolve().parents[1] / "scenes" / "printer.json"


def locate(scan):
    """Fit the circular wall at probe height, using the labelled centre row."""
    width, height = scan["width"], scan["height"]
    label = scan["labels"].index("workpiece")
    scale = math.tan(scan["fov_y"] / 2) * scan["aspect"]
    samples = []
    for col in range(width):
        index = (height // 2) * width + col
        if scan["ids"][index] != label:
            continue
        # The rail keeps this camera facing +Z with image right along -X.
        slope = scale * ((col + 0.5) * 2 / width - 1)
        depth = scan["distances"][index] / math.hypot(1, slope)
        samples.append((-depth * slope, depth))
    if len(samples) < 6:
        raise RuntimeError("Too few returns from the print")
    # Centre the equation x²+z² = 2*cx*x + 2*cz*z + constant.
    mx, mz = (sum(axis) / len(samples) for axis in zip(*samples))
    xx = xz = zz = bx = bz = 0.0
    for x, z in samples:
        u, v = x - mx, z - mz
        xx += u*u
        xz += u*v
        zz += v*v
        bx += u*(x*x + z*z) / 2
        bz += v*(x*x + z*z) / 2
    det = xx*zz - xz*xz
    if det < 1e-9:
        raise RuntimeError("Print profile is degenerate")
    x = scan["eye"][0] + (bx*zz - bz*xz) / det
    z = scan["eye"][2] + (bz*xx - bx*xz) / det
    return round(x, 4), round(z, 4)


def unload(request):
    def step(ticks, **targets):
        return request(op="step", ticks=ticks, set=targets)

    initial = request()
    if initial["rays"]["portal"]["hit"] != "door":
        raise RuntimeError("Expected a closed door")
    opened = step(240, open=1.95, inspect=0.48)
    if opened["passed"] != 1 or opened["rays"]["portal"]["hit"] is not None:
        raise RuntimeError("Opening obstructed")
    x, z = locate(request(op="scan", ray="profile", width=63, height=31)["scan"])
    x0, _, z0 = initial["bodies"]["cup"]["p"]
    target = initial["goal"]["point"]
    above = step(272, rail_x=round(x - x0, 4), rail_z=round(z - z0, 4))
    top = request(op="scan", ray="gap", width=33, height=21)["scan"]
    pixel = top["width"] * top["height"] // 2
    if above["rays"]["gap"]["hit"] != "workpiece" or top["ids"][pixel] != top["labels"].index("workpiece"):
        raise RuntimeError("No cap below the cup")
    gap = round(top["distances"][pixel], 4)
    touch = step(138, lower=round(gap + 0.006, 4))
    if "workpiece" not in touch["bodies"]["cup"]["contacts"]:
        raise RuntimeError("Missing physical contact")
    picked = step(18, grip=1)
    if not picked["drives"]["grip"]["attached"] or picked["passed"] != 2:
        raise RuntimeError("Pickup failed")
    raised = step(150, lower=0)
    through = step(222, rail_x=-x0)
    if not raised["drives"]["grip"]["attached"] or through["passed"] != 3:
        raise RuntimeError("Transfer through the door failed")
    step(224, rail_x=target[0] - x0, rail_z=target[2] - z0)
    # The tray and print plate are level. Leave a short gap before release.
    over_tray = step(138, lower=round(gap - 0.02, 4))
    if not over_tray["drives"]["grip"]["attached"]:
        raise RuntimeError("Lost the print before release")
    placed = step(90, grip=0)
    if placed["passed"] != 4 or "tray" not in placed["bodies"]["workpiece"]["contacts"]:
        raise RuntimeError("Print did not settle on the tray")
    step(132, lower=0)
    final = step(360, open=0, inspect=0)
    if (final["passed"] != 5 or final["rays"]["portal"]["hit"] != "door"
            or not final["goal"]["success"] or final["goal"]["held"] < final["goal"]["hold"]):
        raise RuntimeError("Door closure or final hold failed")
    return x, z, final


def experiment(cli, out, dx, dz, capture):
    spec = json.loads(MODEL.read_text())
    item = next(b for b in spec["bodies"] if b["id"] == "workpiece")
    item["pos"][0] += dx
    item["pos"][2] += dz
    model, tape, log = out / "model.json", out / "actions.jsonl", out / "observations.jsonl"
    model.write_text(json.dumps(spec, indent=2) + "\n")
    with log.open("wb") as trace, subprocess.Popen(
            [*cli, "run", model, "--record", tape, "--require-success"],
            stdin=subprocess.PIPE, stdout=subprocess.PIPE) as proc:
        def request(**cmd):
            if cmd:
                proc.stdin.write(json.dumps(cmd, separators=(",", ":")).encode() + b"\n")
                proc.stdin.flush()
            line = proc.stdout.readline()
            trace.write(line)
            state = json.loads(line)
            if not state["ok"]:
                raise RuntimeError(state["error"])
            return state

        try:
            x, z, final = unload(request)
        finally:
            proc.stdin.close()
        if proc.wait(timeout=5):
            raise RuntimeError("Simulator rejected the episode")
    replay = [*cli, "run", model, "--script", tape, "--require-success"]
    if capture:
        replay.extend(["--capture", out / "finish.png"])
    data = subprocess.check_output(replay, timeout=30)
    (out / "replay.jsonl").write_bytes(data)
    if data != log.read_bytes():
        raise RuntimeError("Replay diverged")
    return dict(directory=str(out), success=True, replay_identical=True, dx=dx, dz=dz,
                measured_xz=[x, z], tick=final["tick"], error_m=final["goal"]["distance"],
                completed_at=final["goal"]["completed_at"], held=final["goal"]["held"],
                checkpoints={s["id"]: s["completed_at"] for s in final["checkpoints"]})


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--kx", default="./build/kx")
    parser.add_argument("--dx", type=float, default=0, help="Initial print X offset in metres")
    parser.add_argument("--dz", type=float, default=0, help="Initial print Z offset in metres")
    parser.add_argument("--out", type=Path, help="New directory for this episode")
    parser.add_argument("--capture", action="store_true", help="Render the final frame on the GPU")
    args = parser.parse_args()
    if not (abs(args.dx) <= 0.14 and abs(args.dz) <= 0.10):
        parser.error("Use offsets within ±0.14 m in X and ±0.10 m in Z")
    if args.out:
        args.out.mkdir(parents=True, exist_ok=False)
    else:
        Path("build").mkdir(exist_ok=True)
        args.out = Path(tempfile.mkdtemp(prefix="unload.", dir="build"))
    summary = experiment([args.kx, "robot"], args.out, args.dx, args.dz, args.capture)
    (args.out / "summary.json").write_text(json.dumps(summary, indent=2) + "\n")
    print(json.dumps(summary))


if __name__ == "__main__":
    main()
