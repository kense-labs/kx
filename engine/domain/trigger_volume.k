// Pure-K, KRun-safe Spatial Trigger Volumes (Godot Area3D / UE5 TriggerVolume).
// Supports AABB, Sphere, and Capsule shapes with 32-bit SemanticLayer mask filtering,
// exact Enter/Stay/Exit event diffing, and gravity/drag/acoustic reverb zone overrides.
namespace trigger_volume;

import std;
import vec;
import math;

let MAX_VOLUMES:   i64 = 64;
let MAX_OVERLAPS:  i64 = 256;
let MAX_EVENTS:    i64 = 256;

let SHAPE_AABB:    i32 = 0;
let SHAPE_SPHERE:  i32 = 1;
let SHAPE_CAPSULE: i32 = 2;

let TRIG_ENTER: i32 = 1;
let TRIG_STAY:  i32 = 2;
let TRIG_EXIT:  i32 = 3;

// Bounds-checked trigger volume ID validator (native K formal verification target).
fn valid_volume_id(id: i64, count: i64) -> bool
    requires count >= 0 && count <= 64
    ensures result == (id >= 0 && id < count)
{
    return id >= 0 && id < count;
}

// Bounds-checked overlap/event slot validator (native K formal verification target).
fn valid_pair_slot(idx: i64, count: i64) -> bool
    requires count >= 0 && count <= 256
    ensures result == (idx >= 0 && idx < count)
{
    return idx >= 0 && idx < count;
}

struct Volume {
    enabled:          bool   = true,
    shape:            i32    = SHAPE_AABB,
    center:           float3 = float3 { 0.0, 0.0, 0.0 },
    half_extents:     float3 = float3 { 1.0, 1.0, 1.0 }, // AABB half-size; Sphere uses .x; Capsule uses .x=radius, .y=half_height
    layer_mask:       u32    = 0xFFFFFFFF,
    gravity_scale:    f32    = 1.0,
    linear_drag:      f32    = 0.0,
    reverb_preset_id: i32    = 0,
    user_tag:         i64    = 0,
}

struct ProbeBody {
    entity_id: i64    = 0,
    pos:       float3 = float3 { 0.0, 0.0, 0.0 },
    radius:    f32    = 0.35,
    layer_bit: u32    = 1,
}

struct OverlapPair {
    volume_id: i32 = -1,
    entity_id: i64 = -1,
}

struct TriggerEvent {
    kind:      i32 = 0,
    volume_id: i32 = -1,
    entity_id: i64 = -1,
    user_tag:  i64 = 0,
}

struct ZoneEnv {
    gravity_scale:    f32 = 1.0,
    linear_drag:      f32 = 0.0,
    reverb_preset_id: i32 = 0,
    matched:          bool = false,
}

struct System {
    volumes:      Volume[64]        = [Volume { .. }; 64],
    vol_count:    i64               = 0,
    prev_pairs:   OverlapPair[256]  = [OverlapPair { .. }; 256],
    prev_count:   i64               = 0,
    curr_pairs:   OverlapPair[256]  = [OverlapPair { .. }; 256],
    curr_count:   i64               = 0,
    events:       TriggerEvent[256] = [TriggerEvent { .. }; 256],
    event_count:  i64               = 0,
}

fn add_volume(sys: System&, v: Volume) -> i32 {
    if sys.vol_count >= MAX_VOLUMES { return -1; }
    let id = sys.vol_count;
    sys.volumes[id] = v;
    sys.vol_count += 1;
    return id as i32;
}

