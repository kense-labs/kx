// Pure-K, KRun-Safe Render Dependency Graph (UE5 RDG) Compiler & Transient Memory Aliasing Solver.
// Performs Kahn topological pass scheduling, reverse-BFS dead-pass culling (including quality masks
// for Desktop/Ultra vs Mobile profiles), exact resource lifetime [first_use, last_use] analysis,
// and interval-graph physical slot coloring so non-overlapping transient RTs share VRAM safely.
namespace rdg_graph;

import std;

let MAX_RDG_PASSES: i64 = 48;
let MAX_RDG_RES:    i64 = 48;
let MAX_RDG_IO:     i64 = 8;

let QUALITY_DESKTOP: i32 = 1;
let QUALITY_MOBILE:  i32 = 2;
let QUALITY_ALL:     i32 = 3;

let QUEUE_GRAPHICS:      i32 = 0;
let QUEUE_ASYNC_COMPUTE: i32 = 1;

let STATE_UNDEF:     i32 = 0;
let STATE_RT_WRITE:  i32 = 1;
let STATE_SRV_READ:  i32 = 2;
let STATE_UAV_WRITE: i32 = 3;
let STATE_COPY_SRC:  i32 = 4;
let STATE_COPY_DST:  i32 = 5;

let MAX_RDG_BARRIERS: i64 = 128;

// --- Native K Formal Verification Contracts (SMT-verified, 0 counterexamples) ---

fn valid_pass_idx(idx: i64, count: i64) -> bool
    requires count >= 0 && count <= MAX_RDG_PASSES
    ensures result == (idx >= 0 && idx < count)
{
    return idx >= 0 && idx < count;
}

fn valid_res_idx(idx: i64, count: i64) -> bool
    requires count >= 0 && count <= MAX_RDG_RES
    ensures result == (idx >= 0 && idx < count)
{
    return idx >= 0 && idx < count;
}

fn intervals_disjoint(f1: i64, l1: i64, f2: i64, l2: i64) -> bool
    requires f1 >= 0 && l1 >= f1 && l1 < MAX_RDG_PASSES
    requires f2 >= 0 && l2 >= f2 && l2 < MAX_RDG_PASSES
    ensures result == (l1 < f2 || l2 < f1)
{
    return l1 < f2 || l2 < f1;
}

fn can_alias_desc(w1: i32, h1: i32, fmt1: i32, use1: i32, mips1: i32,
                  w2: i32, h2: i32, fmt2: i32, use2: i32, mips2: i32) -> bool
    ensures result == (w1 == w2 && h1 == h2 && fmt1 == fmt2 && use1 == use2 && mips1 == mips2)
{
    return w1 == w2 && h1 == h2 && fmt1 == fmt2 && use1 == use2 && mips1 == mips2;
}

fn resource_bytes_safe(w: i64, h: i64, bpp: i64) -> i64
    requires w >= 1 && w <= 8192 && h >= 1 && h <= 8192 && bpp >= 1 && bpp <= 16
    ensures result >= 1 && result <= 8192 * 8192 * 16
{
    return w * h * bpp;
}

fn aliasing_savings_pct(logical_bytes: i64, physical_bytes: i64) -> i64
    requires logical_bytes >= 0 && physical_bytes >= 0 && physical_bytes <= logical_bytes
    requires logical_bytes <= 1073741824
    ensures result >= 0 && result <= 100
{
    if logical_bytes == 0 { return 0; }
    let saved = logical_bytes - physical_bytes;
    let pct = (saved * 100) / logical_bytes;
    if pct < 0 { return 0; }
    if pct > 100 { return 100; }
    return pct;
}

fn valid_queue_id(q: i32) -> bool
    ensures result == (q == QUEUE_GRAPHICS || q == QUEUE_ASYNC_COMPUTE)
{
    return q == QUEUE_GRAPHICS || q == QUEUE_ASYNC_COMPUTE;
}

fn needs_barrier(prev_state: i32, next_state: i32) -> bool
    requires prev_state >= STATE_UNDEF && prev_state <= STATE_COPY_DST
    requires next_state >= STATE_UNDEF && next_state <= STATE_COPY_DST
    ensures result == (prev_state != next_state || prev_state == STATE_UAV_WRITE || prev_state == STATE_RT_WRITE)
{
    return prev_state != next_state || prev_state == STATE_UAV_WRITE || prev_state == STATE_RT_WRITE;
}

