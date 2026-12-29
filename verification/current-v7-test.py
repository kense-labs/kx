"""Exercise source and proof rejection in a private local checkout, without running solvers."""
import argparse
from pathlib import Path
import re
import runpy
import shutil
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]
CASES = (
    ("engine/domain/world_ir.k", b"s.len == 11 && s[0] == 'w'", b"s.len == 10 && s[0] == 'w'", "unreviewed input"),
    ("engine/domain/terrain.k", b"fn cell_index", b"fn cell_index2", "unreviewed input"),
    ("engine/infrastructure/udp_transport.k", b"let limit = net_udp::MAX_PACKET + 1;",
     b"let limit = net_udp::MAX_PACKET;", "unreviewed input"),
    ("engine/application/render3d.k", b"shaders_pbr::SURFACE_GRADIENTS, ", b"", "unreviewed input"),
    ("engine/application/render3d.k", b"build_material_mips(r, 0, TEX_ARRAY_LAYERS)",
     b"build_material_mips(r, 0, 1)", "unreviewed input"),
    ("engine/application/shaders_texgen.k", b"sum + 1u + ((sum >> 2u) & 1u)", b"sum + 2u", "unreviewed input"),
    ("engine/application/shaders_env.k", b"1597334677u", b"0u", "unreviewed input"),
    ("engine/application/shaders_post.k", b"? encode_unorm8(color) : color", b"? color : color", "unreviewed input"),
    ("engine/application/shaders_post.k", b"1013904223u ^ phase", b"1013904223u", "unreviewed input"),
    ("engine/application/shaders_pbr.k", b"is_custom ? v_color.a : 1.0", b"1.0", "unreviewed input"),
    ("games/breach/presentation/hud.k", b"fn shutdown", b"fn shutdown2", "unreviewed input"),
    ("specs/tla/UdpReconciliation.cfg", b"MonotonicAck", b"TypeOK", "unreviewed input"),
    ("specs/tla/DestructionSync.frozen", b"deadlock on", b"deadlock off", "unreviewed input"),
    ("bmc/nav_layer_mask.c", b"cover:", b"skip:", "unreviewed input"),
    ("verification/current-v7-bmc.py", b"--unwinding-assertions", b"--no-unwinding-assertions", "unreviewed input"),
    ("bmc/extracted.h", None, b"\n", "bmc: missing=[] extra=['bmc/extracted.h']"),
    ("specs/tla/XpbdJointBreakMonotonic.cfg", b"Joints = {1, 2}", b"Joints = {1}", "modified proof input"),
    ("specs/tla/shadow.cfg", None, b"\n", "specs/tla: missing=[] extra=['specs/tla/shadow.cfg']"),
    ("verification/extracted.h", None, b"\n", "shadowed UDP header"),
    ("verification/unexpected.c", None, b"__CPROVER_assume(0);", "unexpected solver directive"),
)


def run(root, error=None):
    code = ("import runpy, sys; sys.path.insert(0, 'verification'); "
            "runpy.run_path('verification/current-v7.py')['source_check']()")
    result = subprocess.run([sys.executable, "-B", "-c", code], cwd=root,
                            stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
    if error is None:
        if result.returncode:
            raise ValueError(result.stdout)
    elif result.returncode == 0 or "ValueError: " + error not in result.stdout:
        raise ValueError("expected rejection for " + error + "\n" + result.stdout)


def check_logs(run):
    # Exercise the real CBMC parser on private copies, without touching the logs.
    from current_bmc import check_output
    bmc = runpy.run_path(str(ROOT / "verification/current-v7-bmc.py"))
    work = run / "bmc"
    rejected = 0
    for i, spec, symbol, _, _, mask in bmc["instances"]((work / "probe.c").read_text()):
        case = symbol + ("+" + mask if mask else "")
        rule = f"R{i}"
        harness = (ROOT / "bmc" / (spec[0] + ".c")).read_text()
        covers = re.findall(r'"(cover: [^"]+)"', harness)
        oracles = re.findall(rf'"({rule}[a-z]?: [^"]+)"', harness)
        output = (work / case / "original/cbmc.log").read_text()
        check_output(output, 10, covers, oracles, rule, False)
        bad = (
            (output.partition("VERIFICATION FAILED")[0], 10, False),
            (output, 0, False),
            (output, 10, True),
            (output.replace(": SUCCESS", ": FAILURE", 1), 10, False),
            ("warning: unknown intrinsics\n" + output, 10, False),
        )
        for text, status, mutant in bad:
            try:
                check_output(text, status, covers, oracles, rule, mutant)
            except ValueError:
                rejected += 1
            else:
                raise ValueError("accepted invalid result for " + case)
    if rejected != 90:
        raise ValueError("incomplete CBMC log cases")
    print(f"PASS: {rejected} invalid log, status or mutation combinations rejected.")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--run", type=Path, help="also exercise CBMC result parsing on an existing verification run")
    args = parser.parse_args()
    driver = "verification/current-v7.py"
    inputs = runpy.run_path(str(ROOT / driver))["source_check"]()
    if args.run:
        check_logs(args.run)
    build = ROOT / "build"
    build.mkdir(exist_ok=True)
    with tempfile.TemporaryDirectory(prefix="v7-rejection.", dir=build) as folder:
        root = Path(folder) / "copy"
        # Shallow sources ignore --local/--shared and may have the three pinned
        # commits only in FETCH_HEAD. Fetch those exact objects into the copy.
        subprocess.run(["git", "clone", "--quiet", "--no-checkout",
                        str(ROOT), str(root)], check=True)
        if subprocess.check_output(["git", "rev-parse", "--is-shallow-repository"], cwd=ROOT).strip() == b"true":
            pins = runpy.run_path(str(ROOT / driver))
            subprocess.run(["git", "fetch", "--quiet", "--no-tags", "--depth=1", "origin",
                            pins["SYNC"], pins["PROOFS"], pins["REVIEW"]], cwd=root, check=True)
        for name in [driver, *inputs["source_files"], *inputs["proof_files"], *inputs["inventory"], *inputs["helpers"]]:
            dest = root / name
            dest.parent.mkdir(parents=True, exist_ok=True)
            shutil.copyfile(ROOT / name, dest)
        run(root)
        for name, old, new, error in CASES:
            path = root / name
            if old is None:
                path.write_bytes(new)
            else:
                raw = path.read_bytes()
                if old not in raw:
                    raise ValueError("test fixture changed: " + name)
                path.write_bytes(raw.replace(old, new, 1))
            run(root, error)
            if old is None:
                path.unlink()
            else:
                path.write_bytes(raw)
            print("rejected", name)
        run(root)
    print(f"PASS: {len(CASES)} invalid inputs rejected. Unmodified inputs accepted before and after.")


if __name__ == "__main__":
    main()
