# Bounded Model Checking Rules (KX @ ec5d046)

Status: approved by user via `implementation_plan.md` (human-approved formal proof obligations R1–R15).

## R1: Terrain Grid Cell Index Safety and Bijection
- **Target**: `engine/domain/terrain.k:22-25` (`terrain::cell_index`)
- **Source**: Module doc comment ("Bounds-checked flat index for (gx, gz). Returns -1 if out of range.") and terrain `GRID = 48`, `CELLS = 2304`.
- **Rule**: For every 64-bit signed `(gx, gz)` (full `int64_t` range; no bound), `cell_index` never triggers a K runtime overflow/unreachable trap, returns `-1` iff `gx < 0 || gx >= 48 || gz < 0 || gz >= 48`, and otherwise returns `idx` satisfying `0 <= idx < 2304`, `idx / 48 == gz`, and `idx % 48 == gx`.
- **Assertion**: `__CPROVER_assert(ok, "R1: terrain cell_index bounds and bijection")` + built-in K overflow/unreachable traps.

## R2: Wavefront OBJ Face Index Parser Safety and Oracle Equivalence
- **Target**: `engine/domain/mesh_obj.k:16-39` (`mesh_obj::parse_face_index`)
- **Source**: Module doc comment ("Parse one OBJ face vertex token into a 0-based vertex index bounded by [0, vertex_count - 1]. Returns -1 on invalid input.").
- **Rule**: For every byte slice `token` of length `0..10` (covers empty, minus-only, multi-digit up to `10^7` exceeding `MAX_INDEX_VAL = 1000000`, slash suffix `a/b/c`, and non-digit rejection; longer tokens repeat the same digit/rejection loop) and symbolic `vertex_count` covering negative, zero, positive, and `> MAX_INDEX_VAL` values, `parse_face_index` never triggers a K slice OOB or signed overflow trap and always matches an independent reference oracle.
- **Assertion**: `__CPROVER_assert(actual == expected, "R2: obj parse_face_index oracle equivalence")` + built-in K slice/overflow traps.

## R3: Multiplayer Wire Field Parser Safety and Oracle Equivalence
- **Target**: `engine/domain/net_sync.k:99-125` (`net_sync::parse_i64_field`)
- **Source**: Module doc comment ("Bounds- and overflow-checked on arbitrary untrusted network input.") and CSV wire protocol `"seq,epoch,client,kind,x_mm,y_mm,z_mm,param"`.
- **Rule**: For every byte slice `s` of length `0..10` (covers empty, negative sign, up to 9+ digits exceeding the `100000000` overflow guard, delimiter `','`, CR/LF termination, and trailing junk), symbolic start offset `pos` in `[0, len]`, and `last` in `{0, 1}`, `parse_i64_field` never triggers a K slice OOB or signed overflow trap, keeps `pos` within `[start_pos, len]`, and matches an independent reference oracle on both return value and ok flag.
- **Assertion**: `__CPROVER_assert(ok == exp_ok && (!ok || (val == exp_val && pos == exp_pos)), "R3: net_sync parse_i64_field oracle equivalence")` + built-in K slice/overflow traps.

## R4: Multiplayer Event Domain Validation (Full 64-bit Symbolic Range)
- **Target**: `engine/domain/net_sync.k:60-68` (`net_sync::valid_event`)
- **Source**: Authoritative event domain invariants (`seq > 0`, `epoch > 0`, `client > 0`, `kind in [1, 6]`, `x_mm/y_mm/z_mm in [-1000000, 1000000]`, `param in [0, 100000]`).
- **Rule**: For every 8-tuple of unconstrained 64-bit signed integers `(seq, epoch, client, kind, x_mm, y_mm, z_mm, param)` (full `int64_t` range; no bound, no assumptions), `valid_event` never triggers a K runtime overflow/unreachable trap and returns `true` iff all four domain predicates hold simultaneously.
- **Assertion**: `__CPROVER_assert((bool)actual == expected, "R4: net_sync valid_event full 64-bit domain predicate")` + built-in K runtime traps.

