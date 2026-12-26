// Pure-K Declarative Voyager World IR (`.kxworld` JSON Codec, Scatter & Incremental Patcher).
// Designed so ANY LLM (Claude, Gemini, GPT, open-weights) can author, inspect, and hot-edit
// photorealistic or stylized 3D worlds with physical lighting, PBR materials, parametric/glTF
// assets, cameras, procedural scatters, and Box3D physics — 100% pure K & KRun-safe.
namespace world_ir;

import std;
import vec;
import math;
import engine.domain.materials;
import engine.domain.material_graph;
import engine.domain.blueprint_vm;
import engine.domain.scene_tree;
import engine.domain.tween;

let MAX_WORLD_BYTES: i64 = 2097152; // 2 MiB world doc safety cap
let MAX_CAMERAS:     i64 = 16;
let MAX_MATS:        i64 = 192;
let MAX_MESHES:      i64 = 192;
let MAX_NODES:       i64 = 8192;
let MAX_SCATTERS:    i64 = 96;
let MAX_LIGHTS:      i64 = 64;
let MAX_TEXTURES:    i64 = 32;
let MAX_ANIMS:       i64 = 64;

// Tonemapper modes
let TONE_AGX:         i32 = 0; // Blender 4.0+ cinema AgX Punchy (default)
let TONE_PBR_NEUTRAL: i32 = 1; // Khronos PBR Neutral (true color fidelity)
let TONE_ACES:        i32 = 2; // Frostbite / Academy ACES Filmic

// Environment presets
let ENV_GOLDEN:     i32 = 0;
let ENV_STORM:      i32 = 1;
let ENV_DUSK:       i32 = 2;
let ENV_WET_FOREST: i32 = 3;
let ENV_SUNNY_TOWN: i32 = 4;
let ENV_STUDIO:     i32 = 5;

// Procedural / External mesh kinds
let MESH_BEVEL_BOX:   i32 = 0;
let MESH_SPHERE:      i32 = 1;
let MESH_CYLINDER:    i32 = 2;
let MESH_CAPSULE:     i32 = 3;
let MESH_TORUS:       i32 = 4;
let MESH_ARCH:        i32 = 5;
let MESH_ROOF:        i32 = 6;
let MESH_TREE_TRUNK:  i32 = 7;
let MESH_FOLIAGE:     i32 = 8;
let MESH_ROCK:        i32 = 9;
let MESH_RALLY_CAR:   i32 = 10;
let MESH_ROAD:        i32 = 11;
let MESH_PLANE:       i32 = 12;
let MESH_GLTF:              i32 = 13;
let MESH_OBJ:               i32 = 14;
let MESH_PINE_CARDS:        i32 = 15;
let MESH_OAK_CARDS:         i32 = 16;
let MESH_FERN_CLUMP:        i32 = 17;
let MESH_TIRE_TREAD:        i32 = 18;
let MESH_SPOKE_RIM:         i32 = 19;
let MESH_CORNICE_HOUSE:     i32 = 20;
let MESH_WIN_UNIT:          i32 = 21;
let MESH_TILE_ROOF:         i32 = 22;
let MESH_DETAILED_ARCH:     i32 = 23;
let MESH_CLASSICAL_FOUNTAIN:i32 = 24;
let MESH_WATER_ARCS:        i32 = 25;
let MESH_CAFE_SET:          i32 = 26;
let MESH_PLANTER:           i32 = 27;
let MESH_GUARDRAIL:         i32 = 28;
let MESH_CAR_INTERIOR:      i32 = 29;
let MESH_RALLY_SIGN:        i32 = 30;
let MESH_GRASS_TUFT:        i32 = 31;
let MESH_FALLEN_LOG:        i32 = 32;
let MESH_CRITTER:           i32 = 33;
let MESH_BALCONY:           i32 = 34;
let MESH_SHOPFRONT:         i32 = 35;
let MESH_STREET_LAMP:       i32 = 36;
let MESH_BENCH:             i32 = 37;
let MESH_FLOWER_BOX:        i32 = 38;
let MESH_PRODUCE_CRATE:     i32 = 39;
let MESH_PARASOL:           i32 = 40;
let MESH_LATHE:             i32 = 41;
let MESH_SIGN_BOARD:        i32 = 42;
let MESH_CURVED_GLASS:      i32 = 43;
let MESH_SIDE_GLASS:        i32 = 44;
let MESH_PIPE:              i32 = 45;

// Declarative Animation Channel Kinds
let ANIM_SPIN:              i32 = 0;
let ANIM_BOB:               i32 = 1;
let ANIM_SWAY:              i32 = 2;
let ANIM_ORBIT:             i32 = 3;
let ANIM_WAVE:              i32 = 4;

// Physics body modes for world nodes
let PHYS_NONE:         i32 = 0;
let PHYS_STATIC:       i32 = 1;
let PHYS_DYNAMIC:      i32 = 2;
let PHYS_DESTRUCTIBLE: i32 = 3;

struct EnvironmentSpec {
    preset:          i32    = ENV_GOLDEN,
    sun_elevation:   f32    = 0.42, // radians
    sun_azimuth:     f32    = -1.58,
    sun_intensity:   f32    = 1.0,
    cloud_coverage:  f32    = 0.48,
    fog_density:     f32    = 0.0020,
    fog_height:      f32    = 0.075,
    volumetric_str:  f32    = 0.55,
    wetness:         f32    = 0.15,
    wind:            f32    = 0.35,
    exposure_ev:     f32    = 0.0,
    tonemapper:      i32    = TONE_AGX,
    gi_strength:     f32    = 1.0,
    ssr_strength:    f32    = 1.0,
    bloom_strength:  f32    = 0.35,
    ambient_tint:    float3 = float3 { 1.0, 1.0, 1.0 },
    use_terrain:     bool   = false,
    use_scene_probe: bool   = true,
    probe_pos:       float3 = float3 { 0.0, 1.45, 0.0 },
    probe_exclude_r: f32    = 2.65,
}

struct CameraSpec {
    name:        u8[32] = [0; 32],
    name_len:    i64    = 0,
    pos:         float3 = float3 { 12.0, 4.5, 16.0 },
    target:      float3 = float3 { 0.0, 1.5, 0.0 },
    fov_deg:     f32    = 52.0,
    focal_dist:  f32    = 14.0,
    f_stop:      f32    = 8.0, // <=0 disables DoF, 1.4..2.8 strong cinematic bokeh, 8..16 deep focus
    dof_enabled: bool   = false,
}

struct MaterialSpec {
    name:                u8[32] = [0; 32],
    name_len:            i64    = 0,
    base_color:          float3 = float3 { 0.8, 0.8, 0.8 },
    roughness:           f32    = 0.55,
    metallic:            f32    = 0.0,
    clearcoat:           f32    = 0.0,
    clearcoat_roughness: f32    = 0.08,
    sss:                 f32    = 0.0,
    sheen:               f32    = 0.0,
    bump:                f32    = 0.04,
    uv_scale:            f32    = 1.0,
    emissive:            float3 = float3 { 0.0, 0.0, 0.0 },
    transmission:        f32    = 0.0,
    ior:                 f32    = 1.5,
    proc_id:             f32    = 31.0, // default PROC_CLEAN_PBR
    albedo_tex:          u8[128] = [0; 128],
    albedo_tex_len:      i64    = 0,
    normal_tex:          u8[128] = [0; 128],
    normal_tex_len:      i64    = 0,
}

struct MeshSpec {
    name:     u8[32]  = [0; 32],
    name_len: i64     = 0,
    kind:     i32     = MESH_BEVEL_BOX,
    path:     u8[128] = [0; 128],
    path_len: i64     = 0,
    size:     float3  = float3 { 0.5, 0.5, 0.5 }, // half-extents or (r, h, d)
    p0:       f32     = 0.06, // bevel / r_top / major_r / hill_amp
    p1:       f32     = 2.0,  // segs / minor_r / overhang / uv_repeat
    p2:         f32     = 0.0,  // conifer flag / hill_freq / thickness
    seed:       u32     = 42,
    subdivide:  i32      = 0,    // 0..2 Loop subdivision levels for smooth Class-A surfaces!
    crease_deg: f32      = 60.0,
    script:     u8[1024] = [0; 1024],
    script_len: i64      = 0,
}

struct TextureSpec {
    name:       u8[32] = [0; 32],
    name_len:   i64    = 0,
    preset:     u8[32] = [0; 32],
    preset_len: i64    = 0,
    title:      u8[64] = [0; 64],
    title_len:  i64    = 0,
    subtitle:   u8[64] = [0; 64],
    sub_len:    i64    = 0,
    bg_color:   u8[4]  = [242, 240, 232, 255],
    accent:     u8[4]  = [190, 38, 28, 255],
    text_color: u8[4]  = [24, 24, 28, 255],
    weathering: f32    = 0.12,
    seed:       u32    = 1337,
}

struct AnimSpec {
    target:     u8[32] = [0; 32],
    target_len: i64    = 0,
    kind:       i32    = ANIM_SPIN,
    axis:       float3 = float3 { 0.0, 1.0, 0.0 },
    amp:        f32    = 1.0,
    speed:      f32    = 1.0,
    phase:      f32    = 0.0,
}

struct TweenSpec {
    target:     u8[32] = [0; 32],
    target_len: i64    = 0,
    prop:       i32    = tween::PROP_POS,
    to_val:     float3 = float3 { 0.0, 0.0, 0.0 },
    duration:   f32    = 1.0,
    delay:      f32    = 0.0,
    trans:      i32    = tween::TRANS_CUBIC,
    ease:       i32    = tween::EASE_IN_OUT,
    loops:      i32    = 1,
    ping_pong:  bool   = false,
    parallel:   bool   = true,
}

struct NodeSpec {
    id:           u8[32] = [0; 32],
    id_len:       i64    = 0,
    parent:       u8[32] = [0; 32],
    parent_len:   i64    = 0,
    mesh:         u8[32] = [0; 32],
    mesh_len:     i64    = 0,
    material:     u8[32] = [0; 32],
    mat_len:      i64    = 0,
    group:          u8[32] = [0; 32],
    group_len:      i64    = 0,
    data_layer:     u8[32] = [0; 32],
    data_layer_len: i64    = 0,
    pos:          float3 = float3 { 0.0, 0.0, 0.0 },
    rot_deg:      float3 = float3 { 0.0, 0.0, 0.0 }, // pitch(X), yaw(Y), roll(Z) in degrees
    scale:        float3 = float3 { 1.0, 1.0, 1.0 },
    tint:         u8[4]  = [255, 255, 255, 255],
    physics:      i32    = PHYS_NONE,
    mass:         f32    = 1.0,
    cast_shadow:  bool   = true,
    process_mode: i32    = scene_tree::PROCESS_INHERIT,
    area_radius:  f32    = 0.0, // >0 registers a Godot Area3D trigger sphere!
    vis_begin:    f32    = 0.0, // Godot GeometryInstance3D visibility_range_begin
    vis_end:      f32    = 0.0, // >0 enables distance fade/cull beyond vis_end meters
}

// Bounds-checked Godot ProcessMode string parser (CBMC Rule R13 target).
// Returns 0..4 for inherit/pausable/when_paused/always/disabled, or -1 on unknown string.
fn parse_process_mode_code(s: const u8[:]) -> i64 {
    if s.len == 7 && s[0] == 'i' && s[1] == 'n' && s[2] == 'h' && s[3] == 'e' && s[4] == 'r' && s[5] == 'i' && s[6] == 't' {
        return 0;
    }
    if s.len == 8 && s[0] == 'p' && s[1] == 'a' && s[2] == 'u' && s[3] == 's' && s[4] == 'a' && s[5] == 'b' && s[6] == 'l' && s[7] == 'e' {
        return 1;
    }
    if s.len == 11 && s[0] == 'w' && s[1] == 'h' && s[2] == 'e' && s[3] == 'n' && s[4] == '_' && s[5] == 'p' && s[6] == 'a' && s[7] == 'u' && s[8] == 's' && s[9] == 'e' && s[10] == 'd' {
        return 2;
    }
    if s.len == 6 && s[0] == 'a' && s[1] == 'l' && s[2] == 'w' && s[3] == 'a' && s[4] == 'y' && s[5] == 's' {
        return 3;
    }
    if s.len == 8 && s[0] == 'd' && s[1] == 'i' && s[2] == 's' && s[3] == 'a' && s[4] == 'b' && s[5] == 'l' && s[6] == 'e' && s[7] == 'd' {
        return 4;
    }
    return -1;
}

struct ScatterSpec {
    mesh:           u8[32] = [0; 32],
    mesh_len:       i64    = 0,
    material:       u8[32] = [0; 32],
    mat_len:        i64    = 0,
    count:          i64    = 16,
    seed:           u32    = 1337,
    area_min:       float2 = float2 { -30.0, -30.0 },
    area_max:       float2 = float2 {  30.0,  30.0 },
    scale_min:      f32    = 0.8,
    scale_max:      f32    = 1.35,
    avoid_road_w:   f32    = 0.0,  // >0 avoids winding road corridor |x - sin(z*0.045)*4.5| < w
    verge_max_w:    f32    = 0.0,  // >0 restricts scatter strictly to road verge band [avoid_road_w .. verge_max_w]
    avoid_center_r: f32    = 0.0,  // >0 avoids circle around (0,0)
    hill_amp:       f32    = 0.0,  // matches plane terrain hill formula so trees sit grounded!
    hill_freq:      f32    = 0.06,
    y_offset:       f32    = 0.0,
    tint:           u8[4]  = [255, 255, 255, 255],
}

struct LightSpec {
    kind:        i32    = 1, // 1=point, 2=spot
    pos:         float3 = float3 { 0.0, 4.0, 0.0 },
    dir:         float3 = float3 { 0.0, -1.0, 0.0 },
    color:       float3 = float3 { 1.0, 0.92, 0.80 },
    intensity:   f32    = 12.0,
    range:       f32    = 24.0,
    cone_deg:    f32    = 35.0,
    cast_shadow: bool   = false,
}

