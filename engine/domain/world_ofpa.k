// Pure-K World Partition OFPA (One-File-Per-Actor) Sharding, 3-Way Merge & Prefab Variant Overrides (S5).
// Enables conflict-aware concurrent world editing across multiple engineers or AI agents.
namespace world_ofpa;

import std;
import vec;
import math;

let MAX_OFPA_ACTORS: i64    = 256;
let MAX_OFPA_OVERRIDES: i64 = 64;
let OFPA_FIELD_COUNT: i64   = 5;

let OFPA_FIELD_POS: i64   = 1;  // bit 0
let OFPA_FIELD_ROT: i64   = 2;  // bit 1
let OFPA_FIELD_SCALE: i64 = 4;  // bit 2
let OFPA_FIELD_MAT: i64   = 8;  // bit 3
let OFPA_FIELD_LAYER: i64 = 16; // bit 4

// --- Native K Formal Verification Contracts (6 LIA SMT obligations) ---

fn valid_ofpa_actor_idx(idx: i64, count: i64) -> bool
    requires count >= 0 && count <= MAX_OFPA_ACTORS
    ensures result == (idx >= 0 && idx < count)
{
    return idx >= 0 && idx < count;
}

fn valid_ofpa_count(count: i64) -> bool
    ensures result == (count >= 0 && count <= MAX_OFPA_ACTORS)
{
    return count >= 0 && count <= MAX_OFPA_ACTORS;
}

fn valid_ofpa_field_bit(bit: i64) -> bool
    ensures result == (bit >= 0 && bit < OFPA_FIELD_COUNT)
{
    return bit >= 0 && bit < OFPA_FIELD_COUNT;
}

fn ofpa_merge_clean(conflict_mask: i64) -> bool
    requires conflict_mask >= 0
    ensures result == (conflict_mask == 0)
{
    return conflict_mask == 0;
}

fn valid_override_count(count: i64) -> bool
    ensures result == (count >= 0 && count <= MAX_OFPA_OVERRIDES)
{
    return count >= 0 && count <= MAX_OFPA_OVERRIDES;
}

// Per-frame OFPA dirty-actor flush batch cap (prevents editor autosave/merge IO spikes).
fn ofpa_flush_batch(dirty_actors: i64, max_flush: i64) -> i64
    ensures result >= 0 && result <= MAX_OFPA_ACTORS
{
    if dirty_actors <= 0 || max_flush <= 0 { return 0; }
    let d = if dirty_actors > MAX_OFPA_ACTORS { MAX_OFPA_ACTORS } else { dirty_actors };
    let m = if max_flush > MAX_OFPA_ACTORS { MAX_OFPA_ACTORS } else { max_flush };
    if d <= m { return d; }
    return m;
}

struct OfpaActor {
    guid:       u64    = 0,
    pos:        float3 = float3 { 0.0, 0.0, 0.0 },
    rot_deg:    float3 = float3 { 0.0, 0.0, 0.0 },
    scale:      float3 = float3 { 1.0, 1.0, 1.0 },
    mat_id:     i64    = 0,
    data_layer: i64    = 0,
    prefab_id:  u64    = 0,
    deleted:    bool   = false,
}

struct PrefabOverride {
    actor_guid: u64    = 0,
    field_mask: i64    = 0,
    pos:        float3 = float3 { 0.0, 0.0, 0.0 },
    rot_deg:    float3 = float3 { 0.0, 0.0, 0.0 },
    scale:      float3 = float3 { 1.0, 1.0, 1.0 },
    mat_id:     i64    = 0,
    data_layer: i64    = 0,
}

struct OfpaMergeResult {
    merged:        OfpaActor = OfpaActor { .. },
    conflict_mask: i64       = 0,
    ours_mask:     i64       = 0,
    theirs_mask:   i64       = 0,
    clean:         bool      = true,
}

struct OfpaWorldMergeSummary {
    merged_count:   i64 = 0,
    clean_count:    i64 = 0,
    conflict_count: i64 = 0,
    added_ours:     i64 = 0,
    added_theirs:   i64 = 0,
}

fn hex_nibble(n: u64) -> u8 {
    let v = (n & 15) as u8;
    if v < 10 { return 48 + v; }
    return 97 + (v - 10);
}

