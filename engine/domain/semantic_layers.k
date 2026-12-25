// Pure-K, KRun-safe Global 32-Bit Named Semantic Layers (Godot CollisionLayer x Mask matrix).
// Shared across physics3d, spatial_index, nav3d, ai_grid, ai_eqs, and render3d culling/picking.
namespace semantic_layers;

import std;

let MAX_LAYERS: i64 = 32;

// 16 Engine-standard semantic layer indices (16..31 reserved for game-defined layers)
let IDX_TERRAIN:      i64 = 0;
let IDX_STATIC_WORLD: i64 = 1;
let IDX_ACTOR:        i64 = 2;
let IDX_VEHICLE:      i64 = 3;
let IDX_PROJECTILE:   i64 = 4;
let IDX_COVER:        i64 = 5;
let IDX_TRIGGER:      i64 = 6;
let IDX_INTERACTABLE: i64 = 7;
let IDX_OCCLUDER:     i64 = 8;
let IDX_WATER:        i64 = 9;
let IDX_FOLIAGE:      i64 = 10;
let IDX_DEBRIS:       i64 = 11;
let IDX_CAMERA_BLOCK: i64 = 12;
let IDX_AI_SENSOR:    i64 = 13;
let IDX_NAV_SOLID:    i64 = 14;
let IDX_UI_PICK:      i64 = 15;

let BIT_TERRAIN:      u32 = 1 << 0;
let BIT_STATIC_WORLD: u32 = 1 << 1;
let BIT_ACTOR:        u32 = 1 << 2;
let BIT_VEHICLE:      u32 = 1 << 3;
let BIT_PROJECTILE:   u32 = 1 << 4;
let BIT_COVER:        u32 = 1 << 5;
let BIT_TRIGGER:      u32 = 1 << 6;
let BIT_INTERACTABLE: u32 = 1 << 7;
let BIT_OCCLUDER:     u32 = 1 << 8;
let BIT_WATER:        u32 = 1 << 9;
let BIT_FOLIAGE:      u32 = 1 << 10;
let BIT_DEBRIS:       u32 = 1 << 11;
let BIT_CAMERA_BLOCK: u32 = 1 << 12;
let BIT_AI_SENSOR:    u32 = 1 << 13;
let BIT_NAV_SOLID:    u32 = 1 << 14;
let BIT_UI_PICK:      u32 = 1 << 15;
let MASK_ALL:         u32 = 0xFFFFFFFF;

// Bounds-checked layer index validator (native K formal verification target).
fn valid_layer_index(idx: i64) -> bool
    ensures result == (idx >= 0 && idx < 32)
{
    return idx >= 0 && idx < 32;
}

// Overflow-free bit computation for layer index (native K formal verification target).
fn layer_bit(idx: i64) -> u32
    requires idx >= 0 && idx < 32
    ensures result != 0
{
    return (1 as u32) << (idx as u32);
}

// Symmetric bidirectional Layer x Mask collision/query filter (native K formal verification target).
fn layers_match(layer_a: u32, mask_a: u32, layer_b: u32, mask_b: u32) -> bool
    ensures result == (((layer_a & mask_b) != 0) && ((layer_b & mask_a) != 0))
{
    return ((layer_a & mask_b) != 0) && ((layer_b & mask_a) != 0);
}

// One-way query filter: does an entity carrying `entity_layers` match a query's `query_mask`?
fn query_matches(entity_layers: u32, query_mask: u32) -> bool
    ensures result == ((entity_layers & query_mask) != 0)
{
    return (entity_layers & query_mask) != 0;
}

struct LayerName {
    name:     u8[24] = [0; 24],
    name_len: i64    = 0,
}

root struct LayerTable {
    names: LayerName[32] = [LayerName { .. }; 32],
}

fn copy24(src: const u8[:], dst: u8[24]&) -> i64 {
    let n = if src.len < 24 { src.len } else { 24 };
    for i in n { dst[i] = src[i]; }
    for i in n..24 { dst[i] = 0; }
    return n;
}

fn eq24(buf: const u8[24]&, len: i64, s: const u8[:]) -> bool {
    if len != s.len { return false; }
    for i in len { if buf[i] != s[i] { return false; } }
    return true;
}

fn set_name(t: LayerTable&, idx: i64, name: const u8[:]) -> bool {
    if !valid_layer_index(idx) { return false; }
    t.names[idx].name_len = copy24(name, t.names[idx].name);
    return true;
}

fn init_defaults(t: LayerTable&) {
    let _ = set_name(t, IDX_TERRAIN, "terrain");
    let _ = set_name(t, IDX_STATIC_WORLD, "static_world");
    let _ = set_name(t, IDX_ACTOR, "actor");
    let _ = set_name(t, IDX_VEHICLE, "vehicle");
    let _ = set_name(t, IDX_PROJECTILE, "projectile");
    let _ = set_name(t, IDX_COVER, "cover");
    let _ = set_name(t, IDX_TRIGGER, "trigger");
    let _ = set_name(t, IDX_INTERACTABLE, "interactable");
    let _ = set_name(t, IDX_OCCLUDER, "occluder");
    let _ = set_name(t, IDX_WATER, "water");
    let _ = set_name(t, IDX_FOLIAGE, "foliage");
    let _ = set_name(t, IDX_DEBRIS, "debris");
    let _ = set_name(t, IDX_CAMERA_BLOCK, "camera_block");
    let _ = set_name(t, IDX_AI_SENSOR, "ai_sensor");
    let _ = set_name(t, IDX_NAV_SOLID, "nav_solid");
    let _ = set_name(t, IDX_UI_PICK, "ui_pick");
}

fn find_layer_bit(t: const LayerTable&, name: const u8[:]) -> u32 {
    for i in MAX_LAYERS {
        if eq24(t.names[i].name, t.names[i].name_len, name) {
            return layer_bit(i);
        }
    }
    return 0;
}