fn needs_cross_queue_fence(src_q: i32, dst_q: i32) -> bool
    requires src_q >= QUEUE_GRAPHICS && src_q <= QUEUE_ASYNC_COMPUTE
    requires dst_q >= QUEUE_GRAPHICS && dst_q <= QUEUE_ASYNC_COMPUTE
    ensures result == (src_q != dst_q)
{
    return src_q != dst_q;
}

fn barrier_count_bounded(n: i64) -> bool
    ensures result == (n >= 0 && n <= MAX_RDG_BARRIERS)
{
    return n >= 0 && n <= MAX_RDG_BARRIERS;
}

struct RdgResource {
    id:           i32  = 0,
    name_hash:    u64  = 0,
    w:            i32  = 1,
    h:            i32  = 1,
    format:       i32  = 6, // RGBA16F default
    usage:        i32  = 3, // SAMPLED | COLOR_TARGET
    mips:         i32  = 1,
    bytes_per_px: i32  = 8,
    external:     bool = false,
}

struct RdgPass {
    id:           i32    = 0,
    name_hash:    u64    = 0,
    reads:        i32[8] = [-1; 8],
    read_cnt:     i32    = 0,
    writes:       i32[8] = [-1; 8],
    write_cnt:    i32    = 0,
    side_effect:  bool   = false,
    quality_mask: i32    = QUALITY_ALL,
    queue_id:     i32    = QUEUE_GRAPHICS,
}

struct RdgBarrier {
    exec_step:   i32  = 0,
    res_id:      i32  = -1,
    before_st:   i32  = STATE_UNDEF,
    after_st:    i32  = STATE_UNDEF,
    src_queue:   i32  = QUEUE_GRAPHICS,
    dst_queue:   i32  = QUEUE_GRAPHICS,
    cross_fence: bool = false,
}

// Barrier plans are embedded in the live RDG pool, so this value type must be
// nestable. `root struct` values may only be owned by locals/globals in K.
struct RdgBarrierList {
    fence_count: i64             = 0,
    items:       RdgBarrier[>..] = [],
}

root struct RdgGraph {
    resources: RdgResource[>..] = [],
    passes:    RdgPass[>..]     = [],
}

struct RdgSchedule {
    ok:             bool     = false,
    exec_order:     i32[48]  = [-1; 48],
    exec_count:     i32      = 0,
    alive_pass:     bool[48] = [false; 48],
    alive_res:      bool[48] = [false; 48],
    first_use:      i32[48]  = [-1; 48],
    last_use:       i32[48]  = [-1; 48],
    phys_slot:      i32[48]  = [-1; 48],
    phys_count:     i32      = 0,
    phys_res_rep:   i32[48]  = [-1; 48], // representative RdgResource index for each physical slot
    bytes_logical:  i64      = 0,
    bytes_physical: i64      = 0,
    culled_passes:  i32      = 0,
    aliased_count:  i32      = 0,
}

fn hash_name(s: const u8[:]) -> u64 {
    var h: u64 = 14695981039346656037;
    for b in s { h = (h ^ b) * 1099511628211; }
    return h;
}

fn clear(g: RdgGraph&) {
    g.resources.clear();
    g.passes.clear();
}

fn add_resource(g: RdgGraph&, name: const u8[:], w: i32, h: i32, format: i32, usage: i32,
                bytes_per_px: i32, external: bool = false, mips: i32 = 1) -> i32 {
    if g.resources.len >= MAX_RDG_RES { return -1; }
    let idx = g.resources.len as i32;
    g.resources.push(RdgResource {
        id:           idx,
        name_hash:    hash_name(name),
        w:            clamp(w, 1, 8192),
        h:            clamp(h, 1, 8192),
        format:       format,
        usage:        usage,
        mips:         clamp(mips, 1, 14),
        bytes_per_px: clamp(bytes_per_px, 1, 16),
        external:     external,
    });
    return idx;
}

fn add_pass(g: RdgGraph&, name: const u8[:], quality_mask: i32 = QUALITY_ALL,
            side_effect: bool = false, queue_id: i32 = QUEUE_GRAPHICS) -> i32 {
    if g.passes.len >= MAX_RDG_PASSES { return -1; }
    let q = if valid_queue_id(queue_id) { queue_id } else { QUEUE_GRAPHICS };
    let idx = g.passes.len as i32;
    g.passes.push(RdgPass {
        id:           idx,
        name_hash:    hash_name(name),
        quality_mask: quality_mask,
        side_effect:  side_effect,
        queue_id:     q,
        ..
    });
    return idx;
}

