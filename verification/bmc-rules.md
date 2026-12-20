# Bounded Model Checking Rules (KX @ 10ef572)

Status: headless / not approved by a human (auto-frozen under `/goal`).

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
- **Rule**: For every triple of unconstrained 64-bit signed integers `(dist_mm, prev_lod, hys_mm)` (full `int64_t` range; no bounds, no assumptions), `select_lod` never triggers a K runtime overflow/unreachable trap, always returns a tier in `[0, 3]`, is monotone non-decreasing in `dist_mm`, and matches an independent reference oracle.
- **Assertion**: `__CPROVER_assert(actual == expected, "R8: culling select_lod full 64-bit oracle equivalence")` + monotonicity + bounds + K runtime traps.