struct MaterialGraphNodeSpec {
    op:   i32 = 0,
    in_a: i32 = -1,
    in_b: i32 = -1,
    in_c: i32 = -1,
    p0:   f32 = 0.0,
    p1:   f32 = 0.0,
    p2:   f32 = 0.0,
}

struct MaterialGraphSpec {
    name:       u8[32]                     = [0; 32],
    name_len:   i64                        = 0,
    vm_slot:    i64                        = 0,
    nodes:      MaterialGraphNodeSpec[32]  = [MaterialGraphNodeSpec { .. }; 32],
    node_count: i64                        = 0,
}

struct BlueprintSpec {
    name:       u8[32]                = [0; 32],
    name_len:   i64                   = 0,
    event_kind: i32                   = blueprint_vm::EVENT_ON_TICK,
    insts:      blueprint_vm::Inst[64] = [blueprint_vm::Inst { .. }; 64],
    inst_count: i64                   = 0,
}

// --- Wave 14 Z1: Unified AI-Native `.kxworld` IR v2 Declarative Specs ---

struct TimeOfDaySpec {
    enabled:      bool = false,
    time_sec:     i64  = 43200,
    latitude_deg: i64  = 38,
    cloud_cover:  f32  = 0.35,
    cloud_shadow: f32  = 0.0,
}

struct PostVolumeSpec {
    enabled:          bool   = true,
    unbound:          bool   = false,
    priority:         i64    = 0,
    box_min:          float3 = float3 { -10.0, -10.0, -10.0 },
    box_max:          float3 = float3 {  10.0,  10.0,  10.0 },
    blend_radius:     f32    = 2.0,
    temperature:      f32    = 0.0,
    tint:             f32    = 0.0,
    saturation:       f32    = 1.0,
    contrast:         f32    = 1.0,
    gain_rgb:         float3 = float3 { 1.0, 1.0, 1.0 },
    lens_flare_boost: f32    = 0.0,
}

struct AbilityDefSpec {
    ability_id:     i64 = 1,
    cost_resource:  i64 = 10,
    cooldown_ms:    i64 = 1000,
    duration_ms:    i64 = 1000,
    period_ms:      i64 = 500,
    hp_delta:       i64 = -10,
    blocked_tags:   u32 = 0,
    grant_tags:     u32 = 0,
}

struct QuestObjSpec {
    obj_id:       i64 = 1,
    prereq_idx:   i64 = -1,
    target_count: i64 = 1,
}

struct CraftRecipeSpec {
    in_item:   i64[3] = [0; 3],
    in_count:  i64[3] = [0; 3],
    out_item:  i64    = 0,
    out_count: i64    = 1,
    out_atk:   i64    = 0,
    out_def:   i64    = 0,
}

struct SquadSpec {
    formation:    i64    = 0,
    spacing_m:    f32    = 2.5,
    member_count: i64    = 4,
    origin:       float3 = float3 { 0.0, 0.0, 0.0 },
}

root struct World {
    title:        u8[64]                    = [0; 64],
    title_len:    i64                       = 0,
    env:          EnvironmentSpec           = EnvironmentSpec { .. },
    time_of_day:  TimeOfDaySpec             = TimeOfDaySpec { .. },
    cameras:      CameraSpec[>..]           = [],
    textures:     TextureSpec[>..]          = [],
    mats:         MaterialSpec[>..]         = [],
    mat_graphs:   MaterialGraphSpec[>..]    = [],
    blueprints:   BlueprintSpec[>..]        = [],
    meshes:       MeshSpec[>..]             = [],
    nodes:        NodeSpec[>..]             = [],
    scatters:     ScatterSpec[>..]          = [],
    lights:       LightSpec[>..]            = [],
    anims:        AnimSpec[>..]             = [],
    tweens:       TweenSpec[>..]            = [],
    post_volumes: PostVolumeSpec[>..]       = [],
    abilities:    AbilityDefSpec[>..]       = [],
    quests:       QuestObjSpec[>..]         = [],
    recipes:      CraftRecipeSpec[>..]      = [],
    squads:       SquadSpec[>..]            = [],
    valid:        bool                      = false,
}

// --- Native K Formal Verification Contracts for World IR Scanner & Copy Bounds ---

fn valid_span(start: i64, end: i64, lim: i64) -> bool
    requires lim >= 0 && lim <= 16777216
    ensures result == (start >= 0 && end >= start && end <= lim)
{
    return start >= 0 && end >= start && end <= lim;
}

fn clamp_copy_len(src_len: i64, cap: i64) -> i64
    requires src_len >= 0 && cap >= 0 && cap <= 1024
    ensures result >= 0 && result <= cap && result <= src_len
{
    return if src_len < cap { src_len } else { cap };
}

fn valid_world_arr_len(n: i64, max_n: i64) -> bool
    requires max_n >= 0 && max_n <= 65536
    ensures result == (n >= 0 && n <= max_n)
{
    return n >= 0 && n <= max_n;
}

// Names come from JSON string spans. Truncate only between complete UTF-8
// characters and escapes so a long label cannot invalidate the next reply.
fn text_prefix(src: const u8[:], capacity: i64) -> i64 {
    if src.len <= capacity { return src.len; }
    var i: i64 = 0;
    while i < capacity {
        var next = i + 1;
        if src[i] == '\\' {
            next = if src[i + 1] == 'u' { i + 6 } else { i + 2 };
            // A high surrogate and the following low surrogate encode one character.
            if next == i + 6 && next <= capacity && (src[i + 2] == 'd' || src[i + 2] == 'D') {
                let d = src[i + 3];
                if d == '8' || d == '9' || d == 'a' || d == 'A' || d == 'b' || d == 'B' {
                    next += 6;
                }
            }
        } else {
            while next <= capacity && (src[next] & 192) == 128 { next += 1; }
        }
        if next > capacity { break; }
        i = next;
    }
    return i;
}

fn copy_name32(src: const u8[:], dst: u8[32]&) -> i64 {
    let n = text_prefix(src, 32);
    for i in n { dst[i] = src[i]; }
    for i in n..32 { dst[i] = 0; }
    return n;
}

fn copy_name64(src: const u8[:], dst: u8[64]&) -> i64 {
    let n = text_prefix(src, 64);
    for i in n { dst[i] = src[i]; }
    for i in n..64 { dst[i] = 0; }
    return n;
}

fn copy_path128(src: const u8[:], dst: u8[128]&) -> i64 {
    let n = text_prefix(src, 128);
    for i in n { dst[i] = src[i]; }
    for i in n..128 { dst[i] = 0; }
    return n;
}

fn eq_name32(buf: const u8[32]&, len: i64, s: const u8[:]) -> bool {
    if len != s.len { return false; }
    for i in len { if buf[i] != s[i] { return false; } }
    return true;
}

fn eq_name32_pair(a: const u8[32]&, alen: i64, b: const u8[32]&, blen: i64) -> bool {
    if alen != blen { return false; }
    for i in alen { if a[i] != b[i] { return false; } }
    return true;
}

fn clear_world(w: World&) {
    w.title_len = 0;
    w.env = EnvironmentSpec { .. };
    w.time_of_day = TimeOfDaySpec { .. };
    w.cameras.clear();
    w.textures.clear();
    w.mats.clear();
    w.mat_graphs.clear();
    w.blueprints.clear();
    w.meshes.clear();
    w.nodes.clear();
    w.scatters.clear();
    w.lights.clear();
    w.anims.clear();
    w.tweens.clear();
    w.post_volumes.clear();
    w.abilities.clear();
    w.quests.clear();
    w.recipes.clear();
    w.squads.clear();
    w.valid = false;
}

// --- Minimal Self-Contained JSON Scanner (strictly bounds-checked, KRun-safe) ---

fn skip_ws(src: const u8[:], pos: i64&, lim: i64) {
    while pos < lim {
        let c = src[pos];
        if c == ' ' || c == '\t' || c == '\r' || c == '\n' { pos += 1; }
        else { break; }
    }
}

// An even number of backslashes before a quote ends a JSON string.
fn unescaped(src: const u8[:], quote: i64) -> bool {
    var start = quote;
    while start > 0 && src[start - 1] == '\\' { start -= 1; }
    return (quote - start) % 2 == 0;
}

fn match_bracket(src: const u8[:], start: i64, lim: i64, open_c: u8, close_c: u8) -> i64, i64 {
    if start < 0 || lim < start || lim > src.len { return -1, -1; }
    var i = start;
    var lead_str = false;
    while i < lim {
        let c = src[i];
        if c == '"' && unescaped(src, i) { lead_str = !lead_str; }
        else if !lead_str && c == open_c { break; }
        i += 1;
    }
    if i >= lim { return -1, -1; }
    let s0 = i;
    var depth: i64 = 0;
    var in_str = false;
    while i < lim {
        let c = src[i];
        if c == '"' && unescaped(src, i) { in_str = !in_str; }
        else if !in_str {
            if c == open_c { depth += 1; }
            else if c == close_c {
                depth -= 1;
                if depth == 0 { return s0, i + 1; }
            }
        }
        i += 1;
    }
    return -1, -1;
}

// Find a top-level key directly inside object span [obj_start+1 .. obj_end-1] (respecting nesting depth!).
fn find_prop(src: const u8[:], obj_start: i64, obj_end: i64, key: const u8[:]) -> i64 {
    if obj_start < 0 || obj_end <= obj_start + 1 || key.len == 0 { return -1; }
    var i = obj_start + 1;
    var depth: i64 = 0;
    while i < obj_end - 1 {
        let c = src[i];
        if c == '"' {
            let s0 = i + 1;
            var j = s0;
            while j < obj_end - 1 {
                if src[j] == '"' && unescaped(src, j) { break; }
                j += 1;
            }
            let s1 = j;
            i = j + 1;
            if depth == 0 && (s1 - s0) == key.len && src[s0..s1] == key {
                skip_ws(src, i, obj_end);
                if i < obj_end && src[i] == ':' {
                    i += 1;
                    skip_ws(src, i, obj_end);
                    return i;
                }
            }
            continue;
        }
        if c == '{' || c == '[' { depth += 1; }
        else if c == '}' || c == ']' { depth -= 1; }
        i += 1;
    }
    return -1;
}

fn read_str_val(src: const u8[:], pos: i64, lim: i64, out: u8[>..]&) -> bool {
    out.clear();
    if pos < 0 || pos >= lim || lim > src.len || src[pos] != '"' { return false; }
    var i = pos + 1;
    while i < lim {
        if src[i] == '"' && unescaped(src, i) {
            out.append(src[pos + 1..i]);
            return true;
        }
        i += 1;
    }
    return false;
}

// Decode a JSON string literal with standard escape unescaping (`\"`, `\\`, `\/`, `\n`, `\r`, `\t`, `\b`, `\f`).
fn read_str_unescaped(src: const u8[:], pos: i64, lim: i64, out: u8[>..]&) -> bool {
    out.clear();
    if pos < 0 || pos >= lim || lim > src.len || src[pos] != '"' { return false; }
    var i = pos + 1;
    while i < lim {
        let c = src[i];
        if c == '"' { return true; }
        if c == '\\' {
            if i + 1 >= lim { out.clear(); return false; }
            let esc = src[i + 1];
            if esc == '"' { out.push('"'); }
            else if esc == '\\' { out.push('\\'); }
            else if esc == '/' { out.push('/'); }
            else if esc == 'n' { out.push('\n'); }
            else if esc == 'r' { out.push('\r'); }
            else if esc == 't' { out.push('\t'); }
            else if esc == 'b' { out.push(8); }
            else if esc == 'f' { out.push(12); }
            else { out.push('\\'); out.push(esc); }
            i += 2;
            continue;
        }
        out.push(c);
        i += 1;
    }
    out.clear();
    return false;
}

fn read_f32_elem(src: const u8[:], pos: i64&, lim: i64, need_comma: bool) -> f32, bool {
    skip_ws(src, pos, lim);
    if need_comma {
        if pos >= lim || src[pos] != ',' { return 0.0, false; }
        pos += 1;
        skip_ws(src, pos, lim);
    }
    if pos >= lim { return 0.0, false; }
    let start = pos;
    while pos < lim {
        let c = src[pos];
        if !((c >= '0' && c <= '9') || c == '-' || c == '+' || c == '.' || c == 'e' || c == 'E') { break; }
        pos += 1;
    }
    if pos == start { return 0.0, false; }
    let v, ok = parse_flt(src[start..pos]);
    if !ok || !is_finite(v) || abs(v) > 1e9 { return 0.0, false; }
    return v as f32, true;
}

fn read_f32_val(src: const u8[:], pos: i64&, lim: i64) -> f32, bool {
    return read_f32_elem(src, pos, lim, false);
}

fn prop_f32(src: const u8[:], o0: i64, o1: i64, key: const u8[:], def_v: f32) -> f32 {
    var p = find_prop(src, o0, o1, key);
    if p < 0 { return def_v; }
    let v, ok = read_f32_val(src, p, o1);
    return if ok { v } else { def_v };
}

fn prop_bool(src: const u8[:], o0: i64, o1: i64, key: const u8[:], def_v: bool) -> bool {
    let p = find_prop(src, o0, o1, key);
    if p < 0 { return def_v; }
    if p + 4 <= o1 && src[p..p + 4] == "true" { return true; }
    if p + 5 <= o1 && src[p..p + 5] == "false" { return false; }
    return def_v;
}

fn prop_vec3(src: const u8[:], o0: i64, o1: i64, key: const u8[:], def_v: float3) -> float3 {
    let p0 = find_prop(src, o0, o1, key);
    if p0 < 0 || p0 >= o1 || src[p0] != '[' { return def_v; }
    let a0, a1 = match_bracket(src, p0, o1, '[', ']');
    if a0 != p0 || a1 <= a0 + 1 { return def_v; }
    let lim = a1 - 1;
    var p = a0 + 1;
    let x, ok0 = read_f32_elem(src, p, lim, false);
    let y, ok1 = read_f32_elem(src, p, lim, true);
    let z, ok2 = read_f32_elem(src, p, lim, true);
    skip_ws(src, p, lim);
    if ok0 && ok1 && ok2 && p == lim { return float3 { x, y, z }; }
    return def_v;
}

