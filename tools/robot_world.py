"""Export one full KX robot audit frame as a visual-only V7 .kxworld.

--session verifies an isolated copy of the complete robot_use recording.
--model and --state are for inspecting unverified KX robot run output.
Each node belongs to its rigid body's group. No dynamics or controller is
transferred to the world. Use encode(scene(model, state)) for V7 JSON.
"""
import argparse
from decimal import Decimal
import hashlib
import json
import math
from pathlib import Path
import re
import shutil
import subprocess
import tempfile


def _number(n, low, high):
    if type(n) not in (int, float) or not low <= n <= high:
        raise ValueError("invalid or out-of-range number")
    return float(n)


def _vec(v, size=3, low=-1000, high=1000):
    if not isinstance(v, (list, tuple)) or len(v) != size:
        raise ValueError(f"expected {size} components")
    return [_number(n, low, high) for n in v]


def _unit(q):
    q = _vec(q, 4, -2, 2)
    norm2 = sum(i * i for i in q)
    if abs(norm2 - 1) > 0.002:
        raise ValueError("expected a unit xyzw quaternion")
    return [i / math.sqrt(norm2) for i in q]


def _mul(a, b):
    x, y, z, w = a
    i, j, k, s = b
    return [w*i + x*s + y*k - z*j, w*j - x*k + y*s + z*i,
            w*k + x*j - y*i + z*s, w*s - x*i - y*j - z*k]


def _angles(q):
    # world_ir composes qy * qx * qz. At either pole absorb roll into yaw.
    x, y, z, w = q
    a, b = 2*(x*z + w*y), 1 - 2*(x*x + y*y)
    cp = math.hypot(a, b)
    pitch = math.atan2(2*(w*x - y*z), cp)
    if cp < 1e-10:
        yaw, roll = math.atan2(2*(w*y - x*z), 1 - 2*(y*y + z*z)), 0
    else:
        yaw = math.atan2(a, b)
        roll = math.atan2(2*(x*y + w*z), 1 - 2*(x*x + z*z))
    return [math.degrees(t) for t in (pitch, yaw, roll)]


def _geometry(shape):
    if "half" in shape and not {"radius", "height"}.intersection(shape):
        return "box", _vec(shape["half"], low=0.02, high=100)
    if "half" in shape or "radius" not in shape:
        raise ValueError("invalid robot primitive")
    r = _number(shape["radius"], 0.02, 20)
    if "height" in shape:
        return "cylinder", [r, _number(shape["height"], 0.04, 200) / 2, r]
    return "sphere", [r, r, r]


def scene(model: dict, state: dict) -> dict:
    """Flatten audit body poses and compound local poses into visual nodes."""
    if not isinstance(model, dict) or not isinstance(state, dict):
        raise ValueError("expected model and audit objects")
    bodies, poses = model.get("bodies"), state.get("bodies")
    tick = state.get("tick", 0)
    if (not isinstance(bodies, list) or not 1 <= len(bodies) <= 128
            or not isinstance(poses, dict) or len(poses) != len(bodies)
            or type(tick) is not int or not 0 <= tick < 2**63 or state.get("ok", True) is not True):
        raise ValueError("expected full audit state matching the model")
    meshes = {
        "box": dict(kind="bevel_box", p0=0.004, p1=2),
        "cylinder": dict(kind="cylinder", p0=1, p1=32, p2=0.002),
        "sphere": dict(kind="sphere", p1=24),
    }
    nodes, seen = [], set()
    for i, body in enumerate(bodies):
        name = body.get("id") if isinstance(body, dict) else None
        if (not isinstance(name, str) or not re.fullmatch(r"[A-Za-z0-9_-]{1,32}", name)
                or name in seen or not isinstance(poses.get(name), dict)):
            raise ValueError("duplicate, invalid or missing body")
        seen.add(name)
        pose = poses[name]
        p = _vec(pose.get("p"), low=-1e6, high=1e6)
        q = _unit(pose.get("q"))
        rgb = _vec(body.get("rgb", [107, 130, 152]), low=0, high=255)
        if any(not c.is_integer() for c in rgb):
            raise ValueError("expected RGB bytes")
        parts = body.get("shapes", [body])
        if (not isinstance(parts, list) or not 1 <= len(parts) <= 16
                or len(parts) + len(nodes) > 256
                or ("shapes" in body and {"half", "radius", "height"}.intersection(body))):
            raise ValueError("invalid compound geometry")
        for j, part in enumerate(parts):
            if not isinstance(part, dict):
                raise ValueError("invalid shape")
            mesh, scale = _geometry(part)
            # A simple body's pos/quat describe its initial pose only.
            pos, orientation, node_id = p, q, name
            if "shapes" in body:
                offset = _vec(part.get("pos", [0, 0, 0]))
                rotated = _mul(_mul(q, [*offset, 0]), [-q[0], -q[1], -q[2], q[3]])
                pos = [a + b for a, b in zip(p, rotated)]
                orientation = _mul(q, _unit(part.get("quat", [0, 0, 0, 1])))
                # The suffix cannot collide with a legal single body ID.
                node_id = f"{name[:24]}.{i}.{j}"
            nodes.append(dict(id=node_id, group=name, mesh=mesh, material="paint",
                              pos=pos, rot=_angles(orientation), scale=scale,
                              tint=[c / 255 for c in rgb], physics="none"))
    eye = _vec(model.get("eye", [4, 3, 5]))
    look = _vec(model.get("look", [0, 0.8, 0]))
    if math.hypot(eye[0] - look[0], eye[2] - look[2]) < 0.001:
        raise ValueError("invalid exterior camera")
    used = {node["mesh"] for node in nodes}
    return dict(
        title=f"KX robot | tick {tick}",
        environment=dict(preset="studio", tonemapper="pbr_neutral", use_terrain=False,
                         use_scene_probe=False, wetness=0, fog_density=0, wind=0,
                         volumetric_strength=0, sun_elevation=0.78, sun_azimuth=-0.8),
        cameras=[dict(name="overview", pos=eye, target=look, fov=52, dof=False)],
        materials=[dict(name="paint", base_color=[1, 1, 1], roughness=0.48, metallic=0.1, bump=0)],
        meshes=[dict(name=name, size=[1, 1, 1], **m) for name, m in meshes.items() if name in used],
        nodes=nodes,
    )


