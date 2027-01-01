// Pure-K UE5 AI Smart Objects (Atomic Slot Reservation) & ZoneGraph Multi-Lane Graph (Wave 9 T3).
// Provides mutually exclusive contextual AI interaction slots (cover, bench, console, workstation)
// with GAS tag filtering, lease expiry, plus directed multi-lane traffic/crowd splines.
namespace smart_object;

import std;
import vec;
import math;

let MAX_SO_SLOTS: i64    = 256;
let MAX_ZONE_LANES: i64  = 32;
let MAX_LANE_POINTS: i64 = 8;

let SLOT_FREE: i64     = 0;
let SLOT_CLAIMED: i64  = 1;
let SLOT_OCCUPIED: i64 = 2;

// --- Native K Formal Verification Contracts (7 LIA SMT obligations) ---

fn valid_so_slot(idx: i64, count: i64) -> bool
    requires count >= 0 && count <= MAX_SO_SLOTS
    ensures result == (idx >= 0 && idx < count)
{
    return idx >= 0 && idx < count;
}

fn valid_so_count(count: i64) -> bool
    ensures result == (count >= 0 && count <= MAX_SO_SLOTS)
{
    return count >= 0 && count <= MAX_SO_SLOTS;
}

fn valid_so_state(state: i64) -> bool
    ensures result == (state >= SLOT_FREE && state <= SLOT_OCCUPIED)
{
    return state >= SLOT_FREE && state <= SLOT_OCCUPIED;
}

fn so_claim_exclusive(state: i64, owner_id: i64) -> bool
    requires state >= SLOT_FREE && state <= SLOT_OCCUPIED
    ensures result == (state == SLOT_FREE && owner_id == 0)
{
    return state == SLOT_FREE && owner_id == 0;
}

fn valid_zone_lane(idx: i64, count: i64) -> bool
    requires count >= 0 && count <= MAX_ZONE_LANES
    ensures result == (idx >= 0 && idx < count)
{
    return idx >= 0 && idx < count;
}

fn valid_zone_wp(idx: i64, count: i64) -> bool
    requires count >= 0 && count <= MAX_LANE_POINTS
    ensures result == (idx >= 0 && idx < count)
{
    return idx >= 0 && idx < count;
}

// Per-frame Smart Object atomic slot reservation budget across competing AI agents.
fn so_claim_budget(requests: i64, max_claims: i64) -> i64
    ensures result >= 0 && result <= MAX_SO_SLOTS
{
    if requests <= 0 || max_claims <= 0 { return 0; }
    let r = if requests > MAX_SO_SLOTS { MAX_SO_SLOTS } else { requests };
    let m = if max_claims > MAX_SO_SLOTS { MAX_SO_SLOTS } else { max_claims };
    if r <= m { return r; }
    return m;
}

struct SmartSlot {
    object_id:    i64    = 0,
    pos:          float3 = float3 { 0.0, 0.0, 0.0 },
    forward:      float3 = float3 { 0.0, 0.0, -1.0 },
    tags_mask:    u64    = 0,
    state:        i64    = SLOT_FREE,
    owner_agent:  i64    = 0,
    lease_rem_s:  f32    = 0.0,
}

struct Registry {
    slots: SmartSlot[256] = [SmartSlot { .. }; 256],
    count: i64            = 0,
}

fn register_slot(reg: Registry&, object_id: i64, pos: float3, forward: float3, tags_mask: u64) -> i64 {
    if !valid_so_count(reg.count) || reg.count >= MAX_SO_SLOTS { return -1; }
    let idx = reg.count;
    reg.slots[idx] = SmartSlot {
        object_id: object_id,
        pos: pos,
        forward: normalize(forward),
        tags_mask: tags_mask,
        state: SLOT_FREE,
        owner_agent: 0,
        lease_rem_s: 0.0,
    };
    reg.count += 1;
    return idx;
}

// Find nearest free slot satisfying `required_tags` within `max_dist`.
fn find_best_slot(reg: const Registry&, query_pos: float3, required_tags: u64, max_dist: f32 = 50.0) -> i64 {
    var best_idx: i64 = -1;
    var best_d2 = max_dist * max_dist;
    let cnt = min(reg.count, MAX_SO_SLOTS);
    for i in cnt {
        let s = reg.slots[i];
        if !so_claim_exclusive(s.state, s.owner_agent) { continue; }
        if (s.tags_mask & required_tags) != required_tags { continue; }
        let d = s.pos - query_pos;
        let d2 = dot(d, d);
        if d2 < best_d2 {
            best_d2 = d2;
            best_idx = i;
        }
    }
    return best_idx;
}

fn claim_slot(reg: Registry&, slot_idx: i64, agent_id: i64, lease_sec: f32 = 10.0) -> bool {
    if agent_id <= 0 || !valid_so_count(reg.count) || !valid_so_slot(slot_idx, reg.count) { return false; }
    let s = reg.slots[slot_idx];
    if !so_claim_exclusive(s.state, s.owner_agent) { return false; }
    reg.slots[slot_idx].state = SLOT_CLAIMED;
    reg.slots[slot_idx].owner_agent = agent_id;
    reg.slots[slot_idx].lease_rem_s = max(0.5, lease_sec);
    return true;
}