fn prop_vec2(src: const u8[:], o0: i64, o1: i64, key: const u8[:], def_v: float2) -> float2 {
    let p0 = find_prop(src, o0, o1, key);
    if p0 < 0 || p0 >= o1 || src[p0] != '[' { return def_v; }
    let a0, a1 = match_bracket(src, p0, o1, '[', ']');
    if a0 != p0 || a1 <= a0 + 1 { return def_v; }
    let lim = a1 - 1;
    var p = a0 + 1;
    let x, ok0 = read_f32_elem(src, p, lim, false);
    let y, ok1 = read_f32_elem(src, p, lim, true);
    skip_ws(src, p, lim);
    if ok0 && ok1 && p == lim { return float2 { x, y }; }
    return def_v;
}

fn prop_tint(src: const u8[:], o0: i64, o1: i64, key: const u8[:], def_v: u8[4]) -> u8[4] {
    let p0 = find_prop(src, o0, o1, key);
    if p0 < 0 || p0 >= o1 || src[p0] != '[' { return def_v; }
    let a0, a1 = match_bracket(src, p0, o1, '[', ']');
    if a0 != p0 || a1 <= a0 + 1 { return def_v; }
    let lim = a1 - 1;
    var p = a0 + 1;
    let r, ok0 = read_f32_elem(src, p, lim, false);
    let g, ok1 = read_f32_elem(src, p, lim, true);
    let b, ok2 = read_f32_elem(src, p, lim, true);
    if !(ok0 && ok1 && ok2) { return def_v; }
    // RGB and optional alpha are in the same range, normalized or byte.
    let a, has_alpha = read_f32_elem(src, p, lim, true);
    skip_ws(src, p, lim);
    if p != lim { return def_v; }
    let sc: f32 = if r <= 1.0 && g <= 1.0 && b <= 1.0 && (!has_alpha || a <= 1.0) { 255.0 } else { 1.0 };
    return [
        clamp(round(r * sc) as i64, 0, 255) as u8,
        clamp(round(g * sc) as i64, 0, 255) as u8,
        clamp(round(b * sc) as i64, 0, 255) as u8,
        if has_alpha { clamp(round(a * sc) as i64, 0, 255) as u8 } else { 255 },
    ];
}

fn next_array_obj(src: const u8[:], scan: i64&, arr_end: i64) -> i64, i64 {
    var i = scan;
    var in_str = false;
    while i < arr_end {
        let c = src[i];
        if c == '"' && unescaped(src, i) { in_str = !in_str; }
        else if !in_str && c == '{' {
            let s0, s1 = match_bracket(src, i, arr_end, '{', '}');
            if s0 >= 0 {
                scan = s1;
                return s0, s1;
            }
            return -1, -1;
        }
        i += 1;
    }
    scan = arr_end;
    return -1, -1;
}

fn proc_id_from_name(s: const u8[:]) -> f32 {
    if s == "concrete" { return materials::PROC_CONCRETE; }
    if s == "brick" { return materials::PROC_BRICK; }
    if s == "steel" { return materials::PROC_STEEL; }
    if s == "wood" { return materials::PROC_WOOD; }
    if s == "barrel" { return materials::PROC_EXPLOSIVE; }
    if s == "armor" { return materials::PROC_ARMOR; }
    if s == "tire" { return materials::PROC_TIRE; }
    if s == "glass" { return materials::PROC_GLASS; }
    if s == "fabric" { return materials::PROC_FABRIC; }
    if s == "foliage" { return materials::PROC_FOLIAGE; }
    if s == "walnut" { return materials::PROC_GUNWOOD; }
    if s == "corrugated" { return materials::PROC_CORRUGATED; }
    if s == "rock" { return materials::PROC_ROCK; }
    if s == "terrain" { return materials::PROC_TERRAIN; }
    if s == "asphalt_wet" || s == "asphalt" { return materials::PROC_ASPHALT_WET; }
    if s == "car_paint" { return materials::PROC_CAR_PAINT; }
    if s == "stucco" { return materials::PROC_STUCCO; }
    if s == "roof_tile" { return materials::PROC_ROOF_TILE; }
    if s == "cobblestone" { return materials::PROC_COBBLESTONE; }
    if s == "bark" { return materials::PROC_BARK; }
    if s == "forest_floor" { return materials::PROC_FOREST_FLOOR; }
    if s == "water" { return materials::PROC_WATER; }
    if s == "painted_wood" { return materials::PROC_PAINTED_WOOD; }
    if s == "limestone" { return materials::PROC_LIMESTONE; }
    if s == "marble" { return materials::PROC_MARBLE; }
    if s == "fur" || s == "sheen" { return materials::PROC_FUR_SHEEN; }
    if s == "warm_window" { return materials::PROC_WARM_WINDOW; }
    if s == "chrome" { return materials::PROC_CHROME; }
    if s == "optic" { return materials::PROC_OPTIC; }
    if s == "pine_cards" { return materials::PROC_PINE_CARDS; }
    if s == "oak_cards" { return materials::PROC_OAK_CARDS; }
    if s == "fern_cards" { return materials::PROC_FERN_CARDS; }
    return materials::PROC_CLEAN_PBR;
}

fn mesh_kind_from_name(s: const u8[:]) -> i32 {
    if s == "bevel_box" || s == "box" { return MESH_BEVEL_BOX; }
    if s == "sphere" { return MESH_SPHERE; }
    if s == "cylinder" { return MESH_CYLINDER; }
    if s == "capsule" { return MESH_CAPSULE; }
    if s == "torus" { return MESH_TORUS; }
    if s == "arch" { return MESH_ARCH; }
    if s == "roof" || s == "pitched_roof" { return MESH_ROOF; }
    if s == "tree_trunk" || s == "trunk" { return MESH_TREE_TRUNK; }
    if s == "foliage" || s == "canopy" { return MESH_FOLIAGE; }
    if s == "rock" || s == "boulder" { return MESH_ROCK; }
    if s == "rally_car" { return MESH_RALLY_CAR; }
    if s == "road" { return MESH_ROAD; }
    if s == "plane" || s == "ground" || s == "water_plane" { return MESH_PLANE; }
    if s == "gltf" || s == "glb" { return MESH_GLTF; }
    if s == "obj" { return MESH_OBJ; }
    if s == "pine_cards" { return MESH_PINE_CARDS; }
    if s == "oak_cards" { return MESH_OAK_CARDS; }
    if s == "fern_clump" || s == "fern" { return MESH_FERN_CLUMP; }
    if s == "tire_tread" || s == "tire" { return MESH_TIRE_TREAD; }
    if s == "spoke_rim" || s == "rim" { return MESH_SPOKE_RIM; }
    if s == "cornice_house" { return MESH_CORNICE_HOUSE; }
    if s == "win_unit" || s == "recessed_window" { return MESH_WIN_UNIT; }
    if s == "tile_roof" || s == "detailed_roof" { return MESH_TILE_ROOF; }
    if s == "detailed_arch" { return MESH_DETAILED_ARCH; }
    if s == "classical_fountain" { return MESH_CLASSICAL_FOUNTAIN; }
    if s == "water_arcs" { return MESH_WATER_ARCS; }
    if s == "cafe_set" || s == "bistro" { return MESH_CAFE_SET; }
    if s == "planter" { return MESH_PLANTER; }
    if s == "guardrail" { return MESH_GUARDRAIL; }
    if s == "car_interior" || s == "roll_cage" { return MESH_CAR_INTERIOR; }
    if s == "rally_sign" || s == "chevron_sign" { return MESH_RALLY_SIGN; }
    if s == "grass_tuft" || s == "grass" { return MESH_GRASS_TUFT; }
    if s == "fallen_log" || s == "log" { return MESH_FALLEN_LOG; }
    if s == "critter" { return MESH_CRITTER; }
    if s == "balcony" { return MESH_BALCONY; }
    if s == "shopfront" { return MESH_SHOPFRONT; }
    if s == "street_lamp" || s == "lantern" { return MESH_STREET_LAMP; }
    if s == "bench" { return MESH_BENCH; }
    if s == "flower_box" { return MESH_FLOWER_BOX; }
    if s == "produce_crate" { return MESH_PRODUCE_CRATE; }
    if s == "parasol" || s == "umbrella" { return MESH_PARASOL; }
    if s == "lathe" || s == "vase" || s == "pottery" { return MESH_LATHE; }
    if s == "sign_board" || s == "sign" || s == "plaque" || s == "plate" || s == "decal_panel" { return MESH_SIGN_BOARD; }
    if s == "curved_glass" || s == "windshield" { return MESH_CURVED_GLASS; }
    if s == "side_glass" { return MESH_SIDE_GLASS; }
    if s == "pipe" || s == "solid" || s == "bob" { return MESH_PIPE; }
    return MESH_BEVEL_BOX;
}

fn parse_env(src: const u8[:], o0: i64, o1: i64, env: EnvironmentSpec&) {
    var sbuf: u8[>..] = [];
    let pk = find_prop(src, o0, o1, "preset");
    if pk >= 0 && read_str_val(src, pk, o1, sbuf) {
        if sbuf == "storm" || sbuf == "overcast_storm" { env.preset = ENV_STORM; }
        else if sbuf == "dusk" { env.preset = ENV_DUSK; }
        else if sbuf == "wet_forest" { env.preset = ENV_WET_FOREST; }
        else if sbuf == "sunny_town" { env.preset = ENV_SUNNY_TOWN; }
        else if sbuf == "studio" { env.preset = ENV_STUDIO; }
        else { env.preset = ENV_GOLDEN; }
    }
    let tk = find_prop(src, o0, o1, "tonemapper");
    if tk >= 0 && read_str_val(src, tk, o1, sbuf) {
        if sbuf == "pbr_neutral" { env.tonemapper = TONE_PBR_NEUTRAL; }
        else if sbuf == "aces" { env.tonemapper = TONE_ACES; }
        else { env.tonemapper = TONE_AGX; }
    }
    env.sun_elevation  = prop_f32(src, o0, o1, "sun_elevation", env.sun_elevation);
    env.sun_azimuth    = prop_f32(src, o0, o1, "sun_azimuth", env.sun_azimuth);
    env.sun_intensity  = prop_f32(src, o0, o1, "sun_intensity", env.sun_intensity);
    env.cloud_coverage = prop_f32(src, o0, o1, "cloud_coverage", env.cloud_coverage);
    env.fog_density    = prop_f32(src, o0, o1, "fog_density", env.fog_density);
    env.fog_height     = prop_f32(src, o0, o1, "fog_height", env.fog_height);
    env.volumetric_str = prop_f32(src, o0, o1, "volumetric_strength", env.volumetric_str);
    env.wetness        = prop_f32(src, o0, o1, "wetness", env.wetness);
    env.wind           = prop_f32(src, o0, o1, "wind", env.wind);
    env.exposure_ev    = prop_f32(src, o0, o1, "exposure_ev", env.exposure_ev);
    env.gi_strength    = prop_f32(src, o0, o1, "gi_strength", env.gi_strength);
    env.ssr_strength   = prop_f32(src, o0, o1, "ssr_strength", env.ssr_strength);
    env.bloom_strength = prop_f32(src, o0, o1, "bloom_strength", env.bloom_strength);
    env.ambient_tint   = prop_vec3(src, o0, o1, "ambient_tint", env.ambient_tint);
    env.use_terrain    = prop_bool(src, o0, o1, "use_terrain", env.use_terrain);
    env.use_scene_probe = prop_bool(src, o0, o1, "use_scene_probe", env.use_scene_probe);
    env.probe_pos      = prop_vec3(src, o0, o1, "probe_pos", env.probe_pos);
    env.probe_exclude_r = max(0.0, prop_f32(src, o0, o1, "probe_exclude_r", env.probe_exclude_r));
}