## R5: glTF 2.0 Unsigned Integer Token Parser Safety and Oracle Equivalence
- **Target**: `engine/domain/gltf.k:49-76` (`gltf::parse_u32_token`)
- **Source**: Module doc comment ("Bounds- and overflow-checked non-negative integer token parser for untrusted glTF JSON.") and `MAX_U32_VAL = 100000000`.
- **Rule**: For every byte slice `src` of length `0..10` (covers empty, leading whitespace, multi-digit values exceeding `10^8`, negative signs, and non-digit tokens), symbolic start offset `pos` in `[-1, len + 1]`, and unconstrained 64-bit signed `max_val`, `parse_u32_token` never triggers a K slice OOB, division-by-zero, or signed overflow trap, advances `pos` strictly within `(start_pos, len]` on success, bounds `0 <= val <= max_val`, and matches an independent reference oracle on `(ok, val, pos)`.
- **Assertion**: `__CPROVER_assert(((bool)ok == exp_ok) && actual == exp_val && pos == exp_pos, "R5: gltf parse_u32_token oracle equivalence")` + built-in K slice/overflow traps.

## R6: Binary UDP Wire Header Decoder Safety and Oracle Equivalence
- **Target**: `engine/domain/net_udp.k:100-126` (`net_udp::decode_header`)
- **Source**: Module doc comment ("Strictly bounds- and domain-checked binary UDP header decoder") and fixed 24-byte LE header (`MAGIC=0x4B585533`, `PROTO_VER=1`, `kind in 1..4`, `epoch > 0`, `seq > 0`, `payload + 24 == buf.len <= 1200`).
- **Rule**: For every byte buffer of length `0..44` plus oversized `1201` (covering `<24` short, exact `24`, `40`, arbitrary payload lengths, and `>1200` oversized datagrams; only bytes `0..23` are indexed after length gating), `decode_header` never triggers a K slice OOB or signed overflow trap and matches an independent reference oracle on `ok` and all 8 decoded header fields.
- **Assertion**: `__CPROVER_assert(eq, "R6: net_udp decode_header binary wire oracle equivalence")` + built-in K slice/overflow traps.

## R7: Binary glTF 2.0 (.glb) Container Header & Chunk Safety and Oracle Equivalence
- **Target**: `engine/domain/gltf.k:367-412` (`gltf::parse_glb_header`)
- **Source**: Module doc comment ("Strictly bounds- and alignment-checked binary glTF 2.0 (.glb) header & chunk validator") and glTF 2.0 GLB specification (`magic=0x46546C67`, `version=2`, 4-byte aligned total/JSON/BIN chunks, `<= 16 MiB`, zero 32-bit wraparound).
- **Rule**: For every byte buffer of length `0..48` plus oversized `16777217` (covering `<20` short, exact JSON-only, JSON+BIN, misaligned lengths, malicious `0xFFFFFFFC` wraparound, and `>16 MiB` oversized inputs), `parse_glb_header` never triggers a K slice OOB, signed overflow, or narrowing cast trap, and matches an independent reference oracle on `ok` and all 6 header fields.
- **Assertion**: `__CPROVER_assert(eq, "R7: gltf parse_glb_header container safety and oracle equivalence")` + built-in K slice/overflow/range traps.

## R8: Hysteresis Multi-LOD Selector Safety, Monotonicity & Full 64-bit Oracle Equivalence
- **Target**: `engine/domain/culling.k:84-111` (`culling::select_lod`)
- **Source**: Module doc comment ("Deterministic integer hysteresis LOD selector") and tier thresholds `28m / 68m / 140m` with bounded hysteresis `<= 5m`.
- **Rule**: For every triple of unconstrained 64-bit signed integers `(dist_mm, prev_lod, hys_mm)` (full `int64_t` range; no bounds), `select_lod` never triggers a K runtime overflow/unreachable trap, always returns a tier in `[0, 3]`, is monotone non-decreasing in `dist_mm`, and matches an independent reference oracle.
- **Assertion**: `__CPROVER_assert(actual == expected, "R8: culling select_lod full 64-bit oracle equivalence")` + monotonicity + bounds + K runtime traps.