def encode(world: dict) -> bytes:
    """Keep UTF-8 names and emit fixed decimals for older V7 readers."""
    raw = json.dumps(world, ensure_ascii=False, allow_nan=False, separators=(",", ":"))
    token = r'"(?:[^"\\]|\\.)*"|-?\d+(?:\.\d+)?[eE][+-]?\d+'
    fixed = re.sub(token, lambda m: m[0] if m[0][0] == '"' else format(Decimal(m[0]), "f"), raw)
    data = (fixed + "\n").encode("utf-8")
    if len(data) > 2 << 20:
        raise ValueError("world exceeds V7 input limit")
    return data


def _frame(path, tick):
    selected = None
    with path.open("rb") as stream:
        while True:
            line = stream.readline((1 << 20) + 1)
            if not line:
                break
            if len(line) > 1 << 20:
                raise ValueError("oversized audit frame")
            frame = json.loads(line)
            if not isinstance(frame, dict) or type(frame.get("tick")) is not int:
                raise ValueError("expected audit JSONL")
            if tick is None or frame["tick"] == tick:
                selected = frame
    if selected is None:
        raise ValueError("requested tick not recorded")
    return selected


def _verified(args):
    import robot_use_verify as check

    # Verify precisely the files we will use, including the emitted audit.
    # The verifier copies model/command files itself but compares streams in place.
    trace = check.trace
    try:
        if args.learn_from and args.session.samefile(args.learn_from):
            raise ValueError("self_experience")
        with tempfile.TemporaryDirectory() as tmp:
            work = Path(tmp)
            summary = trace.read(args.session / "summary.json", trace.MAX_FRAME)
            (work / "summary.json").write_bytes(summary)
            rounds = check.snapshot(args.session, work, check.agent.decode(summary, "summary"))
            number = len(rounds) if args.round is None else args.round
            if not 1 <= number <= len(rounds):
                raise ValueError("round not recorded")
            for folder in rounds:
                for name in ("replay.jsonl", "audit.jsonl"):
                    with trace.regular(folder / name, 1 << 30) as src, (work / folder.name / name).open("xb") as dst:
                        shutil.copyfileobj(src, dst)
            proof = check.verify(work, args.kx.resolve(strict=True),
                                 parent=args.learn_from, demonstration=args.demonstration)
            chosen = work / rounds[number - 1].name
            return (json.loads((chosen / "model.json").read_bytes()),
                    _frame(chosen / "audit.jsonl", args.tick), number, proof)
    except (trace.Invalid, trace.Mismatch, check.agent.Failure) as exc:
        raise ValueError(f"session verification failed: {exc}") from exc


def main():
    cli = argparse.ArgumentParser(description=__doc__)
    mode = cli.add_mutually_exclusive_group(required=True)
    mode.add_argument("--session", type=Path)
    mode.add_argument("--model", type=Path)
    cli.add_argument("--state", type=Path, help="full audit JSONL for --model")
    cli.add_argument("--kx", type=Path, default=Path("./build/kx"))
    cli.add_argument("--round", type=int, help="one-based session round (default last)")
    cli.add_argument("--tick", type=int, help="exact recorded tick (default last frame)")
    cli.add_argument("--learn-from", type=Path, help="also verify the parent session")
    cli.add_argument("--demonstration", type=Path, help="also verify the arrangement examples")
    cli.add_argument("--out", required=True, type=Path, help="new .kxworld file")
    args = cli.parse_args()
    try:
        if args.session:
            if args.state:
                raise ValueError("--state requires --model")
            model, frame, number, proof = _verified(args)
        else:
            if not args.state or args.round is not None or args.learn_from or args.demonstration:
                raise ValueError("raw export requires only --model, --state and optional --tick")
            if args.model.stat().st_size > 262144:
                raise ValueError("oversized model")
            model = json.loads(args.model.read_bytes())
            frame, number, proof = _frame(args.state, args.tick), None, None
        world = scene(model, frame)
        data = encode(world)
        with args.out.open("xb") as output:
            output.write(data)
        print(json.dumps(dict(ok=True, visual_only=True, verified=proof is not None, verification=proof,
                              round=number, tick=frame["tick"], nodes=len(world["nodes"]),
                              sha256=hashlib.sha256(data).hexdigest(), world=str(args.out))))
        return 0
    except (OSError, ValueError, KeyError, TypeError, IndexError, AttributeError,
            ArithmeticError, RuntimeError, subprocess.SubprocessError) as exc:
        print(json.dumps(dict(ok=False, error=str(exc))))
        return 2


if __name__ == "__main__":
    raise SystemExit(main())