// Parse a full `.kxworld` JSON document (or apply an incremental patch when clear_first == false!).
fn parse_world_impl(src: const u8[:], w: World&, clear_first: bool) -> bool {
    if src.len < 2 || src.len > MAX_WORLD_BYTES { return false; }
    let r0, r1 = match_bracket(src, 0, src.len, '{', '}');
    if r0 < 0 { return false; }
    if clear_first { clear_world(w); }

    var sbuf: u8[>..] = [];
    let tk = find_prop(src, r0, r1, "title");
    if tk >= 0 && read_str_val(src, tk, r1, sbuf) {
        w.title_len = copy_name64(sbuf, w.title);
    }

    // 1. Environment
    let ek = find_prop(src, r0, r1, "environment");
    if ek >= 0 {
        let e0, e1 = match_bracket(src, ek, r1, '{', '}');
        if e0 >= 0 { parse_env(src, e0, e1, w.env); }
    }

    // 2. Cameras
    let ck = find_prop(src, r0, r1, "cameras");
    if ck >= 0 {
        let a0, a1 = match_bracket(src, ck, r1, '[', ']');
        if a0 >= 0 {
            var scan = a0 + 1;
            while scan < a1 && w.cameras.len < MAX_CAMERAS {
                let o0, o1 = next_array_obj(src, scan, a1);
                if o0 < 0 { break; }
                var cam = CameraSpec { .. };
                let nk = find_prop(src, o0, o1, "name");
                if nk >= 0 && read_str_val(src, nk, o1, sbuf) { cam.name_len = copy_name32(sbuf, cam.name); }
                cam.pos = prop_vec3(src, o0, o1, "pos", cam.pos);
                cam.target = prop_vec3(src, o0, o1, "target", cam.target);
                cam.fov_deg = clamp(prop_f32(src, o0, o1, "fov", cam.fov_deg), 18.0, 110.0);
                cam.focal_dist = max(0.5, prop_f32(src, o0, o1, "focal_dist", cam.focal_dist));
                cam.f_stop = prop_f32(src, o0, o1, "f_stop", cam.f_stop);
                cam.dof_enabled = prop_bool(src, o0, o1, "dof", cam.f_stop > 0.1 && cam.f_stop < 6.0);
                var c_rep = false;
                if !clear_first && cam.name_len > 0 {
                    for i in w.cameras.len {
                        if eq_name32_pair(w.cameras[i].name, w.cameras[i].name_len, cam.name, cam.name_len) {
                            w.cameras[i] = cam;
                            c_rep = true;
                            break;
                        }
                    }
                }
                if !c_rep { w.cameras.push(cam); }
            }
        }
    }

    // 2b. Procedural Typography / Graphic Decal Canvas Textures (upsert by name!)
    let txk = find_prop(src, r0, r1, "textures");
    if txk >= 0 {
        let a0, a1 = match_bracket(src, txk, r1, '[', ']');
        if a0 >= 0 {
            var scan = a0 + 1;
            while scan < a1 && w.textures.len < MAX_TEXTURES {
                let o0, o1 = next_array_obj(src, scan, a1);
                if o0 < 0 { break; }
                var tx = TextureSpec { .. };
                let nk = find_prop(src, o0, o1, "name");
                if nk >= 0 && read_str_val(src, nk, o1, sbuf) { tx.name_len = copy_name32(sbuf, tx.name); }
                let pk = find_prop(src, o0, o1, "preset");
                if pk >= 0 && read_str_val(src, pk, o1, sbuf) { tx.preset_len = copy_name32(sbuf, tx.preset); }
                let tik = find_prop(src, o0, o1, "title");
                if tik >= 0 && read_str_val(src, tik, o1, sbuf) { tx.title_len = copy_name64(sbuf, tx.title); }
                let suk = find_prop(src, o0, o1, "subtitle");
                if suk >= 0 && read_str_val(src, suk, o1, sbuf) { tx.sub_len = copy_name64(sbuf, tx.subtitle); }
                tx.bg_color   = prop_tint(src, o0, o1, "bg_color", tx.bg_color);
                tx.accent     = prop_tint(src, o0, o1, "accent", tx.accent);
                tx.text_color = prop_tint(src, o0, o1, "text_color", tx.text_color);
                tx.weathering = clamp(prop_f32(src, o0, o1, "weathering", tx.weathering), 0.0, 0.75);
                tx.seed       = max(1, round(prop_f32(src, o0, o1, "seed", 1337.0)) as i64) as u32;
                var rep_tx = false;
                if !clear_first && tx.name_len > 0 {
                    for i in w.textures.len {
                        if eq_name32_pair(w.textures[i].name, w.textures[i].name_len, tx.name, tx.name_len) {
                            w.textures[i] = tx;
                            rep_tx = true;
                            break;
                        }
                    }
                }
                if !rep_tx { w.textures.push(tx); }
            }
        }
    }

    // 3. Materials (upsert by name for live LLM patching!)
    let mk = find_prop(src, r0, r1, "materials");
    if mk >= 0 {
        let a0, a1 = match_bracket(src, mk, r1, '[', ']');
        if a0 >= 0 {
            var scan = a0 + 1;
            while scan < a1 && w.mats.len < MAX_MATS {
                let o0, o1 = next_array_obj(src, scan, a1);
                if o0 < 0 { break; }
                var m = MaterialSpec { .. };
                var mat_rep_idx: i64 = -1;
                let nk = find_prop(src, o0, o1, "name");
                if nk >= 0 && read_str_val(src, nk, o1, sbuf) { m.name_len = copy_name32(sbuf, m.name); }
                if !clear_first && m.name_len > 0 {
                    for i in w.mats.len {
                        if eq_name32_pair(w.mats[i].name, w.mats[i].name_len, m.name, m.name_len) {
                            m = w.mats[i];
                            mat_rep_idx = i;
                            break;
                        }
                    }
                }
                m.base_color = prop_vec3(src, o0, o1, "base_color", m.base_color);
                m.roughness = clamp(prop_f32(src, o0, o1, "roughness", m.roughness), 0.03, 1.0);
                m.metallic = clamp(prop_f32(src, o0, o1, "metallic", m.metallic), 0.0, 1.0);
                m.clearcoat = clamp(prop_f32(src, o0, o1, "clearcoat", m.clearcoat), 0.0, 1.0);
                m.clearcoat_roughness = clamp(prop_f32(src, o0, o1, "clearcoat_roughness", m.clearcoat_roughness), 0.02, 0.8);
                m.sss = clamp(prop_f32(src, o0, o1, "sss", m.sss), 0.0, 1.5);
                m.sheen = clamp(prop_f32(src, o0, o1, "sheen", m.sheen), 0.0, 1.0);
                m.bump = clamp(prop_f32(src, o0, o1, "bump", m.bump), 0.0, 0.30);
                m.uv_scale = max(0.05, prop_f32(src, o0, o1, "uv_scale", m.uv_scale));
                m.emissive = prop_vec3(src, o0, o1, "emissive", m.emissive);
                m.transmission = clamp(prop_f32(src, o0, o1, "transmission", m.transmission), 0.0, 1.0);
                m.ior = clamp(prop_f32(src, o0, o1, "ior", m.ior), 1.0, 2.5);
                let prk = find_prop(src, o0, o1, "procedural");
                if prk >= 0 && read_str_val(src, prk, o1, sbuf) { m.proc_id = proc_id_from_name(sbuf); }
                let vmsk = find_prop(src, o0, o1, "vm_slot");
                if vmsk >= 0 {
                    let sl = clamp(round(prop_f32(src, o0, o1, "vm_slot", 0.0)) as i64, 0, 31);
                    m.proc_id = 100 + sl;
                }
                if prop_bool(src, o0, o1, "svt", false) { m.proc_id = 132.0; }
                let atk = find_prop(src, o0, o1, "albedo_tex");
                if atk >= 0 && read_str_unescaped(src, atk, o1, sbuf) { m.albedo_tex_len = copy_path128(sbuf, m.albedo_tex); }
                let ntk = find_prop(src, o0, o1, "normal_tex");
                if ntk >= 0 && read_str_unescaped(src, ntk, o1, sbuf) { m.normal_tex_len = copy_path128(sbuf, m.normal_tex); }

                if mat_rep_idx >= 0 {
                    w.mats[mat_rep_idx] = m;
                } else {
                    w.mats.push(m);
                }
            }
        }
    }

    // 3b. Declarative UE5 Material Graphs (`"material_graphs": [{"name": ..., "vm_slot": 0, "nodes": [...]}]`)
    let mgk = find_prop(src, r0, r1, "material_graphs");
    if mgk >= 0 {
        let a0, a1 = match_bracket(src, mgk, r1, '[', ']');
        if a0 >= 0 {
            var scan = a0 + 1;
            while scan < a1 && w.mat_graphs.len < 32 {
                let o0, o1 = next_array_obj(src, scan, a1);
                if o0 < 0 { break; }
                var mg = MaterialGraphSpec { .. };
                let nk = find_prop(src, o0, o1, "name");
                if nk >= 0 && read_str_val(src, nk, o1, sbuf) { mg.name_len = copy_name32(sbuf, mg.name); }
                mg.vm_slot = clamp(round(prop_f32(src, o0, o1, "vm_slot", 0.0)) as i64, 0, 31);
                let ndk = find_prop(src, o0, o1, "nodes");
                if ndk >= 0 {
                    let na0, na1 = match_bracket(src, ndk, o1, '[', ']');
                    if na0 >= 0 {
                        var nscan = na0 + 1;
                        while nscan < na1 && mg.node_count < 32 {
                            let no0, no1 = next_array_obj(src, nscan, na1);
                            if no0 < 0 { break; }
                            let op_code = clamp(round(prop_f32(src, no0, no1, "op", 0.0)) as i64, 0, material_graph::OP_MAX_VALID) as i32;
                            mg.nodes[mg.node_count] = MaterialGraphNodeSpec {
                                op:   op_code,
                                in_a: (round(prop_f32(src, no0, no1, "a", -1.0)) as i64) as i32,
                                in_b: (round(prop_f32(src, no0, no1, "b", -1.0)) as i64) as i32,
                                in_c: (round(prop_f32(src, no0, no1, "c", -1.0)) as i64) as i32,
                                p0:   prop_f32(src, no0, no1, "p0", 0.0),
                                p1:   prop_f32(src, no0, no1, "p1", 0.0),
                                p2:   prop_f32(src, no0, no1, "p2", 0.0),
                            };
                            mg.node_count += 1;
                        }
                    }
                }
                w.mat_graphs.push(mg);
            }
        }
    }

    // 3c. Declarative Pure-K Blueprint Event Graphs (`"blueprints": [{"name": ..., "event": 2, "insts": [...]}]`)
    let bpk = find_prop(src, r0, r1, "blueprints");
    if bpk >= 0 {
        let a0, a1 = match_bracket(src, bpk, r1, '[', ']');
        if a0 >= 0 {
            var scan = a0 + 1;
            while scan < a1 && w.blueprints.len < 32 {
                let o0, o1 = next_array_obj(src, scan, a1);
                if o0 < 0 { break; }
                var bp = BlueprintSpec { .. };
                let nk = find_prop(src, o0, o1, "name");
                if nk >= 0 && read_str_val(src, nk, o1, sbuf) { bp.name_len = copy_name32(sbuf, bp.name); }
                bp.event_kind = clamp(round(prop_f32(src, o0, o1, "event", 0.0)) as i64, 0, 3) as i32;
                let ik = find_prop(src, o0, o1, "insts");
                if ik >= 0 {
                    let ia0, ia1 = match_bracket(src, ik, o1, '[', ']');
                    if ia0 >= 0 {
                        var iscan = ia0 + 1;
                        while iscan < ia1 && bp.inst_count < blueprint_vm::MAX_BP_INSTS {
                            let io0, io1 = next_array_obj(src, iscan, ia1);
                            if io0 < 0 { break; }
                            let op = clamp(round(prop_f32(src, io0, io1, "op", 0.0)) as i64, 0, 13) as i32;
                            bp.insts[bp.inst_count] = blueprint_vm::Inst {
                                op:  op,
                                dst: (round(prop_f32(src, io0, io1, "dst", 0.0)) as i64) as i32,
                                a:   (round(prop_f32(src, io0, io1, "a", 0.0)) as i64) as i32,
                                b:   (round(prop_f32(src, io0, io1, "b", 0.0)) as i64) as i32,
                                imm: prop_f32(src, io0, io1, "imm", 0.0),
                            };
                            bp.inst_count += 1;
                        }
                    }
                }
                w.blueprints.push(bp);
            }
        }
    }

    // 4. Meshes
    let msk = find_prop(src, r0, r1, "meshes");
    if msk >= 0 {
        let a0, a1 = match_bracket(src, msk, r1, '[', ']');
        if a0 >= 0 {
            var scan = a0 + 1;
            while scan < a1 && w.meshes.len < MAX_MESHES {
                let o0, o1 = next_array_obj(src, scan, a1);
                if o0 < 0 { break; }
                var ms = MeshSpec { .. };
                let nk = find_prop(src, o0, o1, "name");
                if nk >= 0 && read_str_val(src, nk, o1, sbuf) { ms.name_len = copy_name32(sbuf, ms.name); }
                let kk = find_prop(src, o0, o1, "kind");
                if kk >= 0 && read_str_val(src, kk, o1, sbuf) { ms.kind = mesh_kind_from_name(sbuf); }
                let pk = find_prop(src, o0, o1, "path");
                if pk >= 0 && read_str_unescaped(src, pk, o1, sbuf) { ms.path_len = copy_path128(sbuf, ms.path); }
                let sck = find_prop(src, o0, o1, "script");
                if sck >= 0 && read_str_unescaped(src, sck, o1, sbuf) {
                    let slen = clamp_copy_len(sbuf.len, 1024);
                    for si in slen { ms.script[si] = sbuf[si]; }
                    ms.script_len = slen;
                }
                ms.size = prop_vec3(src, o0, o1, "size", ms.size);
                ms.p0 = prop_f32(src, o0, o1, "p0", ms.p0);
                ms.p1 = prop_f32(src, o0, o1, "p1", ms.p1);
                ms.p2 = prop_f32(src, o0, o1, "p2", ms.p2);
                ms.seed = max(1, round(prop_f32(src, o0, o1, "seed", 42.0)) as i64) as u32;
                ms.subdivide = clamp(round(prop_f32(src, o0, o1, "subdivide", 0.0)) as i64, 0, 2) as i32;
                ms.crease_deg = clamp(prop_f32(src, o0, o1, "crease_deg", 60.0), 15.0, 175.0);
                var ms_rep = false;
                if !clear_first && ms.name_len > 0 {
                    for i in w.meshes.len {
                        if eq_name32_pair(w.meshes[i].name, w.meshes[i].name_len, ms.name, ms.name_len) {
                            w.meshes[i] = ms;
                            ms_rep = true;
                            break;
                        }
                    }
                }
                if !ms_rep { w.meshes.push(ms); }
            }
        }
    }

    // 5. Nodes (upsert by id for incremental LLM patching!)
    let nk2 = find_prop(src, r0, r1, "nodes");
    if nk2 >= 0 {
        let a0, a1 = match_bracket(src, nk2, r1, '[', ']');
        if a0 >= 0 {
            var scan = a0 + 1;
            while scan < a1 && w.nodes.len < MAX_NODES {
                let o0, o1 = next_array_obj(src, scan, a1);
                if o0 < 0 { break; }
                var nd = NodeSpec { .. };
                var nd_rep_idx: i64 = -1;
                let idk = find_prop(src, o0, o1, "id");
                if idk >= 0 && read_str_val(src, idk, o1, sbuf) { nd.id_len = copy_name32(sbuf, nd.id); }
                // Seed from existing node on patch so partial updates preserve omitted mesh/material/parent/transforms!
                if !clear_first && nd.id_len > 0 {
                    for i in w.nodes.len {
                        if eq_name32_pair(w.nodes[i].id, w.nodes[i].id_len, nd.id, nd.id_len) {
                            nd = w.nodes[i];
                            nd_rep_idx = i;
                            break;
                        }
                    }
                }
                let par_k = find_prop(src, o0, o1, "parent");
                if par_k >= 0 && read_str_val(src, par_k, o1, sbuf) { nd.parent_len = copy_name32(sbuf, nd.parent); }
                let mfk = find_prop(src, o0, o1, "mesh");
                if mfk >= 0 && read_str_val(src, mfk, o1, sbuf) { nd.mesh_len = copy_name32(sbuf, nd.mesh); }
                let matk = find_prop(src, o0, o1, "material");
                if matk >= 0 && read_str_val(src, matk, o1, sbuf) { nd.mat_len = copy_name32(sbuf, nd.material); }
                nd.pos = prop_vec3(src, o0, o1, "pos", nd.pos);
                nd.rot_deg = prop_vec3(src, o0, o1, "rot", nd.rot_deg);
                nd.scale = prop_vec3(src, o0, o1, "scale", nd.scale);
                nd.tint = prop_tint(src, o0, o1, "tint", nd.tint);
                let phk = find_prop(src, o0, o1, "physics");
                if phk >= 0 && read_str_val(src, phk, o1, sbuf) {
                    if sbuf == "static" { nd.physics = PHYS_STATIC; }
                    else if sbuf == "dynamic" { nd.physics = PHYS_DYNAMIC; }
                    else if sbuf == "destructible" { nd.physics = PHYS_DESTRUCTIBLE; }
                    else { nd.physics = PHYS_NONE; }
                }
                nd.mass = max(0.1, prop_f32(src, o0, o1, "mass", nd.mass));
                nd.cast_shadow = prop_bool(src, o0, o1, "cast_shadow", nd.cast_shadow);
                let grpk = find_prop(src, o0, o1, "group");
                if grpk >= 0 && read_str_val(src, grpk, o1, sbuf) { nd.group_len = copy_name32(sbuf, nd.group); }
                let dlk = find_prop(src, o0, o1, "data_layer");
                if dlk >= 0 && read_str_val(src, dlk, o1, sbuf) { nd.data_layer_len = copy_name32(sbuf, nd.data_layer); }
                let pmk = find_prop(src, o0, o1, "process_mode");
                if pmk >= 0 && read_str_val(src, pmk, o1, sbuf) {
                    let pmc = parse_process_mode_code(sbuf);
                    nd.process_mode = if pmc >= 0 { pmc as i32 } else { scene_tree::PROCESS_INHERIT };
                }
                nd.area_radius = max(0.0, prop_f32(src, o0, o1, "area_radius", nd.area_radius));
                nd.vis_begin   = max(0.0, prop_f32(src, o0, o1, "vis_begin", nd.vis_begin));
                nd.vis_end     = max(0.0, prop_f32(src, o0, o1, "vis_end", nd.vis_end));

                if nd_rep_idx >= 0 {
                    w.nodes[nd_rep_idx] = nd;
                } else {
                    w.nodes.push(nd);
                }
            }
        }
    }

    // 5b. Turing-Complete Node Removal (`remove_nodes`: ["id1", ...], cascades to parented children!)
    if !clear_first {
        let rmk = find_prop(src, r0, r1, "remove_nodes");
        if rmk >= 0 {
            let a0, a1 = match_bracket(src, rmk, r1, '[', ']');
            if a0 >= 0 {
                var rem_ids: u8[32][>..] = [];
                var rem_lens: i64[>..] = [];
                var pos = a0 + 1;
                while pos < a1 {
                    skip_ws(src, pos, a1);
                    if pos >= a1 { break; }
                    if src[pos] == '"' {
                        if read_str_val(src, pos, a1, sbuf) && sbuf.len > 0 {
                            var nm: u8[32] = [0; 32];
                            let nl = copy_name32(sbuf, nm);
                            rem_ids.push(nm);
                            rem_lens.push(nl);
                        }
                        pos += 1;
                        while pos < a1 && !(src[pos] == '"' && unescaped(src, pos)) { pos += 1; }
                    }
                    pos += 1;
                }
                if rem_ids.len > 0 {
                    var kept: NodeSpec[>..] = [];
                    for i in w.nodes.len {
                        let nd = w.nodes[i];
                        var drop = false;
                        // Check self + up to 8 parent ancestors
                        var cur_id = nd.id; var cur_len = nd.id_len;
                        var cur_par = nd.parent; var cur_plen = nd.parent_len;
                        for _d in 9 {
                            if cur_len > 0 {
                                for r in rem_ids.len {
                                    if eq_name32_pair(cur_id, cur_len, rem_ids[r], rem_lens[r]) {
                                        drop = true;
                                        break;
                                    }
                                }
                            }
                            if drop || cur_plen <= 0 { break; }
                            // Also check parent name directly in case parent was removed before child
                            for r in rem_ids.len {
                                if eq_name32_pair(cur_par, cur_plen, rem_ids[r], rem_lens[r]) {
                                    drop = true;
                                    break;
                                }
                            }
                            if drop { break; }
                            var p_idx: i64 = -1;
                            for j in w.nodes.len {
                                if w.nodes[j].id_len > 0 && eq_name32_pair(w.nodes[j].id, w.nodes[j].id_len, cur_par, cur_plen) {
                                    p_idx = j; break;
                                }
                            }
                            if p_idx < 0 || p_idx == i { break; }
                            cur_id = w.nodes[p_idx].id; cur_len = w.nodes[p_idx].id_len;
                            cur_par = w.nodes[p_idx].parent; cur_plen = w.nodes[p_idx].parent_len;
                        }
                        if !drop { kept.push(nd); }
                    }
                    w.nodes.clear();
                    for knd in kept { w.nodes.push(knd); }
                }
            }
        }
        if prop_bool(src, r0, r1, "clear_scatters", false) {
            w.scatters.clear();
        }
    }

    // 6. Procedural Scatters
    let sck = find_prop(src, r0, r1, "scatters");
    if sck >= 0 {
        let a0, a1 = match_bracket(src, sck, r1, '[', ']');
        if a0 >= 0 {
            var scan = a0 + 1;
            while scan < a1 && w.scatters.len < MAX_SCATTERS {
                let o0, o1 = next_array_obj(src, scan, a1);
                if o0 < 0 { break; }
                var sc = ScatterSpec { .. };
                let mfk = find_prop(src, o0, o1, "mesh");
                if mfk >= 0 && read_str_val(src, mfk, o1, sbuf) { sc.mesh_len = copy_name32(sbuf, sc.mesh); }
                let matk = find_prop(src, o0, o1, "material");
                if matk >= 0 && read_str_val(src, matk, o1, sbuf) { sc.mat_len = copy_name32(sbuf, sc.material); }
                sc.count = clamp(round(prop_f32(src, o0, o1, "count", 16.0)) as i64, 1, 512);
                sc.seed = max(1, round(prop_f32(src, o0, o1, "seed", 1337.0)) as i64) as u32;
                sc.area_min = prop_vec2(src, o0, o1, "area_min", sc.area_min);
                sc.area_max = prop_vec2(src, o0, o1, "area_max", sc.area_max);
                sc.scale_min = max(0.1, prop_f32(src, o0, o1, "scale_min", sc.scale_min));
                sc.scale_max = max(sc.scale_min, prop_f32(src, o0, o1, "scale_max", sc.scale_max));
                sc.avoid_road_w = max(0.0, prop_f32(src, o0, o1, "avoid_road_w", sc.avoid_road_w));
                sc.verge_max_w = max(0.0, prop_f32(src, o0, o1, "verge_max_w", sc.verge_max_w));
                sc.avoid_center_r = max(0.0, prop_f32(src, o0, o1, "avoid_center_r", sc.avoid_center_r));
                sc.hill_amp = prop_f32(src, o0, o1, "hill_amp", sc.hill_amp);
                sc.hill_freq = prop_f32(src, o0, o1, "hill_freq", sc.hill_freq);
                sc.y_offset = prop_f32(src, o0, o1, "y_offset", sc.y_offset);
                sc.tint = prop_tint(src, o0, o1, "tint", sc.tint);
                w.scatters.push(sc);
            }
        }
    }

    // 7. Dynamic Lights
    let lk = find_prop(src, r0, r1, "lights");
    if lk >= 0 {
        let a0, a1 = match_bracket(src, lk, r1, '[', ']');
        if a0 >= 0 {
            if !clear_first { w.lights.clear(); }
            var scan = a0 + 1;
            while scan < a1 && w.lights.len < MAX_LIGHTS {
                let o0, o1 = next_array_obj(src, scan, a1);
                if o0 < 0 { break; }
                var lt = LightSpec { .. };
                let kk = find_prop(src, o0, o1, "kind");
                if kk >= 0 && read_str_val(src, kk, o1, sbuf) {
                    lt.kind = if sbuf == "spot" { 2 } else { 1 };
                }
                lt.pos = prop_vec3(src, o0, o1, "pos", lt.pos);
                lt.dir = prop_vec3(src, o0, o1, "dir", lt.dir);
                lt.color = prop_vec3(src, o0, o1, "color", lt.color);
                lt.intensity = max(0.0, prop_f32(src, o0, o1, "intensity", lt.intensity));
                lt.range = max(1.0, prop_f32(src, o0, o1, "range", lt.range));
                lt.cone_deg = clamp(prop_f32(src, o0, o1, "cone_deg", lt.cone_deg), 5.0, 88.0);
                lt.cast_shadow = prop_bool(src, o0, o1, "cast_shadow", lt.cast_shadow);
                w.lights.push(lt);
            }
        }
    }

    // 8. Declarative Real-Time Animations (`spin`, `bob`, `sway`, `orbit`, `wave`)
    let ank = find_prop(src, r0, r1, "animations");
    if ank >= 0 {
        let a0, a1 = match_bracket(src, ank, r1, '[', ']');
        if a0 >= 0 {
            var scan = a0 + 1;
            while scan < a1 && w.anims.len < MAX_ANIMS {
                let o0, o1 = next_array_obj(src, scan, a1);
                if o0 < 0 { break; }
                var an = AnimSpec { .. };
                let tk2 = find_prop(src, o0, o1, "target");
                if tk2 >= 0 && read_str_val(src, tk2, o1, sbuf) { an.target_len = copy_name32(sbuf, an.target); }
                let kk2 = find_prop(src, o0, o1, "kind");
                if kk2 >= 0 && read_str_val(src, kk2, o1, sbuf) {
                    if sbuf == "bob" { an.kind = ANIM_BOB; }
                    else if sbuf == "sway" { an.kind = ANIM_SWAY; }
                    else if sbuf == "orbit" { an.kind = ANIM_ORBIT; }
                    else if sbuf == "wave" { an.kind = ANIM_WAVE; }
                    else { an.kind = ANIM_SPIN; }
                }
                an.axis  = prop_vec3(src, o0, o1, "axis", an.axis);
                an.amp   = prop_f32(src, o0, o1, "amp", an.amp);
                an.speed = prop_f32(src, o0, o1, "speed", an.speed);
                an.phase = prop_f32(src, o0, o1, "phase", an.phase);
                var rep_an = false;
                if !clear_first && an.target_len > 0 {
                    for i in w.anims.len {
                        if eq_name32_pair(w.anims[i].target, w.anims[i].target_len, an.target, an.target_len) && w.anims[i].kind == an.kind {
                            w.anims[i] = an; rep_an = true; break;
                        }
                    }
                }
                if !rep_an { w.anims.push(an); }
            }
        }
    }

    // 9. Declarative Godot Tweens (`tweens`: [{target, prop, to, duration, trans, ease, delay, loops, ping_pong, parallel}])
    let twk = find_prop(src, r0, r1, "tweens");
    if twk >= 0 {
        let a0, a1 = match_bracket(src, twk, r1, '[', ']');
        if a0 >= 0 {
            var scan = a0 + 1;
            while scan < a1 && w.tweens.len < MAX_ANIMS {
                let o0, o1 = next_array_obj(src, scan, a1);
                if o0 < 0 { break; }
                var tw = TweenSpec { .. };
                let tk3 = find_prop(src, o0, o1, "target");
                if tk3 >= 0 && read_str_val(src, tk3, o1, sbuf) { tw.target_len = copy_name32(sbuf, tw.target); }
                let pk3 = find_prop(src, o0, o1, "prop");
                if pk3 >= 0 && read_str_val(src, pk3, o1, sbuf) { tw.prop = tween::prop_from_name(sbuf); }
                tw.to_val    = prop_vec3(src, o0, o1, "to", tw.to_val);
                tw.duration  = max(0.01, prop_f32(src, o0, o1, "duration", 1.0));
                tw.delay     = max(0.0, prop_f32(src, o0, o1, "delay", 0.0));
                let trk = find_prop(src, o0, o1, "trans");
                if trk >= 0 && read_str_val(src, trk, o1, sbuf) { tw.trans = tween::trans_from_name(sbuf); }
                let eak = find_prop(src, o0, o1, "ease");
                if eak >= 0 && read_str_val(src, eak, o1, sbuf) { tw.ease = tween::ease_from_name(sbuf); }
                tw.loops     = round(prop_f32(src, o0, o1, "loops", 1.0)) as i32;
                tw.ping_pong = prop_bool(src, o0, o1, "ping_pong", false);
                tw.parallel  = prop_bool(src, o0, o1, "parallel", true);
                w.tweens.push(tw);
            }
        }
    }

    // Wave 14 Z1: Optional Declarative IR v2 Blocks (time_of_day, post_volumes, abilities, quests, recipes, squads)
    let todk = find_prop(src, r0, r1, "time_of_day");
    if todk >= 0 {
        let t0, t1 = match_bracket(src, todk, r1, '{', '}');
        if t0 >= 0 {
            w.time_of_day.enabled = prop_bool(src, t0, t1, "enabled", true);
            w.time_of_day.time_sec = round(prop_f32(src, t0, t1, "time_sec", 43200.0)) as i64;
            w.time_of_day.latitude_deg = round(prop_f32(src, t0, t1, "latitude_deg", 38.0)) as i64;
            w.time_of_day.cloud_cover = prop_f32(src, t0, t1, "cloud_cover", 0.35);
            w.time_of_day.cloud_shadow = prop_f32(src, t0, t1, "cloud_shadow", 0.0);
        }
    }
    let pvk = find_prop(src, r0, r1, "post_volumes");
    if pvk >= 0 {
        let a0, a1 = match_bracket(src, pvk, r1, '[', ']');
        if a0 >= 0 {
            var scan = a0 + 1;
            while scan < a1 && w.post_volumes.len < 16 {
                let o0, o1 = next_array_obj(src, scan, a1);
                if o0 < 0 { break; }
                var pv = PostVolumeSpec { .. };
                pv.enabled = prop_bool(src, o0, o1, "enabled", true);
                pv.unbound = prop_bool(src, o0, o1, "unbound", false);
                pv.priority = round(prop_f32(src, o0, o1, "priority", 0.0)) as i64;
                pv.box_min = prop_vec3(src, o0, o1, "box_min", pv.box_min);
                pv.box_max = prop_vec3(src, o0, o1, "box_max", pv.box_max);
                pv.blend_radius = prop_f32(src, o0, o1, "blend_radius", 2.0);
                pv.temperature = prop_f32(src, o0, o1, "temperature", 0.0);
                pv.tint = prop_f32(src, o0, o1, "tint", 0.0);
                pv.saturation = prop_f32(src, o0, o1, "saturation", 1.0);
                pv.contrast = prop_f32(src, o0, o1, "contrast", 1.0);
                pv.gain_rgb = prop_vec3(src, o0, o1, "gain_rgb", pv.gain_rgb);
                pv.lens_flare_boost = prop_f32(src, o0, o1, "lens_flare_boost", 0.0);
                w.post_volumes.push(pv);
            }
        }
    }
    let abk = find_prop(src, r0, r1, "abilities");
    if abk >= 0 {
        let a0, a1 = match_bracket(src, abk, r1, '[', ']');
        if a0 >= 0 {
            var scan = a0 + 1;
            while scan < a1 && w.abilities.len < 32 {
                let o0, o1 = next_array_obj(src, scan, a1);
                if o0 < 0 { break; }
                var ab = AbilityDefSpec { .. };
                ab.ability_id = round(prop_f32(src, o0, o1, "id", 1.0)) as i64;
                ab.cost_resource = round(prop_f32(src, o0, o1, "cost", 10.0)) as i64;
                ab.cooldown_ms = round(prop_f32(src, o0, o1, "cooldown_ms", 1000.0)) as i64;
                ab.duration_ms = round(prop_f32(src, o0, o1, "duration_ms", 1000.0)) as i64;
                ab.period_ms = round(prop_f32(src, o0, o1, "period_ms", 500.0)) as i64;
                ab.hp_delta = round(prop_f32(src, o0, o1, "hp_delta", -10.0)) as i64;
                w.abilities.push(ab);
            }
        }
    }
    let qk = find_prop(src, r0, r1, "quests");
    if qk >= 0 {
        let a0, a1 = match_bracket(src, qk, r1, '[', ']');
        if a0 >= 0 {
            var scan = a0 + 1;
            while scan < a1 && w.quests.len < 32 {
                let o0, o1 = next_array_obj(src, scan, a1);
                if o0 < 0 { break; }
                var q = QuestObjSpec { .. };
                q.obj_id = round(prop_f32(src, o0, o1, "id", 1.0)) as i64;
                q.prereq_idx = round(prop_f32(src, o0, o1, "prereq", -1.0)) as i64;
                q.target_count = round(prop_f32(src, o0, o1, "target", 1.0)) as i64;
                w.quests.push(q);
            }
        }
    }
    let rk = find_prop(src, r0, r1, "recipes");
    if rk >= 0 {
        let a0, a1 = match_bracket(src, rk, r1, '[', ']');
        if a0 >= 0 {
            var scan = a0 + 1;
            while scan < a1 && w.recipes.len < 32 {
                let o0, o1 = next_array_obj(src, scan, a1);
                if o0 < 0 { break; }
                var rc = CraftRecipeSpec { .. };
                rc.in_item[0] = round(prop_f32(src, o0, o1, "in0", 0.0)) as i64;
                rc.in_count[0] = round(prop_f32(src, o0, o1, "cnt0", 0.0)) as i64;
                rc.in_item[1] = round(prop_f32(src, o0, o1, "in1", 0.0)) as i64;
                rc.in_count[1] = round(prop_f32(src, o0, o1, "cnt1", 0.0)) as i64;
                rc.out_item = round(prop_f32(src, o0, o1, "out_item", 0.0)) as i64;
                rc.out_count = round(prop_f32(src, o0, o1, "out_count", 1.0)) as i64;
                rc.out_atk = round(prop_f32(src, o0, o1, "out_atk", 0.0)) as i64;
                rc.out_def = round(prop_f32(src, o0, o1, "out_def", 0.0)) as i64;
                w.recipes.push(rc);
            }
        }
    }
    let sqk = find_prop(src, r0, r1, "squads");
    if sqk >= 0 {
        let a0, a1 = match_bracket(src, sqk, r1, '[', ']');
        if a0 >= 0 {
            var scan = a0 + 1;
            while scan < a1 && w.squads.len < 8 {
                let o0, o1 = next_array_obj(src, scan, a1);
                if o0 < 0 { break; }
                var sq = SquadSpec { .. };
                sq.formation = round(prop_f32(src, o0, o1, "formation", 0.0)) as i64;
                sq.spacing_m = prop_f32(src, o0, o1, "spacing", 2.5);
                sq.member_count = round(prop_f32(src, o0, o1, "members", 4.0)) as i64;
                sq.origin = prop_vec3(src, o0, o1, "origin", sq.origin);
                w.squads.push(sq);
            }
        }
    }

    if w.cameras.len == 0 {
        var dc = CameraSpec { .. };
        dc.name_len = copy_name32("default", dc.name);
        w.cameras.push(dc);
    }
    w.valid = true;
    return true;
}