fn pass_read(g: RdgGraph&, pass_id: i32, res_id: i32) -> bool {
    if !valid_pass_idx(pass_id, g.passes.len) || !valid_res_idx(res_id, g.resources.len) {
        return false;
    }
    let cnt = g.passes[pass_id].read_cnt;
    if cnt >= MAX_RDG_IO as i32 { return false; }
    for i in cnt {
        if g.passes[pass_id].reads[i] == res_id { return true; }
    }
    g.passes[pass_id].reads[cnt] = res_id;
    g.passes[pass_id].read_cnt = cnt + 1;
    return true;
}

fn pass_write(g: RdgGraph&, pass_id: i32, res_id: i32) -> bool {
    if !valid_pass_idx(pass_id, g.passes.len) || !valid_res_idx(res_id, g.resources.len) {
        return false;
    }
    let cnt = g.passes[pass_id].write_cnt;
    if cnt >= MAX_RDG_IO as i32 { return false; }
    for i in cnt {
        if g.passes[pass_id].writes[i] == res_id { return true; }
    }
    g.passes[pass_id].writes[cnt] = res_id;
    g.passes[pass_id].write_cnt = cnt + 1;
    return true;
}

// Compile RDG: quality filter -> dependency graph + Kahn topological sort -> reverse-BFS dead-pass
// culling -> lifetime interval computation -> interval-graph physical slot aliasing.
fn compile(g: const RdgGraph&, root_res: i32, quality_bit: i32, out: RdgSchedule&) -> bool {
    out = RdgSchedule { .. };
    let pc = g.passes.len;
    let rc = g.resources.len;
    if pc <= 0 || pc > MAX_RDG_PASSES || rc <= 0 || rc > MAX_RDG_RES { return false; }
    if !valid_res_idx(root_res, rc) { return false; }

    var enabled:    bool[48] = [false; 48];
    var active_cnt: i32      = 0;
    for p in pc {
        if (g.passes[p].quality_mask & quality_bit) != 0 {
            enabled[p] = true;
            active_cnt += 1;
        }
    }
    if active_cnt == 0 { return false; }

    // Build adjacency edges u -> v where pass u writes resource r and pass v reads or overwrites r.
    // To avoid self-loops on read-modify-write passes, require u != v.
    var adj:         bool[2304] = [false; 2304]; // 48 x 48
    var indeg:       i32[48]    = [0; 48];
    var last_writer: i32[48]    = [-1; 48];
    for p in pc {
        if !enabled[p] { continue; }
        let pa = g.passes[p];
        for ri in pa.read_cnt {
            let r = pa.reads[ri];
            if r >= 0 && r < rc as i32 {
                let w = last_writer[r];
                if w >= 0 && w != p as i32 && !adj[w * 48 + p] {
                    adj[w * 48 + p] = true;
                    indeg[p] += 1;
                }
            }
        }
        for wi in pa.write_cnt {
            let r = pa.writes[wi];
            if r >= 0 && r < rc as i32 {
                let prev_w = last_writer[r];
                if prev_w >= 0 && prev_w != p as i32 && !adj[prev_w * 48 + p] {
                    adj[prev_w * 48 + p] = true;
                    indeg[p] += 1;
                }
                last_writer[r] = p as i32;
            }
        }
    }
    // Also detect explicit backward dependencies: if pass A reads r written ONLY by a later pass B, add B -> A.
    for p in pc {
        if !enabled[p] { continue; }
        let pa = g.passes[p];
        for ri in pa.read_cnt {
            let r = pa.reads[ri];
            if r >= 0 && r < rc as i32 {
                // If no earlier pass wrote r, depend on the first enabled writer of r.
                var has_earlier = false;
                for q in p {
                    if !enabled[q] { continue; }
                    for wi in g.passes[q].write_cnt {
                        if g.passes[q].writes[wi] == r { has_earlier = true; }
                    }
                }
                if !has_earlier {
                    for q in pc {
                        if !enabled[q] || q == p { continue; }
                        for wi in g.passes[q].write_cnt {
                            if g.passes[q].writes[wi] == r && !adj[q * 48 + p] {
                                adj[q * 48 + p] = true;
                                indeg[p] += 1;
                            }
                        }
                    }
                }
            }
        }
    }

    // Kahn topological sort (deterministic lowest-id tie-break).
    var topo:     i32[48]  = [-1; 48];
    var topo_cnt: i32      = 0;
    var visited:  bool[48] = [false; 48];
    for _step in active_cnt {
        var pick: i32 = -1;
        for p in pc {
            if enabled[p] && !visited[p] && indeg[p] == 0 {
                pick = p as i32;
                break;
            }
        }
        if pick < 0 { return false; } // Cycle detected: fail closed!
        visited[pick] = true;
        topo[topo_cnt] = pick;
        topo_cnt += 1;
        for q in pc {
            if enabled[q] && adj[pick * 48 + q] {
                indeg[q] -= 1;
            }
        }
    }
    if topo_cnt != active_cnt { return false; }

    // Reverse BFS dead-pass culling from root_res + side_effect passes.
    var needed_res: bool[48] = [false; 48];
    needed_res[root_res] = true;
    for p in pc {
        if enabled[p] && g.passes[p].side_effect {
            out.alive_pass[p] = true;
        }
    }
    var changed = true;
    while changed {
        changed = false;
        for ti in topo_cnt {
            let p = topo[topo_cnt - 1 - ti];
            let pa = g.passes[p];
            if !out.alive_pass[p] {
                for wi in pa.write_cnt {
                    let r = pa.writes[wi];
                    if r >= 0 && r < rc as i32 && needed_res[r] {
                        out.alive_pass[p] = true;
                        changed = true;
                        break;
                    }
                }
            }
            if out.alive_pass[p] {
                for ri in pa.read_cnt {
                    let r = pa.reads[ri];
                    if r >= 0 && r < rc as i32 && !needed_res[r] {
                        needed_res[r] = true;
                        changed = true;
                    }
                }
                for wi in pa.write_cnt {
                    let r = pa.writes[wi];
                    if r >= 0 && r < rc as i32 && !needed_res[r] {
                        needed_res[r] = true;
                        changed = true;
                    }
                }
            }
        }
    }

    // Compact live passes in topological order.
    for ti in topo_cnt {
        let p = topo[ti];
        if out.alive_pass[p] {
            out.exec_order[out.exec_count] = p;
            out.exec_count += 1;
        }
    }
    out.culled_passes = (pc as i32) - out.exec_count;
    if out.exec_count == 0 { return false; }

    // Compute exact [first_use, last_use] lifetime across compacted execution order.
    for ei in out.exec_count {
        let p = out.exec_order[ei];
        let pa = g.passes[p];
        for ri in pa.read_cnt {
            let r = pa.reads[ri];
            if r >= 0 && r < rc as i32 {
                out.alive_res[r] = true;
                if out.first_use[r] < 0 { out.first_use[r] = ei; }
                out.last_use[r] = ei;
            }
        }
        for wi in pa.write_cnt {
            let r = pa.writes[wi];
            if r >= 0 && r < rc as i32 {
                out.alive_res[r] = true;
                if out.first_use[r] < 0 { out.first_use[r] = ei; }
                out.last_use[r] = ei;
            }
        }
    }

    // Interval-graph physical slot coloring for non-external transient resources.
    for r in rc {
        if !out.alive_res[r] || g.resources[r].external { continue; }
        let res = g.resources[r];
        let rb = resource_bytes_safe(res.w, res.h, res.bytes_per_px);
        out.bytes_logical += rb;
        let f1 = out.first_use[r] as i64;
        let l1 = out.last_use[r] as i64;
        if f1 < 0 || l1 < f1 || l1 >= MAX_RDG_PASSES { continue; }

        var chosen: i32 = -1;
        for slot in out.phys_count {
            let rep_idx = out.phys_res_rep[slot];
            let rep = g.resources[rep_idx];
            if !can_alias_desc(res.w, res.h, res.format, res.usage, res.mips,
                               rep.w, rep.h, rep.format, rep.usage, rep.mips) {
                continue;
            }
            var conflict = false;
            for prev in r {
                if out.phys_slot[prev] == slot {
                    let f2 = out.first_use[prev] as i64;
                    let l2 = out.last_use[prev] as i64;
                    if f2 >= 0 && l2 >= f2 && l2 < MAX_RDG_PASSES {
                        if !intervals_disjoint(f1, l1, f2, l2) {
                            conflict = true;
                            break;
                        }
                    }
                }
            }
            if !conflict {
                chosen = slot;
                break;
            }
        }
        if chosen >= 0 {
            out.phys_slot[r] = chosen;
            out.aliased_count += 1;
        } else {
            let slot = out.phys_count;
            out.phys_slot[r] = slot;
            out.phys_res_rep[slot] = r as i32;
            out.phys_count += 1;
            out.bytes_physical += rb;
        }
    }

    out.ok = true;
    return true;
}

