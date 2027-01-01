// Pure-K UE5.5 World Partition Multi-Observer Streaming Source Union Scheduler (KRun-safe).
// Computes the union of active StreamingSourceProviders (player, drone, pre-cut sequencer camera)
// so covered cells promote cleanly to FULL/HLOD and are NEVER unloaded while any source covers them.
namespace stream_sources;

import std;
import vec;

let MAX_STREAM_SOURCES: i64 = 8;
let MAX_STREAM_CELLS:   i64 = 64;

let CELL_UNLOADED: i64 = 0;
let CELL_HLOD:     i64 = 1;
let CELL_FULL:     i64 = 2;

// --- Formally Verified Contracts (Native K Built-In SMT Prover: 7 Obligations) ---

fn valid_source_idx(idx: i64, cnt: i64) -> bool
    requires cnt >= 0 && cnt <= MAX_STREAM_SOURCES
    ensures result == (idx >= 0 && idx < cnt)
{
    return idx >= 0 && idx < cnt;
}

fn valid_cell_idx(idx: i64, cnt: i64) -> bool
    requires cnt >= 0 && cnt <= MAX_STREAM_CELLS
    ensures result == (idx >= 0 && idx < cnt)
{
    return idx >= 0 && idx < cnt;
}

fn valid_cell_lod_state(st: i64) -> bool
    ensures result == (st >= CELL_UNLOADED && st <= CELL_FULL)
{
    return st >= CELL_UNLOADED && st <= CELL_FULL;
}

fn cell_state_union_max(a: i64, b: i64) -> i64
    requires a >= CELL_UNLOADED && a <= CELL_FULL && b >= CELL_UNLOADED && b <= CELL_FULL
    ensures result >= a && result >= b && result <= CELL_FULL
{
    if a >= b { return a; }
    return b;
}

fn source_radii_ordered(full_r: i64, hlod_r: i64) -> bool
    requires full_r >= 1 && hlod_r >= 1
    ensures result == (hlod_r >= full_r)
{
    return hlod_r >= full_r;
}

fn cell_covered_never_unloaded(st: i64) -> bool
    requires st >= CELL_UNLOADED && st <= CELL_FULL
    ensures result == (st != CELL_UNLOADED)
{
    return st != CELL_UNLOADED;
}

// Per-frame World Partition multi-observer cell promotion budget.
fn cell_promote_budget(pending_cells: i64, max_promotes: i64) -> i64
    ensures result >= 0 && result <= MAX_STREAM_CELLS
{
    if pending_cells <= 0 || max_promotes <= 0 { return 0; }
    let p = if pending_cells > MAX_STREAM_CELLS { MAX_STREAM_CELLS } else { pending_cells };
    let m = if max_promotes > MAX_STREAM_CELLS { MAX_STREAM_CELLS } else { max_promotes };
    if p <= m { return p; }
    return m;
}

struct StreamSource {
    pos:     float3 = float3 { 0.0, 0.0, 0.0 },
    full_r:  f32    = 30.0,
    hlod_r:  f32    = 80.0,
    enabled: bool   = true,
}

struct WorldCell {
    center: float3 = float3 { 0.0, 0.0, 0.0 },
    state:  i64    = CELL_UNLOADED,
}

struct SourceGrid {
    sources:      StreamSource[8] = [StreamSource { .. }; 8],
    source_count: i64             = 0,
    cells:        WorldCell[64]   = [WorldCell { .. }; 64],
    cell_count:   i64             = 0,
    full_count:   i64             = 0,
    hlod_count:   i64             = 0,
}

fn add_source(g: SourceGrid&, pos: float3, full_r: f32, hlod_r: f32) -> i64 {
    if g.source_count >= MAX_STREAM_SOURCES { return -1; }
    let fr = max(1.0, full_r);
    let hr = max(fr, hlod_r);
    let idx = g.source_count;
    g.sources[idx] = StreamSource { pos: pos, full_r: fr, hlod_r: hr, enabled: true };
    g.source_count += 1;
    return idx;
}

fn add_cell(g: SourceGrid&, center: float3) -> i64 {
    if g.cell_count >= MAX_STREAM_CELLS { return -1; }
    let idx = g.cell_count;
    g.cells[idx] = WorldCell { center: center, state: CELL_UNLOADED };
    g.cell_count += 1;
    return idx;
}

fn set_source_enabled(g: SourceGrid&, idx: i64, en: bool) -> bool {
    let sc = min(g.source_count, MAX_STREAM_SOURCES);
    if !valid_source_idx(idx, sc) { return false; }
    g.sources[idx].enabled = en;
    return true;
}

// Compute exact multi-source union LOD state for all world partition cells!
fn evaluate_streaming_union(g: SourceGrid&) -> i64 {
    let sc = min(g.source_count, MAX_STREAM_SOURCES);
    let cc = min(g.cell_count, MAX_STREAM_CELLS);
    g.full_count = 0;
    g.hlod_count = 0;

    for ci in cc {
        if !valid_cell_idx(ci, cc) { break; }
        var st: i64 = CELL_UNLOADED;
        let cp = g.cells[ci].center;
        for si in sc {
            if !valid_source_idx(si, sc) { break; }
            let src = g.sources[si];
            if !src.enabled { continue; }
            let d = length(cp - src.pos);
            let want = if d <= src.full_r { CELL_FULL } else if d <= src.hlod_r { CELL_HLOD } else { CELL_UNLOADED };
            st = cell_state_union_max(st, want);
        }
        g.cells[ci].state = st;
        if st == CELL_FULL { g.full_count += 1; }
        else if st == CELL_HLOD { g.hlod_count += 1; }
    }
    return g.full_count + g.hlod_count;
}
