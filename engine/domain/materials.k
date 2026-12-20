// Pure-K Data-Driven PBR Material Registry + Hot-Reload `.kmat` Parser/Serializer.
// Uploaded directly as a GPU storage buffer (std430) so artists can hot-reload surface response
// (roughness, metallic, bump relief, triplanar scale, wear, SSS) without recompiling shaders.
namespace materials;

import std;
import vec;
import math;

let MAX_MATERIALS: i64 = 16;

// 48-byte std430 GPU material record (3 x float4).
struct MaterialGpu {
    albedo_rough: float4 = float4 { 1.0, 1.0, 1.0, 0.78 }, // rgb: tint multiplier, w: roughness override
    metal_bump:   float4 = float4 { 0.0, 0.06, 1.0, 0.25 }, // x: metallic, y: bump_scale, z: triplanar_scale, w: wear
    sss_emissive: float4 = float4 { 0.0, 0.0, 0.0, 0.0 },   // x: sss_strength, y: emissive_scale, z: wet_bias, w: unused
}

root struct Library {
    entries: MaterialGpu[16] = [MaterialGpu { .. }; 16],
    version: i64             = 1,
}

fn init_defaults(lib: Library&) {
    // 0: Concrete
    lib.entries[0]  = MaterialGpu { albedo_rough: float4 { 1.0, 1.0, 1.0, 0.84 }, metal_bump: float4 { 0.04, 0.062, 1.0, 0.28 }, sss_emissive: float4 { 0.0, 1.0, 1.0, 0.0 } };
    // 1: Brick
    lib.entries[1]  = MaterialGpu { albedo_rough: float4 { 1.0, 1.0, 1.0, 0.80 }, metal_bump: float4 { 0.02, 0.085, 1.0, 0.30 }, sss_emissive: float4 { 0.0, 1.0, 1.0, 0.0 } };
    // 2: Steel
    lib.entries[2]  = MaterialGpu { albedo_rough: float4 { 1.0, 1.0, 1.0, 0.28 }, metal_bump: float4 { 0.88, 0.038, 1.0, 0.38 }, sss_emissive: float4 { 0.0, 1.0, 1.0, 0.0 } };
    // 3: Wood crates
    lib.entries[3]  = MaterialGpu { albedo_rough: float4 { 1.0, 1.0, 1.0, 0.84 }, metal_bump: float4 { 0.02, 0.060, 1.0, 0.25 }, sss_emissive: float4 { 0.0, 1.0, 1.0, 0.0 } };
    // 4: Explosive fuel drum
    lib.entries[4]  = MaterialGpu { albedo_rough: float4 { 1.0, 1.0, 1.0, 0.34 }, metal_bump: float4 { 0.62, 0.068, 1.0, 0.40 }, sss_emissive: float4 { 0.0, 1.0, 1.0, 0.0 } };
    // 5: NATO Armor
    lib.entries[5]  = MaterialGpu { albedo_rough: float4 { 1.0, 1.0, 1.0, 0.42 }, metal_bump: float4 { 0.60, 0.036, 1.0, 0.55 }, sss_emissive: float4 { 0.0, 1.0, 1.0, 0.0 } };
    // 6: Armored Tire
    lib.entries[6]  = MaterialGpu { albedo_rough: float4 { 1.0, 1.0, 1.0, 0.90 }, metal_bump: float4 { 0.04, 0.065, 1.0, 0.35 }, sss_emissive: float4 { 0.0, 1.0, 1.0, 0.0 } };
    // 7: Optical Glass / Emissive
    lib.entries[7]  = MaterialGpu { albedo_rough: float4 { 1.0, 1.0, 1.0, 0.05 }, metal_bump: float4 { 0.15, 0.000, 1.0, 0.00 }, sss_emissive: float4 { 0.0, 1.0, 0.0, 0.0 } };
    // 8: Burlap / Tactical Cloth / Gloves
    lib.entries[8]  = MaterialGpu { albedo_rough: float4 { 1.0, 1.0, 1.0, 0.92 }, metal_bump: float4 { 0.00, 0.062, 1.0, 0.22 }, sss_emissive: float4 { 0.0, 1.0, 0.8, 0.0 } };
    // 9: Alpine Pine Foliage & Grass (with SSS translucency)
    lib.entries[9]  = MaterialGpu { albedo_rough: float4 { 1.0, 1.0, 1.0, 0.86 }, metal_bump: float4 { 0.00, 0.105, 1.0, 0.00 }, sss_emissive: float4 { 0.48, 1.0, 0.2, 0.0 } };
    // 10: Oiled Walnut Gunwood
    lib.entries[10] = MaterialGpu { albedo_rough: float4 { 1.0, 1.0, 1.0, 0.48 }, metal_bump: float4 { 0.02, 0.012, 1.0, 0.15 }, sss_emissive: float4 { 0.0, 1.0, 0.4, 0.0 } };
    // 11: Corrugated ISO Container Steel
    lib.entries[11] = MaterialGpu { albedo_rough: float4 { 1.0, 1.0, 1.0, 0.44 }, metal_bump: float4 { 0.62, 0.105, 1.0, 0.65 }, sss_emissive: float4 { 0.0, 1.0, 1.0, 0.0 } };
    // 12: Alpine Granite Boulder
    lib.entries[12] = MaterialGpu { albedo_rough: float4 { 1.0, 1.0, 1.0, 0.92 }, metal_bump: float4 { 0.02, 0.095, 1.0, 0.60 }, sss_emissive: float4 { 0.0, 1.0, 0.9, 0.0 } };
    // 13: Reserved / Interior Concrete
    lib.entries[13] = lib.entries[0];
    // 14: Multi-Layer Battlefield Terrain
    lib.entries[14] = MaterialGpu { albedo_rough: float4 { 1.0, 1.0, 1.0, 0.88 }, metal_bump: float4 { 0.02, 0.082, 1.0, 0.45 }, sss_emissive: float4 { 0.0, 1.0, 1.0, 0.0 } };
    // 15: Default fallback
    lib.entries[15] = lib.entries[0];
    lib.version = 1;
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

// Parse hot-reloadable `.kmat` lines: "M <id> <r_tint> <g_tint> <b_tint> <rough> <metal> <bump> <sss>"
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
                clamp(r, 0.1, 2.0), clamp(g, 0.1, 2.0), clamp(b, 0.1, 2.0), clamp(rough, 0.04, 1.0),
            };
            lib.entries[id].metal_bump.x = clamp(metal, 0.0, 1.0);
            lib.entries[id].metal_bump.y = clamp(bump, 0.0, 0.25);
            lib.entries[id].sss_emissive.x = clamp(sss, 0.0, 1.5);
            updated += 1;
        }
    }
    if updated > 0 { lib.version += 1; }
    return updated;
}

fn serialize_kmat(lib: const Library&, out: u8[>..]&) {
    out.clear();
    out.append("# KX Data-Driven PBR Material Library (Hot-Reloadable)\n");
    out.append("# M <id> <r> <g> <b> <rough> <metal> <bump> <sss>\n");
    for i in MAX_MATERIALS {
        let e = lib.entries[i];
        format(out, "M ", i, " ",
               round(e.albedo_rough.x * 100.0) / 100.0, " ",
               round(e.albedo_rough.y * 100.0) / 100.0, " ",
               round(e.albedo_rough.z * 100.0) / 100.0, " ",
               round(e.albedo_rough.w * 100.0) / 100.0, " ",
               round(e.metal_bump.x * 100.0) / 100.0, " ",
               round(e.metal_bump.y * 1000.0) / 1000.0, " ",
               round(e.sss_emissive.x * 100.0) / 100.0, "\n");
    }
}