fn parse_world(src: const u8[:], w: World&) -> bool {
    return parse_world_impl(src, w, true);
}

fn apply_patch(src: const u8[:], w: World&) -> bool {
    return parse_world_impl(src, w, false);
}

// Godot PackedScene.instantiate(): merge a prefab `World` cleanly into `dst` under a unique prefix + root transform!
fn instantiate_prefab(src: const World&, dst: World&, prefix: const u8[:],
                      offset_pos: float3, offset_rot_deg: float3 = float3 { 0.0, 0.0, 0.0 },
                      scale_mul: f32 = 1.0) -> i64 {
    if !src.valid || prefix.len == 0 { return 0; }
    // Merge missing textures, materials, meshes without clobbering destination definitions
    for tx in src.textures {
        if dst.textures.len >= MAX_TEXTURES { break; }
        var dup = false;
        for d in dst.textures {
            if eq_name32_pair(d.name, d.name_len, tx.name, tx.name_len) { dup = true; break; }
        }
        if !dup { dst.textures.push(tx); }
    }
    for m in src.mats {
        if dst.mats.len >= MAX_MATS { break; }
        var dup = false;
        for d in dst.mats {
            if eq_name32_pair(d.name, d.name_len, m.name, m.name_len) { dup = true; break; }
        }
        if !dup { dst.mats.push(m); }
    }
    for ms in src.meshes {
        if dst.meshes.len >= MAX_MESHES { break; }
        var dup = false;
        for d in dst.meshes {
            if eq_name32_pair(d.name, d.name_len, ms.name, ms.name_len) { dup = true; break; }
        }
        if !dup { dst.meshes.push(ms); }
    }
    var added: i64 = 0;
    let sc = max(0.05, scale_mul);
    let q_off = euler_deg_to_quat(offset_rot_deg);
    for i in src.nodes.len {
        if dst.nodes.len >= MAX_NODES { break; }
        var nd = src.nodes[i];
        // Skip ground/road planes when instancing a prop/actor prefab into another world
        var is_ground = false;
        for ms in src.meshes {
            if eq_name32_pair(ms.name, ms.name_len, nd.mesh, nd.mesh_len) && (ms.kind == MESH_PLANE || ms.kind == MESH_ROAD) {
                is_ground = true; break;
            }
        }
        if is_ground { continue; }
        var id_buf: u8[>..] = [];
        format(id_buf, prefix, "_", if nd.id_len > 0 { nd.id[..nd.id_len] } else { "n" });
        if nd.id_len == 0 { format(id_buf, i); }
        nd.id_len = copy_name32(id_buf, nd.id);
        if nd.parent_len > 0 {
            var p_buf: u8[>..] = [];
            format(p_buf, prefix, "_", nd.parent[..nd.parent_len]);
            nd.parent_len = copy_name32(p_buf, nd.parent);
        } else {
            let rp = quat_rotate(q_off, nd.pos * float3 { sc, sc, sc });
            nd.pos = offset_pos + rp;
            nd.rot_deg = nd.rot_deg + offset_rot_deg;
            nd.scale = nd.scale * float3 { sc, sc, sc };
        }
        dst.nodes.push(nd);
        added += 1;
    }
    return added;
}

