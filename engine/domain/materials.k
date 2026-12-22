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
    metal_bump:     float4 = float4 { 0.0, 0.05, 1.0, 0.25 }, // x: metallic, y: bump_scale, z: uv/triplanar_scale, w: wear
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
    lib.count = 35;
    lib.version = 1;
}

fn alloc(lib: Library&, mat: MaterialGpu) -> i64 {
    let idx = if lib.count < MAX_MATERIALS { lib.count } else { MAX_MATERIALS - 1 };
    lib.entries[idx] = mat;
    if lib.count < MAX_MATERIALS { lib.count += 1; }
    lib.version += 1;
    return idx;
}

fn next_num_tok(s: const u8[:], pos: i64&) -> f32, bool {
    while pos < s.len && (s[pos] == ' ' || s[pos] == '\t' || s[pos] == '\r') { pos += 1; }
    if pos >= s.len { return 0.0, false; }
    var neg = false;
    if s[pos] == '-' { neg = true; pos += 1; }
    var iv: i64 = 0;
    var fv: f32 = 0.0;
    var sc: f32 = 0.1;
    var digs: i64 = 0;
    while pos < s.len && s[pos] >= '0' && s[pos] <= '9' {
        if iv < 10000000 { iv = iv * 10 + (s[pos] - '0'); }
        digs += 1; pos += 1;
    }
    if pos < s.len && s[pos] == '.' {
        pos += 1;
        while pos < s.len && s[pos] >= '0' && s[pos] <= '9' {
            fv += (s[pos] - '0') * sc;
            sc *= 0.1; digs += 1; pos += 1;
        }
    }
    if digs == 0 { return 0.0, false; }
    let v: f32 = iv + fv;
    return if neg { -v } else { v }, true;
}

// Parse hot-reloadable `.kmat` lines:
//   "M <id> <r> <g> <b> <rough> <metal> <bump> <sss> [coat coat_r sheen trans ior]"
fn parse_kmat(src: const u8[:], lib: Library&) -> i64 {
    var updated: i64 = 0;
    var i: i64 = 0;
    while i < src.len {
        var end = i;
        while end < src.len && src[end] != '\n' { end += 1; }
        let line = src[i..end];
        i = end + 1;
        if line.len < 4 || line[0] != 'M' || line[1] != ' ' { continue; }
        var p: i64 = 2;
        let id_f, ok0 = next_num_tok(line, p);
        let r, ok1 = next_num_tok(line, p);
        let g, ok2 = next_num_tok(line, p);
        let b, ok3 = next_num_tok(line, p);
        let rough, ok4 = next_num_tok(line, p);
        let metal, ok5 = next_num_tok(line, p);
        let bump, ok6 = next_num_tok(line, p);
        let sss, ok7 = next_num_tok(line, p);
        let id = round(id_f) as i64;
        if ok0 && ok1 && ok2 && ok3 && ok4 && ok5 && ok6 && ok7 && id >= 0 && id < MAX_MATERIALS {
            lib.entries[id].albedo_rough = float4 {
                clamp(r, 0.01, 2.0), clamp(g, 0.01, 2.0), clamp(b, 0.01, 2.0), clamp(rough, 0.03, 1.0),
            };
            lib.entries[id].metal_bump.x = clamp(metal, 0.0, 1.0);
            lib.entries[id].metal_bump.y = clamp(bump, 0.0, 0.30);
            lib.entries[id].sss_emissive.x = clamp(sss, 0.0, 1.5);
            let coat, ok8 = next_num_tok(line, p);
            let coat_r, ok9 = next_num_tok(line, p);
            let sheen, ok10 = next_num_tok(line, p);
            if ok8 { lib.entries[id].coat_sheen.x = clamp(coat, 0.0, 1.0); }
            if ok9 { lib.entries[id].coat_sheen.y = clamp(coat_r, 0.02, 0.8); }
            if ok10 { lib.entries[id].coat_sheen.z = clamp(sheen, 0.0, 1.0); }
            updated += 1;
        }
    }
    if updated > 0 { lib.version += 1; }
    return updated;
}

fn serialize_kmat(lib: const Library&, out: u8[>..]&) {
    out.clear();
    out.append("# KX OpenPBR / Principled Material Library (Hot-Reloadable)\n");
    out.append("# M <id> <r> <g> <b> <rough> <metal> <bump> <sss> <coat> <coat_r> <sheen>\n");
    let n = clamp(lib.count, 16, MAX_MATERIALS);
    for i in n {
        let e = lib.entries[i];
        format(out, "M ", i, " ",
               round(e.albedo_rough.x * 100.0) / 100.0, " ",
               round(e.albedo_rough.y * 100.0) / 100.0, " ",
               round(e.albedo_rough.z * 100.0) / 100.0, " ",
               round(e.albedo_rough.w * 100.0) / 100.0, " ",
               round(e.metal_bump.x * 100.0) / 100.0, " ",
               round(e.metal_bump.y * 1000.0) / 1000.0, " ",
               round(e.sss_emissive.x * 100.0) / 100.0, " ",
               round(e.coat_sheen.x * 100.0) / 100.0, " ",
               round(e.coat_sheen.y * 100.0) / 100.0, " ",
               round(e.coat_sheen.z * 100.0) / 100.0, "\n");
    }
}