// Deterministic UE5-style OFPA shard path: "__ExternalActors__/<hh>/<hh>/<16-hex-guid>.kxactor"
fn actor_shard_key(guid: u64, out_key: u8[>..]&) {
    out_key.clear();
    let prefix = "__ExternalActors__/";
    for i in prefix.len { out_key.push(prefix[i]); }
    let h1 = (guid ^ (guid >> 32)) * 2654435761;
    out_key.push(hex_nibble(h1 >> 4));
    out_key.push(hex_nibble(h1));
    out_key.push('/');
    out_key.push(hex_nibble(h1 >> 12));
    out_key.push(hex_nibble(h1 >> 8));
    out_key.push('/');
    for s in 16 {
        let shift = ((15 - s) * 4) as u64;
        out_key.push(hex_nibble(guid >> shift));
    }
    let ext = ".kxactor";
    for i in ext.len { out_key.push(ext[i]); }
}

fn vec3_same(a: float3, b: float3) -> bool {
    return abs(a.x - b.x) < 1.0e-4 && abs(a.y - b.y) < 1.0e-4 && abs(a.z - b.z) < 1.0e-4;
}

// Field-level 3-Way Concurrent Actor Merger (Base / Ours / Theirs):
// - Disjoint edits merge losslessly (`conflict_mask == 0`, `clean == true`).
// - Same-field identical edits converge cleanly (`conflict_mask == 0`).
// - Same-field divergent edits flag exact bit in `conflict_mask` (never silently dropped!).
fn merge_actor_3way(base: OfpaActor, ours: OfpaActor, theirs: OfpaActor) -> OfpaMergeResult {
    var out = OfpaMergeResult { merged: base, .. };
    out.merged.guid = base.guid;
    out.merged.prefab_id = ours.prefab_id;

    // Field 0: Position
    let o_pos = !vec3_same(base.pos, ours.pos);
    let t_pos = !vec3_same(base.pos, theirs.pos);
    if o_pos { out.ours_mask = out.ours_mask | OFPA_FIELD_POS; }
    if t_pos { out.theirs_mask = out.theirs_mask | OFPA_FIELD_POS; }
    if o_pos && !t_pos { out.merged.pos = ours.pos; }
    else if !o_pos && t_pos { out.merged.pos = theirs.pos; }
    else if o_pos && t_pos {
        out.merged.pos = ours.pos;
        if !vec3_same(ours.pos, theirs.pos) { out.conflict_mask = out.conflict_mask | OFPA_FIELD_POS; }
    }

    // Field 1: Rotation
    let o_rot = !vec3_same(base.rot_deg, ours.rot_deg);
    let t_rot = !vec3_same(base.rot_deg, theirs.rot_deg);
    if o_rot { out.ours_mask = out.ours_mask | OFPA_FIELD_ROT; }
    if t_rot { out.theirs_mask = out.theirs_mask | OFPA_FIELD_ROT; }
    if o_rot && !t_rot { out.merged.rot_deg = ours.rot_deg; }
    else if !o_rot && t_rot { out.merged.rot_deg = theirs.rot_deg; }
    else if o_rot && t_rot {
        out.merged.rot_deg = ours.rot_deg;
        if !vec3_same(ours.rot_deg, theirs.rot_deg) { out.conflict_mask = out.conflict_mask | OFPA_FIELD_ROT; }
    }

    // Field 2: Scale
    let o_scl = !vec3_same(base.scale, ours.scale);
    let t_scl = !vec3_same(base.scale, theirs.scale);
    if o_scl { out.ours_mask = out.ours_mask | OFPA_FIELD_SCALE; }
    if t_scl { out.theirs_mask = out.theirs_mask | OFPA_FIELD_SCALE; }
    if o_scl && !t_scl { out.merged.scale = ours.scale; }
    else if !o_scl && t_scl { out.merged.scale = theirs.scale; }
    else if o_scl && t_scl {
        out.merged.scale = ours.scale;
        if !vec3_same(ours.scale, theirs.scale) { out.conflict_mask = out.conflict_mask | OFPA_FIELD_SCALE; }
    }

    // Field 3: Material ID
    let o_mat = base.mat_id != ours.mat_id;
    let t_mat = base.mat_id != theirs.mat_id;
    if o_mat { out.ours_mask = out.ours_mask | OFPA_FIELD_MAT; }
    if t_mat { out.theirs_mask = out.theirs_mask | OFPA_FIELD_MAT; }
    if o_mat && !t_mat { out.merged.mat_id = ours.mat_id; }
    else if !o_mat && t_mat { out.merged.mat_id = theirs.mat_id; }
    else if o_mat && t_mat {
        out.merged.mat_id = ours.mat_id;
        if ours.mat_id != theirs.mat_id { out.conflict_mask = out.conflict_mask | OFPA_FIELD_MAT; }
    }

    // Field 4: Data Layer
    let o_lay = base.data_layer != ours.data_layer;
    let t_lay = base.data_layer != theirs.data_layer;
    if o_lay { out.ours_mask = out.ours_mask | OFPA_FIELD_LAYER; }
    if t_lay { out.theirs_mask = out.theirs_mask | OFPA_FIELD_LAYER; }
    if o_lay && !t_lay { out.merged.data_layer = ours.data_layer; }
    else if !o_lay && t_lay { out.merged.data_layer = theirs.data_layer; }
    else if o_lay && t_lay {
        out.merged.data_layer = ours.data_layer;
        if ours.data_layer != theirs.data_layer { out.conflict_mask = out.conflict_mask | OFPA_FIELD_LAYER; }
    }

    out.clean = ofpa_merge_clean(out.conflict_mask);
    return out;
}

