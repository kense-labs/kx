# Bounded Model Checking Rules (KX @ 2960007)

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
