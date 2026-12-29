// GPU-baked material arrays. Renderer3D supplies the base level texel size.
// Each group contains color, tangent normal, and surface parameters.
//   Layers  0.. 2: Porous Conifer Pine Bough Frond (Albedo+AlphaCutout, Normal, AO/Rough/SSS)
//   Layers  3.. 5: Porous Mediterranean Oak Leaf Spray (Albedo+AlphaCutout, Normal, AO/Rough/SSS)
//   Layers  6.. 8: Pacific Northwest Sword-Fern Frond (Albedo+AlphaCutout, Normal, AO/Rough/SSS)
//   Layers  9..11: Tileable Multi-Scale Wet Asphalt Aggregate + Cracks + Puddle Height
//   Layers 12..14: Tileable European Granite Cobblestone Setts + Deep POM Height
//   Layers 15..17: Tileable Furrowed Organic Tree Bark + Moss Crevices + Height
//   Layers 18..20: Tileable Hand-Troweled Mediterranean Stucco Plaster + Height
//   Layers 21..23: Tileable Weathered Terracotta Barrel Roof Tiles + Height
namespace shaders_texgen;

let TEX_PINE_ALB:     i32 = 0;
let TEX_PINE_NRM:     i32 = 1;
let TEX_PINE_ORM:     i32 = 2;
let TEX_OAK_ALB:      i32 = 3;
let TEX_OAK_NRM:      i32 = 4;
let TEX_OAK_ORM:      i32 = 5;
let TEX_FERN_ALB:     i32 = 6;
let TEX_FERN_NRM:     i32 = 7;
let TEX_FERN_ORM:     i32 = 8;
let TEX_ASPHALT_ALB:  i32 = 9;
let TEX_ASPHALT_NRM:  i32 = 10;
let TEX_ASPHALT_ORM:  i32 = 11;
let TEX_COBBLE_ALB:   i32 = 12;
let TEX_COBBLE_NRM:   i32 = 13;
let TEX_COBBLE_ORM:   i32 = 14;
let TEX_BARK_ALB:     i32 = 15;
let TEX_BARK_NRM:     i32 = 16;
let TEX_BARK_ORM:     i32 = 17;
let TEX_STUCCO_ALB:   i32 = 18;
let TEX_STUCCO_NRM:   i32 = 19;
let TEX_STUCCO_ORM:   i32 = 20;
let TEX_ROOFTILE_ALB: i32 = 21;
let TEX_ROOFTILE_NRM: i32 = 22;
let TEX_ROOFTILE_ORM: i32 = 23;

// Four stored UNORM8 values. Round half-way cases to the even code so a
// long chain does not consistently tilt tangent normals toward one axis.
fn mip_code(total: i64) -> i64
    requires rgba_sum: total >= 0 && total <= 1020
    ensures byte: result >= 0 && result <= 255
    ensures nearest: result * 4 - 2 <= total && total <= result * 4 + 2
    ensures even_tie: total % 4 != 2 || result % 2 == 0
{
    let even = 2 * (total / 8);
    let offset = total - even * 4;
    if offset <= 2 { return even; }
    if offset >= 6 { return even + 2; }
    return even + 1;
}

// Each group of layers writes disjoint tiles in a separate scratch image.
// Source and destination never alias during a dispatch.
let MATERIAL_MIP_CS = """
    layout(local_size_x = 8, local_size_y = 8, local_size_z = 1) in;
    layout(set = 0, binding = 0) uniform sampler2DArray source_tex;
    layout(rgba8, set = 1, binding = 0) writeonly uniform image2D tiles;
    layout(set = 2, binding = 0) uniform MipUBO {
        vec4 info; // destination edge, source mip, first layer, tile columns
    };

    uvec4 codes(ivec2 p, int layer, int mip) {
        return uvec4(texelFetch(source_tex, ivec3(p, layer), mip) * 255.0 + 0.5);
    }

    void main() {
        ivec3 id = ivec3(gl_GlobalInvocationID);
        int edge = int(info.x);
        if (id.x >= edge || id.y >= edge) return;
        int mip = int(info.y);
        int layer = int(info.z) + id.z;
        int columns = int(info.w);
        ivec2 p = id.xy * 2;
        uvec4 sum = codes(p, layer, mip) + codes(p + ivec2(1, 0), layer, mip)
                  + codes(p + ivec2(0, 1), layer, mip) + codes(p + ivec2(1, 1), layer, mip);
        uvec4 q = (sum + 1u + ((sum >> 2u) & 1u)) >> 2u;
        ivec2 dst = id.xy + ivec2(id.z % columns, id.z / columns) * edge;
        imageStore(tiles, dst, vec4(q) * (1.0 / 255.0));
    }
""";