// Evaluate matching sculpted plane height for scatter grounding.
fn sample_hill_y(x: f32, z: f32, amp: f32, freq: f32) -> f32 {
    if amp <= 0.001 { return 0.0; }
    let road_cx = sin(z * 0.045) * 4.5;
    let road_d = abs(x - road_cx);
    let flat_mask = clamp((road_d - 4.2) / 5.5, 0.0, 1.0);
    let sm = flat_mask * flat_mask * (3.0 - 2.0 * flat_mask);
    let h1 = sin(x * freq + 0.4) * cos(z * freq * 0.85 - 0.3) * amp;
    let h2 = sin((x * 0.7 - z * 0.6) * freq * 2.1) * amp * 0.35;
    let bank = clamp((road_d - 5.2) * 0.14, 0.0, 6.5) * (0.45 + 0.55 * sin(z * 0.07 + x * 0.05));
    return sm * (h1 + h2 + bank);
}

fn next_rand01(s: u32&) -> f32 {
    s = s * 1664525 + 1013904223;
    return ((s >> 8) & 16777215) as f32 / 16777216.0;
}

// Deterministically expand all procedural scatter blocks into concrete world nodes.
fn expand_scatters(w: World&) -> i64 {
    var added: i64 = 0;
    for sc in w.scatters {
        var seed = sc.seed ^ 2654435761;
        var placed: i64 = 0;
        var tries: i64 = 0;
        let max_tries = sc.count * 6;
        while placed < sc.count && tries < max_tries && w.nodes.len < MAX_NODES {
            tries += 1;
            var rx = sc.area_min.x + next_rand01(seed) * (sc.area_max.x - sc.area_min.x);
            let rz = sc.area_min.y + next_rand01(seed) * (sc.area_max.y - sc.area_min.y);
            if sc.verge_max_w > sc.avoid_road_w + 0.1 {
                // Dedicated roadside verge band: packs ferns, grass & rocks densely along BOTH winding road shoulders!
                let road_cx = sin(rz * 0.045) * 4.5;
                let side: f32 = if next_rand01(seed) < 0.5 { -1.0 } else { 1.0 };
                let dist_w = sc.avoid_road_w + next_rand01(seed) * (sc.verge_max_w - sc.avoid_road_w);
                rx = road_cx + side * dist_w;
            } else if sc.avoid_road_w > 0.0 {
                let road_cx = sin(rz * 0.045) * 4.5;
                if abs(rx - road_cx) < sc.avoid_road_w { continue; }
            }
            if sc.avoid_center_r > 0.0 && (rx * rx + rz * rz) < sc.avoid_center_r * sc.avoid_center_r {
                continue;
            }
            let sy = sc.scale_min + next_rand01(seed) * (sc.scale_max - sc.scale_min);
            let s_xz = sy * (0.88 + next_rand01(seed) * 0.24);
            let yaw = next_rand01(seed) * 360.0;
            let wy = sample_hill_y(rx, rz, sc.hill_amp, sc.hill_freq) + sc.y_offset;
            var nd = NodeSpec {
                mesh: sc.mesh, mesh_len: sc.mesh_len,
                material: sc.material, mat_len: sc.mat_len,
                pos: float3 { rx, wy, rz },
                rot_deg: float3 { 0.0, yaw, 0.0 },
                scale: float3 { s_xz, sy, s_xz },
                tint: sc.tint,
                physics: PHYS_NONE,
                cast_shadow: true,
                ..
            };
            w.nodes.push(nd);
            placed += 1;
            added += 1;
        }
    }
    return added;
}

// Convert Euler XYZ degrees (pitch, yaw, roll) into a normalized quaternion (x, y, z, w).
fn euler_deg_to_quat(deg: float3) -> float4 {
    let rad: f32 = 0.0174532925;
    let hx = deg.x * rad * 0.5;
    let hy = deg.y * rad * 0.5;
    let hz = deg.z * rad * 0.5;
    let cx = cos(hx); let sx = sin(hx);
    let cy = cos(hy); let sy = sin(hy);
    let cz = cos(hz); let sz = sin(hz);
    // Y * X * Z intrinsic yaw-pitch-roll order
    let qx = cy * sx * cz + sy * cx * sz;
    let qy = sy * cx * cz - cy * sx * sz;
    let qz = cy * cx * sz - sy * sx * cz;
    let qw = cy * cx * cz + sy * sx * sz;
    let l = sqrt(qx * qx + qy * qy + qz * qz + qw * qw);
    if l > 0.0001 { return float4 { qx / l, qy / l, qz / l, qw / l }; }
    return float4 { 0.0, 0.0, 0.0, 1.0 };
}