// Sparse Prefab Variant Override Layer Application
fn apply_prefab_override(actor: OfpaActor, ov: PrefabOverride) -> OfpaActor {
    var out = actor;
    if ov.actor_guid != 0 && ov.actor_guid != actor.guid { return out; }
    if (ov.field_mask & OFPA_FIELD_POS)   != 0 { out.pos = ov.pos; }
    if (ov.field_mask & OFPA_FIELD_ROT)   != 0 { out.rot_deg = ov.rot_deg; }
    if (ov.field_mask & OFPA_FIELD_SCALE) != 0 { out.scale = ov.scale; }
    if (ov.field_mask & OFPA_FIELD_MAT)   != 0 { out.mat_id = ov.mat_id; }
    if (ov.field_mask & OFPA_FIELD_LAYER) != 0 { out.data_layer = ov.data_layer; }
    return out;
}

fn find_actor_by_guid(list: const OfpaActor[:], guid: u64) -> i64 {
    for i in list.len {
        if list[i].guid == guid { return i; }
    }
    return -1;
}

// Whole-world 3-way OFPA shard merge (handles modified actors, independent additions from ours & theirs).
fn merge_worlds_3way(base: const OfpaActor[:], ours: const OfpaActor[:], theirs: const OfpaActor[:],
                     out_actors: OfpaActor[>..]&, out_conflicts: i64[>..]&) -> OfpaWorldMergeSummary {
    out_actors.clear();
    out_conflicts.clear();
    var sum = OfpaWorldMergeSummary { .. };

    // 1. Merge actors present in Base
    for i in min(base.len, MAX_OFPA_ACTORS) {
        let b = base[i];
        let oi = find_actor_by_guid(ours, b.guid);
        let ti = find_actor_by_guid(theirs, b.guid);
        let oa = if oi >= 0 { ours[oi] } else { b };
        let ta = if ti >= 0 { theirs[ti] } else { b };
        let r = merge_actor_3way(b, oa, ta);
        out_actors.push(r.merged);
        out_conflicts.push(r.conflict_mask);
        sum.merged_count += 1;
        if r.clean { sum.clean_count += 1; } else { sum.conflict_count += 1; }
    }

    // 2. Append actors newly created in Ours
    for i in ours.len {
        if out_actors.len >= MAX_OFPA_ACTORS { break; }
        let oa = ours[i];
        if find_actor_by_guid(base, oa.guid) >= 0 { continue; }
        let ti = find_actor_by_guid(theirs, oa.guid);
        if ti >= 0 {
            let r = merge_actor_3way(oa, oa, theirs[ti]);
            out_actors.push(r.merged);
            out_conflicts.push(r.conflict_mask);
            if r.clean { sum.clean_count += 1; } else { sum.conflict_count += 1; }
        } else {
            out_actors.push(oa);
            out_conflicts.push(0);
            sum.clean_count += 1;
        }
        sum.added_ours += 1;
        sum.merged_count += 1;
    }

    // 3. Append actors newly created in Theirs (not in Base or Ours)
    for i in theirs.len {
        if out_actors.len >= MAX_OFPA_ACTORS { break; }
        let ta = theirs[i];
        if find_actor_by_guid(base, ta.guid) >= 0 { continue; }
        if find_actor_by_guid(ours, ta.guid) >= 0 { continue; }
        out_actors.push(ta);
        out_conflicts.push(0);
        sum.added_theirs += 1;
        sum.clean_count += 1;
        sum.merged_count += 1;
    }
    return sum;
}