// Callers use integer lattice cells or seeds in tenths, including negative
// offsets for branches. Recover those integers before mixing so contracted
// multiply-adds cannot change which leaf, stone or Voronoi feature is drawn.
let BAKE_CELLS = """
    float h12(vec2 p) {
        ivec2 cell = ivec2(floor(p * 10.0 + 0.5));
        return lattice_value(cell, 374761393u);
    }

    vec2 h22(vec2 p) {
        ivec2 cell = ivec2(floor(p * 10.0 + 0.5));
        return vec2(lattice_value(cell, 668265263u), lattice_value(cell, 1274126177u));
    }
""";

// Both the baked material array and linear UNORM8 presentation use these
// exact code centers. Leave float and sRGB attachments to their own transfer.
let UNORM8_LIB = """
    float nearest_code(float x) {
        float lo = floor(x);
        float fraction = x - lo;
        if (fraction == 0.5) return lo + mod(lo, 2.0);
        return (fraction > 0.5) ? lo + 1.0 : lo;
    }

    vec4 encode_unorm8(vec4 color) {
        vec4 v = clamp(color, 0.0, 1.0) * 255.0;
        vec4 codes = vec4(nearest_code(v.r), nearest_code(v.g), nearest_code(v.b), nearest_code(v.a));
        return codes * (1.0 / 255.0);
    }
""";