fn quat_mul(a: float4, b: float4) -> float4 {
    return float4 {
        a.w * b.x + a.x * b.w + a.y * b.z - a.z * b.y,
        a.w * b.y - a.x * b.z + a.y * b.w + a.z * b.x,
        a.w * b.z + a.x * b.y - a.y * b.x + a.z * b.w,
        a.w * b.w - a.x * b.x - a.y * b.y - a.z * b.z,
    };
}

fn quat_rotate(q: float4, v: float3) -> float3 {
    let qv = float3 { q.x, q.y, q.z };
    let t = cross(qv, v) * float3 { 2.0, 2.0, 2.0 };
    return v + t * float3 { q.w, q.w, q.w } + cross(qv, t);
}

// Resolve hierarchical parent->child transforms (up to depth 8) so LLMs author children in clean local space!
fn node_world_transform(w: const World&, idx: i64) -> float3, float4, float3 {
    let nd = w.nodes[idx];
    var pos = nd.pos;
    var rot = euler_deg_to_quat(nd.rot_deg);
    var scl = nd.scale;
    var cur_par = nd.parent;
    var cur_len = nd.parent_len;
    for _depth in 8 {
        if cur_len <= 0 { break; }
        var p_idx: i64 = -1;
        for i in w.nodes.len {
            if w.nodes[i].id_len > 0 && eq_name32_pair(w.nodes[i].id, w.nodes[i].id_len, cur_par, cur_len) {
                p_idx = i;
                break;
            }
        }
        if p_idx < 0 || p_idx == idx { break; }
        let pn = w.nodes[p_idx];
        let pq = euler_deg_to_quat(pn.rot_deg);
        pos = pn.pos + quat_rotate(pq, pos * pn.scale);
        rot = quat_mul(pq, rot);
        scl = scl * pn.scale;
        cur_par = pn.parent;
        cur_len = pn.parent_len;
    }
    return pos, rot, scl;
}

// Evaluate exact surface height at world (x, z) from active plane/road nodes (grounds LLM props cleanly!).
fn query_ground_y(w: const World&, x: f32, z: f32) -> f32 {
    var best_y: f32 = 0.0;
    var found = false;
    for ni in w.nodes.len {
        let nd = w.nodes[ni];
        var mi: i64 = -1;
        for j in w.meshes.len {
            if eq_name32_pair(w.meshes[j].name, w.meshes[j].name_len, nd.mesh, nd.mesh_len) {
                mi = j; break;
            }
        }
        if mi < 0 { continue; }
        let ms = w.meshes[mi];
        if ms.kind == MESH_PLANE {
            let h_freq = if ms.p2 > 0.001 { ms.p2 } else { 0.06 };
            let gy = nd.pos.y + sample_hill_y(x - nd.pos.x, z - nd.pos.z, ms.p0, h_freq);
            if !found || gy > best_y { best_y = gy; found = true; }
        } else if ms.kind == MESH_ROAD {
            let amp = if ms.p0 > 0.01 { ms.p0 } else { 4.5 };
            let freq = if ms.p2 > 0.001 { ms.p2 } else { 0.045 };
            let rcx = sin((z - nd.pos.z) * freq) * amp + nd.pos.x;
            let hw = max(1.0, ms.size.x);
            let d = abs(x - rcx);
            if d <= hw * 1.1 {
                let u = clamp(d / hw, 0.0, 1.0);
                let gy = nd.pos.y + (0.07 - 0.09 * u * u);
                if !found || gy > best_y { best_y = gy; found = true; }
            }
        }
    }
    return best_y;
}

fn preset_name(p: i32) -> const u8[:] {
    if p == ENV_STORM { return "storm"; }
    if p == ENV_DUSK { return "dusk"; }
    if p == ENV_WET_FOREST { return "wet_forest"; }
    if p == ENV_SUNNY_TOWN { return "sunny_town"; }
    if p == ENV_STUDIO { return "studio"; }
    return "golden";
}

fn tonemapper_name(t: i32) -> const u8[:] {
    if t == TONE_PBR_NEUTRAL { return "pbr_neutral"; }
    if t == TONE_ACES { return "aces"; }
    return "agx";
}

fn mesh_kind_name(k: i32) -> const u8[:] {
    if k == MESH_SPHERE { return "sphere"; }
    if k == MESH_CYLINDER { return "cylinder"; }
    if k == MESH_CAPSULE { return "capsule"; }
    if k == MESH_TORUS { return "torus"; }
    if k == MESH_ARCH { return "arch"; }
    if k == MESH_ROOF { return "roof"; }
    if k == MESH_TREE_TRUNK { return "tree_trunk"; }
    if k == MESH_FOLIAGE { return "foliage"; }
    if k == MESH_ROCK { return "rock"; }
    if k == MESH_RALLY_CAR { return "rally_car"; }
    if k == MESH_ROAD { return "road"; }
    if k == MESH_PLANE { return "plane"; }
    if k == MESH_GLTF { return "gltf"; }
    if k == MESH_OBJ { return "obj"; }
    if k == MESH_PINE_CARDS { return "pine_cards"; }
    if k == MESH_OAK_CARDS { return "oak_cards"; }
    if k == MESH_FERN_CLUMP { return "fern_clump"; }
    if k == MESH_TIRE_TREAD { return "tire_tread"; }
    if k == MESH_SPOKE_RIM { return "spoke_rim"; }
    if k == MESH_CORNICE_HOUSE { return "cornice_house"; }
    if k == MESH_WIN_UNIT { return "win_unit"; }
    if k == MESH_TILE_ROOF { return "tile_roof"; }
    if k == MESH_DETAILED_ARCH { return "detailed_arch"; }
    if k == MESH_CLASSICAL_FOUNTAIN { return "classical_fountain"; }
    if k == MESH_WATER_ARCS { return "water_arcs"; }
    if k == MESH_CAFE_SET { return "cafe_set"; }
    if k == MESH_PLANTER { return "planter"; }
    if k == MESH_GUARDRAIL { return "guardrail"; }
    if k == MESH_CAR_INTERIOR { return "car_interior"; }
    if k == MESH_RALLY_SIGN { return "rally_sign"; }
    if k == MESH_GRASS_TUFT { return "grass_tuft"; }
    if k == MESH_FALLEN_LOG { return "fallen_log"; }
    if k == MESH_CRITTER { return "critter"; }
    if k == MESH_BALCONY { return "balcony"; }
    if k == MESH_SHOPFRONT { return "shopfront"; }
    if k == MESH_STREET_LAMP { return "street_lamp"; }
    if k == MESH_BENCH { return "bench"; }
    if k == MESH_FLOWER_BOX { return "flower_box"; }
    if k == MESH_PRODUCE_CRATE { return "produce_crate"; }
    if k == MESH_PARASOL { return "parasol"; }
    if k == MESH_LATHE { return "lathe"; }
    if k == MESH_SIGN_BOARD { return "sign_board"; }
    if k == MESH_CURVED_GLASS { return "curved_glass"; }
    if k == MESH_SIDE_GLASS { return "side_glass"; }
    if k == MESH_PIPE { return "pipe"; }
    return "bevel_box";
}

fn proc_name_from_id(pid: f32) -> const u8[:] {
    let i = round(pid) as i64;
    if i == 0 { return "concrete"; }
    if i == 1 { return "brick"; }
    if i == 2 { return "steel"; }
    if i == 3 { return "wood"; }
    if i == 4 { return "barrel"; }
    if i == 5 { return "armor"; }
    if i == 6 { return "tire"; }
    if i == 7 { return "glass"; }
    if i == 8 { return "fabric"; }
    if i == 9 { return "foliage"; }
    if i == 10 { return "walnut"; }
    if i == 11 { return "corrugated"; }
    if i == 12 { return "rock"; }
    if i == 14 { return "terrain"; }
    if i == 16 { return "asphalt_wet"; }
    if i == 17 { return "car_paint"; }
    if i == 18 { return "stucco"; }
    if i == 19 { return "roof_tile"; }
    if i == 20 { return "cobblestone"; }
    if i == 21 { return "bark"; }
    if i == 22 { return "forest_floor"; }
    if i == 23 { return "water"; }
    if i == 24 { return "painted_wood"; }
    if i == 25 { return "limestone"; }
    if i == 26 { return "marble"; }
    if i == 27 { return "fur"; }
    if i == 28 { return "warm_window"; }
    if i == 29 { return "chrome"; }
    if i == 30 { return "optic"; }
    if i == 32 { return "pine_cards"; }
    if i == 33 { return "oak_cards"; }
    if i == 34 { return "fern_cards"; }
    return "clean_pbr";
}

fn fmt_f3(out: u8[>..]&, val: f32) {
    let v = if val == val { clamp(val, -99999.0, 99999.0) } else { 0.0 };
    let sc = round(v * 1000.0) as i64;
    if sc < 0 { out.push('-'); }
    let a = if sc < 0 { -sc } else { sc };
    format(out, a / 1000, ".");
    let f = a % 1000;
    if f < 100 { out.push('0'); }
    if f < 10 { out.push('0'); }
    format(out, f);
}

fn fmt_v3(out: u8[>..]&, v: float3) {
    out.push('['); fmt_f3(out, v.x); out.push(','); fmt_f3(out, v.y); out.push(','); fmt_f3(out, v.z); out.push(']');
}

// Geometry needs round-trippable floats, including sub-millimetre offsets.
// The fixed three-decimal formatter is for compact inspection results.
fn write_vec3(out: u8[>..]&, v: float3) {
    format(out, "[", v.x, ",", v.y, ",", v.z, "]");
}

fn write_color(out: u8[>..]&, c: u8[4]) {
    // Avoid ambiguity with normalized [0..1] colors in prop_tint.
    if c[0] <= 1 && c[1] <= 1 && c[2] <= 1 && c[3] <= 1 {
        format(out, "[", c[0] / 255.0, ",", c[1] / 255.0, ",", c[2] / 255.0, ",", c[3] / 255.0, "]");
    } else {
        format(out, "[", c[0], ",", c[1], ",", c[2], ",", c[3], "]");
    }
}

