// Pure-K Data-Driven OpenPBR / Principled Material Registry + Hot-Reload `.kmat` Codec (KRun-safe).
// Supports 256 GPU material records (std430, 96 bytes = 6 x float4 each) covering:
//   - Base Albedo, Metallic, Roughness, Bump/POM relief, Triplanar Scale, Wear
//   - Clearcoat (automotive paint, wet rain-slicked asphalt, lacquered surfaces)
//   - Subsurface Scattering (SSS foliage, skin, stylized characters)
//   - Sheen (Charlie retro-reflective cloth, velvet, moss, fur)
//   - HDR Emissive, Transmission & IOR (refractive glass / clear water)
//   - Texture Array Slots (Albedo sRGB, Tangent Normal, ORM) + 32 Procedural Generators
namespace materials;

import std;
import vec;
import math;

let MAX_MATERIALS: i64 = 256;

// Built-in procedural surface shader IDs (stored in sss_emissive.w).
let PROC_CONCRETE:     f32 = 0.0;
let PROC_BRICK:        f32 = 1.0;
let PROC_STEEL:        f32 = 2.0;
let PROC_WOOD:         f32 = 3.0;
let PROC_EXPLOSIVE:    f32 = 4.0;
let PROC_ARMOR:        f32 = 5.0;
let PROC_TIRE:         f32 = 6.0;
let PROC_GLASS:        f32 = 7.0;
let PROC_FABRIC:       f32 = 8.0;
let PROC_FOLIAGE:      f32 = 9.0;
let PROC_GUNWOOD:      f32 = 10.0;
let PROC_CORRUGATED:   f32 = 11.0;
let PROC_ROCK:         f32 = 12.0;
let PROC_TERRAIN:      f32 = 14.0;
let PROC_ASPHALT_WET:  f32 = 16.0;
let PROC_CAR_PAINT:    f32 = 17.0;
let PROC_STUCCO:       f32 = 18.0;
let PROC_ROOF_TILE:    f32 = 19.0;
let PROC_COBBLESTONE:  f32 = 20.0;
let PROC_BARK:         f32 = 21.0;
let PROC_FOREST_FLOOR: f32 = 22.0;
let PROC_WATER:        f32 = 23.0;
let PROC_PAINTED_WOOD: f32 = 24.0;
let PROC_LIMESTONE:    f32 = 25.0;
let PROC_MARBLE:       f32 = 26.0;
let PROC_FUR_SHEEN:    f32 = 27.0;
let PROC_WARM_WINDOW:  f32 = 28.0;
let PROC_CHROME:       f32 = 29.0;
let PROC_OPTIC:        f32 = 30.0;
let PROC_CLEAN_PBR:    f32 = 31.0;
let PROC_PINE_CARDS:   f32 = 32.0;
let PROC_OAK_CARDS:    f32 = 33.0;
let PROC_FERN_CARDS:   f32 = 34.0;

// 96-byte std430 GPU Principled BSDF material record (6 x float4).
struct MaterialGpu {
    albedo_rough:   float4 = float4 { 1.0, 1.0, 1.0, 0.78 },  // rgb: tint/base_color, w: roughness
    metal_bump:     float4 = float4 { 0.0, 0.05, 1.0, 0.25 }, // x: metallic, y: bump_scale, zw: UV scale/wear, except Breach 0..12 (reference roughness/metal)
    sss_emissive:   float4 = float4 { 0.0, 1.0, 0.8, 31.0 },  // x: sss_strength, y: emissive_scale, z: wet_bias, w: proc_id
    coat_sheen:     float4 = float4 { 0.0, 0.08, 0.0, 0.5 },  // x: clearcoat, y: clearcoat_rough, z: sheen, w: sheen_rough
    emissive_trans: float4 = float4 { 0.0, 0.0, 0.0, 0.0 },   // rgb: HDR emissive radiance, w: transmission (0..1)
    tex_params:     float4 = float4 { -1.0, -1.0, -1.0, 1.5 },// x: albedo_layer, y: normal_layer, z: orm_layer, w: ior
}

root struct Library {
    entries: MaterialGpu[256] = [MaterialGpu { .. }; 256],
    count:   i64              = 32,
    version: i64              = 1,
}