## R9: SceneTree Generational Handle Validation & ABA Rejection (Full-Width)
- **Target**: `engine/domain/scene_tree.k:176-180` (`scene_tree::validate_slot_gen`)
- **Source**: Module doc comment ("Pure generational handle validator ... Guarantees zero OOB slot reads and strict ABA stale-generation rejection.").
- **Rule**: For every unconstrained 5-tuple `(slot: int64_t, gen: uint32_t, pool_len: int64_t, alive: bool, slot_gen: uint32_t)` across the full bit-width domain (no bounds), `validate_slot_gen` never traps and returns `true` iff `0 <= slot < pool_len`, `pool_len > 0`, `alive == true`, `gen != 0`, and `slot_gen == gen`.
- **Assertion**: `__CPROVER_assert((bool)actual == expected, "R9: scene_tree validate_slot_gen full-width ABA oracle equivalence")` + strict bounds/liveness assertion + K runtime traps.

## R10: Multi-Layer 3D NavMap Cell Index Safety & Bijection (Full 64-bit)
- **Target**: `engine/domain/nav3d.k:85-93` (`nav3d::layer_cell_index`)
- **Source**: Module doc comment ("Bounds- and overflow-checked 3D multi-layer grid cell index ... Returns -1 if any coordinate/dimension is out of range; otherwise strict bijection in [0, num_layers * grid_w * grid_h).") and `MAX_LAYERS = 2`, `MAX_CELLS = 32768`.
- **Rule**: For every unconstrained 6-tuple of 64-bit signed integers `(layer, cx, cz, grid_w, grid_h, num_layers)` (full `int64_t` range; no bounds), `layer_cell_index` never triggers a K signed overflow/unreachable trap, returns `-1` outside valid bounds (`1 <= grid_w, grid_h <= 128`, `1 <= num_layers <= 2`, `0 <= layer < num_layers`, `0 <= cx < grid_w`, `0 <= cz < grid_h`), and otherwise returns `idx` in `[0, 32768)` satisfying exact Euclidean inverse uniqueness for `(layer, cz, cx)` and oracle equivalence.
- **Assertion**: `__CPROVER_assert(actual == expected, "R10: nav3d layer_cell_index full 64-bit bounds and bijection")` + Euclidean inverse assertion + K runtime traps.

## R11: AudioBus Cycle-Free Send-Graph Validator Safety & Oracle Equivalence
- **Target**: `engine/domain/audio_bus.k:136-147` (`audio_bus::can_route_bus`)
- **Source**: Module doc comment ("Pure cycle-free send-graph validator ... Guarantees bus 0 (Master) stays the unique root sink, bounds stay safe, and idx -> target creates no cycle.") and `MAX_BUSES = 16`.
- **Rule**: For every send-table slice of length `0..16` with unconstrained 64-bit signed entries and unconstrained 64-bit signed `(count, idx, target)`, `can_route_bus` never triggers a K slice OOB or overflow trap, always rejects bus `0` (Master) re-routing, self-loops, out-of-range indices, and cycles, and matches an independent reference oracle.
- **Assertion**: `__CPROVER_assert((bool)actual == expected, "R11: audio_bus can_route_bus cycle-free DAG oracle equivalence")` + Master-sink/bounds invariant + K slice/runtime traps.

## R12: UndoRedo Cursor/Count State-Machine Transitions (Full 64-bit)
- **Target**: `engine/domain/undo_redo.k:52-69` (`undo_redo::step_cursor`)
- **Source**: Module doc comment ("Pure cursor/count state machine transition ... Guarantees 0 <= cursor <= count <= cap and strict forward-redo truncation on OP_COMMIT.") and `MAX_HISTORY = 64`.
- **Rule**: For every unconstrained 4-tuple of 64-bit signed integers `(cursor, count, cap, op)` (full `int64_t` range; no bounds), `step_cursor` never triggers a K signed overflow/unreachable trap, preserves `0 <= nc <= nt <= cap` on every accepted transition, enforces `nc == nt` on `OP_COMMIT` (forward redo truncation), and matches an independent reference oracle on `(nc, nt, ok)`.
- **Assertion**: `__CPROVER_assert(nc == exp_c && nt == exp_t && (bool)ok == exp_ok, "R12: undo_redo step_cursor full 64-bit state-machine oracle equivalence")` + bounds/truncation invariants + K runtime traps.