fn occupy_slot(reg: Registry&, slot_idx: i64, agent_id: i64) -> bool {
    if agent_id <= 0 || !valid_so_count(reg.count) || !valid_so_slot(slot_idx, reg.count) { return false; }
    let s = reg.slots[slot_idx];
    if s.state != SLOT_CLAIMED || s.owner_agent != agent_id { return false; }
    reg.slots[slot_idx].state = SLOT_OCCUPIED;
    return true;
}

fn release_slot(reg: Registry&, slot_idx: i64, agent_id: i64) -> bool {
    if agent_id <= 0 || !valid_so_count(reg.count) || !valid_so_slot(slot_idx, reg.count) { return false; }
    if reg.slots[slot_idx].owner_agent != agent_id { return false; }
    reg.slots[slot_idx].state = SLOT_FREE;
    reg.slots[slot_idx].owner_agent = 0;
    reg.slots[slot_idx].lease_rem_s = 0.0;
    return true;
}

// Expire stale claimed leases so crashed/stuck agents never permanently starve a Smart Object!
fn tick_leases(reg: Registry&, dt: f32) -> i64 {
    var expired: i64 = 0;
    let cnt = min(reg.count, MAX_SO_SLOTS);
    for i in cnt {
        if reg.slots[i].state == SLOT_CLAIMED {
            reg.slots[i].lease_rem_s -= dt;
            if reg.slots[i].lease_rem_s <= 0.0 {
                reg.slots[i].state = SLOT_FREE;
                reg.slots[i].owner_agent = 0;
                reg.slots[i].lease_rem_s = 0.0;
                expired += 1;
            }
        }
    }
    return expired;
}

// --- ZoneGraph Multi-Lane Directed Crowd / Traffic Spline Graph ---

struct ZoneLane {
    points:      float3[8] = [float3 { 0.0, 0.0, 0.0 }; 8],
    point_count: i64       = 0,
    width:       f32       = 2.0,
    speed_limit: f32       = 5.0,
    left_lane:   i64       = -1,
    right_lane:  i64       = -1,
    tags_mask:   u64       = 0,
}

struct ZoneGraph {
    lanes:      ZoneLane[32] = [ZoneLane { .. }; 32],
    lane_count: i64          = 0,
}

fn add_lane(zg: ZoneGraph&, pts: const float3[:], width: f32 = 2.0, speed_limit: f32 = 5.0,
            left_lane: i64 = -1, right_lane: i64 = -1, tags_mask: u64 = 0) -> i64 {
    if zg.lane_count >= MAX_ZONE_LANES || pts.len < 2 { return -1; }
    let lid = zg.lane_count;
    let n = min(pts.len, MAX_LANE_POINTS);
    var ln = ZoneLane {
        point_count: n, width: max(0.5, width), speed_limit: max(0.5, speed_limit),
        left_lane: left_lane, right_lane: right_lane, tags_mask: tags_mask, ..
    };
    for i in n { ln.points[i] = pts[i]; }
    zg.lanes[lid] = ln;
    zg.lane_count += 1;
    return lid;
}

fn can_switch_lane(zg: const ZoneGraph&, from_lane: i64, to_lane: i64) -> bool {
    if zg.lane_count < 0 || zg.lane_count > MAX_ZONE_LANES { return false; }
    if !valid_zone_lane(from_lane, zg.lane_count) || !valid_zone_lane(to_lane, zg.lane_count) { return false; }
    let ln = zg.lanes[from_lane];
    return ln.left_lane == to_lane || ln.right_lane == to_lane;
}

fn sample_lane_pos_dir(zg: const ZoneGraph&, lane_id: i64, t_norm: f32) -> float3, float3 {
    if zg.lane_count < 0 || zg.lane_count > MAX_ZONE_LANES || !valid_zone_lane(lane_id, zg.lane_count) {
        return float3 { 0.0, 0.0, 0.0 }, float3 { 0.0, 0.0, -1.0 };
    }
    let ln = zg.lanes[lane_id];
    if ln.point_count < 2 { return ln.points[0], float3 { 0.0, 0.0, -1.0 }; }
    let u = clamp(t_norm, 0.0, 1.0);
    let seg_max: f32 = ln.point_count - 1;
    let sf = u * seg_max;
    let i0 = clamp(floor(sf) as i64, 0, ln.point_count - 2);
    let i0_f: f32 = i0;
    let f = clamp(sf - i0_f, 0.0, 1.0);
    let p0 = ln.points[i0];
    let p1 = ln.points[i0 + 1];
    let pos = p0 + (p1 - p0) * float3 { f, f, f };
    let d = p1 - p0;
    let dir = if length(d) > 0.0001 { normalize(d) } else { float3 { 0.0, 0.0, -1.0 } };
    return pos, dir;
}