fn make_principled(albedo: float3, rough: f32, metal: f32, bump: f32, proc_id: f32,
                   coat: f32 = 0.0, coat_r: f32 = 0.06, sss: f32 = 0.0, sheen: f32 = 0.0,
                   emissive: float3 = float3 { 0.0, 0.0, 0.0 }, trans: f32 = 0.0, ior: f32 = 1.5) -> MaterialGpu {
    return MaterialGpu {
        albedo_rough:   float4 { albedo.x, albedo.y, albedo.z, clamp(rough, 0.03, 1.0) },
        metal_bump:     float4 { clamp(metal, 0.0, 1.0), clamp(bump, 0.0, 0.30), 1.0, 0.25 },
        sss_emissive:   float4 { clamp(sss, 0.0, 1.5), 1.0, 0.85, proc_id },
        coat_sheen:     float4 { clamp(coat, 0.0, 1.0), clamp(coat_r, 0.02, 0.8), clamp(sheen, 0.0, 1.0), 0.45 },
        emissive_trans: float4 { emissive.x, emissive.y, emissive.z, clamp(trans, 0.0, 1.0) },
        tex_params:     float4 { -1.0, -1.0, -1.0, clamp(ior, 1.0, 2.5) },
    };
}

fn init_defaults(lib: Library&) {
    // 0..15: Backwards-compatible Frostbite/Breach material indices
    lib.entries[0]  = make_principled(float3 { 1.0, 1.0, 1.0 }, 0.84, 0.04, 0.062, PROC_CONCRETE);
    lib.entries[1]  = make_principled(float3 { 1.0, 1.0, 1.0 }, 0.80, 0.02, 0.088, PROC_BRICK);
    lib.entries[2]  = make_principled(float3 { 1.0, 1.0, 1.0 }, 0.28, 0.88, 0.038, PROC_STEEL, 0.12, 0.15);
    lib.entries[3]  = make_principled(float3 { 1.0, 1.0, 1.0 }, 0.84, 0.02, 0.060, PROC_WOOD);
    lib.entries[4]  = make_principled(float3 { 1.0, 1.0, 1.0 }, 0.34, 0.62, 0.068, PROC_EXPLOSIVE, 0.35, 0.18);
    lib.entries[5]  = make_principled(float3 { 1.0, 1.0, 1.0 }, 0.44, 0.58, 0.036, PROC_ARMOR, 0.18, 0.22);
    lib.entries[6]  = make_principled(float3 { 1.0, 1.0, 1.0 }, 0.90, 0.04, 0.065, PROC_TIRE);
    lib.entries[7]  = make_principled(float3 { 0.86, 0.94, 1.0 }, 0.05, 0.05, 0.000, PROC_GLASS, 0.85, 0.04, 0.0, 0.0, float3 { 0.0, 0.0, 0.0 }, 0.72, 1.52);
    lib.entries[8]  = make_principled(float3 { 1.0, 1.0, 1.0 }, 0.92, 0.00, 0.062, PROC_FABRIC, 0.0, 0.1, 0.0, 0.45);
    lib.entries[9]  = make_principled(float3 { 1.0, 1.0, 1.0 }, 0.78, 0.00, 0.095, PROC_FOLIAGE, 0.0, 0.1, 0.62, 0.28);
    lib.entries[10] = make_principled(float3 { 1.0, 1.0, 1.0 }, 0.46, 0.02, 0.014, PROC_GUNWOOD, 0.30, 0.14);
    lib.entries[11] = make_principled(float3 { 1.0, 1.0, 1.0 }, 0.44, 0.62, 0.105, PROC_CORRUGATED, 0.10, 0.24);
    lib.entries[12] = make_principled(float3 { 1.0, 1.0, 1.0 }, 0.90, 0.02, 0.095, PROC_ROCK);
    lib.entries[13] = lib.entries[0];
    lib.entries[14] = make_principled(float3 { 1.0, 1.0, 1.0 }, 0.88, 0.02, 0.082, PROC_TERRAIN);
    lib.entries[15] = lib.entries[0];

    // 16..31: Voyager Universal Principled Material Presets (Automotive, Architecture, Nature, Stylized)
    lib.entries[16] = make_principled(float3 { 0.14, 0.145, 0.155 }, 0.34, 0.02, 0.055, PROC_ASPHALT_WET, 0.72, 0.06);
    lib.entries[17] = make_principled(float3 { 0.78, 0.08, 0.06 },   0.26, 0.72, 0.004, PROC_CAR_PAINT,   1.00, 0.04);
    lib.entries[18] = make_principled(float3 { 0.90, 0.84, 0.74 },   0.84, 0.00, 0.042, PROC_STUCCO,      0.00, 0.10, 0.0, 0.12);
    lib.entries[19] = make_principled(float3 { 0.70, 0.28, 0.16 },   0.74, 0.02, 0.095, PROC_ROOF_TILE,   0.10, 0.28);
    lib.entries[20] = make_principled(float3 { 0.48, 0.46, 0.43 },   0.62, 0.03, 0.085, PROC_COBBLESTONE, 0.35, 0.14);
    lib.entries[21] = make_principled(float3 { 0.24, 0.17, 0.12 },   0.92, 0.00, 0.110, PROC_BARK,        0.00, 0.10, 0.0, 0.15);
    lib.entries[22] = make_principled(float3 { 0.18, 0.21, 0.11 },   0.88, 0.00, 0.088, PROC_FOREST_FLOOR,0.08, 0.22, 0.0, 0.25);
    lib.entries[23] = make_principled(float3 { 0.12, 0.34, 0.38 },   0.04, 0.00, 0.020, PROC_WATER,       1.00, 0.03, 0.15, 0.0, float3 { 0.0, 0.0, 0.0 }, 0.92, 1.333);
    lib.entries[24] = make_principled(float3 { 0.36, 0.22, 0.13 },   0.64, 0.02, 0.035, PROC_PAINTED_WOOD,0.22, 0.20);
    lib.entries[25] = make_principled(float3 { 0.78, 0.74, 0.65 },   0.78, 0.02, 0.068, PROC_LIMESTONE);
    lib.entries[26] = make_principled(float3 { 0.88, 0.86, 0.82 },   0.16, 0.02, 0.012, PROC_MARBLE,      0.65, 0.06);
    lib.entries[27] = make_principled(float3 { 0.84, 0.54, 0.32 },   0.88, 0.00, 0.045, PROC_FUR_SHEEN,   0.00, 0.10, 0.42, 0.88);
    lib.entries[28] = make_principled(float3 { 1.00, 0.82, 0.52 },   0.18, 0.05, 0.008, PROC_WARM_WINDOW, 0.55, 0.08, 0.0, 0.0, float3 { 3.8, 2.3, 1.0 });
    lib.entries[29] = make_principled(float3 { 0.92, 0.94, 0.96 },   0.09, 0.98, 0.006, PROC_CHROME,      0.30, 0.04);
    lib.entries[30] = make_principled(float3 { 1.00, 0.96, 0.88 },   0.08, 0.10, 0.004, PROC_OPTIC,       0.90, 0.04, 0.0, 0.0, float3 { 8.5, 7.2, 5.2 });
    lib.entries[31] = make_principled(float3 { 0.82, 0.82, 0.82 },   0.52, 0.00, 0.000, PROC_CLEAN_PBR);
    // 32..34: Porous Alpha-Cutout Mipmapped Foliage Cards (Pine Boughs, Oak Leaf Sprays, Sword-Ferns)
    lib.entries[32] = make_principled(float3 { 0.92, 0.96, 0.90 },   0.68, 0.00, 0.080, PROC_PINE_CARDS, 0.0, 0.10, 0.78, 0.20);
    lib.entries[33] = make_principled(float3 { 0.96, 1.00, 0.92 },   0.60, 0.00, 0.075, PROC_OAK_CARDS,  0.0, 0.10, 0.85, 0.22);
    lib.entries[34] = make_principled(float3 { 0.94, 1.00, 0.90 },   0.54, 0.00, 0.070, PROC_FERN_CARDS, 0.0, 0.10, 0.92, 0.25);

    for i in 35..MAX_MATERIALS {
        lib.entries[i] = lib.entries[31];
    }
    // The legacy Breach shader adds the artist's deltas to its procedural
    // surface. Preserve the references through hot edits. Voyager material
    // slots and the terrain/mesh slots 13..15 use native UV scale and wear.
    for i in 13 {
        lib.entries[i].metal_bump.z = lib.entries[i].albedo_rough.w;
        lib.entries[i].metal_bump.w = lib.entries[i].metal_bump.x;
    }
    lib.count = 35;
    lib.version = 1;
}

