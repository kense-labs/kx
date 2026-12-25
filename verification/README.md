# KX Formal Verification Report (@ ec5d046)

**All 28 TLA+ safety invariants (across 8 specs and 16 exhaustive BFS configs: `DestructionChain`, `DestructionSync`, `ResourceLifecycle`, `UdpReconciliation`, `SceneTreeLifecycle`, `AudioBusRouting`, `UndoRedoTransaction`, and `PipeModelPipeline`, totaling 20.94M generated / 3.38M distinct states with 0 left on queue) passed at both base and larger model sizes. All 15 CBMC bounded model checks (`R1`–`R15`, covering 16 unmodified K-generated C functions) passed with 100% cover reachability (88/88) and 100% targeted mutant detection (43/43 total mutants caught). Zero escape hatches.**

> Status: All 28 TLA+ invariants and CBMC rules `R1`–`R15` are frozen against sync commit `ec5d0465c41c646e96f05b9dd3a05a41283000b0`.

## Reproduce

```sh
cd /Volumes/GXF-Q-8T/kense/kx
make verify
```

Prerequisites: Python 3, Git, Java 11+ (tested on OpenJDK 27), `tla2tools-1.7.4.jar`, `k v0.8.5`, `cbmc 6.11.0`, `kissat` (bundled with Kani 0.68.0), and `dmoka-skills` scripts.

---

## 1. TLA+ / TLC Model Checking (`specs/tla/`)

All seven specifications are anchored line-by-line to sync commit `9f513e297df4560f5c85d9b9101b8b936540f7f2`, verified with `anchors.sh` (`ANCHORS OK`), frozen with `freeze.sh` (`FROZEN OK`), checked with deadlock detection enabled and zero state constraints, and validated with `escape-hatches.sh` (`escape hatches: 0`).

| Model & Config | Parameters | Generated | Distinct | Queue Left | Depth | Verdict |
| :--- | :--- | ---: | ---: | ---: | ---: | :--- |
| `DestructionChain` (base) | 2 barrels, 3 welds | 250 | 56 | 0 | 7 | **PASS** |
| `DestructionChainLarger` | 3 barrels, 4 welds | 1,490 | 240 | 0 | 9 | **PASS** |
| `DestructionSync` (base) | 2 clients, 2 epochs, 2 events | 32,513 | 6,733 | 0 | 20 | **PASS** |
| `DestructionSyncLarger` | 3 clients, 2 epochs, 3 events | 17,972,821 | 3,186,834 | 0 | 33 | **PASS** |
| `ResourceLifecycle` (base) | 2 child slots, 4 churn ops (`gpu/phys/audio/ui`) | 363 | 72 | 0 | 7 | **PASS** |
| `ResourceLifecycleLarger` | 3 child slots, 5 churn ops (`gpu/phys/audio/ui`) | 1,997 | 276 | 0 | 9 | **PASS** |
| `UdpReconciliation` (base) | MaxSeq 3, MaxPending 2, MaxEpoch 2 | 107,162 | 19,701 | 0 | 21 | **PASS** |
| `UdpReconciliationLarger` | MaxSeq 3, MaxPending 3, MaxEpoch 2 | 83,739 | 15,295 | 0 | 21 | **PASS** |
| `SceneTreeLifecycle` (base) | 3 slots `{0,1,2}`, MaxGen 2, MaxOps 4 | 40,012 | 3,224 | 0 | 8 | **PASS** |
| `SceneTreeLifecycleLarger` | 4 slots `{0,1,2,3}`, MaxGen 3, MaxOps 5 | 2,512,229 | 121,961 | 0 | 9 | **PASS** |
| `AudioBusRouting` (base) | 4 buses `{0..3}`, MaxOps 4 | 7,127 | 1,473 | 0 | 5 | **PASS** |
| `AudioBusRoutingLarger` | 5 buses `{0..4}`, MaxOps 5 | 165,369 | 24,506 | 0 | 6 | **PASS** |
| `UndoRedoTransaction` (base) | Cap 3, MaxOps 5, Vals `{1,2}` | 728 | 232 | 0 | 6 | **PASS** |
| `UndoRedoTransactionLarger` | Cap 4, MaxOps 6, Vals `{1,2}` | 1,794 | 549 | 0 | 7 | **PASS** |
| `PipeModelPipeline` (base) | MaxSteps 3, MaxParts 2, MaxRuns 2, Variants `{1,2}` | 1,193 | 333 | 0 | 12 | **PASS** |
| `PipeModelPipelineLarger` | MaxSteps 4, MaxParts 3, MaxRuns 3, Variants `{1,2}` | 4,403 | 1,195 | 0 | 16 | **PASS** |

