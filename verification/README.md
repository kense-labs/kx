# KX Formal Verification Report (@ 600ab34)

**All 11 TLA+ safety invariants (across `DestructionChain`, `DestructionSync`, and `ResourceLifecycle`) passed exhaustively at both base and larger model sizes (up to 17.97M generated / 3.19M distinct states). All 4 CBMC bounded model checks passed on unmodified K-generated C code with 100% cover reachability and 100% targeted mutant detection. Zero escape hatches.**

> Note: Rules and invariants were frozen under headless `/goal` execution (marked "not approved by a human").

## Reproduce

```sh
cd /Volumes/GXF-Q-8T/kense/kx
make verify
```

Prerequisites: Python 3, Git, Java 11+ (tested on OpenJDK 27), `tla2tools-1.7.4.jar`, `k v0.8.5`, `cbmc 6.11.0`, `kissat` (bundled with Kani 0.68.0), and `dmoka-skills` scripts.

---

## 1. TLA+ / TLC Model Checking (`specs/tla/`)

All three specifications are anchored line-by-line to sync commit `600ab3463e7f789833f051503ff2eb6069d63e21`, verified with `anchors.sh` (`ANCHORS OK`), frozen with `freeze.sh`, checked with deadlock detection enabled and zero state constraints, and validated with `escape-hatches.sh` (`escape hatches: 0`).

| Model & Config | Parameters | Generated | Distinct | Queue Left | Depth | Verdict |
| :--- | :--- | ---: | ---: | ---: | ---: | :--- |
| `DestructionChain` (base) | 2 barrels, 3 welds | 250 | 56 | 0 | 7 | **PASS** |
| `DestructionChainLarger` | 3 barrels, 4 welds | 1,490 | 240 | 0 | 9 | **PASS** |
| `DestructionSync` (base) | 2 clients, 2 epochs, 2 events | 32,513 | 6,733 | 0 | 18 | **PASS** |
| `DestructionSyncLarger` | 3 clients, 2 epochs, 3 events | 17,972,821 | 3,186,834 | 0 | 33 | **PASS** |
| `ResourceLifecycle` (base) | 2 child slots, 4 churn ops | 363 | 72 | 0 | 7 | **PASS** |
| `ResourceLifecycleLarger` | 3 child slots, 5 churn ops | 1,997 | 276 | 0 | 9 | **PASS** |

### Invariant & Targeted Mutant Summary

| Spec | Invariant | Anchored Source | Targeted Mutant | Outcome |
| :--- | :--- | :--- | :--- | :--- |
| `DestructionSync` | `MonotonicEventSeq` | `engine/domain/net_sync.k:72-96` | `L74: seq \|-> lastSeq + 1` → `lastSeq` | **sync** (VIOLATION) |
| `DestructionSync` | `NoPostResetLeak` | `games/breach/bin/breach_server.k:136-151` | `L72: req.ep = epoch` → `req.ep <= epoch` | **sync** (VIOLATION) |
| `DestructionSync` | `ClientConvergence` | `games/breach/bin/breach_server.k:152-169` | `L97: [cLog EXCEPT ![c] = log]` → `cLog` | **sync** (VIOLATION) |
| `DestructionSync` | `HostSeatInvariant` | `engine/domain/session.k:54-63` | `L50: [s \in {1,2} \|-> 0]` → `[seats EXCEPT ![1] = 0]` | **sync** (VIOLATION) |
| `DestructionChain` | `DetonateAtMostOnce` | `engine/domain/destruction.k:157-172` | `L37: THEN "detonated"` → `THEN "primed"` | **sync** (VIOLATION) |
| `DestructionChain` | `WeldCountConsistent` | `engine/domain/destruction.k:119-128` | `L48: IF weldIntact[w]` → `IF TRUE` | **sync** (VIOLATION) |
| `DestructionChain` | `BrokenWeldMonotone` | `engine/domain/destruction.k:119-128` | `L52: restore weldIntact[w]=TRUE & dec brokenCount` | **sync** (VIOLATION) |
| `ResourceLifecycle` | `NoZombieAfterShutdown` | `engine/infrastructure/transport.k:51-122` | `L95: skip reaping active/exited child on shutdown` | **sync** (VIOLATION) |
| `ResourceLifecycle` | `ZeroLeaksAfterShutdown` | `engine/application/render3d.k:1592-1670` | `L91: gpuHandles' = 0` → `gpuHandles` | **sync** (VIOLATION) |
| `ResourceLifecycle` | `BoundedHandles` | `engine/application/render3d.k:1669` | `L33: gpuHandles' = 1` → `gpuHandles + 1` | **sync** (VIOLATION) |
| `ResourceLifecycle` | `NoDoubleRelease` | `engine/domain/lifecycle.k:37-46` | `L81: flag doubleRelease on idempotent stop` | **sync** (VIOLATION) |

---

## 2. CBMC Bounded Model Checking on Unmodified K-Generated C (`bmc/`)

[extract.py](../bmc/extract.py) compiles `engine/tests/engine_tests.k` with `k -O0 --no-bce` and extracts the **unmodified C functions** along with K's own checked slice macro (`K_IDX`) and signed overflow runtime traps (`k_add_i64`, `k_sub_i64`, `k_mul_i64`, `k_neg_i64`), turning every K runtime trap into a CBMC assertion. Frozen rules SHA-256 (`verification/bmc-rules.md`): `332a6dd192c5f973a7e2c6b32a9a46781c319af49390e5a6d9135779aa048919`.

| Harness | Target K Function | Bounds & Reason | Covers | Verdict & Time | Targeted Mutant |
| :--- | :--- | :--- | :--- | :--- | :--- |
| `harness_terrain_index` | `engine/domain/terrain.k:22` (`terrain::cell_index`) | Full 64-bit signed `(gx, gz)` (no bound) | 5/5 | **VERIFIED** (0.1 s) | `, 48,` → `, 47,` (**CAUGHT** R1) |
| `harness_obj_parser` | `engine/domain/mesh_obj.k:16` (`mesh_obj::parse_face_index`) | `len` 0..10 (`unwind 12`: covers empty, sign, slash, >`10^6` guard); `vcount` in `[-4, 16] U {1000001}` | 6/6 | **VERIFIED** (26.5 s) | `(val_g), 1,` → `(val_g), 0,` (**CAUGHT** R2) |
| `harness_net_parser` | `engine/domain/net_sync.k:99` (`net_sync::parse_i64_field`) | `len` 0..10 (`unwind 12`: covers empty, sign, sep, CR/LF, >`10^8` guard); `start_pos` in `[0, len]`, `last` in `{0, 1}` | 5/5 | **VERIFIED** (116.9 s, kissat) | `k_neg_i64(...)` → `val_g` (**CAUGHT** R3) |
| `harness_event_valid` | `engine/domain/net_sync.k:60` (`net_sync::valid_event`) | Full 64-bit signed 8-tuple (no bound, no assumptions) | 6/6 | **VERIFIED** (0.1 s) | `> (k_i64)(6)` → `> (k_i64)(7)` (**CAUGHT** R4) |

### Scope Limits (What Formal Verification Does Not Cover)
- Inputs longer than 10 bytes for `parse_face_index` / `parse_i64_field` (longer digit strings terminate at the `10^6` / `10^8` overflow guards before iteration 10; longer slash suffixes are ignored after `'/'`).
- Native C/C++ internals of SDL3 GPU, Box3D, Nuklear, and OS sockets (covered instead by end-to-end tests in `make test`).
- Floating-point rounding behavior inside shaders and Box3D rigid-body impulse integration.