// Formal material-slot & kmat field-count bounds (native K compiler + SMT verified).
fn alloc_slot_index(count: i64) -> i64
    requires count >= 0
    ensures result >= 0 && result < MAX_MATERIALS
{
    if count < MAX_MATERIALS { return count; }
    return MAX_MATERIALS - 1;
}

fn checked_material_id(id: i64) -> i64
    ensures result == -1 || (result >= 0 && result < MAX_MATERIALS)
{
    if id < 0 || id >= MAX_MATERIALS { return -1; }
    return id;
}

fn alloc(lib: Library&, mat: MaterialGpu) -> i64 {
    let idx = alloc_slot_index(if lib.count >= 0 { lib.count } else { 0 });
    lib.entries[idx] = mat;
    if lib.count < MAX_MATERIALS { lib.count += 1; }
    lib.version += 1;
    return idx;
}

// A file may update any subset of entries. Validate the whole edit before
// publishing it so an incomplete save cannot leave a half-updated GPU table.
fn parse_kmat(src: const u8[:], lib: Library&) -> i64 {
    if src.len > 65536 { return 0; }
    var entries = lib.entries;
    var seen: bool[256] = [false; 256];
    var updated: i64 = 0;
    for line in split(src, '\n') {
        let data, _, _ = split_once(line, '#');
        let fields = words(data);
        if fields.len == 0 { continue; }
        // Breach, OpenPBR, or OpenPBR with transmission and index of refraction.
        if (fields.len != 9 && fields.len != 12 && fields.len != 14) || fields[0] != "M" { return 0; }
        let raw_id, valid_id = parse_int(fields[1]);
        let id = if valid_id { checked_material_id(raw_id) } else { -1 };
        if id < 0 || seen[id] { return 0; }
        var v: f32[12] = [0.0; 12];
        for i in (fields.len - 2) {
            let x, ok = parse_flt(fields[i + 2]);
            if !ok || !is_finite(x) { return 0; }
            v[i] = clamp(x, 0.0, 2.5) as f32;
        }
        seen[id] = true;
        entries[id].albedo_rough = float4 {
            clamp(v[0], 0.01, 2.0), clamp(v[1], 0.01, 2.0), clamp(v[2], 0.01, 2.0), clamp(v[3], 0.03, 1.0),
        };
        entries[id].metal_bump.x = clamp(v[4], 0.0, 1.0);
        entries[id].metal_bump.y = clamp(v[5], 0.0, 0.30);
        entries[id].sss_emissive.x = clamp(v[6], 0.0, 1.5);
        if fields.len >= 12 {
            entries[id].coat_sheen.x = clamp(v[7], 0.0, 1.0);
            entries[id].coat_sheen.y = clamp(v[8], 0.02, 0.8);
            entries[id].coat_sheen.z = clamp(v[9], 0.0, 1.0);
        }
        if fields.len == 14 {
            entries[id].emissive_trans.w = clamp(v[10], 0.0, 1.0);
            entries[id].tex_params.w = clamp(v[11], 1.0, 2.5);
        }
        updated += 1;
    }
    if updated > 0 {
        lib.entries = entries;
        lib.version += 1;
    }
    return updated;
}

fn serialize_kmat(lib: const Library&, out: u8[>..]&) {
    out.clear();
    out.append("# KX OpenPBR / Principled Material Library (Hot-Reloadable)\n");
    out.append("# M <id> <r> <g> <b> <rough> <metal> <bump> <sss> <coat> <coat_r> <sheen> <transmission> <ior>\n");
    for i in MAX_MATERIALS {
        let e = lib.entries[i];
        format(out, "M ", i, " ", e.albedo_rough.x, " ", e.albedo_rough.y, " ", e.albedo_rough.z, " ",
               e.albedo_rough.w, " ", e.metal_bump.x, " ", e.metal_bump.y, " ", e.sss_emissive.x, " ",
               e.coat_sheen.x, " ", e.coat_sheen.y, " ", e.coat_sheen.z, " ",
               e.emissive_trans.w, " ", e.tex_params.w, "\n");
    }
}