### Invariant & Targeted Mutant Summary (28/28 ABLE TO FAIL)

| Spec | Invariant | Anchored Source | Targeted Mutant | Outcome |
| :--- | :--- | :--- | :--- | :--- |
| `DestructionSync` | `MonotonicEventSeq` | `engine/domain/net_sync.k:72-96` | `L74: seq \|-> lastSeq + 1` → `lastSeq` | **ABLE TO FAIL** |
| `DestructionSync` | `NoPostResetLeak` | `games/breach/bin/breach_server.k:136-151` | `L72: req.ep = epoch` → `req.ep <= epoch` | **ABLE TO FAIL** |
| `DestructionSync` | `ClientConvergence` | `games/breach/bin/breach_server.k:152-169` | `L97: [cLog EXCEPT ![c] = log]` → `cLog` | **ABLE TO FAIL** |
| `DestructionSync` | `HostSeatInvariant` | `engine/domain/session.k:54-63` | `L50: [s \in {1,2} \|-> 0]` → `[seats EXCEPT ![1] = 0]` | **ABLE TO FAIL** |
| `DestructionChain` | `DetonateAtMostOnce` | `engine/domain/destruction.k:157-172` | `L37: THEN "detonated"` → `THEN "primed"` | **ABLE TO FAIL** |
| `DestructionChain` | `WeldCountConsistent` | `engine/domain/destruction.k:119-128` | `L48: IF weldIntact[w]` → `IF TRUE` | **ABLE TO FAIL** |
| `DestructionChain` | `BrokenWeldMonotone` | `engine/domain/destruction.k:119-128` | `L52: restore weldIntact[w]=TRUE & dec brokenCount` | **ABLE TO FAIL** |
| `ResourceLifecycle` | `NoZombieAfterShutdown` | `engine/infrastructure/transport.k:51-121` | `L103: skip reaping active/exited child on shutdown` | **ABLE TO FAIL** |
| `ResourceLifecycle` | `ZeroLeaksAfterShutdown` | `games/voyager/presentation/studio_hud.k:140-158` | `L101: uiHandles' = 0` → `uiHandles` | **ABLE TO FAIL** |
| `ResourceLifecycle` | `BoundedHandles` | `engine/application/render3d.k:1457` | `L37: gpuHandles' = 1` → `gpuHandles + 1` | **ABLE TO FAIL** |
| `ResourceLifecycle` | `NoDoubleRelease` | `engine/domain/lifecycle.k:39-49` | `L86: flag doubleRelease on idempotent stop` | **ABLE TO FAIL** |
| `UdpReconciliation` | `BoundedPendingInputs` | `engine/domain/net_udp.k:207-223` | `L50: skip ring-buffer eviction when full` | **ABLE TO FAIL** |
| `UdpReconciliation` | `MonotonicAck` | `engine/domain/net_udp.k:227-256` | `L107: accept out-of-order older ack` | **ABLE TO FAIL** |
| `UdpReconciliation` | `EpochResetClearsStale` | `engine/domain/net_udp.k:229-236` | `L104: retain stale pending inputs on epoch reset` | **ABLE TO FAIL** |
| `UdpReconciliation` | `StateConvergenceAfterReconcile` | `engine/domain/net_udp.k:227-256` | `L112: skip adopting authoritative state on reconcile` | **ABLE TO FAIL** |
| `SceneTreeLifecycle` | `NoStaleHandleDereference` | `engine/domain/scene_tree.k:176-186` | `L157: drop generation equality guard (ABA)` | **ABLE TO FAIL** |
| `SceneTreeLifecycle` | `AcyclicHierarchy` | `engine/domain/scene_tree.k:311-322` | `L85: ~IsAncestor(ch, np)` → `TRUE` | **ABLE TO FAIL** |
| `SceneTreeLifecycle` | `PausedRespectsProcessMode` | `engine/domain/scene_tree.k:361-377` | `L109: ELSE ~paused` → `ELSE TRUE` | **ABLE TO FAIL** |
| `SceneTreeLifecycle` | `AreaEnterExitBalanced` | `engine/domain/scene_tree.k:605-636` | `L125: skip clearing areaInside on exit` | **ABLE TO FAIL** |
| `AudioBusRouting` | `SendGraphAcyclic` | `engine/domain/audio_bus.k:136-157` | `L56: ~Reaches(target, idx)` → `TRUE` | **ABLE TO FAIL** |
| `AudioBusRouting` | `MasterSinkOnly` | `engine/domain/audio_bus.k:100-157` | `L57: route non-Master bus to sink -1` | **ABLE TO FAIL** |
| `AudioBusRouting` | `SoloExcludesNonSolo` | `engine/domain/audio_bus.k:188-205` | `L39: drop (~anyS \/ cSolo) gate in EvalAudible` | **ABLE TO FAIL** |
| `UndoRedoTransaction` | `CursorWithinBounds` | `engine/domain/undo_redo.k:64-67` | `L32: IF cursor < Cap` → `IF TRUE` (overflow cap) | **ABLE TO FAIL** |
| `UndoRedoTransaction` | `CommitTruncatesRedo` | `engine/domain/undo_redo.k:115-130` | `L33: keep stale redo tail after commit` | **ABLE TO FAIL** |
| `UndoRedoTransaction` | `UndoRedoRestoresExactState` | `engine/domain/undo_redo.k:132-139` | `L60: hist[cursor].old` → `hist[cursor].new` | **ABLE TO FAIL** |
| `PipeModelPipeline` | `BudgetBounded` | `engine/domain/model_pipe.k:272-278` | `L51: IF steps < MaxSteps` → `IF TRUE` | **ABLE TO FAIL** |
| `PipeModelPipeline` | `ExportRequiresValidEval` | `engine/domain/solid_model.k:2125-2144` | `L101: /\ AllWatertight` → `/\ Len(parts) > 0` | **ABLE TO FAIL** |
| `PipeModelPipeline` | `VariantIsolation` | `engine/domain/model_pipe.k:1217-1255` | `L40: parts' = <<>>` → `parts' = parts` | **ABLE TO FAIL** |

