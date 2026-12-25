// Pure-K, KRun-safe Environment Query System (EQS) — generic spatial reasoning & candidate ranking.
// Works across any genre (cover/defilade search, stealth spots, camera framing, spawn selection, loot/goal picking).
namespace ai_eqs;

import std;
import vec;
import math;
import engine.domain.nav3d;
import engine.domain.ai_grid;

let MAX_CANDIDATES: i64 = 256;

// Bounds-checked candidate selection validator (native K formal verification target).
fn valid_candidate_index(idx: i64, count: i64) -> bool
    requires count >= 0 && count <= 256
    ensures result == (idx >= 0 && idx < count)
{
    return idx >= 0 && idx < count;
}

struct Candidate {
    pos:      float3 = float3 { 0.0, 0.0, 0.0 },
    score:    f32    = 0.0,
    filtered: bool   = false,
    id:       i64    = 0,
}

root struct QueryResult {
    items:    Candidate[>..] = [],
    best_idx: i64            = -1,
}

fn clear(q: QueryResult&) {
    q.items.clear();
    q.best_idx = -1;
}

// Generator 1: Concentric rings of candidate points around `center`.
fn gen_rings(q: QueryResult&, center: float3, min_r: f32, max_r: f32,
             rings: i64, spokes: i64) -> i64 {
    clear(q);
    let rn = clamp(rings, 1, 8);
    let sn = clamp(spokes, 4, 32);
    let r0 = max(0.2, min_r);
    let r1 = max(r0, max_r);
    var next_id: i64 = 0;
    for ri in rn {
        let u = if rn == 1 { 1.0 } else { (ri as f32) / (rn - 1) };
        let r = r0 + (r1 - r0) * u;
        for si in sn {
            if q.items.len >= MAX_CANDIDATES { return q.items.len; }
            let ang = (si as f32) * (6.2831853 / sn);
            q.items.push(Candidate {
                pos: float3 { center.x + cos(ang) * r, center.y, center.z + sin(ang) * r },
                score: 0.0, filtered: false, id: next_id,
            });
            next_id += 1;
        }
    }
    return q.items.len;
}

// Generator 2: NavMesh-validated walkable points around `center` snapped to exact walkable layer heights.
fn gen_nav_rings(q: QueryResult&, map: const nav3d::NavMap&, center: float3,
                 min_r: f32, max_r: f32, rings: i64, spokes: i64,
                 agent_mask: u32 = 0xFFFFFFFF) -> i64 {
    let _ = gen_rings(q, center, min_r, max_r, rings, spokes);
    if !map.baked { return q.items.len; }
    for i in q.items.len {
        let p = q.items[i].pos;
        let li = nav3d::world_to_layer(map, p, agent_mask);
        let cx, cz = nav3d::world_to_cell(map, p);
        if nav3d::is_walkable_3d(map, li, cx, cz, agent_mask) {
            let cid = nav3d::cell_idx_3d(map, li, cx, cz);
            q.items[i].pos = float3 { p.x, map.heights[cid], p.z };
        } else {
            q.items[i].filtered = true;
        }
    }
    return q.items.len;
}

// Scorer 1: Prefer proximity to an ideal distance from `ref_pos` (weight > 0 prefers ideal_dist).
fn score_distance(q: QueryResult&, ref_pos: float3, ideal_dist: f32, max_dist: f32, weight: f32) {
    let denom = max(0.5, max_dist);
    for i in q.items.len {
        if q.items[i].filtered { continue; }
        let d = length(q.items[i].pos - ref_pos);
        let norm = clamp(1.0 - abs(d - ideal_dist) / denom, 0.0, 1.0);
        q.items[i].score += norm * weight;
    }
}

// Scorer 2: Add weighted sample from any generic ai_grid::ScalarField (e.g. threat, heat, density).
fn score_scalar_field(q: QueryResult&, field: const ai_grid::ScalarField&, weight: f32) {
    for i in q.items.len {
        if q.items[i].filtered { continue; }
        let v = ai_grid::scalar_sample(field, q.items[i].pos.x, q.items[i].pos.z);
        q.items[i].score += v * weight;
    }
}

// Scorer 3: Filter or score Line-of-Sight against a VisibilityGrid from `observer_pos`.
// Set `prefer_occluded = true` to score concealed/defilade/cover positions; `false` for clear sightlines.
fn score_los(q: QueryResult&, vis: const ai_grid::VisibilityGrid&, observer_pos: float3,
             eye_height: f32, prefer_occluded: bool, weight: f32, hard_filter: bool = false) {
    for i in q.items.len {
        if q.items[i].filtered { continue; }
        let p = q.items[i].pos;
        let tgt = float3 { p.x, p.y + eye_height, p.z };
        let has_los = ai_grid::vis_has_los(vis, observer_pos, tgt);
        let want = if prefer_occluded { !has_los } else { has_los };
        if hard_filter && !want {
            q.items[i].filtered = true;
        } else if want {
            q.items[i].score += weight;
        }
    }
}

// Scorer 4: Elevation advantage relative to `ref_y`.
fn score_elevation(q: QueryResult&, ref_y: f32, scale_m: f32, weight: f32) {
    let sc = max(0.5, scale_m);
    for i in q.items.len {
        if q.items[i].filtered { continue; }
        let norm = clamp((q.items[i].pos.y - ref_y) / sc, -1.0, 1.0);
        q.items[i].score += norm * weight;
    }
}

// Finalize: pick deterministic highest-scoring unfiltered candidate (returns index or -1).
fn finalize_best(q: QueryResult&) -> i64 {
    var best: i64 = -1;
    var best_sc: f32 = -1e18;
    for i in q.items.len {
        if q.items[i].filtered { continue; }
        if best < 0 || q.items[i].score > best_sc {
            best = i;
            best_sc = q.items[i].score;
        }
    }
    q.best_idx = if best >= 0 && valid_candidate_index(best, q.items.len) { best } else { -1 };
    return q.best_idx;
}