## R13: NavLayer 32-Bit Mask Algebra & WorldIR ProcessMode Parser Safety
- **Target**: `engine/domain/nav3d.k:96-98` (`nav3d::layer_mask_allows`) and `engine/domain/world_ir.k:234-251` (`world_ir::parse_process_mode_code`)
- **Source**: Navigation layer 32-bit bitmask overlap (`(cell_mask & agent_mask) != 0`) and Godot `ProcessMode` string parser (`inherit` / `pausable` / `when_paused` / `always` / `disabled` -> `0..4`, else `-1`).
- **Rule**: For every unconstrained 32-bit pair `(cell_mask, agent_mask)` and every byte slice `s` of length `0..13` (covering empty, all 5 valid mode strings of length `6..11`, and longer strings), neither function triggers a K slice OOB or runtime trap, `layer_mask_allows` obeys commutativity and zero-annihilation, `parse_process_mode_code` outputs strictly in `[-1, 4]`, and both match independent reference oracles.
- **Assertion**: `__CPROVER_assert(mode_act == mode_exp && (bool)mask_act == mask_exp, "R13: nav3d layer_mask_allows and world_ir parse_process_mode_code oracle equivalence")` + bitmask algebra + output bounds + K slice traps.

## R14: Solid-Model Closed Edge-Manifold (Watertight) Verifier Safety & Oracle Equivalence
- **Target**: `engine/domain/solid_model.k:63-100` (`solid_model::check_closed_manifold_edges` & `solid_model::flip_directed_edge`)
- **Source**: Module doc comment ("Pure closed-solid edge-manifold predicate over sorted directed half-edges") and `MAX_SOLID_VERTS = 1000000`.
- **Rule**: For every symbolic sorted-edge slice `sorted_edges` of length `0..6` (covering empty, odd counts, paired half-edges, closed 2-face shells, open boundary edges, duplicate non-manifold edges, degenerate self-loops `u == v`, and out-of-range vertex IDs) with unconstrained 64-bit packed edge keys and full unconstrained 64-bit signed `vertex_count`, `check_closed_manifold_edges` never triggers a K slice OOB, range-cast, division-by-zero, or signed overflow trap, and returns `true` iff `vertex_count in [1, 1000000]`, `len` is positive even, keys are strictly ascending with valid distinct endpoints `< vertex_count`, and every directed edge `(u -> v)` has its exact reverse `(v -> u)` present.
- **Assertion**: `__CPROVER_assert((bool)actual == expected, "R14: solid_model check_closed_manifold_edges oracle equivalence")` + bounds invariant + K slice/overflow/range traps.

## R15: GLB 2.0 Export Container Layout & Alignment Safety (Full 64-bit)
- **Target**: `engine/domain/solid_model.k:104-126` (`solid_model::validate_glb_layout`)
- **Source**: Module doc comment ("Pure 4-byte-aligned GLB 2.0 container layout & overflow validator") and `GLB_MAX_BYTES = 16777216` (matching `gltf::GLB_MAX_BYTES`).
- **Rule**: For every unconstrained pair of 64-bit signed integers `(json_len, bin_len)` (full `int64_t` range; no bounds, no assumptions), `validate_glb_layout` never triggers a K signed overflow or narrowing cast trap, enforces 4-byte alignment on JSON/BIN/total lengths and `24 <= total_len <= 16777216` whenever accepted, and matches an independent reference oracle on `ok` and all 4 layout fields.
- **Assertion**: `__CPROVER_assert(eq, "R15: solid_model validate_glb_layout full 64-bit alignment and oracle equivalence")` + alignment/bounds invariants + K runtime traps.
