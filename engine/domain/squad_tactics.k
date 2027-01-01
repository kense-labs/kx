// Pure-K AI Tactical Squad Coordinator, Formations, Cover Scoring & Flanking Roles (Wave 12 X5).
// Coordinates up to 16 tactical AI agents in Line/Wedge/Column/Diamond formations, scores
// battlefield cover nodes against enemy threat vectors, and assigns Suppress/Flank roles!
namespace squad_tactics;

import std;
import vec;
import math;

let MAX_SQUAD_MEMBERS: i64 = 16;
let MAX_COVER_POINTS:  i64 = 32;

let FORM_LINE:    i64 = 0;
let FORM_WEDGE:   i64 = 1;
let FORM_COLUMN:  i64 = 2;
let FORM_DIAMOND: i64 = 3;
let FORM_MAX:     i64 = 3;

let ROLE_POINTMAN:    i64 = 0;
let ROLE_SUPPRESS:    i64 = 1;
let ROLE_FLANK_LEFT:  i64 = 2;
let ROLE_FLANK_RIGHT: i64 = 3;
let ROLE_MEDIC:       i64 = 4;
let ROLE_MAX:         i64 = 4;

// --- Native K Formal Verification Contracts (6 LIA SMT obligations) ---

fn valid_squad_member(idx: i64, count: i64) -> bool
    requires count >= 0 && count <= MAX_SQUAD_MEMBERS
    ensures result == (idx >= 0 && idx < count)
{
    return idx >= 0 && idx < count;
}

fn valid_cover_idx(idx: i64, count: i64) -> bool
    requires count >= 0 && count <= MAX_COVER_POINTS
    ensures result == (idx >= 0 && idx < count)
{
    return idx >= 0 && idx < count;
}

fn valid_formation_kind(kind: i64) -> bool
    ensures result == (kind >= FORM_LINE && kind <= FORM_MAX)
{
    return kind >= FORM_LINE && kind <= FORM_MAX;
}

fn valid_tactical_role(role: i64) -> bool
    ensures result == (role >= ROLE_POINTMAN && role <= ROLE_MAX)
{
    return role >= ROLE_POINTMAN && role <= ROLE_MAX;
}

fn clamp_cover_score(s: i64) -> i64
    ensures result >= 0 && result <= 100
{
    if s < 0 { return 0; }
    if s > 100 { return 100; }
    return s;
}

// Per-frame tactical squad cover-node evaluation budget.
fn cover_eval_budget(cover_cnt: i64, max_evals: i64) -> i64
    ensures result >= 0 && result <= MAX_COVER_POINTS
{
    if cover_cnt <= 0 || max_evals <= 0 { return 0; }
    let c = if cover_cnt > MAX_COVER_POINTS { MAX_COVER_POINTS } else { cover_cnt };
    let m = if max_evals > MAX_COVER_POINTS { MAX_COVER_POINTS } else { max_evals };
    if c <= m { return c; }
    return m;
}

struct CoverPoint {
    pos:      float3 = float3 { 0.0, 0.0, 0.0 },
    normal:   float3 = float3 { 0.0, 0.0, 1.0 }, // faces AWAY from cover wall toward threat
    height_m: f32    = 1.2,
    occupied: bool   = false,
}

struct SquadMember {
    agent_id:      i64    = 0,
    pos:           float3 = float3 { 0.0, 0.0, 0.0 },
    role:          i64    = ROLE_SUPPRESS,
    target_pos:    float3 = float3 { 0.0, 0.0, 0.0 },
    assigned_cov:  i64    = -1,
    alive:         bool   = true,
}

struct Squad {
    members:      SquadMember[16] = [SquadMember { .. }; 16],
    member_count: i64             = 0,
    formation:    i64             = FORM_WEDGE,
    spacing_m:    f32             = 2.6,
    threat_pos:   float3          = float3 { 0.0, 0.0, -20.0 },
    has_threat:   bool            = false,
}

fn add_member(sq: Squad&, agent_id: i64, pos: float3) -> i64 {
    if sq.member_count >= MAX_SQUAD_MEMBERS { return -1; }
    let idx = sq.member_count;
    sq.members[idx] = SquadMember { agent_id: agent_id, pos: pos, role: ROLE_SUPPRESS, target_pos: pos, assigned_cov: -1, alive: true };
    sq.member_count += 1;
    return idx;
}