let TEXGEN_FS = """
    layout(location = 0) in vec2 v_uv;
    layout(location = 0) out vec4 out_col;

    layout(set = 3, binding = 0) uniform TexGenUBO {
        vec4 info; // x: layer_id (0..23), y: base texel size, z: unused, w: unused
    };

    const float PI = 3.14159265;

    // Periodic tileable value noise (seamless at UV boundaries [0..1]!)
    float tile_noise(vec2 uv, float period) {
        vec2 p = uv * period;
        vec2 i = floor(p);
        vec2 f = fract(p);
        f = f * f * (3.0 - 2.0 * f);
        vec2 i00 = mod(i, period);
        vec2 i10 = mod(i + vec2(1.0, 0.0), period);
        vec2 i01 = mod(i + vec2(0.0, 1.0), period);
        vec2 i11 = mod(i + vec2(1.0, 1.0), period);
        return mix(mix(h12(i00), h12(i10), f.x), mix(h12(i01), h12(i11), f.x), f.y);
    }

    float tile_fbm(vec2 uv, float base_p) {
        float v = 0.0;
        float a = 0.5;
        float p = base_p;
        for (int i = 0; i < 5; i++) {
            v += a * tile_noise(uv, p);
            p *= 2.0;
            a *= 0.5;
        }
        return v;
    }

    // Periodic tileable Voronoi returning (dist_to_edge, cell_dist, cell_hash)
    vec3 tile_voronoi(vec2 uv, float period, float jitter) {
        vec2 p = uv * period;
        vec2 n = floor(p);
        vec2 f = fract(p);
        float md = 8.0;
        vec2 mr = vec2(0.0);
        vec2 mg = vec2(0.0);
        float cid = 0.0;
        for (int j = -1; j <= 1; j++) {
            for (int i = -1; i <= 1; i++) {
                vec2 g = vec2(float(i), float(j));
                vec2 cell = mod(n + g, period);
                vec2 o = 0.5 + (h22(cell) - 0.5) * jitter;
                vec2 r = g + o - f;
                float d = dot(r, r);
                if (d < md) {
                    md = d;
                    mr = r;
                    mg = g;
                    cid = h12(cell + vec2(7.3, 19.1));
                }
            }
        }
        float edge_d = 8.0;
        for (int j = -1; j <= 1; j++) {
            for (int i = -1; i <= 1; i++) {
                vec2 g = mg + vec2(float(i), float(j));
                vec2 cell = mod(n + g, period);
                vec2 o = 0.5 + (h22(cell) - 0.5) * jitter;
                vec2 r = g + o - f;
                if (dot(mr - r, mr - r) > 0.0001) {
                    edge_d = min(edge_d, dot(0.5 * (mr + r), normalize(r - mr)));
                }
            }
        }
        return vec3(edge_d, sqrt(md), cid);
    }

    // Distance to line segment AB returning (dist, t_along_segment)
    vec2 sd_seg(vec2 p, vec2 a, vec2 b) {
        vec2 pa = p - a, ba = b - a;
        float h = clamp(dot(pa, ba) / max(dot(ba, ba), 1e-6), 0.0, 1.0);
        return vec2(length(pa - ba * h), h);
    }

    // --- SET 0: High-Res 1024^2 Porous Conifer Spruce/Fir Bough Frond (22 wispy lateral shoots + fine needles!) ---
    // Returns: (alpha_mask, height, needle_vs_twig, color_var)
    vec4 eval_pine_frond(vec2 uv) {
        vec2 p = vec2(uv.x - 0.5, uv.y); // x in [-0.5..0.5], y in [0..1] (0=base stem, 1=tip)
        float bend = sin(p.y * 3.8) * 0.025 * p.y;
        float stem_d = abs(p.x - bend);
        float stem_w = mix(0.018, 0.0035, p.y);
        float stem_m = (1.0 - smoothstep(stem_w * 0.45, stem_w, stem_d)) * smoothstep(0.01, 0.04, p.y) * (1.0 - smoothstep(0.88, 0.97, p.y));

        float alpha = stem_m;
        float height = stem_m * 0.65;
        float is_needle = 0.0;
        float cvar = 0.45;

        // 26 irregular wispy lateral spruce shoots with organic empty air-gaps & serrated feathery needle clusters (ZERO cardboard wedges!)
        for (int i = 0; i < 26; i++) {
            float fi = float(i);
            if (h12(vec2(fi, 5.5)) < 0.18 && i > 2 && i < 23) continue;
            float t_base = 0.05 + (fi / 25.0) * 0.89;
            float side = (mod(fi, 2.0) < 0.5) ? -1.0 : 1.0;
            float env = sin(clamp(t_base * 1.02, 0.04, 0.98) * PI);
            float rnd_l = h12(vec2(fi, 3.1));
            float len = (0.09 + 0.36 * env) * (0.46 + 0.78 * rnd_l);
            float ang = side * (0.50 + 0.48 * (1.0 - t_base) + (h12(vec2(fi, 9.7)) - 0.5) * 0.34);
            vec2 a = vec2(sin(t_base * 3.8) * 0.025 * t_base, t_base);
            vec2 dir = vec2(sin(ang), cos(ang));
            vec2 b = a + dir * len;
            vec2 sg = sd_seg(p, a, b);

            float tw_w = mix(0.0075, 0.0020, sg.y);
            float tw_m = 1.0 - smoothstep(tw_w * 0.4, tw_w, sg.x);
            if (tw_m > alpha) {
                alpha = tw_m;
                height = max(height, tw_m * 0.55);
            }

            // Ultra-fine feathery conifer needles fanning off each shoot with airy organic spacing!
            if (sg.x < 0.105) {
                vec2 perp = vec2(-dir.y, dir.x);
                vec2 rel = p - a;
                float u_al = dot(rel, dir);
                float v_pr = dot(rel, perp);
                float u_n = u_al / max(len, 0.01);
                if (u_n > -0.05 && u_n < 1.12) {
                    float n_side = (v_pr >= 0.0) ? 1.0 : -1.0;
                    // Irregular bushy tufted spruce needle clusters (criss-crossed angles — ZERO regular comb/palm teeth!)
                    float j_ang = (h12(vec2(floor(u_al * 44.0), fi * 3.7)) - 0.5) * 0.45;
                    float slant_coord = u_al * 88.0 - abs(v_pr) * (36.0 + j_ang * 24.0) + fi * 3.1;
                    float n_idx = floor(slant_coord);
                    float n_f = fract(slant_coord);
                    float rnd = h12(vec2(n_idx, fi * 7.3 + n_side * 2.1));
                    float clump = 0.55 + 0.45 * sin(u_al * 32.0 + fi * 4.3);
                    float n_len = (0.038 + 0.064 * rnd) * clump * sin(clamp(u_n, 0.0, 1.0) * PI * 0.90 + 0.16);
                    float dist_v = abs(v_pr);
                    if (dist_v < n_len) {
                        float tip_taper = 1.0 - (dist_v / max(n_len, 0.001));
                        float n_w = mix(0.11, 0.34, tip_taper);
                        float nd = 1.0 - smoothstep(n_w * 0.22, n_w, abs(n_f - 0.5));
                        if (nd > 0.05) {
                            float nh = (0.48 + 0.52 * (1.0 - abs(n_f - 0.5) * 2.0)) * (0.58 + 0.42 * tip_taper);
                            if (nd > alpha * 0.90) {
                                alpha = max(alpha, nd);
                                height = max(height, nh);
                                is_needle = 1.0;
                                cvar = 0.22 + 0.78 * clamp(0.42 * rnd + 0.58 * (1.0 - tip_taper) * (0.30 + 0.70 * t_base), 0.0, 1.0);
                            }
                        }
                    }
                }
            }
        }
        return vec4(alpha, height, is_needle, cvar);
    }

    // --- SET 1: High-Res 1024^2 Mediterranean Olive / Oak Leaf Spray (38 fine varied veined leaves — zero origami plates!) ---
    vec4 eval_oak_spray(vec2 uv) {
        vec2 p = uv - vec2(0.5, 0.06);
        float bend = sin(p.y * 4.5) * 0.032;
        vec2 st = sd_seg(p, vec2(0.0, 0.0), vec2(bend, 0.82));
        float sw = mix(0.012, 0.0025, st.y);
        float stem_m = 1.0 - smoothstep(sw * 0.35, sw, st.x);

        float alpha = stem_m;
        float height = stem_m * 0.45;
        float is_leaf = 0.0;
        float cvar = 0.4;

        // 50 crisp airy Mediterranean olive/oak lanceolate leaves with visible twig gaps & high-contrast veining!
        for (int i = 0; i < 50; i++) {
            float fi = float(i);
            float r1 = h12(vec2(fi * 3.7, 1.3));
            float r2 = h12(vec2(fi * 5.1, 8.9));
            float r3 = h12(vec2(fi * 2.3, 14.7));
            float t_y = 0.08 + (fi / 49.0) * 0.82;
            float side = (mod(fi, 2.0) < 0.5) ? -1.0 : 1.0;
            float spread = (0.05 + 0.32 * sin(t_y * PI) * (0.35 + 0.72 * r1)) * side;
            vec2 center = vec2(spread + (r2 - 0.5) * 0.09, t_y + (r3 - 0.5) * 0.06);
            float ang = side * (0.32 + 1.05 * r2) + (r1 - 0.5) * 0.72;
            float ca = cos(ang), sa = sin(ang);
            vec2 lp = mat2(ca, -sa, sa, ca) * (p - center);

            float lx = 0.028 + 0.017 * r3;
            float ly = 0.064 + 0.028 * r1;
            vec2 q = lp / vec2(lx, ly);
            float rad = length(q);
            if (rad < 1.28) {
                float theta = atan(q.x, q.y);
                float lobe = 1.0 + 0.14 * cos(theta * 6.0) * smoothstep(-0.7, 0.5, q.y) - 0.22 * max(0.0, -q.y);
                float leaf_d = rad / max(lobe, 0.36);
                float m = 1.0 - smoothstep(0.84, 0.98, leaf_d);
                if (m > 0.05) {
                    float midrib = exp(-abs(q.x) * 22.0) * (1.0 - smoothstep(-0.8, 0.95, -q.y));
                    float veins = pow(0.5 + 0.5 * sin((q.y * 18.0 - abs(q.x) * 14.0)), 4.0) * 0.22;
                    float lh = (0.40 + 0.46 * (1.0 - leaf_d * leaf_d) + midrib * 0.22 - veins) * (0.64 + 0.36 * (fi / 49.0));
                    if (m >= alpha * 0.90 && lh >= height * 0.80) {
                        alpha = max(alpha, m);
                        height = lh;
                        is_leaf = 1.0;
                        cvar = clamp(0.18 + 0.52 * r1 + 0.30 * (q.y * 0.5 + 0.5) - midrib * 0.16, 0.0, 1.0);
                    }
                }
            }
        }
        return vec4(alpha, height, is_leaf, cvar);
    }

    // --- SET 2: High-Res 1024^2 Pacific Northwest Sword-Fern Frond (arched rachis + 32 serrated pinnae!) ---
    vec4 eval_fern_frond(vec2 uv) {
        vec2 p = vec2(uv.x - 0.5, uv.y);
        float bend = sin(p.y * 2.8) * 0.028 * p.y;
        float stem_w = mix(0.013, 0.0022, p.y);
        float stem_m = (1.0 - smoothstep(stem_w * 0.4, stem_w, abs(p.x - bend))) * smoothstep(0.01, 0.04, p.y) * (1.0 - smoothstep(0.90, 0.98, p.y));

        float alpha = stem_m;
        float height = stem_m * 0.52;
        float is_leaf = 0.0;
        float cvar = 0.35;

        for (int i = 0; i < 32; i++) {
            float fi = float(i);
            float t_y = 0.06 + (fi / 31.0) * 0.89;
            float side = (mod(fi, 2.0) < 0.5) ? -1.0 : 1.0;
            float env = pow(sin(clamp(t_y, 0.04, 0.98) * PI), 0.72);
            float plen = (0.04 + 0.35 * env) * (0.88 + 0.20 * h12(vec2(fi, 4.1)));
            float ang = side * (1.28 - 0.42 * t_y);
            vec2 a = vec2(sin(t_y * 2.8) * 0.028 * t_y, t_y);
            vec2 dir = vec2(sin(ang), cos(ang));
            vec2 rel = p - a;
            float u = dot(rel, dir) / max(plen, 0.005);
            float v = dot(rel, vec2(-dir.y, dir.x));
            if (u > -0.02 && u < 1.02) {
                float pw = (0.017 + 0.014 * env) * sin(clamp(u, 0.0, 1.0) * PI * 0.88 + 0.12) * (1.0 - u * 0.35);
                pw *= (0.85 + 0.18 * sin(u * 30.0));
                float m = 1.0 - smoothstep(pw * 0.52, pw, abs(v));
                if (m > 0.05) {
                    float rib = exp(-abs(v) / max(pw * 0.3, 0.002));
                    float lh = 0.48 + 0.38 * (1.0 - abs(v) / max(pw, 0.002)) + rib * 0.14;
                    alpha = max(alpha, m);
                    height = max(height, lh);
                    is_leaf = 1.0;
                    cvar = clamp(0.28 + 0.46 * u + 0.26 * t_y, 0.0, 1.0);
                }
            }
        }
        return vec4(alpha, height, is_leaf, cvar);
    }

    // --- SET 3: High-Res 1024^2 Crisp Crushed-Granite Wet Asphalt Aggregate + Hairline Tar Cracks ---
    vec4 eval_asphalt(vec2 uv) {
        vec3 v_agg1  = tile_voronoi(uv, 44.0, 0.94);
        vec3 v_agg2  = tile_voronoi(uv, 104.0, 0.95);
        float macro_dip = tile_fbm(uv, 4.0);
        float micro_var = tile_fbm(uv + vec2(0.19, 0.41), 16.0);
        float grit = tile_noise(uv, 256.0);
        // Authentic organic hairline tar cracks (Metal-safe ascending smoothstep!)
        float seam_f = abs(tile_fbm(uv + vec2(0.27, -0.14), 6.0) - 0.5);
        float crack = (1.0 - smoothstep(0.002, 0.014, seam_f)) * smoothstep(0.46, 0.70, micro_var);
        // Distinct sharp crushed-mineral aggregate facets for crisp grazing specular & visible micro-normals!
        float stone1 = smoothstep(0.08, 0.78, 1.0 - v_agg1.y * 0.92);
        float stone2 = smoothstep(0.06, 0.80, 1.0 - v_agg2.y * 0.94);
        float pebble_h = clamp(stone1 * 0.46 + stone2 * 0.34 + grit * 0.20, 0.0, 1.0);
        float h = clamp(macro_dip * 0.22 + pebble_h * 0.78 - crack * 0.34, 0.0, 1.0);
        return vec4(h, pebble_h, crack, v_agg1.z);
    }

    // --- SET 4: High-Res 1024^2 Weathered European Granite Cobblestone Setts (Flat-Chiseled Tops + Deep Mossy Joints!) ---
    vec4 eval_cobble(vec2 uv) {
        // Clean staggered European running-bond granite setts (straight courses with natural chisel variation, ZERO S-wave warp!)
        vec2 grid = vec2(10.0, 14.0);
        vec2 p = uv * grid;
        float row = floor(p.y);
        float row_w = mod(row, grid.y);
        p.x += mod(row_w, 2.0) * 0.5 + (h12(vec2(row_w, 3.1)) - 0.5) * 0.22;
        vec2 cell = vec2(mod(floor(p.x), grid.x), row_w);
        vec2 f = fract(p) - 0.5;

        float cid = h12(cell + vec2(11.7, 5.3));
        float cid2 = h12(cell + vec2(23.1, 9.7));
        float warp = (tile_fbm(uv, 28.0) - 0.5) * 0.058;
        vec2 af = abs(f) + vec2(warp * 0.72, warp * 0.58);
        // Tight flat-topped hammered European granite setts (narrow gritty joints, chiseled rough faces — ZERO puffy pillows!)
        vec2 box_d = max(af - vec2(0.435, 0.415), vec2(0.0));
        float d_edge = length(box_d) + min(max(af.x - 0.435, af.y - 0.415), 0.0);
        float stone_mask = 1.0 - smoothstep(-0.006, 0.036, d_edge);
        float bevel = 1.0 - smoothstep(-0.045, 0.028, d_edge);
        float tilt = (f.x * (cid - 0.5) + f.y * (cid2 - 0.5)) * 0.16;
        float chip = tile_fbm(uv + vec2(cid * 0.5, cid2 * 0.3), 46.0);
        float grain = tile_noise(uv, 192.0);
        float h = mix(0.08 + grain * 0.18, 0.74 + bevel * 0.06 + tilt + (chip - 0.5) * 0.24 + (grain - 0.5) * 0.14 + (cid - 0.5) * 0.14, stone_mask);
        return vec4(clamp(h, 0.0, 1.0), stone_mask, cid, chip);
    }

    // --- SET 5: Tileable Furrowed Organic Bark Plates + Damp Mossy Crevices (100% seamless in X & Y!) ---
    vec4 eval_bark(vec2 uv) {
        float warp = (tile_fbm(uv, 6.0) - 0.5) * 0.16;
        vec2 buv = vec2(fract(uv.x + warp * 0.22), uv.y);
        // Integer-period multipliers (X*3 @ period 6 = 18 horizontal, Y*1 @ period 6 = 6 vertical) -> 3:1 tall bark plates, zero Y wrap seam!
        vec3 v1 = tile_voronoi(vec2(buv.x * 3.0, buv.y), 6.0, 0.85);
        float furrow = smoothstep(0.04, 0.26, v1.x);
        float ridge_tex = tile_fbm(vec2(buv.x * 2.0, buv.y), 12.0);
        float micro = tile_noise(uv, 96.0);
        float moss = smoothstep(0.56, 0.78, tile_fbm(uv + vec2(0.4, 0.2), 6.0)) * (1.0 - furrow * 0.55);
        float h = clamp(furrow * 0.64 + ridge_tex * 0.26 + micro * 0.10, 0.0, 1.0);
        return vec4(h, furrow, v1.z, moss);
    }

    // --- SET 6: High-Res 1024^2 Aged Mediterranean Hand-Troweled Lime Plaster (soft mineral patina, zero Voronoi crackle!) ---
    vec4 eval_stucco(vec2 uv) {
        float macro = tile_fbm(uv, 4.0);
        float patch_m = tile_fbm(uv + vec2(0.37, 0.61), 8.0);
        float sweep = sin((uv.x * 5.0 + macro * 2.2) * PI) * cos((uv.y * 5.0 - macro * 1.6) * PI) * 0.5 + 0.5;
        float grit = tile_fbm(uv, 40.0);
        float sand = tile_noise(uv, 192.0);
        float flake = smoothstep(0.68, 0.84, patch_m) * 0.22;
        float h = clamp(0.46 + sweep * 0.16 + grit * 0.22 + sand * 0.14 - flake, 0.0, 1.0);
        return vec4(h, macro, grit, flake);
    }

    // --- SET 7: Tileable Weathered Terracotta Barrel Roof Tiles ---
    vec4 eval_rooftile(vec2 uv) {
        vec2 grid = vec2(10.0, 8.0);
        vec2 p = uv * grid;
        vec2 cell = mod(floor(p), grid);
        vec2 f = fract(p);
        float cid = h12(cell + vec2(3.7, 19.3));
        // Cylindrical clay barrel arch across X + overlapping stepped lip along Y
        float barrel = sin(clamp(f.x, 0.0, 1.0) * PI);
        float lip = smoothstep(0.0, 0.10, f.y);
        float overlap_slope = mix(0.28, 1.0, f.y);
        float clay_grain = tile_fbm(uv, 32.0);
        float moss = smoothstep(0.62, 0.84, tile_fbm(uv + vec2(0.15, 0.33), 8.0)) * (1.0 - barrel * 0.45);
        float h = clamp((0.18 + barrel * 0.62) * lip * (0.72 + 0.28 * overlap_slope) + (clay_grain - 0.5) * 0.08, 0.0, 1.0);
        return vec4(h, barrel * lip, cid, moss);
    }

    float sample_set_height(int set_id, vec2 uv) {
        vec2 wuv = (set_id >= 3) ? fract(uv) : clamp(uv, vec2(0.0), vec2(1.0));
        if (set_id == 0) return eval_pine_frond(wuv).y;
        if (set_id == 1) return eval_oak_spray(wuv).y;
        if (set_id == 2) return eval_fern_frond(wuv).y;
        if (set_id == 3) return eval_asphalt(wuv).x;
        if (set_id == 4) return eval_cobble(wuv).x;
        if (set_id == 5) return eval_bark(wuv).x;
        if (set_id == 6) return eval_stucco(wuv).x;
        return eval_rooftile(wuv).x;
    }

    void bake(out vec4 material) {
        // Sample every set and its height taps from the same texel center.
        vec2 center_uv = (floor(v_uv / info.y) + 0.5) * info.y;
        int layer = int(info.x + 0.5);
        int set_id = layer / 3;
        int kind = layer - set_id * 3; // 0 = Albedo+(Alpha|Height), 1 = Tangent Normal, 2 = ORM (AO, Rough, SSS/Wear)
        float e = info.y * 1.5;

        if (kind == 1) {
            // Analytical central-difference tangent-space normal map (dynamic loop avoids 4x FXC shader inlining!)
            int n_tap = (info.z < -1.0) ? 0 : 4;
            float gx = 0.0;
            float gy = 0.0;
            for (int di = 0; di < n_tap; di++) {
                vec2 ofs = (di == 0) ? vec2(-e, 0.0) : ((di == 1) ? vec2(e, 0.0) : ((di == 2) ? vec2(0.0, -e) : vec2(0.0, e)));
                float hs = sample_set_height(set_id, center_uv + ofs);
                if (di == 0) gx += hs;
                else if (di == 1) gx -= hs;
                else if (di == 2) gy += hs;
                else gy -= hs;
            }
            float scale = (set_id <= 2) ? 3.2 : ((set_id == 3) ? 7.4 : ((set_id == 6) ? 2.6 : 5.4));
            vec3 n = normalize(vec3(gx * scale, gy * scale, 1.0));
            material = vec4(n * 0.5 + 0.5, 1.0);
            return;
        }

        if (set_id == 0) {
            vec4 d = eval_pine_frond(center_uv);
            vec3 twig = vec3(0.085, 0.056, 0.036);
            // Deep cool Pacific Northwest Douglas-fir / boreal spruce emerald (dilate needle RGB into empty alpha -> ZERO brown/white mip halos!)
            vec3 deep_n = vec3(0.009, 0.042, 0.028);
            vec3 tip_n  = vec3(0.028, 0.092, 0.056);
            vec3 needle_c = mix(deep_n, tip_n, d.w);
            float is_solid_twig = step(0.18, d.x) * (1.0 - d.z);
            vec3 col = mix(needle_c, twig, is_solid_twig);
            // Output sRGB-encoded color for RGBA8 storage (PBR_FS decodes pow 2.2!)
            if (kind == 0) { material = vec4(pow(clamp(col, 0.0, 1.0), vec3(1.0 / 2.2)), clamp(d.x, 0.0, 1.0)); return; }
            float ao = clamp(0.42 + 0.58 * d.y, 0.0, 1.0);
            float rough = mix(0.88, 0.62 + (1.0 - d.w) * 0.22, d.z);
            float sss = d.z * (0.35 + 0.65 * d.w);
            material = vec4(ao, rough, sss, d.y);
            return;
        }
        if (set_id == 1) {
            vec4 d = eval_oak_spray(center_uv);
            vec3 twig = vec3(0.095, 0.065, 0.042);
            // Authentic Tuscan Mediterranean olive canopy (dilate leaf RGB into empty alpha -> ZERO mip fringe!)
            vec3 deep_l = vec3(0.036, 0.088, 0.038);
            vec3 sun_l  = vec3(0.165, 0.245, 0.115);
            vec3 leaf_c = mix(deep_l, sun_l, d.w);
            vec3 col = mix(leaf_c, twig, step(0.18, d.x) * (1.0 - d.z));
            if (kind == 0) { material = vec4(pow(clamp(col, 0.0, 1.0), vec3(1.0 / 2.2)), clamp(d.x, 0.0, 1.0)); return; }
            float ao = clamp(0.24 + 0.76 * d.y, 0.0, 1.0);
            float rough = mix(0.86, 0.54 + (1.0 - d.w) * 0.24, d.z);
            float sss = d.z * (0.48 + 0.52 * d.w);
            material = vec4(ao, rough, sss, d.y);
            return;
        }
        if (set_id == 2) {
            vec4 d = eval_fern_frond(center_uv);
            vec3 stem = vec3(0.045, 0.088, 0.026);
            // Rich deep Pacific Northwest velvety sword-fern (botanical matte roughness, zero wet-plastic glare or mip halo!)
            vec3 base_f = vec3(0.015, 0.060, 0.017);
            vec3 tip_f  = vec3(0.048, 0.120, 0.032);
            vec3 fern_c = mix(base_f, tip_f, d.w);
            vec3 col = mix(fern_c, stem, step(0.18, d.x) * (1.0 - d.z));
            if (kind == 0) { material = vec4(pow(clamp(col, 0.0, 1.0), vec3(1.0 / 2.2)), clamp(d.x, 0.0, 1.0)); return; }
            float ao = clamp(0.32 + 0.68 * d.y, 0.0, 1.0);
            float rough = mix(0.80, 0.58 + (1.0 - d.w) * 0.22, d.z);
            float sss = d.z * (0.58 + 0.36 * d.w);
            material = vec4(ao, rough, sss, d.y);
            return;
        }
        if (set_id == 3) {
            vec4 d = eval_asphalt(center_uv);
            vec3 bitumen = vec3(0.055, 0.058, 0.064);
            vec3 granite = mix(vec3(0.12, 0.125, 0.13), vec3(0.20, 0.195, 0.185), d.w);
            vec3 col = mix(bitumen, granite, smoothstep(0.38, 0.78, d.y));
            col = mix(col, vec3(0.022, 0.022, 0.025), d.z * 0.85);
            if (kind == 0) { material = vec4(pow(clamp(col, 0.0, 1.0), vec3(1.0 / 2.2)), d.x); return; }
            float ao = clamp(0.48 + 0.52 * d.x - d.z * 0.35, 0.15, 1.0);
            float rough = mix(0.28, 0.56, smoothstep(0.40, 0.80, d.y));
            material = vec4(ao, rough, d.z, d.x);
            return;
        }
        if (set_id == 4) {
            vec4 d = eval_cobble(center_uv);
            vec3 mortar = vec3(0.11, 0.105, 0.095);
            vec3 cool_st = vec3(0.36, 0.37, 0.38);
            vec3 warm_st = vec3(0.48, 0.42, 0.36);
            vec3 slate_st = vec3(0.28, 0.30, 0.33);
            vec3 st = mix(cool_st, warm_st, smoothstep(0.2, 0.8, d.z));
            st = mix(st, slate_st, smoothstep(0.72, 0.95, d.w) * 0.65) * (0.82 + 0.34 * d.w);
            vec3 moss = vec3(0.09, 0.17, 0.06);
            vec3 joint_c = mix(mortar, moss, smoothstep(0.55, 0.85, tile_fbm(center_uv, 6.0)) * 0.55);
            vec3 col = mix(joint_c, st, d.y);
            if (kind == 0) { material = vec4(pow(clamp(col, 0.0, 1.0), vec3(1.0 / 2.2)), d.x); return; }
            float ao = clamp(0.32 + 0.68 * d.x, 0.25, 1.0);
            float rough = mix(0.94, 0.44 + d.w * 0.24, d.y);
            material = vec4(ao, rough, 1.0 - d.y, d.x);
            return;
        }
        if (set_id == 5) {
            vec4 d = eval_bark(center_uv);
            vec3 dark_c = vec3(0.11, 0.080, 0.055);
            vec3 plate  = mix(vec3(0.25, 0.180, 0.120), vec3(0.35, 0.255, 0.175), d.z);
            vec3 col = mix(dark_c, plate, d.y);
            col = mix(col, vec3(0.09, 0.18, 0.060), d.w * 0.65);
            if (kind == 0) { material = vec4(pow(clamp(col, 0.0, 1.0), vec3(1.0 / 2.2)), d.x); return; }
            float ao = clamp(0.42 + 0.58 * d.x, 0.36, 1.0);
            float rough = mix(0.95, 0.82, d.y);
            material = vec4(ao, rough, d.w, d.x);
            return;
        }
        if (set_id == 6) {
            vec4 d = eval_stucco(center_uv);
            float shade = 0.84 + 0.22 * d.y + 0.08 * d.z - d.w * 0.32;
            vec3 col = vec3(shade, shade * 0.99, shade * 0.97);
            if (kind == 0) { material = vec4(pow(clamp(col, 0.0, 1.0), vec3(1.0 / 2.2)), d.x); return; }
            float ao = clamp(0.74 + 0.26 * d.x - d.w * 0.35, 0.35, 1.0);
            float rough = clamp(0.78 + (d.z - 0.5) * 0.18, 0.64, 0.96);
            material = vec4(ao, rough, d.w, d.x);
            return;
        }
        vec4 d = eval_rooftile(center_uv);
        vec3 deep_t = vec3(0.46, 0.15, 0.075);
        vec3 sun_t  = vec3(0.76, 0.31, 0.15);
        vec3 col = mix(deep_t, sun_t, clamp(d.z * 0.75 + d.y * 0.25, 0.0, 1.0));
        col = mix(col, vec3(0.14, 0.20, 0.08), d.w * 0.45);
        if (kind == 0) { material = vec4(pow(clamp(col, 0.0, 1.0), vec3(1.0 / 2.2)), d.x); return; }
        float ao = clamp(0.32 + 0.68 * d.x, 0.25, 1.0);
        float rough = mix(0.88, 0.62 + d.z * 0.18, d.y);
        material = vec4(ao, rough, d.w, d.x);
    }

    void main() {
        vec4 material;
        bake(material);
        // Give the UNORM attachment an exact code center. In particular
        // neutral tangent components at 127.5 must map to 128 on both APIs.
        out_col = encode_unorm8(material);
    }
""";
