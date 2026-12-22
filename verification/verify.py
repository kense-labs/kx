"""Reproduce all frozen TLA+/TLC and CBMC formal verification checks for KX."""
from pathlib import Path
import os
import shutil
import subprocess
import sys

SYNC = "ffcd2d4425d89de1b1fea9a03b870f256dbad3fd"
DMOKA = Path(os.environ.get(
    "DMOKA_SKILLS",
    str(Path.home() / ".gemini/config/plugins/dmoka-skills/skills"),
))
TLA = DMOKA / "model-check-design/scripts"
BMC = DMOKA / "bounded-model-check/scripts"


def run(*args, expect=None):
    proc = subprocess.run([str(a) for a in args], text=True,
                          stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
    print(proc.stdout, end="", flush=True)
    proc.check_returncode()
    if expect and expect not in proc.stdout:
        raise SystemExit(f"Missing expected output: {expect}")
    return proc.stdout


def prepare():
    verified_sources = [
        "engine/domain/session.k",
        "engine/domain/net_sync.k",
        "engine/domain/net_udp.k",
        "engine/domain/destruction.k",
        "engine/domain/terrain.k",
        "engine/domain/mesh_obj.k",
        "engine/domain/gltf.k",
        "engine/domain/skeleton.k",
        "engine/domain/materials.k",
        "engine/domain/fracture.k",
        "engine/domain/world_stream.k",
        "engine/domain/culling.k",
        "engine/domain/lifecycle.k",
        "engine/domain/scene_tree.k",
        "engine/domain/nav3d.k",
        "engine/domain/audio_bus.k",
        "engine/domain/undo_redo.k",
        "engine/domain/world_ir.k",
        "engine/domain/solid_model.k",
        "engine/domain/model_pipe.k",
        "engine/infrastructure/transport.k",
        "engine/infrastructure/udp_transport.k",
        "engine/application/render3d.k",
        "engine/application/physics3d.k",
        "engine/application/audio_mix.k",
        "games/breach/bin/breach_server.k",
        "games/breach/presentation/hud.k",
        "games/voyager/presentation/studio_hud.k",
    ]
    run("git", "diff", "--exit-code", SYNC, "--", *verified_sources)
    if Path("/opt/homebrew/opt/openjdk/bin/java").exists():
        os.environ.setdefault("JAVA", "/opt/homebrew/opt/openjdk/bin/java")
    elif Path("/opt/homebrew/opt/openjdk@21/bin/java").exists():
        os.environ.setdefault("JAVA", "/opt/homebrew/opt/openjdk@21/bin/java")
    cached_jar = Path.home() / ".cache/model-check-design/tla2tools-1.7.4.jar"
    if cached_jar.is_file():
        os.environ.setdefault("TLA2TOOLS_JAR", str(cached_jar))
    bundled = Path.home() / ".kani/kani-0.68.0/bin"
    if not shutil.which("cbmc") and (bundled / "cbmc").is_file():
        os.environ["PATH"] = str(bundled) + os.pathsep + os.environ["PATH"]
    run("cbmc", "--version")
    run("k", "--version")
    run(TLA / "setup.sh", expect="READY")


def verify_tla():
    specs = [
        ("specs/tla/DestructionChain.tla",
         ["specs/tla/DestructionChain.cfg", "specs/tla/DestructionChainLarger.cfg"]),
        ("specs/tla/DestructionSync.tla",
         ["specs/tla/DestructionSync.cfg", "specs/tla/DestructionSyncLarger.cfg"]),
        ("specs/tla/ResourceLifecycle.tla",
         ["specs/tla/ResourceLifecycle.cfg", "specs/tla/ResourceLifecycleLarger.cfg"]),
        ("specs/tla/UdpReconciliation.tla",
         ["specs/tla/UdpReconciliation.cfg", "specs/tla/UdpReconciliationLarger.cfg"]),
        ("specs/tla/SceneTreeLifecycle.tla",
         ["specs/tla/SceneTreeLifecycle.cfg", "specs/tla/SceneTreeLifecycleLarger.cfg"]),
        ("specs/tla/AudioBusRouting.tla",
         ["specs/tla/AudioBusRouting.cfg", "specs/tla/AudioBusRoutingLarger.cfg"]),
        ("specs/tla/UndoRedoTransaction.tla",
         ["specs/tla/UndoRedoTransaction.cfg", "specs/tla/UndoRedoTransactionLarger.cfg"]),
        ("specs/tla/PipeModelPipeline.tla",
         ["specs/tla/PipeModelPipeline.cfg", "specs/tla/PipeModelPipelineLarger.cfg"]),
    ]
    for spec, cfgs in specs:
        run(TLA / "anchors.sh", spec, "--repo", ".", expect="ANCHORS OK")
        for cfg in cfgs:
            run(TLA / "freeze.sh", "check", spec, "--config", cfg)
            run(TLA / "model-check-design.sh", spec, "--config", cfg, expect="VERDICT: PASS")

    mutants = [
        ("specs/tla/DestructionSync.tla", "specs/tla/DestructionSync.cfg",
         74, "seq |-> lastSeq + 1", "seq |-> lastSeq", "MonotonicEventSeq"),
        ("specs/tla/DestructionSync.tla", "specs/tla/DestructionSync.cfg",
         72, "req.ep = epoch", "req.ep <= epoch", "NoPostResetLeak"),
        ("specs/tla/DestructionSync.tla", "specs/tla/DestructionSync.cfg",
         97, "[cLog EXCEPT ![c] = log]", "cLog", "ClientConvergence"),
        ("specs/tla/DestructionSync.tla", "specs/tla/DestructionSync.cfg",
         50, r"[s \in {1, 2} |-> 0]", "[seats EXCEPT ![1] = 0]", "HostSeatInvariant"),
        ("specs/tla/DestructionChain.tla", "specs/tla/DestructionChain.cfg",
         37, 'THEN "detonated"', 'THEN "primed"', "DetonateAtMostOnce"),
        ("specs/tla/DestructionChain.tla", "specs/tla/DestructionChain.cfg",
         48, "IF weldIntact[w]", "IF TRUE", "WeldCountConsistent"),
        ("specs/tla/DestructionChain.tla", "specs/tla/DestructionChain.cfg",
         52, "ELSE UNCHANGED <<weldIntact, brokenCount, everBroken>>",
         r"ELSE /\ weldIntact' = [weldIntact EXCEPT ![w] = TRUE] /\ brokenCount' = brokenCount - 1 /\ UNCHANGED everBroken",
         "BrokenWeldMonotone"),
        ("specs/tla/ResourceLifecycle.tla", "specs/tla/ResourceLifecycle.cfg",
         103, 'IF procState[s] \\in {"running", "exited_unreaped"} THEN "reaped" ELSE procState[s]]',
         'procState[s]]',
         "NoZombieAfterShutdown"),
        ("specs/tla/ResourceLifecycle.tla", "specs/tla/ResourceLifecycle.cfg",
         101, "uiHandles' = 0", "uiHandles' = uiHandles",
         "ZeroLeaksAfterShutdown"),
        ("specs/tla/ResourceLifecycle.tla", "specs/tla/ResourceLifecycle.cfg",
         37, "gpuHandles' = 1", "gpuHandles' = gpuHandles + 1",
         "BoundedHandles"),
        ("specs/tla/ResourceLifecycle.tla", "specs/tla/ResourceLifecycle.cfg",
         86, "ELSE UNCHANGED <<procState, doubleRelease>>",
         "ELSE /\\ UNCHANGED procState /\\ doubleRelease' = TRUE",
         "NoDoubleRelease"),
        ("specs/tla/UdpReconciliation.tla", "specs/tla/UdpReconciliation.cfg",
         50, "IF Len(pending) >= MaxPending THEN Tail(pending) ELSE pending", "pending",
         "BoundedPendingInputs"),
        ("specs/tla/UdpReconciliation.tla", "specs/tla/UdpReconciliation.cfg",
         107, "ELSE IF s.ack < cliLastAck", "ELSE IF FALSE",
         "MonotonicAck"),
        ("specs/tla/UdpReconciliation.tla", "specs/tla/UdpReconciliation.cfg",
         104, "pending' = <<>>", "pending' = pending",
         "EpochResetClearsStale"),
        ("specs/tla/UdpReconciliation.tla", "specs/tla/UdpReconciliation.cfg",
         112, "cliState' = s.st + SumSeq(kept)", "cliState' = cliState",
         "StateConvergenceAfterReconcile"),
        ("specs/tla/SceneTreeLifecycle.tla", "specs/tla/SceneTreeLifecycle.cfg",
         157, r"alive[s] /\ g # 0 /\ gen[s] = g", r"alive[s] /\ g # 0",
         "NoStaleHandleDereference"),
        ("specs/tla/SceneTreeLifecycle.tla", "specs/tla/SceneTreeLifecycle.cfg",
         85, "~IsAncestor(ch, np)", "TRUE",
         "AcyclicHierarchy"),
        ("specs/tla/SceneTreeLifecycle.tla", "specs/tla/SceneTreeLifecycle.cfg",
         109, "ELSE ~paused", "ELSE TRUE",
         "PausedRespectsProcessMode"),
        ("specs/tla/SceneTreeLifecycle.tla", "specs/tla/SceneTreeLifecycle.cfg",
         125, "areaInside' = [areaInside EXCEPT ![s] = FALSE]", "areaInside' = areaInside",
         "AreaEnterExitBalanced"),
        ("specs/tla/AudioBusRouting.tla", "specs/tla/AudioBusRouting.cfg",
         56, "~Reaches(target, idx)", "TRUE",
         "SendGraphAcyclic"),
        ("specs/tla/AudioBusRouting.tla", "specs/tla/AudioBusRouting.cfg",
         57, "LET nextSend == [sendIdx EXCEPT ![idx] = target] IN",
         "LET nextSend == [sendIdx EXCEPT ![idx] = -1] IN",
         "MasterSinkOnly"),
        ("specs/tla/AudioBusRouting.tla", "specs/tla/AudioBusRouting.cfg",
         39, r"~cMute /\ (~anyS \/ cSolo)", "~cMute",
         "SoloExcludesNonSolo"),
        ("specs/tla/UndoRedoTransaction.tla", "specs/tla/UndoRedoTransaction.cfg",
         32, "IF cursor < Cap", "IF TRUE",
         "CursorWithinBounds"),
        ("specs/tla/UndoRedoTransaction.tla", "specs/tla/UndoRedoTransaction.cfg",
         33, "THEN Append(base, entry)",
         r"THEN Append(base, entry) \o SubSeq(hist, cursor + 1, count)",
         "CommitTruncatesRedo"),
        ("specs/tla/UndoRedoTransaction.tla", "specs/tla/UndoRedoTransaction.cfg",
         60, "curState' = hist[cursor].old", "curState' = hist[cursor].new",
         "UndoRedoRestoresExactState"),
        ("specs/tla/PipeModelPipeline.tla", "specs/tla/PipeModelPipeline.cfg",
         51, "IF steps < MaxSteps", "IF TRUE",
         "BudgetBounded"),
        ("specs/tla/PipeModelPipeline.tla", "specs/tla/PipeModelPipeline.cfg",
         101, "/\\ AllWatertight", "/\\ Len(parts) > 0",
         "ExportRequiresValidEval"),
        ("specs/tla/PipeModelPipeline.tla", "specs/tla/PipeModelPipeline.cfg",
         40, "parts' = <<>>", "parts' = parts",
         "VariantIsolation"),
    ]
    for spec, cfg, line, old, new, inv in mutants:
        run(TLA / "able-to-fail.sh", spec, "--config", cfg,
            "--line", str(line), "--from", old, "--to", new,
            expect=f"Invariant {inv} is violated.")
    run(TLA / "escape-hatches.sh", SYNC, expect="escape hatches: 0")


def verify_bmc():
    run(BMC / "freeze-rule.sh", "--check", "verification/bmc-rules.md", expect="FROZEN")
    run(sys.executable, "bmc/extract.py")
    check = BMC / "bmc-run.sh"
    kissat = shutil.which("kissat")
    sat_args = ["--external-sat-solver", kissat] if kissat else []
    net_cmd = ["cbmc", *sat_args, "-I.bmc", "bmc/net_parser.c", "--function", "harness_net_parser", "--unwind", "12"]
    gltf_cmd = ["cbmc", *sat_args, "-I.bmc", "bmc/gltf_parser.c", "--function", "harness_gltf_parser", "--unwind", "12"]
    udp_cmd = ["cbmc", *sat_args, "-I.bmc", "bmc/udp_header.c", "--function", "harness_udp_header", "--unwind", "46"]
    glb_cmd = ["cbmc", *sat_args, "-I.bmc", "bmc/glb_header.c", "--function", "harness_glb_header", "--unwind", "50"]
    lod_cmd = ["cbmc", "-I.bmc", "bmc/lod_select.c", "--function", "harness_lod_select"]
    scene_slot_cmd = ["cbmc", "-I.bmc", "bmc/scene_slot_valid.c", "--function", "harness_scene_slot_valid"]
    nav_cell_cmd = ["cbmc", *sat_args, "-I.bmc", "bmc/nav_cell_index.c", "--function", "harness_nav_cell_index"]
    audio_send_cmd = ["cbmc", *sat_args, "-I.bmc", "bmc/audio_bus_send.c", "--function", "harness_audio_bus_send", "--unwind", "18"]
    undo_cur_cmd = ["cbmc", "-I.bmc", "bmc/undo_cursor.c", "--function", "harness_undo_cursor"]
    nav_mask_cmd = ["cbmc", *sat_args, "-I.bmc", "bmc/nav_layer_mask.c", "--function", "harness_nav_layer_mask", "--unwind", "14"]
    solid_closed_cmd = ["cbmc", *sat_args, "-I.bmc", "bmc/solid_closed.c", "--function", "harness_solid_closed", "--unwind", "8"]
    glb_layout_cmd = ["cbmc", "-I.bmc", "bmc/glb_layout.c", "--function", "harness_glb_layout"]

    harnesses = [
        ("terrain_index", "5/5", ["cbmc", "-I.bmc", "bmc/terrain_index.c", "--function", "harness_terrain_index"]),
        ("obj_parser", "6/6", ["cbmc", "-I.bmc", "bmc/obj_parser.c", "--function", "harness_obj_parser", "--unwind", "12"]),
        ("net_parser", "5/5", net_cmd),
        ("event_valid", "6/6", ["cbmc", "-I.bmc", "bmc/event_valid.c", "--function", "harness_event_valid"]),
        ("gltf_parser", "6/6", gltf_cmd),
        ("udp_header", "6/6", udp_cmd),
        ("glb_header", "6/6", glb_cmd),
        ("lod_select", "6/6", lod_cmd),
        ("scene_slot_valid", "6/6", scene_slot_cmd),
        ("nav_cell_index", "6/6", nav_cell_cmd),
        ("audio_bus_send", "6/6", audio_send_cmd),
        ("undo_cursor", "6/6", undo_cur_cmd),
        ("nav_layer_mask", "6/6", nav_mask_cmd),
        ("solid_closed", "6/6", solid_closed_cmd),
        ("glb_layout", "6/6", glb_layout_cmd),
    ]
    for name, cov, cmd in harnesses:
        out = run(check, f".bmc/{name}.log", *cmd, expect="VERIFIED")
        if f"covers {cov} reached" not in out:
            raise SystemExit(f"Incomplete coverage for {name}: expected {cov}")

    header = Path(".bmc/extracted.h")
    orig = header.read_bytes()
    lines = header.read_text().splitlines()

    def find_line(needle: str) -> int:
        hits = [i for i, l in enumerate(lines, 1) if needle in l]
        if len(hits) != 1:
            raise SystemExit(f"Expected 1 line for {needle}, found {hits}")
        return hits[0]

    mutants = [
        (find_line("k_mul_i64((k_i64)(gz_g), 48,"), ", 48,", ", 47,",
         "R1: terrain cell_index bounds and bijection",
         ["cbmc", "-I.bmc", "bmc/terrain_index.c", "--function", "harness_terrain_index"]),
        (find_line("k_sub_i64((k_i64)(val_g), 1,"), "(val_g), 1,", "(val_g), 0,",
         "R2: obj parse_face_index oracle equivalence",
         ["cbmc", "-I.bmc", "bmc/obj_parser.c", "--function", "harness_obj_parser", "--unwind", "12"]),
        (find_line("k_neg_i64(val_g, k_at->file, k_at->line)"),
         "k_neg_i64(val_g, k_at->file, k_at->line)", "val_g",
         "R3: net_sync parse_i64_field oracle equivalence", net_cmd),
        (find_line("(ev_g.kind_g)) > (k_i64)(6)"),
         "> (k_i64)(6)", "> (k_i64)(7)",
         "R4: net_sync valid_event full 64-bit domain predicate",
         ["cbmc", "-I.bmc", "bmc/event_valid.c", "--function", "harness_event_valid"]),
        (find_line("(k_i64)(val_g)) > (k_i64)(max_val_g)"),
         "> (k_i64)(max_val_g)", ">= (k_i64)(max_val_g)",
         "R5: gltf parse_u32_token oracle equivalence", gltf_cmd),
        (find_line("(k_u32)(kind_g)) > (k_u32)(4)"),
         "> (k_u32)(4)", "> (k_u32)(5)",
         "R6: net_udp decode_header binary wire oracle equivalence", udp_cmd),
        (find_line("(k_u32)(ver_g)) == (k_u32)(2)"),
         "== (k_u32)(2)", "== (k_u32)(3)",
         "R7: gltf parse_glb_header container safety and oracle equivalence", glb_cmd),
        (find_line("(k_i64)(hys_mm_g)) > (k_i64)(5000)"),
         "> (k_i64)(5000)", "> (k_i64)(6000)",
         "R8: culling select_lod full 64-bit oracle equivalence", lod_cmd),
        (find_line("(slot_gen_g)) == (k_u32)(gen_g)"),
         "== (k_u32)(gen_g)", ">= (k_u32)(gen_g)",
         "R9: scene_tree validate_slot_gen full-width ABA oracle equivalence", scene_slot_cmd),
        (find_line("(num_layers_g)) > (k_i64)(2)"),
         "> (k_i64)(2)", "> (k_i64)(3)",
         "R10: nav3d layer_cell_index full 64-bit bounds and bijection", nav_cell_cmd),
        (find_line("(idx_g)) <= (k_i64)(0)"),
         "<= (k_i64)(0)", "< (k_i64)(0)",
         "R11: audio_bus can_route_bus cycle-free DAG oracle equivalence", audio_send_cmd),
        (find_line("t26 = k_add_i64((k_i64)(cursor_g), 1,"),
         "k_add_i64((k_i64)(cursor_g), 1, k_at->file, k_at->line)", "count_g",
         "R12: undo_redo step_cursor full 64-bit state-machine oracle equivalence", undo_cur_cmd),
        (find_line("t31 = 2;"),
         "t31 = 2;", "t31 = 3;",
         "R13: nav3d layer_mask_allows and world_ir parse_process_mode_code oracle equivalence", nav_mask_cmd),
        (find_line("(u_g)) == (k_u64)(v_g)"),
         "== (k_u64)(v_g)", "== (k_u64)(vlim_g)",
         "R14: solid_model check_closed_manifold_edges oracle equivalence", solid_closed_cmd),
        (find_line("k_add_i64((k_i64)(20), jpad_g,"),
         "(k_i64)(20), jpad_g,", "(k_i64)(16), jpad_g,",
         "R15: solid_model validate_glb_layout full 64-bit alignment and oracle equivalence", glb_layout_cmd),
    ]
    for idx, (ln, old, new, rule, cmd) in enumerate(mutants, 1):
        run(BMC / "plant-mutant.sh", header, str(ln), old, new, "--",
            check, f".bmc/mutant_r{idx}.log", *cmd, expect="CAUGHT")
        if header.read_bytes() != orig:
            raise SystemExit("Extracted header was not restored after mutant")
        fails = [l for l in Path(f".bmc/mutant_r{idx}.log").read_text().splitlines()
                 if l.endswith(": FAILURE") and "cover:" not in l]
        if not any(rule in l for l in fails):
            raise SystemExit(f"Mutant R{idx} did not trigger {rule}: {fails}")

    run(BMC / "escape-hatches.sh", SYNC, expect="0 new escape hatch")


if __name__ == "__main__":
    prepare()
    verify_tla()
    verify_bmc()
    print("\nALL TLA+/TLC AND CBMC FORMAL PROOFS VERIFIED.")