// Verify schedule safety post-check (zero overlapping lifetimes share any physical slot).
fn verify_no_aliasing_conflicts(sched: const RdgSchedule&, res_count: i64) -> bool {
    if !sched.ok || res_count < 0 || res_count > MAX_RDG_RES { return false; }
    for a in res_count {
        let sa = sched.phys_slot[a];
        if sa < 0 { continue; }
        let fa = sched.first_use[a] as i64;
        let la = sched.last_use[a] as i64;
        if fa < 0 || la < fa || la >= MAX_RDG_PASSES { return false; }
        for b in (a + 1)..res_count {
            if sched.phys_slot[b] != sa { continue; }
            let fb = sched.first_use[b] as i64;
            let lb = sched.last_use[b] as i64;
            if fb < 0 || lb < fb || lb >= MAX_RDG_PASSES { return false; }
            if !intervals_disjoint(fa, la, fb, lb) { return false; }
        }
    }
    return sched.bytes_physical <= sched.bytes_logical;
}

// Emit minimal GPU state-transition barriers & Graphics<->AsyncCompute sync fences across compiled RDG schedule.
fn emit_barriers_and_fences(g: const RdgGraph&, sched: const RdgSchedule&, out: RdgBarrierList&) -> i64 {
    out.items.clear();
    out.fence_count = 0;
    if !sched.ok || g.resources.len <= 0 || g.resources.len > MAX_RDG_RES { return 0; }
    var res_state: i32[48] = [STATE_UNDEF; 48];
    var res_queue: i32[48] = [-1; 48];
    for ei in sched.exec_count {
        let pid = sched.exec_order[ei];
        if !valid_pass_idx(pid, g.passes.len) { continue; }
        let pa = g.passes[pid];
        let q = if valid_queue_id(pa.queue_id) { pa.queue_id } else { QUEUE_GRAPHICS };
        for ri in pa.read_cnt {
            let rid = pa.reads[ri];
            if !valid_res_idx(rid, g.resources.len) { continue; }
            let prev = res_state[rid];
            let prev_q = res_queue[rid];
            let next_st = STATE_SRV_READ;
            let xfence = prev_q >= 0 && needs_cross_queue_fence(prev_q, q);
            if (needs_barrier(prev, next_st) || xfence) && out.items.len < MAX_RDG_BARRIERS {
                out.items.push(RdgBarrier {
                    exec_step: ei, res_id: rid, before_st: prev, after_st: next_st,
                    src_queue: if prev_q >= 0 { prev_q } else { q }, dst_queue: q, cross_fence: xfence,
                });
                if xfence { out.fence_count += 1; }
            }
            res_state[rid] = next_st;
            res_queue[rid] = q;
        }
        for wi in pa.write_cnt {
            let rid = pa.writes[wi];
            if !valid_res_idx(rid, g.resources.len) { continue; }
            let prev = res_state[rid];
            let prev_q = res_queue[rid];
            let next_st = if q == QUEUE_ASYNC_COMPUTE { STATE_UAV_WRITE } else { STATE_RT_WRITE };
            let xfence = prev_q >= 0 && needs_cross_queue_fence(prev_q, q);
            if (needs_barrier(prev, next_st) || xfence) && out.items.len < MAX_RDG_BARRIERS {
                out.items.push(RdgBarrier {
                    exec_step: ei, res_id: rid, before_st: prev, after_st: next_st,
                    src_queue: if prev_q >= 0 { prev_q } else { q }, dst_queue: q, cross_fence: xfence,
                });
                if xfence { out.fence_count += 1; }
            }
            res_state[rid] = next_st;
            res_queue[rid] = q;
        }
    }
    return if barrier_count_bounded(out.items.len) { out.items.len } else { MAX_RDG_BARRIERS };
}