// Export live patched `World` cleanly back to portable `.kxworld` JSON!
fn serialize_world_json(w: const World&, out: u8[>..]&) {
    out.clear();
    out.append("{\n  \"title\": \"");
    out.append(w.title[..w.title_len]);
    out.append("\",\n  \"environment\": {\n    \"preset\": \"");
    out.append(preset_name(w.env.preset));
    out.append("\", \"tonemapper\": \"");
    out.append(tonemapper_name(w.env.tonemapper));
    out.append("\", \"sun_elevation\": "); fmt_f3(out, w.env.sun_elevation);
    out.append(", \"sun_azimuth\": "); fmt_f3(out, w.env.sun_azimuth);
    out.append(", \"sun_intensity\": "); fmt_f3(out, w.env.sun_intensity);
    out.append(", \"cloud_coverage\": "); fmt_f3(out, w.env.cloud_coverage);
    out.append(", \"fog_density\": "); fmt_f3(out, w.env.fog_density);
    out.append(", \"fog_height\": "); fmt_f3(out, w.env.fog_height);
    out.append(", \"volumetric_strength\": "); fmt_f3(out, w.env.volumetric_str);
    out.append(", \"wetness\": "); fmt_f3(out, w.env.wetness);
    out.append(", \"wind\": "); fmt_f3(out, w.env.wind);
    out.append(", \"exposure_ev\": "); fmt_f3(out, w.env.exposure_ev);
    out.append(", \"gi_strength\": "); fmt_f3(out, w.env.gi_strength);
    out.append(", \"ssr_strength\": "); fmt_f3(out, w.env.ssr_strength);
    out.append(", \"bloom_strength\": "); fmt_f3(out, w.env.bloom_strength);
    out.append(", \"ambient_tint\": "); write_vec3(out, w.env.ambient_tint);
    out.append(", \"probe_pos\": "); write_vec3(out, w.env.probe_pos);
    out.append(", \"probe_exclude_r\": "); fmt_f3(out, w.env.probe_exclude_r);
    format(out, ", \"use_scene_probe\": ", if w.env.use_scene_probe { "true" } else { "false" });
    format(out, ", \"use_terrain\": ", if w.env.use_terrain { "true" } else { "false" }, "\n  },\n  \"cameras\": [\n");
    for i in w.cameras.len {
        let c = w.cameras[i];
        if i > 0 { out.append(",\n"); }
        out.append("    {\"name\":\""); out.append(c.name[..c.name_len]);
        out.append("\",\"pos\":"); write_vec3(out, c.pos);
        out.append(",\"target\":"); write_vec3(out, c.target);
        out.append(",\"fov\":"); fmt_f3(out, c.fov_deg);
        out.append(",\"focal_dist\":"); fmt_f3(out, c.focal_dist);
        out.append(",\"f_stop\":"); fmt_f3(out, c.f_stop);
        format(out, ",\"dof\":", if c.dof_enabled { "true" } else { "false" }, "}");
    }
    out.append("\n  ],\n  \"textures\": [\n");
    for i in w.textures.len {
        let tx = w.textures[i];
        if i > 0 { out.append(",\n"); }
        out.append("    {\"name\":\""); out.append(tx.name[..tx.name_len]);
        out.append("\",\"preset\":\""); out.append(tx.preset[..tx.preset_len]);
        out.append("\",\"title\":\""); out.append(tx.title[..tx.title_len]);
        out.append("\",\"subtitle\":\""); out.append(tx.subtitle[..tx.sub_len]);
        out.append("\",\"bg_color\":"); write_color(out, tx.bg_color);
        out.append(",\"accent\":"); write_color(out, tx.accent);
        out.append(",\"text_color\":"); write_color(out, tx.text_color);
        out.append(",\"weathering\":");
        fmt_f3(out, tx.weathering);
        format(out, ",\"seed\":", tx.seed, "}");
    }
    out.append("\n  ],\n  \"materials\": [\n");
    for i in w.mats.len {
        let m = w.mats[i];
        if i > 0 { out.append(",\n"); }
        out.append("    {\"name\":\""); out.append(m.name[..m.name_len]);
        out.append("\",\"base_color\":"); write_vec3(out, m.base_color);
        out.append(",\"roughness\":"); fmt_f3(out, m.roughness);
        out.append(",\"metallic\":"); fmt_f3(out, m.metallic);
        out.append(",\"clearcoat\":"); fmt_f3(out, m.clearcoat);
        out.append(",\"clearcoat_roughness\":"); fmt_f3(out, m.clearcoat_roughness);
        out.append(",\"sss\":"); fmt_f3(out, m.sss);
        out.append(",\"sheen\":"); fmt_f3(out, m.sheen);
        out.append(",\"bump\":"); fmt_f3(out, m.bump);
        out.append(",\"emissive\":"); write_vec3(out, m.emissive);
        out.append(",\"transmission\":"); fmt_f3(out, m.transmission);
        out.append(",\"ior\":"); fmt_f3(out, m.ior);
        out.append(",\"procedural\":\""); out.append(proc_name_from_id(m.proc_id)); out.append("\"");
        if m.albedo_tex_len > 0 { out.append(",\"albedo_tex\":\""); out.append(m.albedo_tex[..m.albedo_tex_len]); out.append("\""); }
        out.push('}');
    }
    out.append("\n  ],\n  \"meshes\": [\n");
    for i in w.meshes.len {
        let ms = w.meshes[i];
        if i > 0 { out.append(",\n"); }
        out.append("    {\"name\":\""); out.append(ms.name[..ms.name_len]);
        out.append("\",\"kind\":\""); out.append(mesh_kind_name(ms.kind));
        if ms.path_len > 0 { out.append("\",\"path\":\""); out.append(ms.path[..ms.path_len]); }
        out.append("\",\"size\":"); write_vec3(out, ms.size);
        out.append(",\"p0\":"); fmt_f3(out, ms.p0);
        out.append(",\"p1\":"); fmt_f3(out, ms.p1);
        out.append(",\"p2\":"); fmt_f3(out, ms.p2);
        format(out, ",\"seed\":", ms.seed, ",\"subdivide\":", ms.subdivide, ",\"crease_deg\":");
        fmt_f3(out, ms.crease_deg);
        out.push('}');
    }
    out.append("\n  ],\n  \"nodes\": [\n");
    var n_written: i64 = 0;
    for i in w.nodes.len {
        let nd = w.nodes[i];
        // Skip unnamed auto-expanded scatter clones when scatters array preserves their generator spec!
        if nd.id_len == 0 && w.scatters.len > 0 { continue; }
        if n_written > 0 { out.append(",\n"); }
        out.append("    {");
        if nd.id_len > 0 { out.append("\"id\":\""); out.append(nd.id[..nd.id_len]); out.append("\","); }
        if nd.parent_len > 0 { out.append("\"parent\":\""); out.append(nd.parent[..nd.parent_len]); out.append("\","); }
        out.append("\"mesh\":\""); out.append(nd.mesh[..nd.mesh_len]);
        out.append("\",\"material\":\""); out.append(nd.material[..nd.mat_len]);
        out.append("\",\"pos\":"); write_vec3(out, nd.pos);
        out.append(",\"rot\":"); write_vec3(out, nd.rot_deg);
        out.append(",\"scale\":"); write_vec3(out, nd.scale);
        out.append(",\"tint\":"); write_color(out, nd.tint);
        if nd.physics == PHYS_STATIC { out.append(",\"physics\":\"static\""); }
        else if nd.physics == PHYS_DYNAMIC { out.append(",\"physics\":\"dynamic\""); }
        else if nd.physics == PHYS_DESTRUCTIBLE { out.append(",\"physics\":\"destructible\""); }
        else { out.append(",\"physics\":\"none\""); }
        if nd.mass != 1.0 { format(out, ",\"mass\":", nd.mass); }
        if !nd.cast_shadow { out.append(",\"cast_shadow\":false"); }
        if nd.group_len > 0 { out.append(",\"group\":\""); out.append(nd.group[..nd.group_len]); out.push('"'); }
        if nd.process_mode == scene_tree::PROCESS_PAUSABLE { out.append(",\"process_mode\":\"pausable\""); }
        else if nd.process_mode == scene_tree::PROCESS_WHEN_PAUSED { out.append(",\"process_mode\":\"when_paused\""); }
        else if nd.process_mode == scene_tree::PROCESS_ALWAYS { out.append(",\"process_mode\":\"always\""); }
        else if nd.process_mode == scene_tree::PROCESS_DISABLED { out.append(",\"process_mode\":\"disabled\""); }
        if nd.area_radius > 0.01 { out.append(",\"area_radius\":"); fmt_f3(out, nd.area_radius); }
        if nd.vis_begin > 0.01 { out.append(",\"vis_begin\":"); fmt_f3(out, nd.vis_begin); }
        if nd.vis_end > 0.01 { out.append(",\"vis_end\":"); fmt_f3(out, nd.vis_end); }
        out.push('}');
        n_written += 1;
    }
    out.append("\n  ],\n  \"scatters\": [\n");
    for i in w.scatters.len {
        let sc = w.scatters[i];
        if i > 0 { out.append(",\n"); }
        out.append("    {\"mesh\":\""); out.append(sc.mesh[..sc.mesh_len]);
        out.append("\",\"material\":\""); out.append(sc.material[..sc.mat_len]);
        format(out, "\",\"count\":", sc.count, ",\"seed\":", sc.seed, ",\"area_min\":[");
        fmt_f3(out, sc.area_min.x); out.push(','); fmt_f3(out, sc.area_min.y);
        out.append("],\"area_max\":["); fmt_f3(out, sc.area_max.x); out.push(','); fmt_f3(out, sc.area_max.y);
        out.append("],\"scale_min\":"); fmt_f3(out, sc.scale_min);
        out.append(",\"scale_max\":"); fmt_f3(out, sc.scale_max);
        out.append(",\"avoid_road_w\":"); fmt_f3(out, sc.avoid_road_w);
        out.append(",\"verge_max_w\":"); fmt_f3(out, sc.verge_max_w);
        out.append(",\"avoid_center_r\":"); fmt_f3(out, sc.avoid_center_r);
        out.append(",\"hill_amp\":"); fmt_f3(out, sc.hill_amp);
        out.append(",\"hill_freq\":"); fmt_f3(out, sc.hill_freq);
        out.append(",\"y_offset\":"); fmt_f3(out, sc.y_offset);
        out.append(",\"tint\":"); write_color(out, sc.tint);
        out.push('}');
    }
    out.append("\n  ],\n  \"lights\": [\n");
    for i in w.lights.len {
        let lt = w.lights[i];
        if i > 0 { out.append(",\n"); }
        out.append("    {\"kind\":\""); out.append(if lt.kind == 2 { "spot" } else { "point" });
        out.append("\",\"pos\":"); write_vec3(out, lt.pos);
        out.append(",\"dir\":"); write_vec3(out, lt.dir);
        out.append(",\"color\":"); write_vec3(out, lt.color);
        out.append(",\"intensity\":"); fmt_f3(out, lt.intensity);
        out.append(",\"range\":"); fmt_f3(out, lt.range);
        out.append(",\"cone_deg\":"); fmt_f3(out, lt.cone_deg);
        format(out, ",\"cast_shadow\":", if lt.cast_shadow { "true" } else { "false" }, "}");
    }
    out.append("\n  ],\n  \"animations\": [\n");
    for i in w.anims.len {
        let an = w.anims[i];
        if i > 0 { out.append(",\n"); }
        let kstr = if an.kind == ANIM_BOB { "bob" }
                   else if an.kind == ANIM_SWAY { "sway" }
                   else if an.kind == ANIM_ORBIT { "orbit" }
                   else if an.kind == ANIM_WAVE { "wave" }
                   else { "spin" };
        out.append("    {\"target\":\""); out.append(an.target[..an.target_len]);
        out.append("\",\"kind\":\""); out.append(kstr);
        out.append("\",\"axis\":"); write_vec3(out, an.axis);
        out.append(",\"amp\":"); fmt_f3(out, an.amp);
        out.append(",\"speed\":"); fmt_f3(out, an.speed);
        out.append(",\"phase\":"); fmt_f3(out, an.phase);
        out.push('}');
    }
    if w.tweens.len > 0 {
        out.append("\n  ],\n  \"tweens\": [\n");
        for i in w.tweens.len {
            let tw = w.tweens[i];
            if i > 0 { out.append(",\n"); }
            let pstr = if tw.prop == tween::PROP_ROT { "rot" }
                       else if tw.prop == tween::PROP_SCALE { "scale" }
                       else { "pos" };
            out.append("    {\"target\":\""); out.append(tw.target[..tw.target_len]);
            out.append("\",\"prop\":\""); out.append(pstr);
            out.append("\",\"to\":"); write_vec3(out, tw.to_val);
            out.append(",\"duration\":"); fmt_f3(out, tw.duration);
            out.append(",\"delay\":"); fmt_f3(out, tw.delay);
            format(out, ",\"loops\":", tw.loops, ",\"ping_pong\":", if tw.ping_pong { "true" } else { "false" },
                   ",\"parallel\":", if tw.parallel { "true" } else { "false" }, "}");
        }
    }
    if w.time_of_day.enabled {
        out.append("\n  ],\n  \"time_of_day\": {");
        format(out, "\"enabled\":true,\"time_sec\":", w.time_of_day.time_sec,
               ",\"latitude_deg\":", w.time_of_day.latitude_deg, ",\"cloud_cover\":");
        fmt_f3(out, w.time_of_day.cloud_cover);
        out.append(",\"cloud_shadow\":"); fmt_f3(out, w.time_of_day.cloud_shadow);
        out.append("},\n  \"_v2_tail\": [");
    }
    if w.post_volumes.len > 0 {
        out.append("\n  ],\n  \"post_volumes\": [\n");
        for i in w.post_volumes.len {
            let p = w.post_volumes[i];
            if i > 0 { out.append(",\n"); }
            format(out, "    {\"enabled\":", if p.enabled { "true" } else { "false" },
                   ",\"unbound\":", if p.unbound { "true" } else { "false" },
                   ",\"priority\":", p.priority, ",\"temperature\":");
            fmt_f3(out, p.temperature); out.append(",\"tint\":"); fmt_f3(out, p.tint);
            out.append(",\"saturation\":"); fmt_f3(out, p.saturation);
            out.append(",\"contrast\":"); fmt_f3(out, p.contrast);
            out.append(",\"box_min\":"); write_vec3(out, p.box_min);
            out.append(",\"box_max\":"); write_vec3(out, p.box_max);
            out.append(",\"gain_rgb\":"); write_vec3(out, p.gain_rgb);
            out.push('}');
        }
    }
    if w.abilities.len > 0 {
        out.append("\n  ],\n  \"abilities\": [\n");
        for i in w.abilities.len {
            let a = w.abilities[i];
            if i > 0 { out.append(",\n"); }
            format(out, "    {\"id\":", a.ability_id, ",\"cost\":", a.cost_resource,
                   ",\"cooldown_ms\":", a.cooldown_ms, ",\"duration_ms\":", a.duration_ms,
                   ",\"period_ms\":", a.period_ms, ",\"hp_delta\":", a.hp_delta, "}");
        }
    }
    if w.quests.len > 0 {
        out.append("\n  ],\n  \"quests\": [\n");
        for i in w.quests.len {
            let q = w.quests[i];
            if i > 0 { out.append(",\n"); }
            format(out, "    {\"id\":", q.obj_id, ",\"prereq\":", q.prereq_idx, ",\"target\":", q.target_count, "}");
        }
    }
    if w.recipes.len > 0 {
        out.append("\n  ],\n  \"recipes\": [\n");
        for i in w.recipes.len {
            let r = w.recipes[i];
            if i > 0 { out.append(",\n"); }
            format(out, "    {\"in0\":", r.in_item[0], ",\"cnt0\":", r.in_count[0],
                   ",\"in1\":", r.in_item[1], ",\"cnt1\":", r.in_count[1],
                   ",\"out_item\":", r.out_item, ",\"out_count\":", r.out_count,
                   ",\"out_atk\":", r.out_atk, ",\"out_def\":", r.out_def, "}");
        }
    }
    if w.squads.len > 0 {
        out.append("\n  ],\n  \"squads\": [\n");
        for i in w.squads.len {
            let sq = w.squads[i];
            if i > 0 { out.append(",\n"); }
            format(out, "    {\"formation\":", sq.formation, ",\"members\":", sq.member_count, ",\"spacing\":");
            fmt_f3(out, sq.spacing_m); out.append(",\"origin\":"); write_vec3(out, sq.origin);
            out.push('}');
        }
    }
    out.append("\n  ]\n}\n");
}

// Q6: Deterministic `.kxworld` Incremental Node Patch Serializer (Editor Save-Back -> Re-Loadable JSON!)
fn serialize_nodes_patch(w: const World&, out: u8[>..]&) -> i64 {
    out.clear();
    out.append("{\"nodes\":[");
    var written: i64 = 0;
    for i in w.nodes.len {
        let nd = w.nodes[i];
        if nd.id_len <= 0 { continue; }
        if written > 0 { out.push(','); }
        out.append("{\"id\":\""); out.append(nd.id[..nd.id_len]);
        out.append("\",\"pos\":"); write_vec3(out, nd.pos);
        out.append(",\"rot\":"); write_vec3(out, nd.rot_deg);
        out.append(",\"scale\":"); write_vec3(out, nd.scale);
        if nd.data_layer_len > 0 {
            out.append(",\"data_layer\":\""); out.append(nd.data_layer[..nd.data_layer_len]); out.push('"');
        }
        out.push('}');
        written += 1;
    }
    out.append("]}");
    return written;
}