// Compute formation world target position for member slot `slot_idx` around `leader_pos` & `fwd`.
fn formation_slot_pos(formation: i64, slot_idx: i64, leader_pos: float3, fwd_in: float3, spacing: f32) -> float3 {
    let fwd = normalize(float3 { fwd_in.x, 0.0, fwd_in.z });
    let right = float3 { -fwd.z, 0.0, fwd.x };
    let sp = max(1.0, spacing);
    if slot_idx <= 0 { return leader_pos; }
    let k: f32 = (slot_idx + 1) / 2;
    let side: f32 = if (slot_idx & 1) != 0 { -1.0 } else { 1.0 };
    if formation == FORM_LINE {
        let off_r = side * k * sp;
        return leader_pos + right * float3 { off_r, off_r, off_r };
    }
    if formation == FORM_COLUMN {
        let idx_f: f32 = slot_idx;
        let back = -idx_f * sp;
        return leader_pos + fwd * float3 { back, back, back };
    }
    if formation == FORM_DIAMOND {
        let bx = if slot_idx == 1 { -sp } else if slot_idx == 2 { sp } else { 0.0 };
        let bz = if slot_idx == 1 || slot_idx == 2 { -sp } else { -k * sp };
        return leader_pos + right * float3 { bx, bx, bx } + fwd * float3 { bz, bz, bz };
    }
    // FORM_WEDGE (default V-shape tactical advance)
    let wx = side * k * sp;
    let wz = -k * sp * 0.85;
    return leader_pos + right * float3 { wx, wx, wx } + fwd * float3 { wz, wz, wz };
}

// Score tactical cover quality [0..100] based on protection normal alignment vs threat, height, and distance!
fn score_cover_point(cov: CoverPoint, threat_pos: float3, member_pos: float3) -> i64 {
    if cov.occupied { return 0; }
    let to_thr = threat_pos - cov.pos;
    let d_thr = length(to_thr);
    if d_thr < 1.5 { return 0; }
    let thr_dir = to_thr / float3 { d_thr, d_thr, d_thr };
    let align = dot(normalize(cov.normal), thr_dir); // >0 means wall stands between soldier and threat!
    if align < 0.25 { return 0; }
    let d_mem = length(cov.pos - member_pos);
    let align_pts = align * 60.0;
    let height_pts = clamp(cov.height_m / 1.6, 0.2, 1.0) * 25.0;
    let dist_pts = clamp(1.0 - d_mem / 30.0, 0.0, 1.0) * 15.0;
    return clamp_cover_score(round(align_pts + height_pts + dist_pts) as i64);
}

// Coordinate tactical squad flanking & suppressive fire roles against spotted `threat_pos`!
fn assign_flank_orders(sq: Squad&, threat_pos: float3, flank_dist: f32 = 8.0) -> i64 {
    sq.threat_pos = threat_pos;
    sq.has_threat = true;
    let mc = min(sq.member_count, MAX_SQUAD_MEMBERS);
    if mc <= 0 { return 0; }
    let center = sq.members[0].pos;
    let to_t = threat_pos - center;
    let d = max(1.0, length(to_t));
    let fwd = float3 { to_t.x / d, 0.0, to_t.z / d };
    let right = float3 { -fwd.z, 0.0, fwd.x };
    let fd = max(3.0, flank_dist);

    var assigned: i64 = 0;
    for i in mc {
        if !sq.members[i].alive { continue; }
        let mod4 = i % 4;
        if i == 0 {
            sq.members[i].role = ROLE_POINTMAN;
            sq.members[i].target_pos = center + fwd * float3 { 2.0, 2.0, 2.0 };
        } else if mod4 == 1 {
            sq.members[i].role = ROLE_SUPPRESS;
            sq.members[i].target_pos = center + right * float3 { 2.0, 2.0, 2.0 };
        } else if mod4 == 2 {
            sq.members[i].role = ROLE_FLANK_LEFT;
            sq.members[i].target_pos = threat_pos - right * float3 { fd, fd, fd } - fwd * float3 { 2.0, 2.0, 2.0 };
        } else {
            sq.members[i].role = ROLE_FLANK_RIGHT;
            sq.members[i].target_pos = threat_pos + right * float3 { fd, fd, fd } - fwd * float3 { 2.0, 2.0, 2.0 };
        }
        assigned += 1;
    }
    return assigned;
}