fn sphere_overlaps_volume(v: Volume, pos: float3, radius: f32) -> bool {
    let r = max(0.0, radius);
    if v.shape == SHAPE_SPHERE {
        let rr = max(0.0, v.half_extents.x) + r;
        let d = pos - v.center;
        return dot(d, d) <= rr * rr;
    }
    if v.shape == SHAPE_CAPSULE {
        let hh = max(0.0, v.half_extents.y);
        let cy = clamp(pos.y, v.center.y - hh, v.center.y + hh);
        let d = float3 { pos.x - v.center.x, pos.y - cy, pos.z - v.center.z };
        let rr = max(0.0, v.half_extents.x) + r;
        return dot(d, d) <= rr * rr;
    }
    // SHAPE_AABB
    let cx = clamp(pos.x, v.center.x - abs(v.half_extents.x), v.center.x + abs(v.half_extents.x));
    let cy = clamp(pos.y, v.center.y - abs(v.half_extents.y), v.center.y + abs(v.half_extents.y));
    let cz = clamp(pos.z, v.center.z - abs(v.half_extents.z), v.center.z + abs(v.half_extents.z));
    let d = float3 { pos.x - cx, pos.y - cy, pos.z - cz };
    return dot(d, d) <= r * r;
}

fn has_pair(arr: const OverlapPair[256]&, cnt: i64, vid: i32, eid: i64) -> bool {
    for i in cnt {
        if arr[i].volume_id == vid && arr[i].entity_id == eid { return true; }
    }
    return false;
}

// Update all active trigger overlaps and emit deterministic ENTER / STAY / EXIT events!
fn step(sys: System&, bodies: const ProbeBody[:]) -> i64 {
    sys.curr_count = 0;
    sys.event_count = 0;

    for vi in sys.vol_count {
        let v = sys.volumes[vi];
        if !v.enabled { continue; }
        for b in bodies {
            if (v.layer_mask & b.layer_bit) == 0 { continue; }
            if sphere_overlaps_volume(v, b.pos, b.radius) {
                if sys.curr_count < MAX_OVERLAPS {
                    sys.curr_pairs[sys.curr_count] = OverlapPair { volume_id: vi as i32, entity_id: b.entity_id };
                    sys.curr_count += 1;
                }
                let was_in = has_pair(sys.prev_pairs, sys.prev_count, vi as i32, b.entity_id);
                if sys.event_count < MAX_EVENTS {
                    sys.events[sys.event_count] = TriggerEvent {
                        kind: if was_in { TRIG_STAY } else { TRIG_ENTER },
                        volume_id: vi as i32,
                        entity_id: b.entity_id,
                        user_tag: v.user_tag,
                    };
                    sys.event_count += 1;
                }
            }
        }
    }

    // Any previous pair missing in curr_pairs fires TRIG_EXIT (including despawned entities!)
    for pi in sys.prev_count {
        let pp = sys.prev_pairs[pi];
        if !has_pair(sys.curr_pairs, sys.curr_count, pp.volume_id, pp.entity_id) {
            if sys.event_count < MAX_EVENTS {
                let ut = if valid_volume_id(pp.volume_id, sys.vol_count) { sys.volumes[pp.volume_id].user_tag } else { 0 };
                sys.events[sys.event_count] = TriggerEvent {
                    kind: TRIG_EXIT, volume_id: pp.volume_id, entity_id: pp.entity_id, user_tag: ut,
                };
                sys.event_count += 1;
            }
        }
    }

    // Swap curr -> prev
    for i in sys.curr_count { sys.prev_pairs[i] = sys.curr_pairs[i]; }
    sys.prev_count = sys.curr_count;
    return sys.event_count;
}

// Query combined environment overrides (gravity, drag, acoustic reverb preset) at a world point.
fn sample_zone_env(sys: const System&, pos: float3, layer_bit: u32 = 1) -> ZoneEnv {
    var env = ZoneEnv { .. };
    for vi in sys.vol_count {
        let v = sys.volumes[vi];
        if !v.enabled || (v.layer_mask & layer_bit) == 0 { continue; }
        if sphere_overlaps_volume(v, pos, 0.01) {
            env.gravity_scale = v.gravity_scale;
            env.linear_drag = v.linear_drag;
            env.reverb_preset_id = v.reverb_preset_id;
            env.matched = true;
        }
    }
    return env;
}