---

## 2. CBMC Bounded Model Checking on Unmodified K-Generated C (`bmc/`)

[extract.py](../bmc/extract.py) compiles `engine/tests/engine_tests.k` with `k -O0 --no-bce` and extracts **16 unmodified C functions** along with K's own checked slice macro (`K_IDX`) and signed overflow/division/range runtime traps (`k_add_i64`, `k_sub_i64`, `k_mul_i64`, `k_neg_i64`, `k_div_i64`, `K_RANGE`), turning every K runtime trap into a CBMC assertion. Frozen rules SHA-256 (`verification/bmc-rules.md`): `d7171c561322ae57375e379f9de38e5f760a2c915fa0c12ed5ecb05047e9eda1`.

| Harness | Target K Function | Bounds & Reason | Covers | Verdict & Time | Targeted Mutant |
| :--- | :--- | :--- | :--- | :--- | :--- |
| `harness_terrain_index` | `engine/domain/terrain.k:22` (`terrain::cell_index`) | Full 64-bit signed `(gx, gz)` (no bound) | 5/5 | **VERIFIED** (0.0 s) | `, 48,` → `, 47,` (**CAUGHT** R1) |
| `harness_obj_parser` | `engine/domain/mesh_obj.k:16` (`mesh_obj::parse_face_index`) | `len` 0..10 (`unwind 12`: empty, sign, slash, >`10^6`); `vcount` in `[-4, 16] U {1000001}` | 6/6 | **VERIFIED** (3.4 s) | `(val_g), 1,` → `(val_g), 0,` (**CAUGHT** R2) |
| `harness_net_parser` | `engine/domain/net_sync.k:99` (`net_sync::parse_i64_field`) | `len` 0..10 (`unwind 12`: empty, sign, sep, CR/LF, >`10^8`); `start_pos` in `[0, len]`, `last` in `{0, 1}` | 5/5 | **VERIFIED** (18.0 s, kissat) | `k_neg_i64(...)` → `val_g` (**CAUGHT** R3) |
| `harness_event_valid` | `engine/domain/net_sync.k:60` (`net_sync::valid_event`) | Full 64-bit signed 8-tuple (no bound) | 6/6 | **VERIFIED** (0.1 s) | `> (k_i64)(6)` → `> (k_i64)(7)` (**CAUGHT** R4) |
| `harness_gltf_parser` | `engine/domain/gltf.k:49` (`gltf::parse_u32_token`) | `len` 0..10 (`unwind 12`); `pos` in `[-1, len+1]`; full 64-bit `max_val` | 6/6 | **VERIFIED** (55.7 s, kissat) | `> max_val` → `>= max_val` (**CAUGHT** R5) |
| `harness_udp_header` | `engine/domain/net_udp.k:100` (`net_udp::decode_header`) | `len` 0..44 + oversized `1201` (`unwind 46`) | 6/6 | **VERIFIED** (0.6 s, kissat) | `kind > 4` → `kind > 5` (**CAUGHT** R6) |
| `harness_glb_header` | `engine/domain/gltf.k:367` (`gltf::parse_glb_header`) | `len` 0..48 + oversized `16777217` (`unwind 50`) | 6/6 | **VERIFIED** (2.7 s, kissat) | `ver == 2` → `ver == 3` (**CAUGHT** R7) |
| `harness_lod_select` | `engine/domain/culling.k:84` (`culling::select_lod`) | Unconstrained full 64-bit signed `(dist_mm, prev_lod, hys_mm)` (monotonicity + bounds + oracle) | 6/6 | **VERIFIED** (0.2 s) | `hys > 5000` → `hys > 6000` (**CAUGHT** R8) |
| `harness_scene_slot_valid` | `engine/domain/scene_tree.k:176` (`scene_tree::validate_slot_gen`) | Unconstrained full-width `(slot: i64, gen: u32, pool_len: i64, alive: bool, slot_gen: u32)` | 6/6 | **VERIFIED** (0.0 s) | `slot_gen == gen` → `>= gen` (**CAUGHT** R9) |
| `harness_nav_cell_index` | `engine/domain/nav3d.k:85` (`nav3d::layer_cell_index`) | Unconstrained full 64-bit signed `(layer, cx, cz, grid_w, grid_h, num_layers)` (bounds + Euclidean bijection + oracle) | 6/6 | **VERIFIED** (10.8 s, kissat) | `num_layers > 2` → `> 3` (**CAUGHT** R10) |
| `harness_audio_bus_send` | `engine/domain/audio_bus.k:136` (`audio_bus::can_route_bus`) | `len` 0..16 (`unwind 18`: `MAX_BUSES = 16`); unconstrained 64-bit table entries & `(count, idx, target)` | 6/6 | **VERIFIED** (28.0 s, kissat) | `idx <= 0` → `idx < 0` (**CAUGHT** R11) |
| `harness_undo_cursor` | `engine/domain/undo_redo.k:52` (`undo_redo::step_cursor`) | Unconstrained full 64-bit signed `(cursor, count, cap, op)` (bounds + redo truncation + oracle) | 6/6 | **VERIFIED** (0.1 s) | `cursor + 1` → `count` (**CAUGHT** R12) |
| `harness_nav_layer_mask` | `engine/domain/nav3d.k:96` & `world_ir.k:234` (`layer_mask_allows`, `parse_process_mode_code`) | Full 32-bit `(cell_mask, agent_mask)` + byte slice `len` 0..13 (`unwind 14`: all 5 modes + unknown) | 6/6 | **VERIFIED** (0.4 s, kissat) | `"when_paused" -> 2` → `3` (**CAUGHT** R13) |
| `harness_solid_closed` | `engine/domain/solid_model.k:63` (`solid_model::check_closed_manifold_edges`) | Sorted edge slice `len` 0..6 (`unwind 8`: empty, odd, pair, 6-edge shell, open/dup/self-loop) + full 64-bit `vertex_count` & edge keys | 6/6 | **VERIFIED** (73.3 s, kissat) | `u == v` → `u == vlim` (**CAUGHT** R14) |
| `harness_glb_layout` | `engine/domain/solid_model.k:104` (`solid_model::validate_glb_layout`) | Unconstrained full 64-bit signed `(json_len, bin_len)` (alignment + 16 MiB cap + oracle) | 6/6 | **VERIFIED** (0.3 s) | `20 + jpad` → `16 + jpad` (**CAUGHT** R15) |

### Scope Limits (What Formal Verification Does Not Cover)
- Inputs longer than 10 bytes for `parse_face_index` / `parse_i64_field` / `parse_u32_token` (longer digit strings terminate at the `10^6` / `10^8` overflow guards before iteration 10) and longer than 13 bytes for `parse_process_mode_code` (lengths other than 6/7/8/11 return `-1` immediately).
- Native C/C++ internals of SDL3 GPU, Box3D, Nuklear, and OS sockets (covered instead by end-to-end tests and the 1,000-frame GPU/Box3D soak in `make test`).
- Floating-point rounding behavior inside shaders, audio DSP filters, and Box3D rigid-body impulse integration.
