// Voyager First-Principles Screen-Space Transport & Cinema Post-Processing Shaders:
//   - Pass 3a: Horizon-Based Ground-Truth Ambient Occlusion (GTAO) + Contact Occlusion
//   - Pass 3b: Universal 1-Bounce SSGI + Universal Roughness-Aware SSR (2-Target MRT)
//   - Pass 3c: Joint Normal/Depth Bilateral + Motion-Vector Temporal Denoiser
//   - Pass 5:  Deferred Real PMREM IBL (Kulla-Conty Multi-Scattering) + Clearcoat IBL + SSGI + SSR
//              + Micro-Contact Shadows + 3D Froxel Volumetric Fog + Rayleigh Aerial Perspective
//   - Pass 6a: True Motion-Vector Catmull-Rom TAA with YCoCg Variance Clipping
//   - Pass 6b: Physical Circle-of-Confusion Bokeh Depth of Field (DoF)
//   - Pass 6c: 5-Mip Energy-Conserving Jimenez Karis Downsample + Tent Upsample Pyramid Bloom
//   - Pass 6d: AgX Punchy / Khronos PBR Neutral / ACES Filmic Grading + CAS + 12 AOV Debug Views
namespace shaders_post;

// --- 1. Horizon-Based Ground-Truth Ambient Occlusion (GTAO, Half-Res RGBA16F) ---
// The center of a half-size pixel can lie exactly between two source
// texels. Use the higher index in that case, including odd target sizes.
fn half_source_pixel(pixel: i64, extent: i64) -> i64
    requires extent > 0 && extent <= 65536
    requires pixel >= 0 && (pixel * 2 + 1 < extent || (extent == 1 && pixel == 0))
    ensures result >= 0 && result < extent
    ensures result == pixel * 2 + 1 || (extent == 1 && result == 0)
{
    if extent == 1 { return 0; }
    return pixel * 2 + 1;
}

let GTAO_FS = """
    layout(location = 0) in vec2 v_uv;
    layout(location = 0) out vec4 out_ao;
    layout(set = 2, binding = 0) uniform sampler2D depth_tex;
    layout(set = 2, binding = 1) uniform sampler2D norm_rough_tex;
    layout(set = 3, binding = 0) uniform GtaoUBO {
        vec4 cam_fwd;   // xyz: fwd, w: tan_half_fov
        vec4 cam_right; // xyz: right, w: aspect
        vec4 cam_up;    // xyz: up, w: time_sec
        vec4 eye_pos;   // xyz: eye, w: near_z
        vec4 screen_px; // x: 1/w, y: 1/h, z: far_z, w: quality_tier
    };

    float ign(vec2 p) {
        return fract(52.9829189 * fract(dot(p, vec2(0.06711056, 0.00583715))));
    }

    float lin_depth(float d) {
        float n = eye_pos.w;
        float f = screen_px.z;
        return (d >= 0.9999) ? f : (n * f) / max(f - d * (f - n), 0.0001);
    }

    vec3 recon_wpos(vec2 uv, float z) {
        vec2 ndc = vec2(uv.x * 2.0 - 1.0, 1.0 - uv.y * 2.0);
        vec3 ray = cam_fwd.xyz
                 + cam_right.xyz * (ndc.x * cam_right.w * cam_fwd.w)
                 + cam_up.xyz    * (ndc.y * cam_fwd.w);
        return eye_pos.xyz + ray * z;
    }

    void main() {
        ivec2 size_full = textureSize(depth_tex, 0);
        ivec2 center = min(ivec2(gl_FragCoord.xy) * 2 + 1, size_full - 1);
        vec2 geom_uv = (vec2(center) + 0.5) / vec2(size_full);
        float d0 = textureLod(depth_tex, geom_uv, 0.0).r;
        if (d0 >= 0.9996) { out_ao = vec4(1.0); return; }
        float z0 = lin_depth(d0);
        if (z0 > 130.0) { out_ao = vec4(1.0); return; }

        vec3 P = recon_wpos(geom_uv, z0);
        vec3 N = normalize(textureLod(norm_rough_tex, geom_uv, 0.0).xyz);
        vec3 V = normalize(eye_pos.xyz - P);

        // Dual-scale Horizon GTAO: 1.65m architectural bounce + 0.26m tight micro-contact crease grounding (feet, tires, pots, benches!)
        float rad_px = clamp(1.65 / max(z0 * cam_fwd.w, 0.08) * (0.5 / screen_px.y), 6.0, 56.0);
        float micro_px = clamp(0.26 / max(z0 * cam_fwd.w, 0.08) * (0.5 / screen_px.y), 2.5, 14.0);
        float rot_ang = ign(gl_FragCoord.xy + fract(cam_up.w * 7.3) * 19.0) * 3.14159265;
        float occ = 0.0;
        float occ_micro = 0.0;
        vec3 bent_acc = N * 1.4;
        const int SLICES = 4;
        const int STEPS = 5;

        for (int s = 0; s < SLICES; s++) {
            float a = rot_ang + float(s) * (3.14159265 / float(SLICES));
            vec2 dir = vec2(cos(a), sin(a)) * screen_px.xy;
            float max_h1 = 0.0;
            float max_h2 = 0.0;
            float mh1 = 0.0;
            float mh2 = 0.0;
            vec3 occ_dir1 = vec3(0.0);
            vec3 occ_dir2 = vec3(0.0);
            for (int st = 1; st <= STEPS; st++) {
                float step_f = (float(st) - 0.30) / float(STEPS);
                vec2 off = dir * (step_f * step_f * rad_px);

                vec2 uv1 = clamp(geom_uv + off, vec2(0.002), vec2(0.998));
                float z1 = lin_depth(textureLod(depth_tex, uv1, 0.0).r);
                vec3 d1 = recon_wpos(uv1, z1) - P;
                float l1 = length(d1);
                if (l1 > 0.014 && l1 < 2.8) {
                    float fall1 = clamp(1.0 - l1 / 2.8, 0.0, 1.0);
                    float h1 = max(0.0, dot(d1 / l1, N) - 0.08) * fall1;
                    if (h1 > max_h1) { max_h1 = h1; occ_dir1 = d1 / l1; }
                }

                vec2 uv2 = clamp(geom_uv - off, vec2(0.002), vec2(0.998));
                float z2 = lin_depth(textureLod(depth_tex, uv2, 0.0).r);
                vec3 d2 = recon_wpos(uv2, z2) - P;
                float l2 = length(d2);
                if (l2 > 0.014 && l2 < 2.8) {
                    float fall2 = clamp(1.0 - l2 / 2.8, 0.0, 1.0);
                    float h2 = max(0.0, dot(d2 / l2, N) - 0.08) * fall2;
                    if (h2 > max_h2) { max_h2 = h2; occ_dir2 = d2 / l2; }
                }
            }
            // Tight 2-step micro-contact horizon probe for grounded feet, bench legs, pots, ferns & tires!
            for (int ms = 1; ms <= 2; ms++) {
                vec2 moff = dir * ((float(ms) * 0.5) * micro_px);
                vec2 mu1 = clamp(geom_uv + moff, vec2(0.002), vec2(0.998));
                vec3 md1 = recon_wpos(mu1, lin_depth(textureLod(depth_tex, mu1, 0.0).r)) - P;
                float ml1 = length(md1);
                if (ml1 > 0.010 && ml1 < 0.45) {
                    mh1 = max(mh1, max(0.0, dot(md1 / ml1, N) - 0.06) * clamp(1.0 - ml1 / 0.45, 0.0, 1.0));
                }
                vec2 mu2 = clamp(geom_uv - moff, vec2(0.002), vec2(0.998));
                vec3 md2 = recon_wpos(mu2, lin_depth(textureLod(depth_tex, mu2, 0.0).r)) - P;
                float ml2 = length(md2);
                if (ml2 > 0.010 && ml2 < 0.45) {
                    mh2 = max(mh2, max(0.0, dot(md2 / ml2, N) - 0.06) * clamp(1.0 - ml2 / 0.45, 0.0, 1.0));
                }
            }
            occ += clamp((max_h1 + max_h2) * 0.56, 0.0, 1.0);
            occ_micro += clamp((mh1 + mh2) * 0.62, 0.0, 1.0);
            // Tilt bent normal away from occluded walls/corners toward the open sky/light direction!
            bent_acc -= (occ_dir1 * max_h1 + occ_dir2 * max_h2) * 0.45;
        }
        float ao_macro = clamp(1.0 - (occ / float(SLICES)) * 1.62, 0.06, 1.0);
        float ao_micro = clamp(1.0 - (occ_micro / float(SLICES)) * 1.68, 0.10, 1.0);
        float ao = pow(min(ao_macro, ao_micro), 1.36);
        vec3 bent_n = normalize(mix(N, normalize(bent_acc), 0.75));
        out_ao = vec4(bent_n * 0.5 + 0.5, ao);
    }
""";

// --- 2. Universal 1-Bounce SSGI + Universal Roughness-Aware SSR (Half-Res 2-Target MRT!) ---
let SSGI_SSR_FS = """
    layout(location = 0) in vec2 v_uv;
    layout(location = 0) out vec4 out_gi;  // rgb: indirect 1-bounce radiance, a: hit_confidence
    layout(location = 1) out vec4 out_ssr; // rgb: specular reflection radiance, a: hit_confidence

    layout(set = 2, binding = 0) uniform sampler2D depth_tex;
    layout(set = 2, binding = 1) uniform sampler2D norm_rough_tex;
    layout(set = 2, binding = 2) uniform sampler2D vel_extra_tex;
    layout(set = 2, binding = 3) uniform sampler2D prev_hdr_tex;
    layout(set = 2, binding = 4) uniform sampler2D full_hdr_tex;

    layout(set = 3, binding = 0) uniform GiSsrUBO {
        mat4 view_proj;
        vec4 cam_fwd;   // xyz: fwd, w: tan_half_fov
        vec4 cam_right; // xyz: right, w: aspect
        vec4 cam_up;    // xyz: up, w: time_sec
        vec4 eye_pos;   // xyz: eye, w: near_z
        vec4 params;    // x: 1/w, y: 1/h, z: far_z, w: quality_tier
    };

    float ign(vec2 p) {
        return fract(52.9829189 * fract(dot(p, vec2(0.06711056, 0.00583715))));
    }

    float lin_depth(float d) {
        float n = eye_pos.w;
        float f = params.z;
        return (d >= 0.9999) ? f : (n * f) / max(f - d * (f - n), 0.0001);
    }

    vec3 recon_wpos(vec2 uv, float z) {
        vec2 ndc = vec2(uv.x * 2.0 - 1.0, 1.0 - uv.y * 2.0);
        vec3 ray = cam_fwd.xyz
                 + cam_right.xyz * (ndc.x * cam_right.w * cam_fwd.w)
                 + cam_up.xyz    * (ndc.y * cam_fwd.w);
        return eye_pos.xyz + ray * z;
    }

    vec3 sample_hemi_cos(vec3 N, float u1, float u2) {
        float r = sqrt(max(u1, 0.001));
        float phi = 6.283185 * u2;
        float x = r * cos(phi);
        float y = r * sin(phi);
        float z = sqrt(max(0.0, 1.0 - u1));
        vec3 up = (abs(N.y) < 0.95) ? vec3(0.0, 1.0, 0.0) : vec3(1.0, 0.0, 0.0);
        vec3 tx = normalize(cross(up, N));
        vec3 ty = cross(N, tx);
        return normalize(tx * x + ty * y + N * z);
    }

    void main() {
        float d0 = textureLod(depth_tex, v_uv, 0.0).r;
        if (d0 >= 0.9995 || params.w < 0.5) {
            out_gi = vec4(0.0);
            out_ssr = vec4(0.0);
            return;
        }
        float z0 = lin_depth(d0);
        vec3 wpos = recon_wpos(v_uv, z0);
        vec4 nr = textureLod(norm_rough_tex, v_uv, 0.0);
        vec3 N = normalize(nr.xyz);
        float rough = nr.w;
        float clearcoat = textureLod(vel_extra_tex, v_uv, 0.0).z;
        vec3 V = normalize(eye_pos.xyz - wpos);

        float rnd = ign(gl_FragCoord.xy + fract(cam_up.w * 11.7) * 31.0);

        // (A) True-3D-Crossing, Sky-Masked, Backface-Rejected 1-Bounce Colored SSGI (ZERO inverted halos under splitters/awnings/eaves!)
        vec3 gi_sum = vec3(0.0);
        float gi_hits = 0.0;
        if (z0 < 85.0 && params.w >= 1.5) {
            int rays = (params.w >= 2.5) ? 8 : 3;
            vec3 gi_orig = wpos + N * (0.04 + z0 * 0.002);
            for (int r = 0; r < rays; r++) {
                float u1 = fract(rnd + float(r) * 0.6180339 + 0.13);
                float u2 = fract(rnd * 1.73205 + float(r) * 0.381966);
                vec3 dir = sample_hemi_cos(N, u1, u2);
                // Gap-free exponential interval jitter covers 100% of every [t_prev, t_next] shell -> ZERO concentric floor rings!
                float jr = fract(rnd * 2.17 + float(r) * 0.371 + u1 * 0.53);
                float t_prev = 0.06;
                float prev_dz = 99.0; // Must enter open space (prev_dz <= 0.03) BEFORE counting a front-to-back intersection!
                for (int st = 0; st < 12; st++) {
                    float t_next = t_prev * 1.44 + 0.09;
                    float t_m = mix(t_prev, t_next, fract(jr + float(st) * 0.6180339));
                    t_prev = t_next;
                    vec3 sp = gi_orig + dir * t_m;
                    vec4 sc = view_proj * vec4(sp, 1.0);
                    if (sc.w <= 0.1) break;
                    vec2 suv = vec2(sc.x / sc.w * 0.5 + 0.5, 0.5 - sc.y / sc.w * 0.5);
                    if (suv.x < 0.015 || suv.x > 0.985 || suv.y < 0.015 || suv.y > 0.985) break;
                    float sd0 = textureLod(depth_tex, suv, 0.0).r;
                    if (sd0 >= 0.9985) {
                        prev_dz = -1.0;
                        continue;
                    }
                    float sz = lin_depth(sd0);
                    float dz = sc.w - sz;
                    float thick = 0.16 + t_m * 0.12;
                    if (prev_dz <= 0.035 && dz > 0.035 && dz < thick && sz < 130.0) {
                        // Exact 3D world-space intersection validation: rejects ALL foreground occluder false hits under overhangs!
                        vec3 hit_P = recon_wpos(suv, sz);
                        vec3 to_hit = hit_P - wpos;
                        float h_dist = length(to_hit);
                        if (h_dist > 0.16 && h_dist < 5.5) {
                            vec3 h_dir = to_hit / h_dist;
                            vec3 hit_N = normalize(textureLod(norm_rough_tex, suv, 0.0).xyz);
                            float ray_align = dot(h_dir, dir);
                            float surf_cos  = dot(N, h_dir);
                            float hit_face  = dot(hit_N, -h_dir);
                            if (ray_align > 0.78 && surf_cos > 0.14 && hit_face > 0.18) {
                                float edge_g = smoothstep(0.03, 0.09, suv.x) * (1.0 - smoothstep(0.91, 0.97, suv.x))
                                             * smoothstep(0.03, 0.09, suv.y) * (1.0 - smoothstep(0.91, 0.97, suv.y));
                                vec3 hit_c = textureLod(full_hdr_tex, suv, 0.0).rgb;
                                float lum_h = dot(hit_c, vec3(0.2126, 0.7152, 0.0722));
                                // True radiometric cosine-weighted 1-bounce SSGI preserving rich albedo chromaticity!
                                vec3 sat_c = max(vec3(0.0), mix(vec3(lum_h), hit_c, 1.38));
                                sat_c = sat_c / (1.0 + lum_h * 0.28);
                                float face_w = smoothstep(0.16, 0.48, hit_face);
                                float att = (1.0 / (1.0 + h_dist * 0.24)) * (1.0 - smoothstep(3.8, 5.5, h_dist)) * face_w * edge_g;
                                gi_sum += sat_c * att * 2.15;
                                gi_hits += att;
                            }
                        }
                        break;
                    }
                    prev_dz = dz;
                }
            }
            gi_sum /= float(rays);
            gi_hits /= float(rays);
        }
        out_gi = vec4(gi_sum, gi_hits);

        // (B) Full-Res 56-Step Contact-Hardening SSR (Native 1280x720 crisp reflections in puddles + smooth cone-lod roughness blur!)
        vec3 ssr_col = vec3(0.0);
        float ssr_conf = 0.0;
        float coat_gate = smoothstep(0.18, 0.65, clearcoat);
        float eff_r = (coat_gate > 0.05) ? mix(rough, min(rough, 0.045), coat_gate) : rough;
        if (eff_r < 0.54 && z0 < 110.0 && params.w >= 1.5) {
            vec3 R = reflect(-V, N);
            if (dot(R, N) > 0.02) {
                vec3 ray_orig = wpos + N * (0.018 + z0 * 0.0010);
                float t_m = 0.03 + rnd * 0.016;
                float prev_t = 0.01;
                float prev_dz = -1.0;
                bool hit = false;
                float hit_dist = 0.0;
                vec2 hit_uv = vec2(0.0);
                int max_steps = (params.w >= 2.5) ? 72 : 36;
                for (int ri = 0; ri < max_steps; ri++) {
                    vec3 rp = ray_orig + R * t_m;
                    vec4 rc = view_proj * vec4(rp, 1.0);
                    if (rc.w <= 0.1) break;
                    vec2 ruv = vec2(rc.x / rc.w * 0.5 + 0.5, 0.5 - rc.y / rc.w * 0.5);
                    if (ruv.x < 0.004 || ruv.x > 0.996 || ruv.y < 0.004 || ruv.y > 0.996) break;
                    float rd_s = textureLod(depth_tex, ruv, 0.0).r;
                    float rz = lin_depth(rd_s);
                    float dz = rc.w - rz;
                    float thick = 0.55 + t_m * 0.28;
                    if (rd_s < 0.9992 && prev_dz <= 0.08 && dz > 0.014 && dz < thick && rz < 220.0) {
                        vec3 hit_N = normalize(textureLod(norm_rough_tex, ruv, 0.0).xyz);
                        // Allow double-sided foliage/trees at distance while rejecting close backface self-hits
                        if (t_m > 1.4 || dot(hit_N, -R) > -0.25) {
                            float lo = prev_t;
                            float hi = t_m;
                            hit_uv = ruv;
                            hit_dist = t_m;
                            for (int bi = 0; bi < 5; bi++) {
                                float mid = 0.5 * (lo + hi);
                                vec4 mc = view_proj * vec4(ray_orig + R * mid, 1.0);
                                vec2 muv = vec2(mc.x / mc.w * 0.5 + 0.5, 0.5 - mc.y / mc.w * 0.5);
                                float mz = lin_depth(textureLod(depth_tex, clamp(muv, vec2(0.002), vec2(0.998)), 0.0).r);
                                if (mc.w - mz > 0.010) { hi = mid; hit_uv = muv; hit_dist = mid; }
                                else { lo = mid; }
                            }
                            hit = true;
                            break;
                        }
                    }
                    prev_dz = dz;
                    prev_t = t_m;
                    t_m += 0.038 + t_m * 0.068;
                }
                if (hit) {
                    float edge = smoothstep(0.006, 0.09, hit_uv.x) * (1.0 - smoothstep(0.91, 0.994, hit_uv.x))
                               * smoothstep(0.006, 0.09, hit_uv.y) * (1.0 - smoothstep(0.91, 0.994, hit_uv.y));
                    float rough_fade = 1.0 - smoothstep(0.14, 0.42, eff_r);
                    // Native full-res sampling for mirror puddles & lacquer; smooth mip pyramid blend for damp rough bitumen!
                    float cone_lod = clamp(eff_r * (1.25 + hit_dist * 0.45) * 4.0 + hit_dist * 0.018 * smoothstep(0.04, 0.28, eff_r), 0.0, 3.8);
                    vec2 cl_uv = clamp(hit_uv, vec2(0.002), vec2(0.998));
                    vec3 sharp_c = textureLod(full_hdr_tex, cl_uv, 0.0).rgb;
                    vec3 blur_c  = textureLod(prev_hdr_tex, cl_uv, max(cone_lod - 0.5, 0.0)).rgb;
                    vec3 raw_c = mix(sharp_c, blur_c, smoothstep(0.18, 1.05, cone_lod));
                    float peak = max(raw_c.r, max(raw_c.g, raw_c.b));
                    ssr_col = raw_c / (1.0 + peak * 0.12);
                    ssr_conf = clamp(edge * rough_fade, 0.0, 1.0);
                }
            }
        }
        out_ssr = vec4(ssr_col, ssr_conf);
    }
""";

// --- 3. Joint Normal/Depth Bilateral Spatial + Temporal Denoiser (used for GTAO, SSGI, SSR) ---
let BILATERAL_DENOISE_FS = """
    layout(location = 0) in vec2 v_uv;
    layout(location = 0) out vec4 out_col;
    layout(set = 2, binding = 0) uniform sampler2D curr_tex;
    layout(set = 2, binding = 1) uniform sampler2D hist_tex;
    layout(set = 2, binding = 2) uniform sampler2D norm_rough_tex;
    layout(set = 2, binding = 3) uniform sampler2D depth_tex;
    layout(set = 2, binding = 4) uniform sampler2D vel_extra_tex;

    layout(set = 3, binding = 0) uniform DenoiseUBO {
        vec4 step_dir; // xy: step vector (dx, dy), z: temporal_alpha (0 = spatial only), w: near_z
        vec4 params;   // x: far_z, y: normal_sigma, z: depth_sigma, w: -1 half-size AO, 0 GI, 1 SSR
    };

    float lin_depth(float d) {
        float n = step_dir.w;
        float f = params.x;
        return (d >= 0.9999) ? f : (n * f) / max(f - d * (f - n), 0.0001);
    }

    void main() {
        // Keep the filter on its native grid. Only the geometry guides
        // need the same full-resolution origin as the GTAO producer.
        vec2 geom_uv = v_uv;
        if (params.w < -0.5) {
            ivec2 size_full = textureSize(depth_tex, 0);
            ivec2 center = min(ivec2(gl_FragCoord.xy) * 2 + 1, size_full - 1);
            geom_uv = (vec2(center) + 0.5) / vec2(size_full);
        }
        float d0 = textureLod(depth_tex, geom_uv, 0.0).r;
        if (d0 >= 0.9996) { out_col = textureLod(curr_tex, v_uv, 0.0); return; }
        float z0 = lin_depth(d0);
        vec4 nr0 = textureLod(norm_rough_tex, geom_uv, 0.0);
        vec3 N0 = normalize(nr0.xyz);
        float rough0 = nr0.w;
        float coat0 = textureLod(vel_extra_tex, geom_uv, 0.0).z;

        // Roughness-aware step scaling + confidence-weighted stipple healing when filtering SSR (params.w > 0.5)!
        vec4 c0 = textureLod(curr_tex, v_uv, 0.0);
        float eff_step = 1.0;
        bool ssr_mode = (params.w > 0.5);
        if (ssr_mode) {
            float eff_r0 = mix(rough0, min(rough0, 0.04), smoothstep(0.35, 0.80, coat0));
            eff_step = mix(0.40, 1.85, smoothstep(0.04, 0.24, eff_r0));
        }

        // 7-tap normal- & depth-aware cross-bilateral filter (strictly discards out-of-frame taps -> zero border artifacts!)
        const float offs[7] = float[7](-3.0, -2.0, -1.0, 0.0, 1.0, 2.0, 3.0);
        const float gw[7]   = float[7](0.06, 0.12, 0.20, 0.24, 0.20, 0.12, 0.06);
        vec4 acc = vec4(0.0);
        float wsum = 0.0;
        for (int i = 0; i < 7; i++) {
            vec2 suv = v_uv + step_dir.xy * (offs[i] * eff_step);
            if (suv.x < 0.002 || suv.x > 0.998 || suv.y < 0.002 || suv.y > 0.998) continue;
            vec2 guide_uv = geom_uv + step_dir.xy * (offs[i] * eff_step);
            float ds = textureLod(depth_tex, guide_uv, 0.0).r;
            if (ds >= 0.9996) continue;
            float zs = lin_depth(ds);
            vec3 Ns = normalize(textureLod(norm_rough_tex, guide_uv, 0.0).xyz);
            float wz = exp(-abs(zs - z0) / max(z0 * params.z, 0.06));
            float wn = pow(max(dot(N0, Ns), 0.0), params.y);
            vec4 sv = textureLod(curr_tex, suv, 0.0);
            float cw = ssr_mode ? mix(0.18 + sv.a * 1.85, 1.0, smoothstep(0.05, 0.35, c0.a)) : 1.0;
            float w = gw[i] * wz * wn * cw;
            acc += sv * w;
            wsum += w;
        }
        vec4 filtered = (wsum > 0.0001) ? (acc / wsum) : c0;

        // Optional temporal accumulation pass using exact motion vectors!
        if (step_dir.z > 0.01) {
            vec2 vel = textureLod(vel_extra_tex, geom_uv, 0.0).xy;
            vec2 prev_uv = v_uv - vel;
            if (prev_uv.x > 0.004 && prev_uv.x < 0.996 && prev_uv.y > 0.004 && prev_uv.y < 0.996) {
                vec4 hist = textureLod(hist_tex, prev_uv, 0.0);
                // Soft variance clamp prevents temporal trails during camera pans
                vec4 hi = filtered * 1.45 + vec4(0.08);
                vec4 lo = filtered * 0.55 - vec4(0.04);
                hist = clamp(hist, max(vec4(0.0), lo), hi);
                filtered = mix(filtered, hist, step_dir.z);
            }
        }
        out_col = filtered;
    }
""";

// --- 4. Deferred Real PMREM IBL + Clearcoat IBL + SSGI + Universal SSR + Contact Shadows + 3D Froxel Fog ---
// Match the depth fetch and receiver test in integer texel space. The
// receiver's own depth is not an occluder, even if the ray has moved in z.
let CONTACT_SHADOW_LIB = """
    ivec2 contact_texel(vec2 uv, ivec2 extent) {
        return clamp(ivec2(uv * vec2(extent)), ivec2(0), extent - 1);
    }
    bool contact_blocker(ivec2 receiver, ivec2 tap, float gap) {
        return any(notEqual(receiver, tap)) && gap > 0.020 && gap < 0.34;
    }
""";

let DEFERRED_LIT_FS = """
    layout(location = 0) in vec2 v_uv;
    layout(location = 0) out vec4 out_lit;

    layout(set = 2, binding = 0) uniform sampler2D direct_tex;
    layout(set = 2, binding = 1) uniform sampler2D norm_rough_tex;
    layout(set = 2, binding = 2) uniform sampler2D albedo_metal_tex;
    layout(set = 2, binding = 3) uniform sampler2D vel_extra_tex;
    layout(set = 2, binding = 4) uniform sampler2D depth_tex;
    layout(set = 2, binding = 5) uniform sampler2D gtao_tex;
    layout(set = 2, binding = 6) uniform sampler2D gi_tex;
    layout(set = 2, binding = 7) uniform sampler2D ssr_tex;
    layout(set = 2, binding = 8) uniform sampler2D brdf_lut;
    layout(set = 2, binding = 9) uniform samplerCube irrad_cube;
    layout(set = 2, binding = 10) uniform samplerCube prefilter_cube;
    layout(set = 2, binding = 11) uniform sampler2D froxel_accum;
    layout(set = 2, binding = 12) uniform sampler2D vsm_shadow_tex;

    layout(set = 3, binding = 0) uniform DefUBO {
        mat4 view_proj;
        vec4 cam_fwd;     // xyz: fwd, w: tan_half_fov
        vec4 cam_right;   // xyz: right, w: aspect
        vec4 cam_up;      // xyz: up, w: quality_tier
        vec4 eye_pos;     // xyz: eye, w: near_z (0.12)
        vec4 sun_dir;     // xyz: sun, w: debug_mode
        vec4 env_params;  // x: weather, y: gi_strength, z: ssr_strength, w: froxel_far (160.0)
        vec4 fog_params;       // x: fog_density, y: fog_height, z: far_z (280.0), w: sun_intensity
        vec4 ambient_cfg;      // rgb: ambient_tint, w: froxel_near (0.25)
        vec4 cloud_shadow_cfg; // x: cloud_shadow_str, yz: wind offset, w: cloud_coverage (Wave 11 V1)
        vec4 het_vol_pos;      // xyz: smoke/fire volume center, w: radius (>0.01 active, Wave 15 AA1)
        vec4 het_vol_cfg;      // x: density, y: fire_temp, z: time_sec, w: scatter_g (Wave 15 AA1)
        vec4 substrate_cfg;    // x: irid_str, y: film_nm, z: local_fog_dens, w: local_fog_height (Wave 17 AC1)
    };

    float cs_hash(vec2 p) {
        return fract(sin(dot(p, vec2(127.1, 311.7))) * 43758.5453);
    }

    float cs_noise(vec2 p) {
        vec2 i = floor(p);
        vec2 f = fract(p);
        f = f * f * (3.0 - 2.0 * f);
        float a = cs_hash(i);
        float b = cs_hash(i + vec2(1.0, 0.0));
        float c = cs_hash(i + vec2(0.0, 1.0));
        float d = cs_hash(i + vec2(1.0, 1.0));
        return mix(mix(a, b, f.x), mix(c, d, f.x), f.y);
    }

    float cs_fbm(vec2 p) {
        float v = 0.0;
        float a = 0.55;
        for (int k = 0; k < 3; k++) {
            v += a * cs_noise(p);
            p = p * 2.03 + vec2(7.3, -4.1);
            a *= 0.48;
        }
        return v;
    }

    float lin_depth(float d) {
        float n = eye_pos.w;
        float f = fog_params.z;
        return (d >= 0.9999) ? f : (n * f) / max(f - d * (f - n), 0.0001);
    }

    vec3 recon_wpos(vec2 uv, float z) {
        vec2 ndc = vec2(uv.x * 2.0 - 1.0, 1.0 - uv.y * 2.0);
        vec3 ray = cam_fwd.xyz
                 + cam_right.xyz * (ndc.x * cam_right.w * cam_fwd.w)
                 + cam_up.xyz    * (ndc.y * cam_fwd.w);
        return eye_pos.xyz + ray * z;
    }

    // Jimenez GTAO Multi-Bounce Colored AO Approximation (crevices keep warm/rich bounced hue!)
    vec3 gtao_multibounce(float vis, vec3 albedo) {
        vec3 a =  2.0404 * albedo - 0.3324;
        vec3 b = -4.7951 * albedo + 0.6417;
        vec3 c =  2.7552 * albedo + 0.6903;
        return max(vec3(vis), ((vis * a + b) * vis + c) * vis);
    }

    // Lagarde Frostbite Specular Occlusion from Diffuse AO + Roughness (prevents wet/metal glow in dark crevices!)
    float spec_occlusion(float NdotV, float ao, float rough) {
        return clamp(pow(NdotV + ao, exp2(-16.0 * rough - 1.0)) - 1.0 + ao, 0.0, 1.0);
    }

    void main() {
        int dbg = int(sun_dir.w + 0.5);
        float d0 = textureLod(depth_tex, v_uv, 0.0).r;
        vec3 direct = textureLod(direct_tex, v_uv, 0.0).rgb;

        // Diagnostic AOV modes for humans & multimodal LLM self-inspection!
        vec4 nr = textureLod(norm_rough_tex, v_uv, 0.0);
        vec4 am = textureLod(albedo_metal_tex, v_uv, 0.0);
        vec4 ve = textureLod(vel_extra_tex, v_uv, 0.0);
        vec4 gtao_s = textureLod(gtao_tex, v_uv, 0.0);
        float ao = gtao_s.a;
        vec3 bent_n = normalize(gtao_s.rgb * 2.0 - 1.0);
        vec4 gi_s = textureLod(gi_tex, v_uv, 0.0);
        vec4 ssr_s = textureLod(ssr_tex, v_uv, 0.0);

        if (dbg == 1) { out_lit = vec4(am.rgb, 1.0); return; }
        if (dbg == 2) { out_lit = vec4(nr.xyz * 0.5 + 0.5, 1.0); return; }
        if (dbg == 3 || dbg == 4 || dbg == 7) { out_lit = vec4(direct, 1.0); return; }
        if (dbg == 5) { out_lit = vec4(vec3(ao), 1.0); return; }
        if (dbg == 6) { out_lit = vec4(gi_s.rgb * 2.2, 1.0); return; }
        if (dbg == 8) { out_lit = vec4(nr.w, am.w, ve.z, 1.0); return; } // R=rough, G=metal, B=clearcoat

        float z_lin = lin_depth(d0);
        if (dbg == 11) {
            float zd = clamp(1.0 - z_lin / 80.0, 0.0, 1.0);
            out_lit = vec4(vec3(zd), 1.0);
            return;
        }
        if (dbg == 12) {
            // AI-Native Object/Material Semantic ID AOV (deterministic high-contrast segmentation palette)
            vec3 q = floor(am.rgb * 15.0 + 0.5) * 0.071 + floor(nr.xyz * 4.0 + 0.5) * 0.037;
            vec3 seg = fract(sin(vec3(dot(q, vec3(127.1, 311.7, 74.7)),
                                      dot(q, vec3(269.5, 183.3, 246.1)),
                                      dot(q, vec3(113.5, 271.9, 124.6)))) * 43758.5453);
            out_lit = vec4(d0 >= 0.9995 ? vec3(0.0) : seg, 1.0);
            return;
        }
        if (dbg == 13) {
            // AI-Native Linear Metric Depth AOV (R = z_meters / 256.0, G = frac(z_meters / 16.0), B = sky mask)
            out_lit = vec4(clamp(z_lin / 256.0, 0.0, 1.0), fract(z_lin / 16.0), d0 >= 0.9995 ? 1.0 : 0.0, 1.0);
            return;
        }

        // Sample 3D Froxel Volumetric Fog & Crepuscular God-Rays (trilinear over 8x6 slice atlas!)
        float f_near = ambient_cfg.w;
        float f_far  = env_params.w;
        float f_z = clamp(log(max(z_lin, f_near) / f_near) / log(f_far / f_near), 0.0, 1.0) * 47.0;
        int z0_i = clamp(int(floor(f_z)), 0, 47);
        int z1_i = min(z0_i + 1, 47);
        float zf = fract(f_z);
        vec2 tile_uv = clamp(v_uv, vec2(0.006), vec2(0.994));
        vec2 uv_s0 = (vec2(float(z0_i & 7), float(z0_i >> 3)) + tile_uv) / vec2(8.0, 6.0);
        vec2 uv_s1 = (vec2(float(z1_i & 7), float(z1_i >> 3)) + tile_uv) / vec2(8.0, 6.0);
        vec4 vol = mix(textureLod(froxel_accum, uv_s0, 0.0), textureLod(froxel_accum, uv_s1, 0.0), zf);
        if (dbg == 10) { out_lit = vec4(vol.rgb * 3.0, 1.0); return; }

        // Sky pixels: blend volumetric scattering + heterogeneous smoke/fire volumes cleanly over physical sky dome
        if (d0 >= 0.9995) {
            vec3 sky_c = direct * vol.a + vol.rgb;
            if (het_vol_pos.w > 0.01 && dbg == 0) {
                vec3 vr_dir = normalize(recon_wpos(v_uv, 50.0) - eye_pos.xyz);
                vec3 voc = eye_pos.xyz - het_vol_pos.xyz;
                float vb = dot(voc, vr_dir);
                float vc = dot(voc, voc) - het_vol_pos.w * het_vol_pos.w;
                float vdisc = vb * vb - vc;
                if (vdisc > 0.0) {
                    float vsq = sqrt(vdisc);
                    float vt0 = max(0.0, -vb - vsq);
                    float vt1 = -vb + vsq;
                    if (vt1 > vt0) {
                        float vstep = (vt1 - vt0) * (1.0 / 12.0);
                        float vtrans = 1.0;
                        vec3 vrad = vec3(0.0);
                        for (int vi = 0; vi < 12; vi++) {
                            vec3 vp = eye_pos.xyz + vr_dir * (vt0 + (float(vi) + 0.5) * vstep);
                            vec3 vrel = (vp - het_vol_pos.xyz) / het_vol_pos.w;
                            float radial = clamp(1.0 - dot(vrel, vrel), 0.0, 1.0);
                            float turb = cs_fbm(vrel.xz * 2.6 + vec2(0.0, -het_vol_cfg.z * 0.9) + vrel.y * 1.4);
                            float vdens = radial * (0.55 + 0.85 * turb) * het_vol_cfg.x;
                            float heat = clamp((0.55 - vrel.y * 0.85) * radial * het_vol_cfg.y * (0.6 + 0.6 * turb), 0.0, 1.8);
                            vrad += (vec3(9.0, 2.8, 0.42) * heat * heat + vec3(0.09, 0.10, 0.12) * vdens) * vtrans * vstep;
                            vtrans *= exp(-vdens * vstep * 2.4);
                            if (vtrans < 0.02) { break; }
                        }
                        sky_c = sky_c * vtrans + vrad;
                    }
                }
            }
            out_lit = vec4(max(sky_c, vec3(0.0)), 1.0);
            return;
        }

        vec3 wpos = recon_wpos(v_uv, z_lin);
        vec3 N = normalize(nr.xyz);
        float rough = clamp(nr.w, 0.02, 0.98);
        vec3 albedo = am.rgb;
        float metal = clamp(am.w, 0.0, 1.0);
        float clearcoat = clamp(ve.z, 0.0, 1.0);
        float baked_ao = clamp(ve.w, 0.20, 1.0);
        vec3 V = normalize(eye_pos.xyz - wpos);
        vec3 L = normalize(sun_dir.xyz);
        float NdotV = max(dot(N, V), 0.002);
        vec3 R = reflect(-V, N);
        int weather = int(env_params.x + 0.5);

        // 1. Tight 8-Tap Screen-Space Micro-Contact Shadows toward sun (grounds feet, benches, pots, tires & ferns!)
        float contact_sh = 1.0;
        if (z_lin < 42.0 && dot(N, L) > 0.24 && weather != 1 && cam_up.w >= 1.5) {
            ivec2 extent = textureSize(depth_tex, 0);
            ivec2 receiver = ivec2(gl_FragCoord.xy);
            float occ_c = 0.0;
            for (int ci = 1; ci <= 8; ci++) {
                float fc = float(ci);
                float step_m = 0.022 * fc + 0.012 * fc * fc;
                vec3 sp = wpos + L * step_m + N * 0.018;
                vec4 sc = view_proj * vec4(sp, 1.0);
                if (sc.w > 0.05) {
                    vec2 suv = vec2(sc.x / sc.w * 0.5 + 0.5, 0.5 - sc.y / sc.w * 0.5);
                    if (suv.x > 0.008 && suv.x < 0.992 && suv.y > 0.008 && suv.y < 0.992) {
                        ivec2 tap = contact_texel(suv, extent);
                        float sz = lin_depth(texelFetch(depth_tex, tap, 0).r);
                        if (contact_blocker(receiver, tap, sc.w - sz)) {
                            occ_c = max(occ_c, 1.0 - fc / 9.5);
                        }
                    }
                }
            }
            contact_sh = 1.0 - occ_c * 0.78 * (1.0 - smoothstep(26.0, 42.0, z_lin));
        }

        // 2. Real Physical Multi-Scattering Split-Sum IBL (Irradiance Cubemap + PMREM Cubemap + BRDF LUT!)
        vec3 F0 = mix(vec3(0.04), albedo, metal);
        vec2 brdf = textureLod(brdf_lut, vec2(NdotV, rough), 0.0).rg;
        // Kulla-Conty / Fdez-Aguera Multi-Scattering Energy Compensation (eliminates dark rough metals!)
        vec3 FssEss = F0 * brdf.x + brdf.y;
        float Ess = brdf.x + brdf.y;
        float Ems = max(0.0, 1.0 - Ess);
        vec3 Favg = F0 + (1.0 - F0) / 21.0;
        vec3 Fms = FssEss * Favg / max(vec3(0.001), 1.0 - Ems * Favg);
        vec3 kD = max(vec3(0.0), 1.0 - FssEss - Fms * Ems) * (1.0 - metal);

        // Bit-encoded UE5 mode flags in cam_up.w: +10 = Software Lumen active, +20 = VSM End-to-End Shadow active!
        int q_enc = int(cam_up.w + 0.5);
        bool vsm_active = (q_enc >= 20);
        bool lumen_active = (q_enc >= 10 && q_enc < 20) || (q_enc >= 30);
        vec4 vsm_s = vsm_active ? textureLod(vsm_shadow_tex, v_uv, 0.0) : vec4(1.0, 1.0, 0.0, 0.0);
        if (dbg == 17) {
            // DEBUG_VSM_PAGES: Green = static VSM cache hit, Red = fresh dirty page rendered, Blue = unmapped!
            vec3 vc = (vsm_s.b < 0.5) ? vec3(0.12, 0.22, 0.55)
                    : mix(vec3(0.15, 0.85, 0.30), vec3(0.95, 0.22, 0.15), vsm_s.a);
            vc *= (0.35 + 0.65 * vsm_s.r);
            out_lit = vec4(vc, 0.0);
            return;
        }
        float eff_ao = lumen_active ? (ao * clamp(gi_s.a, 0.15, 1.0)) : ao;
        float total_ao = clamp(eff_ao * baked_ao, 0.05, 1.0);
        vec3 mb_ao = gtao_multibounce(total_ao, albedo);
        float s_occ = spec_occlusion(NdotV, total_ao, rough);

        if (dbg == 14) {
            vec3 lg = max(gi_s.rgb, vec3(0.0));
            out_lit = vec4(lg / (1.0 + lg * 0.65), 1.0);
            return;
        } // DEBUG_LUMEN_GI
        if (dbg == 15) { out_lit = vec4(vec3(clamp(gi_s.a, 0.0, 1.0)), 1.0); return; } // DEBUG_LUMEN_DFAO

        // True Radiometric Daylight Sky-to-Sun Ratio (calibrated for full 6-face sky cubemap -> crisp key vs cool shadow!)
        vec3 ibl_n = normalize(mix(N, bent_n, 0.65));
        float ibl_scale = (weather == 2) ? 0.62
                        : ((weather == 1) ? 1.15
                        : ((weather == 3) ? 0.34
                        : ((weather == 4) ? 0.76
                        : ((weather == 5) ? 1.10 : 0.92))));
        vec3 irr = textureLod(irrad_cube, ibl_n, 0.0).rgb * ambient_cfg.rgb * ibl_scale;
        vec3 hemi_fill = mix(vec3(0.032, 0.028, 0.024), vec3(0.042, 0.072, 0.125), clamp(ibl_n.y * 0.5 + 0.5, 0.0, 1.0));
        if (weather == 2) hemi_fill *= 0.35;
        else if (weather == 5) hemi_fill *= 0.25;
        vec3 diff_ibl = (irr + hemi_fill) * albedo * kD * mb_ao;
        vec3 ssgi_bounce = gi_s.rgb * albedo * kD * env_params.y * (lumen_active ? 1.85 : 1.65) * pow(total_ao, lumen_active ? 0.65 : 1.25);

        // Specular PMREM Prefiltered Environment + Universal SSR (crisp wet tarmac & puddles + local probe fallback!)
        float env_sp_sc = (weather == 3) ? 0.56 : ((weather == 4) ? 0.98 : 1.15);
        float rough_env_damp = mix(1.0, 0.42, smoothstep(0.32, 0.84, rough));
        vec3 env_spec = textureLod(prefilter_cube, R, rough * 4.0).rgb * ambient_cfg.rgb * env_sp_sc * rough_env_damp;
        float ao_ssr_gate = smoothstep(0.18, 0.52, total_ao);
        float base_ssr_w = clamp(ssr_s.a * env_params.z * (1.0 - smoothstep(0.16, 0.48, rough)) * ao_ssr_gate, 0.0, 0.94);
        vec3 spec_rad = mix(env_spec, ssr_s.rgb, base_ssr_w);
        float tight_occ = s_occ * pow(smoothstep(0.08, 0.44, total_ao), 1.25);
        vec3 spec_ibl = spec_rad * (FssEss + Fms * Ems) * tight_occ;

        // Physical Dual-Lobe Clearcoat IBL (energy-conserving IOR 1.54 -> F0=0.048; razor-sharp puddle & car reflections!)
        vec3 coat_ibl = vec3(0.0);
        float coat_att = 1.0;
        vec3 coat_rad_dbg = spec_rad;
        if (clearcoat > 0.01) {
            float Fc = 0.048 + 0.952 * pow(1.0 - NdotV, 5.0);
            float coat_mip = mix(0.0, 1.8, smoothstep(0.28, 0.78, rough));
            float lacquer_boost = mix(1.18, 1.55, smoothstep(0.72, 0.98, clearcoat) * (1.0 - smoothstep(0.22, 0.46, rough)));
            vec3 coat_env = textureLod(prefilter_cube, R, coat_mip).rgb * ambient_cfg.rgb * lacquer_boost;
            float coat_ssr_w = clamp(ssr_s.a * env_params.z * smoothstep(0.18, 0.65, clearcoat) * ao_ssr_gate, 0.0, 0.95);
            vec3 coat_rad = mix(coat_env, ssr_s.rgb, coat_ssr_w);
            coat_rad_dbg = mix(spec_rad, coat_rad, smoothstep(0.15, 0.65, clearcoat));
            float coat_occ = spec_occlusion(NdotV, total_ao, 0.04) * pow(smoothstep(0.12, 0.48, total_ao), 1.35);
            coat_ibl = coat_rad * Fc * clearcoat * coat_occ;
            coat_att = 1.0 - clearcoat * Fc;
        }
        if (dbg == 9) {
            float eff_r_dbg = (clearcoat > 0.20) ? mix(rough, min(rough, 0.045), smoothstep(0.20, 0.70, clearcoat)) : rough;
            float gloss_w = (1.0 - smoothstep(0.10, 0.46, eff_r_dbg)) * ao_ssr_gate;
            // True dielectric Fresnel (F0=0.04) on clearcoat surfaces (wet puddles + car paint!) -> ZERO blown-out silver-chrome hood!
            float diel_f = 0.04 + 0.96 * pow(1.0 - NdotV, 5.0);
            float f_vis = (clearcoat > 0.35) ? diel_f : mix(diel_f, 0.72, metal);
            vec3 ssr_vis = coat_rad_dbg * gloss_w * f_vis * 1.45;
            out_lit = vec4(ssr_vis / (1.0 + ssr_vis * 0.55), 1.0);
            return;
        }

        float vsm_sh = vsm_active ? mix(1.0, min(vsm_s.r, vsm_s.g), 0.88) : 1.0;
        // Wave 11 V1: Optional GPU Volumetric Cloud Shadow Projection (0 new handles; 1.0 when disabled!)
        float cloud_sh = 1.0;
        if (cloud_shadow_cfg.x > 0.001 && L.y > 0.05) {
            float h_cloud = max(12.0, 65.0 - wpos.y);
            vec2 c_proj = wpos.xz + L.xz * (h_cloud / max(L.y, 0.12)) + cloud_shadow_cfg.yz;
            float cn = cs_fbm(c_proj * 0.14);
            float cov = clamp(cloud_shadow_cfg.w, 0.15, 0.95);
            float dens = smoothstep(0.66 - cov * 0.52, 0.86 - cov * 0.36, cn);
            cloud_sh = 1.0 - dens * clamp(cloud_shadow_cfg.x, 0.0, 0.88);
        }
        vec3 color = direct * contact_sh * vsm_sh * cloud_sh + (diff_ibl + ssgi_bounce + spec_ibl) * coat_att + coat_ibl;

        // Wave 17 AC1a: Zero-handle GPU Substrate Airy Thin-Film Iridescence (0 when disabled!)
        if (substrate_cfg.x > 0.001 && dbg == 0) {
            float sin2_t = max(0.0, 1.0 - NdotV * NdotV) / (1.48 * 1.48);
            float cos_t = sqrt(max(0.04, 1.0 - sin2_t));
            float opd = 2.0 * 1.48 * substrate_cfg.y * cos_t;
            vec3 irid_spec = 0.5 + 0.5 * cos(6.2831853 * opd / vec3(650.0, 510.0, 475.0));
            float fres_irid = 0.08 + 0.92 * pow(1.0 - NdotV, 3.0);
            float irid_mask = substrate_cfg.x * (0.35 + 0.65 * max(metal, clearcoat)) * (1.0 - rough * 0.55);
            color += (spec_rad * 0.55 + vec3(0.22)) * irid_spec * fres_irid * irid_mask;
        }

        // 3. Apply 3D Froxel Volumetric Fog (0..160m) + Gentle Far Horizon Aerial Perspective (>65m only, zero milky veil!)
        color = color * vol.a + vol.rgb;

        // Wave 17 AC1b: Zero-handle GPU LocalFogVolume Ground-Hugging Height Slab (0 when disabled!)
        if (substrate_cfg.z > 0.001 && dbg == 0) {
            float lf_h = substrate_cfg.w;
            float lf_dist = min(length(wpos - eye_pos.xyz), 45.0);
            float avg_y = 0.5 * (eye_pos.y + wpos.y);
            float slab_w = clamp(1.0 - avg_y / max(0.2, lf_h), 0.0, 1.0);
            float lf_opt = lf_dist * substrate_cfg.z * slab_w * 0.14;
            float lf_tr = exp(-lf_opt);
            vec3 lf_col = mix(vec3(0.45, 0.56, 0.68), vec3(0.95, 0.78, 0.55), pow(max(dot(normalize(wpos - eye_pos.xyz), L), 0.0), 4.0));
            color = color * lf_tr + lf_col * (1.0 - lf_tr);
        }

        if (weather != 5 && fog_params.x > 0.00001) {
            float dist = length(wpos - eye_pos.xyz);
            float far_d = max(0.0, dist - 65.0);
            float h_fac = exp(-max(0.0, wpos.y) * fog_params.y);
            float aerial = 1.0 - exp(-far_d * fog_params.x * 0.26 * (0.35 + 0.65 * h_fac));
            vec3 rd = normalize(wpos - eye_pos.xyz);
            float sun_m = pow(max(dot(rd, L), 0.0), 6.0);
            vec3 cool_hor = (weather == 1) ? vec3(0.18, 0.24, 0.31)
                          : (weather == 2) ? vec3(0.22, 0.13, 0.20)
                          : (weather == 3) ? vec3(0.22, 0.31, 0.38)
                          : vec3(0.36, 0.50, 0.70);
            vec3 warm_mie = (weather == 1) ? vec3(0.10, 0.13, 0.17)
                          : (weather == 2) ? vec3(0.75, 0.26, 0.12)
                          : vec3(0.80, 0.50, 0.26);
            vec3 aerial_col = cool_hor + warm_mie * sun_m * 0.35;
            color = mix(color, aerial_col, clamp(aerial, 0.0, 0.62));
        }

        // Wave 15 AA1: Zero-handle GPU Heterogeneous Smoke/Fire Volume Raymarcher (Beer-Lambert + Blackbody + HG Scatter + TSR Reactive)
        float het_react = 0.0;
        if (het_vol_pos.w > 0.01 && dbg == 0) {
            vec3 vr_dir = normalize(wpos - eye_pos.xyz);
            float scene_dist = length(wpos - eye_pos.xyz);
            vec3 voc = eye_pos.xyz - het_vol_pos.xyz;
            float vb = dot(voc, vr_dir);
            float vc = dot(voc, voc) - het_vol_pos.w * het_vol_pos.w;
            float vdisc = vb * vb - vc;
            if (vdisc > 0.0) {
                float vsq = sqrt(vdisc);
                float vt0 = max(0.0, -vb - vsq);
                float vt1 = min(scene_dist, -vb + vsq);
                if (vt1 > vt0) {
                    float vstep = (vt1 - vt0) * (1.0 / 12.0);
                    float vtrans = 1.0;
                    vec3 vrad = vec3(0.0);
                    float cos_t = dot(vr_dir, sun_dir.xyz);
                    float g = clamp(het_vol_cfg.w, -0.8, 0.8);
                    float hg = (1.0 - g * g) / pow(max(0.15, 1.0 + g * g - 2.0 * g * cos_t), 1.5);
                    for (int vi = 0; vi < 12; vi++) {
                        vec3 vp = eye_pos.xyz + vr_dir * (vt0 + (float(vi) + 0.5) * vstep);
                        vec3 vrel = (vp - het_vol_pos.xyz) / het_vol_pos.w;
                        float radial = clamp(1.0 - dot(vrel, vrel), 0.0, 1.0);
                        float turb = cs_fbm(vrel.xz * 2.6 + vec2(0.0, -het_vol_cfg.z * 0.9) + vrel.y * 1.4);
                        float vdens = radial * (0.55 + 0.85 * turb) * het_vol_cfg.x;
                        float heat = clamp((0.55 - vrel.y * 0.85) * radial * het_vol_cfg.y * (0.6 + 0.6 * turb), 0.0, 1.8);
                        vec3 fire_col = vec3(9.0, 2.8, 0.42) * heat * heat;
                        vec3 smoke_col = (vec3(0.08, 0.09, 0.11) * (0.35 + 0.45 * hg * fog_params.w)) * vdens;
                        vrad += (fire_col + smoke_col) * vtrans * vstep;
                        vtrans *= exp(-vdens * vstep * 2.4);
                        if (vtrans < 0.02) { break; }
                    }
                    color = color * vtrans + vrad;
                    het_react = clamp(1.0 - vtrans, 0.0, 1.0);
                }
            }
        }

        // Alpha = 0.0 marks static opaque pixels for TSR Reactive Mask (Pass 5.5 particles/translucency & HetVol write >0.0!)
        out_lit = vec4(max(color, vec3(0.0)), het_react);
    }
""";

// --- 5. True Motion-Vector Catmull-Rom TAA with YCoCg Variance Clipping ---
let TAA_FS = """
    layout(location = 0) in vec2 v_uv;
    layout(location = 0) out vec4 out_hdr;
    layout(set = 2, binding = 0) uniform sampler2D curr_tex;
    layout(set = 2, binding = 1) uniform sampler2D hist_tex;
    layout(set = 2, binding = 2) uniform sampler2D vel_extra_tex;
    layout(set = 2, binding = 3) uniform sampler2D depth_tex;
    layout(set = 3, binding = 0) uniform TaaUBO {
        vec4 screen_px; // x: 1/int_w, y: 1/int_h, z: blend_alpha, w: enable_flag
        vec4 tsr_cfg;   // x: 1/out_w, y: 1/out_h, z: render_scale (0.5..1.0), w: rcas_sharpness (0..1)
    };

    vec3 rgb_to_ycocg(vec3 c) {
        return vec3(0.25 * c.r + 0.5 * c.g + 0.25 * c.b,
                    0.5  * c.r - 0.5 * c.b,
                   -0.25 * c.r + 0.5 * c.g - 0.25 * c.b);
    }

    vec3 ycocg_to_rgb(vec3 y) {
        return vec3(y.x + y.y - y.z, y.x + y.z, y.x - y.y - y.z);
    }

    // 5-tap Catmull-Rom bicubic history lookup (eliminates TAA blur on thin wires & textures!)
    vec3 sample_catmull_rom(sampler2D tex, vec2 uv, vec2 px) {
        vec2 tex_size = 1.0 / px;
        vec2 pos = uv * tex_size;
        vec2 tc1 = floor(pos - 0.5) + 0.5;
        vec2 f = pos - tc1;
        vec2 f2 = f * f;
        vec2 f3 = f2 * f;
        vec2 w0 = f2 - 0.5 * (f3 + f);
        vec2 w1 = 1.5 * f3 - 2.5 * f2 + 1.0;
        vec2 w3 = 0.5 * (f3 - f2);
        vec2 w2 = 1.0 - w0 - w1 - w3;
        vec2 w12 = w1 + w2;
        vec2 tc0 = (tc1 - 1.0) * px;
        vec2 tc3 = (tc1 + 2.0) * px;
        vec2 tc12 = (tc1 + w2 / max(w12, vec2(0.0001))) * px;

        vec3 res = vec3(0.0);
        res += textureLod(tex, clamp(vec2(tc12.x, tc0.y),  vec2(0.001), vec2(0.999)), 0.0).rgb * (w12.x * w0.y);
        res += textureLod(tex, clamp(vec2(tc0.x,  tc12.y), vec2(0.001), vec2(0.999)), 0.0).rgb * (w0.x  * w12.y);
        res += textureLod(tex, clamp(vec2(tc12.x, tc12.y), vec2(0.001), vec2(0.999)), 0.0).rgb * (w12.x * w12.y);
        res += textureLod(tex, clamp(vec2(tc3.x,  tc12.y), vec2(0.001), vec2(0.999)), 0.0).rgb * (w3.x  * w12.y);
        res += textureLod(tex, clamp(vec2(tc12.x, tc3.y),  vec2(0.001), vec2(0.999)), 0.0).rgb * (w12.x * w3.y);
        float wsum = w12.x * w0.y + w0.x * w12.y + w12.x * w12.y + w3.x * w12.y + w12.x * w3.y;
        return max(vec3(0.0), res / max(wsum, 0.0001));
    }

    void main() {
        vec2 int_px = screen_px.xy;
        vec2 out_px = (tsr_cfg.x > 0.0) ? tsr_cfg.xy : int_px;
        bool is_upscale = (tsr_cfg.z > 0.01 && tsr_cfg.z < 0.99);
        vec3 curr = is_upscale ? sample_catmull_rom(curr_tex, v_uv, int_px) : textureLod(curr_tex, v_uv, 0.0).rgb;
        if (screen_px.w < 0.5) {
            if (is_upscale && tsr_cfg.w > 0.01) {
                vec3 n = textureLod(curr_tex, clamp(v_uv + vec2(0.0, -int_px.y), vec2(0.001), vec2(0.999)), 0.0).rgb;
                vec3 s = textureLod(curr_tex, clamp(v_uv + vec2(0.0,  int_px.y), vec2(0.001), vec2(0.999)), 0.0).rgb;
                vec3 e = textureLod(curr_tex, clamp(v_uv + vec2( int_px.x, 0.0), vec2(0.001), vec2(0.999)), 0.0).rgb;
                vec3 w = textureLod(curr_tex, clamp(v_uv + vec2(-int_px.x, 0.0), vec2(0.001), vec2(0.999)), 0.0).rgb;
                vec3 mn = min(curr, min(min(n, s), min(e, w)));
                vec3 mx = max(curr, max(max(n, s), max(e, w)));
                vec3 avg = (n + s + e + w) * 0.25;
                curr = clamp(curr + (curr - avg) * clamp(tsr_cfg.w, 0.0, 1.0) * 0.75, mn, mx);
            }
            out_hdr = vec4(max(curr, vec3(0.0)), 1.0);
            return;
        }

        // Pick closest-depth neighbor's velocity at internal resolution for clean foreground silhouette edges!
        vec2 best_uv = v_uv;
        float best_d = textureLod(depth_tex, v_uv, 0.0).r;
        for (int dy = -1; dy <= 1; dy++) {
            for (int dx = -1; dx <= 1; dx++) {
                vec2 nuv = clamp(v_uv + vec2(float(dx), float(dy)) * int_px, vec2(0.001), vec2(0.999));
                float nd = textureLod(depth_tex, nuv, 0.0).r;
                if (nd < best_d) { best_d = nd; best_uv = nuv; }
            }
        }
        vec2 vel = textureLod(vel_extra_tex, best_uv, 0.0).xy;
        vec2 prev_uv = v_uv - vel;
        if (prev_uv.x < 0.002 || prev_uv.x > 0.998 || prev_uv.y < 0.002 || prev_uv.y > 0.998) {
            out_hdr = vec4(max(curr, vec3(0.0)), 1.0);
            return;
        }

        // Karis-tonemapped 3x3 YCoCg variance neighborhood clamp at internal resolution
        vec3 m1 = vec3(0.0);
        vec3 m2 = vec3(0.0);
        for (int dy = -1; dy <= 1; dy++) {
            for (int dx = -1; dx <= 1; dx++) {
                vec3 s = textureLod(curr_tex, clamp(v_uv + vec2(float(dx), float(dy)) * int_px, vec2(0.001), vec2(0.999)), 0.0).rgb;
                vec3 st = rgb_to_ycocg(s / (1.0 + max(max(s.r, s.g), s.b)));
                m1 += st;
                m2 += st * st;
            }
        }
        m1 /= 9.0;
        vec3 sigma = sqrt(max(vec3(0.0), m2 / 9.0 - m1 * m1));
        float var_scale = is_upscale ? 1.50 : 1.25;
        vec3 cmin = m1 - sigma * var_scale;
        vec3 cmax = m1 + sigma * var_scale;

        vec3 hist = sample_catmull_rom(hist_tex, prev_uv, out_px);
        vec3 ht = rgb_to_ycocg(hist / (1.0 + max(max(hist.r, hist.g), hist.b)));
        vec3 h_clamped = ycocg_to_rgb(clamp(ht, cmin, cmax));
        vec3 ct = curr / (1.0 + max(max(curr.r, curr.g), curr.b));

        // TSR v2 Reactive Anti-Ghosting + Depth/Velocity Disocclusion Rejection + Flicker Dampening!
        float reactive_mask = clamp(textureLod(curr_tex, v_uv, 0.0).a, 0.0, 1.0);
        float center_d = textureLod(depth_tex, v_uv, 0.0).r;
        float depth_edge = smoothstep(0.002, 0.025, abs(center_d - best_d));
        vec2 prev_vel = textureLod(vel_extra_tex, prev_uv, 0.0).xy;
        float vel_disocc = smoothstep(1.5, 8.0, length((vel - prev_vel) / out_px));
        float disocc = clamp(max(depth_edge * 0.75, vel_disocc * 0.85), 0.0, 0.90);
        float luma_c = max(max(curr.r, curr.g), curr.b);
        float luma_h = max(max(h_clamped.r, h_clamped.g), h_clamped.b);
        float flicker = smoothstep(0.35, 1.5, abs(luma_c - luma_h) / max(0.05, luma_c + luma_h));
        float reactive = clamp(max(smoothstep(2.5, 8.0, luma_c) * 0.45, max(reactive_mask * 0.90, disocc)), 0.0, 0.95);
        float speed = length(vel / out_px);
        float base_alpha = is_upscale ? max(screen_px.z, 0.90) : screen_px.z;
        float alpha = clamp(mix(base_alpha, 0.16, clamp(speed * 0.08 + reactive + flicker * 0.25, 0.0, 1.0)), 0.15, 0.94);
        vec3 res_t = mix(ct, h_clamped, alpha);
        vec3 res = res_t / max(0.001, 1.0 - max(max(res_t.r, res_t.g), res_t.b));

        // Optional FidelityFX RCAS contrast-adaptive sharpening for crisp TSR sub-native upscale!
        if (tsr_cfg.w > 0.01) {
            vec3 hn = textureLod(hist_tex, clamp(prev_uv + vec2(0.0, -out_px.y), vec2(0.001), vec2(0.999)), 0.0).rgb;
            vec3 hs = textureLod(hist_tex, clamp(prev_uv + vec2(0.0,  out_px.y), vec2(0.001), vec2(0.999)), 0.0).rgb;
            vec3 he = textureLod(hist_tex, clamp(prev_uv + vec2( out_px.x, 0.0), vec2(0.001), vec2(0.999)), 0.0).rgb;
            vec3 hw = textureLod(hist_tex, clamp(prev_uv + vec2(-out_px.x, 0.0), vec2(0.001), vec2(0.999)), 0.0).rgb;
            vec3 rmn = min(res, min(min(hn, hs), min(he, hw)));
            vec3 rmx = max(res, max(max(hn, hs), max(he, hw)));
            vec3 ravg = (hn + hs + he + hw) * 0.25;
            res = clamp(res + (res - ravg) * clamp(tsr_cfg.w, 0.0, 1.0) * 0.55, rmn, rmx);
        }
        out_hdr = vec4(max(res, vec3(0.0)), 1.0);
    }
""";

// --- 6. Physical Circle-of-Confusion Bokeh Depth of Field (DoF) ---
let DOF_FS = """
    layout(location = 0) in vec2 v_uv;
    layout(location = 0) out vec4 out_hdr;
    layout(set = 2, binding = 0) uniform sampler2D hdr_tex;
    layout(set = 2, binding = 1) uniform sampler2D depth_tex;
    layout(set = 3, binding = 0) uniform DofUBO {
        vec4 screen_px; // x: 1/w, y: 1/h, z: near_z, w: far_z
        vec4 dof_cfg;   // x: focal_dist, y: aperture_scale, z: max_radius_px, w: enabled
    };

    float lin_depth(float d) {
        float n = screen_px.z;
        float f = screen_px.w;
        return (d >= 0.9999) ? f : (n * f) / max(f - d * (f - n), 0.0001);
    }

    float calc_coc(float z) {
        float fd = max(dof_cfg.x, 0.5);
        // Real depth-of-field focus zone keeps hero subjects 100% tack-sharp!
        float deadband = fd * 0.22;
        float err = max(0.0, abs(z - fd) - deadband);
        float coc = err / max(z, 0.35) * dof_cfg.y;
        return clamp(coc, 0.0, dof_cfg.z);
    }

    void main() {
        vec3 c0 = textureLod(hdr_tex, v_uv, 0.0).rgb;
        if (dof_cfg.w < 0.5) { out_hdr = vec4(c0, 1.0); return; }

        float z0 = lin_depth(textureLod(depth_tex, v_uv, 0.0).r);
        float coc0 = calc_coc(z0);
        if (coc0 < 0.4) { out_hdr = vec4(c0, 1.0); return; }

        // 24-tap Vogel Golden-Angle Bokeh Disc with background-leakage protection!
        vec3 acc = c0;
        float wsum = 1.0;
        const int TAPS = 24;
        for (int i = 0; i < TAPS; i++) {
            float r = sqrt((float(i) + 0.5) / float(TAPS)) * coc0;
            float ang = float(i) * 2.3999632;
            vec2 off = vec2(cos(ang), sin(ang)) * r * screen_px.xy;
            vec2 suv = clamp(v_uv + off, vec2(0.002), vec2(0.998));
            float zs = lin_depth(textureLod(depth_tex, suv, 0.0).r);
            float cocs = calc_coc(zs);
            // Reject sharp foreground bleeding onto blurred background (or accept soft foreground bokeh!)
            float w = (zs >= z0 - 0.15) ? 1.0 : clamp(cocs / max(coc0, 0.1), 0.0, 1.0);
            vec3 cs = textureLod(hdr_tex, suv, 0.0).rgb;
            // Subtle bokeh highlight weighting for creamy cinematic specular discs
            float lum_w = 1.0 + clamp(dot(cs, vec3(0.21, 0.72, 0.07)) * 0.15, 0.0, 1.5);
            acc += cs * (w * lum_w);
            wsum += w * lum_w;
        }
        out_hdr = vec4(acc / max(wsum, 0.001), 1.0);
    }
""";

// --- 7. 5-Mip Energy-Conserving Jimenez Karis-Weighted Pyramid Bloom ---
let BLOOM_DOWN_FS = """
    layout(location = 0) in vec2 v_uv;
    layout(location = 0) out vec4 out_bloom;
    layout(set = 2, binding = 0) uniform sampler2D src_tex;
    layout(set = 3, binding = 0) uniform BloomUBO {
        vec4 info; // x: 1/src_w, y: 1/src_h, z: threshold (only on mip 0), w: is_first_mip
    };

    vec3 karis_prefilter(vec3 c, float thresh, bool first) {
        c = min(c, vec3(32.0));
        if (!first) return c;
        float br = max(c.r, max(c.g, c.b));
        float knee = thresh * 0.5 + 0.001;
        float soft = clamp(br - thresh + knee, 0.0, 2.0 * knee);
        soft = (soft * soft) / (4.0 * knee);
        float contrib = max(soft, br - thresh) / max(br, 0.0001);
        return c * max(contrib, 0.0);
    }

    float karis_w(vec3 c) {
        float l = dot(c, vec3(0.2126, 0.7152, 0.0722));
        return 1.0 / (1.0 + l);
    }

    void main() {
        vec2 px = info.xy;
        bool first = info.w > 0.5;
        float th = info.z;

        // 13-tap CoD:AW / UE5 Jimenez Downsample filter (zero blocky ringing!)
        vec3 a = karis_prefilter(textureLod(src_tex, v_uv + vec2(-2.0, -2.0) * px, 0.0).rgb, th, first);
        vec3 b = karis_prefilter(textureLod(src_tex, v_uv + vec2( 0.0, -2.0) * px, 0.0).rgb, th, first);
        vec3 c = karis_prefilter(textureLod(src_tex, v_uv + vec2( 2.0, -2.0) * px, 0.0).rgb, th, first);
        vec3 d = karis_prefilter(textureLod(src_tex, v_uv + vec2(-1.0, -1.0) * px, 0.0).rgb, th, first);
        vec3 e = karis_prefilter(textureLod(src_tex, v_uv + vec2( 1.0, -1.0) * px, 0.0).rgb, th, first);
        vec3 f = karis_prefilter(textureLod(src_tex, v_uv + vec2(-2.0,  0.0) * px, 0.0).rgb, th, first);
        vec3 g = karis_prefilter(textureLod(src_tex, v_uv,                        0.0).rgb, th, first);
        vec3 h = karis_prefilter(textureLod(src_tex, v_uv + vec2( 2.0,  0.0) * px, 0.0).rgb, th, first);
        vec3 i = karis_prefilter(textureLod(src_tex, v_uv + vec2(-1.0,  1.0) * px, 0.0).rgb, th, first);
        vec3 j = karis_prefilter(textureLod(src_tex, v_uv + vec2( 1.0,  1.0) * px, 0.0).rgb, th, first);
        vec3 k = karis_prefilter(textureLod(src_tex, v_uv + vec2(-2.0,  2.0) * px, 0.0).rgb, th, first);
        vec3 l = karis_prefilter(textureLod(src_tex, v_uv + vec2( 0.0,  2.0) * px, 0.0).rgb, th, first);
        vec3 m = karis_prefilter(textureLod(src_tex, v_uv + vec2( 2.0,  2.0) * px, 0.0).rgb, th, first);

        vec3 g0 = (d + e + i + j) * 0.25;
        vec3 g1 = (a + b + f + g) * 0.25;
        vec3 g2 = (b + c + g + h) * 0.25;
        vec3 g3 = (f + g + k + l) * 0.25;
        vec3 g4 = (g + h + l + m) * 0.25;

        if (first) {
            // Karis average eliminates firefly pulsing on specular glints!
            float w0 = karis_w(g0) * 0.5;
            float w1 = karis_w(g1) * 0.125;
            float w2 = karis_w(g2) * 0.125;
            float w3 = karis_w(g3) * 0.125;
            float w4 = karis_w(g4) * 0.125;
            vec3 res = (g0 * w0 + g1 * w1 + g2 * w2 + g3 * w3 + g4 * w4) / max(w0 + w1 + w2 + w3 + w4, 0.0001);
            out_bloom = vec4(res, 1.0);
        } else {
            out_bloom = vec4(g0 * 0.5 + (g1 + g2 + g3 + g4) * 0.125, 1.0);
        }
    }
""";

let BLOOM_UP_FS = """
    layout(location = 0) in vec2 v_uv;
    layout(location = 0) out vec4 out_bloom;
    layout(set = 2, binding = 0) uniform sampler2D lo_tex;
    layout(set = 2, binding = 1) uniform sampler2D hi_tex;
    layout(set = 3, binding = 0) uniform BloomUBO {
        vec4 info; // x: radius_x, y: radius_y, z: blend_weight, w: unused
    };

    void main() {
        vec2 r = info.xy;
        // 9-tap tent filter upsample -> silky smooth wide photographic glare!
        vec3 s = textureLod(lo_tex, v_uv + vec2(-r.x, -r.y), 0.0).rgb * 1.0
               + textureLod(lo_tex, v_uv + vec2( 0.0, -r.y), 0.0).rgb * 2.0
               + textureLod(lo_tex, v_uv + vec2( r.x, -r.y), 0.0).rgb * 1.0
               + textureLod(lo_tex, v_uv + vec2(-r.x,  0.0), 0.0).rgb * 2.0
               + textureLod(lo_tex, v_uv,                    0.0).rgb * 4.0
               + textureLod(lo_tex, v_uv + vec2( r.x,  0.0), 0.0).rgb * 2.0
               + textureLod(lo_tex, v_uv + vec2(-r.x,  r.y), 0.0).rgb * 1.0
               + textureLod(lo_tex, v_uv + vec2( 0.0,  r.y), 0.0).rgb * 2.0
               + textureLod(lo_tex, v_uv + vec2( r.x,  r.y), 0.0).rgb * 1.0;
        vec3 base = textureLod(hi_tex, v_uv, 0.0).rgb;
        out_bloom = vec4(base + (s / 16.0) * info.z, 1.0);
    }
""";

// --- 8. Cinema Filmic Grading: AgX Punchy (Blender 4.0+) / Khronos PBR Neutral / ACES + CAS ---
// Hash discrete pixel and rain cell coordinates before applying the
// continuous intensity controls. Keep the one-second grain cycle.
let CAMERA_NOISE = """
    float film_sample(ivec2 pixel, float time_sec) {
        // Avoid folding fract(-t) to fract(t) on D3D. Round down in
        // signed time, then wrap the phase into a 24-bit cycle.
        float ticks = fract(abs(time_sec)) * 16777216.0;
        uint phase = time_sec < 0.0 ? ((0u - uint(ceil(ticks))) & 16777215u) : uint(ticks);
        return lattice_value(pixel, 1013904223u ^ phase);
    }

    float rain_sample(ivec2 cell, int layer) {
        return lattice_value(cell + ivec2(layer * 37), 1664525u);
    }
""";

let TONEMAP_FS = """
    layout(location = 0) in vec2 v_uv;
    layout(location = 0) out vec4 out_ldr;

    layout(set = 2, binding = 0) uniform sampler2D hdr_tex;
    layout(set = 2, binding = 1) uniform sampler2D bloom_tex;

    layout(set = 2, binding = 2) uniform sampler2D depth_tex;
    layout(set = 2, binding = 3) uniform sampler2D vel_tex;
    layout(set = 3, binding = 0) uniform Post {
        vec4 params;      // x: exposure, y: bloom_strength, z: flash_boost, w: debug_mode
        vec4 screen_info; // x: 1/w, y: 1/h, z: weather, w: time_sec
        vec4 grade_cfg;   // x: tonemapper (0=AgX, 1=PBRNeutral, 2=ACES), y: cas_str, z: vignette, w: motion_blur_str
        vec4 cine_cfg;    // x: chromatic_aberration, y: lens_distortion, z: film_grain, w: lens_flare_strength (Wave 9 T2 + Wave 12 X1)
        vec4 grade_bal;   // x: temperature (-1..1), y: tint (-1..1), z: saturation (0..2), w: contrast (0.5..2) (Wave 13 Y1)
        vec4 grade_gain;  // xyz: gain_rgb (0.2..2.0), w: grade_enabled (>0.5 active, 0.0 bit-identical off) (Wave 13 Y1)
        vec4 cam_fwd;
        vec4 cam_right;
        vec4 cam_up;    // xyz: camera up, w: linear UNORM8 destination
        vec4 eye_pos;
        vec4 glass_origin;
        vec4 glass_x;
        vec4 glass_y;
        vec4 access_cfg;  // x: cvd_mode (0..3), y: cvd_strength, z: outline_strength, w: outline_depth_thresh (Wave 18 AD1)
        vec4 beads[64];
    };

    float luma_of(vec3 c) { return dot(c, vec3(0.2126, 0.7152, 0.0722)); }

    // Troy Sobotka / Blender 4.0+ AgX Filmic Tone Mapping (natural highlight desaturation & deep blacks!)
    vec3 agx_default_contrast(vec3 x) {
        vec3 x2 = x * x;
        vec3 x4 = x2 * x2;
        return + 15.5     * x4 * x2
               - 40.14    * x4 * x
               + 31.96    * x4
               - 6.868    * x2 * x
               + 0.4298   * x2
               + 0.1191   * x
               - 0.00232;
    }

    vec3 agx_tonemap(vec3 val) {
        const mat3 agx_mat = mat3(
            0.842479062253094, 0.0423282422610123, 0.0423756549057051,
            0.0784335999999992, 0.878468636469772, 0.0784336,
            0.0792237451477643, 0.0791661274605434, 0.879142973793104
        );
        const mat3 agx_mat_inv = mat3(
            1.19687900512017, -0.0528968517574562, -0.0529716355144438,
           -0.0980208811401368, 1.15190312990417, -0.0980434501171241,
           -0.0990297440797205, -0.0989611768448433, 1.15107367264116
        );
        val = max(val, vec3(1e-6));
        val = agx_mat * val;
        val = clamp(log2(val), -12.47393, 4.026069);
        val = (val - (-12.47393)) / (4.026069 - (-12.47393));
        val = agx_default_contrast(val);
        val = agx_mat_inv * val;
        val = clamp(val, 0.0, 1.0);
        // Official Blender 4.0+ AgX Punchy Look in sRGB + agxEotf back to display-linear (fixes double-gamma!)
        float l = luma_of(val);
        val = pow(max(val, vec3(0.0)), vec3(1.08));
        val = clamp(mix(vec3(l), val, 1.14), 0.0, 1.0);
        // agxEotf: convert AgX sRGB curve back to linear so final pow(1/2.2) encodes sRGB exactly ONCE!
        return pow(max(val, vec3(0.0)), vec3(2.2));
    }

    // Khronos PBR Neutral Tone Mapper (true-to-albedo product & architectural color fidelity)
    vec3 pbr_neutral_tonemap(vec3 color) {
        const float start_c = 0.8 - 0.04;
        const float desat = 0.15;
        float x = min(color.r, min(color.g, color.b));
        float offset = (x < 0.08) ? (x - 6.25 * x * x) : 0.04;
        color -= offset;
        float peak = max(color.r, max(color.g, color.b));
        if (peak < start_c) return clamp(color, 0.0, 1.0);
        float d = 1.0 - start_c;
        float new_peak = 1.0 - d * d / (peak + d - start_c);
        color *= new_peak / peak;
        float g = 1.0 - 1.0 / (desat * (peak - new_peak) + 1.0);
        return clamp(mix(color, vec3(new_peak), g), 0.0, 1.0);
    }

    vec3 aces_tonemap(vec3 x) {
        return clamp((x * (2.51 * x + 0.03)) / (x * (2.43 * x + 0.59) + 0.14), 0.0, 1.0);
    }

    vec4 display_color(vec3 rgb) {
        vec4 color = vec4(rgb, 1.0);
        return (cam_up.w > 0.5) ? encode_unorm8(color) : color;
    }

    void main() {
        int dbg = int(params.w + 0.5);
        int weather = int(screen_info.z + 0.5);
        vec2 px = screen_info.xy;
        vec2 centered = v_uv * 2.0 - 1.0;
        float r2 = dot(centered, centered);
        vec2 uv_s = (dbg == 0 && abs(cine_cfg.y) > 0.0001)
            ? clamp(vec2(0.5) + (v_uv - vec2(0.5)) * (1.0 + cine_cfg.y * r2), vec2(0.001), vec2(0.999))
            : v_uv;

        vec3 cM = textureLod(hdr_tex, uv_s, 0.0).rgb;
        if (dbg >= 1) {
            // Pure diagnostic AOV display (sRGB gamma only, un-bloomed & un-graded!)
            out_ldr = display_color(pow(clamp(cM, 0.0, 1.0), vec3(1.0 / 2.2)));
            return;
        }

        // Perceptual Subpixel Morphological Anti-Aliasing (FXAA-lite) + Selective FidelityFX CAS Micro-Sharpening
        // Eliminates staircase aliasing on thin balcony ironwork, pine needles & car chrome while keeping textures crisp!
        vec3 cN  = textureLod(hdr_tex, v_uv + vec2( 0.0, -px.y), 0.0).rgb;
        vec3 cS  = textureLod(hdr_tex, v_uv + vec2( 0.0,  px.y), 0.0).rgb;
        vec3 cW  = textureLod(hdr_tex, v_uv + vec2(-px.x,  0.0), 0.0).rgb;
        vec3 cE  = textureLod(hdr_tex, v_uv + vec2( px.x,  0.0), 0.0).rgb;
        vec3 cNW = textureLod(hdr_tex, v_uv + vec2(-px.x, -px.y), 0.0).rgb;
        vec3 cNE = textureLod(hdr_tex, v_uv + vec2( px.x, -px.y), 0.0).rgb;
        vec3 cSW = textureLod(hdr_tex, v_uv + vec2(-px.x,  px.y), 0.0).rgb;
        vec3 cSE = textureLod(hdr_tex, v_uv + vec2( px.x,  px.y), 0.0).rgb;

        float lM  = luma_of(cM  / (1.0 + cM));
        float lN  = luma_of(cN  / (1.0 + cN));
        float lS  = luma_of(cS  / (1.0 + cS));
        float lW  = luma_of(cW  / (1.0 + cW));
        float lE  = luma_of(cE  / (1.0 + cE));
        float lNW = luma_of(cNW / (1.0 + cNW));
        float lNE = luma_of(cNE / (1.0 + cNE));
        float lSW = luma_of(cSW / (1.0 + cSW));
        float lSE = luma_of(cSE / (1.0 + cSE));

        float lMin = min(lM, min(min(lN, lS), min(lW, lE)));
        float lMax = max(lM, max(max(lN, lS), max(lW, lE)));
        float lRange = lMax - lMin;

        vec3 hdr = cM;
        float is_edge = 0.0;
        // Grow the filter continuously from the unfiltered center. A small
        // change in HDR contrast must not switch the entire sampling footprint.
        float edge_start = max(0.032, lMax * 0.125);
        if (lRange > edge_start) {
            float coverage = smoothstep(edge_start, 2.0 * edge_start, lRange);
            // A thin highlight can reach a cardinal neighbor without
            // reaching either diagonal. Estimate the tangent from the
            // complete Sobel stencil so diagonal noise cannot steer both
            // taps across that edge. Preserve the gain on linear ramps.
            vec2 corners = vec2((lSW - lNW) + (lSE - lNE),
                                (lNW - lNE) + (lSW - lSE));
            vec2 dir = 0.5 * corners + vec2(lS - lN, lW - lE);
            float dir_red = max((lNW + lNE + lSW + lSE) * 0.03125, 0.0078125);
            // Limit the footprint with one scale. Clamping each component
            // independently rotates nearly axial spans across the edge.
            float minor = min(abs(dir.x), abs(dir.y));
            float major = max(abs(dir.x), abs(dir.y));
            // Around an isolated peak the contrast can be large while
            // the gradient nearly cancels. Scale down the three-pixel
            // span in proportion to the remaining directional signal.
            dir = (dir / max(minor + dir_red, max(major, lRange) / 3.0)) * px;
            vec3 a1 = 0.5 * (textureLod(hdr_tex, clamp(v_uv + dir * (1.0 / 3.0 - 0.5), vec2(0.001), vec2(0.999)), 0.0).rgb
                           + textureLod(hdr_tex, clamp(v_uv + dir * (2.0 / 3.0 - 0.5), vec2(0.001), vec2(0.999)), 0.0).rgb);
            vec3 a2 = 0.5 * a1 + 0.25 * (textureLod(hdr_tex, clamp(v_uv + dir * -0.5, vec2(0.001), vec2(0.999)), 0.0).rgb
                                       + textureLod(hdr_tex, clamp(v_uv + dir *  0.5, vec2(0.001), vec2(0.999)), 0.0).rgb);
            float l2 = luma_of(a2 / (1.0 + a2));
            // Reject out-of-envelope wide taps and fade them in as their
            // luma moves into the interior of the neighborhood range.
            float margin = min(l2 - lMin, lMax - l2);
            float wide = smoothstep(0.0, 0.25 * lRange, margin);
            hdr = mix(cM, mix(a1, a2, wide), coverage);
            is_edge = coverage * smoothstep(0.04, 0.14, lRange);
        }
        if (grade_cfg.y > 0.01) {
            // Strictly neighborhood-clamped CAS: sharpens surface micro-detail while MATHEMATICALLY preventing bright sky halos on dark conifers!
            float gate = smoothstep(0.016, 0.055, lRange) * (1.0 - smoothstep(0.11, 0.26, lRange)) * (1.0 - is_edge * 0.85);
            vec3 mn = min(hdr, min(min(cN, cS), min(cW, cE)));
            vec3 mx = max(hdr, max(max(cN, cS), max(cW, cE)));
            vec3 amp = clamp(min(mn, 2.0 - mx) / max(mx, vec3(0.001)), 0.0, 1.0);
            vec3 w = -sqrt(amp) * (grade_cfg.y * gate);
            hdr = clamp((hdr + (cN + cS + cW + cE) * w) / (1.0 + 4.0 * w), mn, mx);
        }

        // Project the camera ray onto the moving windshield. Keep foreground
        // geometry (dashboard, blade, instruments) dry using the scene depth.
        bool outside = true;
        if (dbg == 0 && weather == 1 && glass_origin.w > 0.5) {
            vec3 ray = cam_fwd.xyz + (centered.x * cam_right.xyz * cam_right.w - centered.y * cam_up.xyz) * cam_fwd.w;
            vec3 n = cross(glass_x.xyz, glass_y.xyz);
            float z = dot(eye_pos.xyz - glass_origin.xyz, n) / max(0.001, -dot(ray, n));
            vec3 p = eye_pos.xyz + ray * z - glass_origin.xyz;
            vec2 pane = vec2(dot(p, glass_x.xyz), dot(p, glass_y.xyz));
            float raw = texture(depth_tex, v_uv).r;
            float depth = eye_pos.w * 280.0 / max(0.001, 280.0 - raw * (280.0 - eye_pos.w));
            outside = z > 0.0 && depth > z && abs(pane.x) < 0.553 - pane.y * 0.16
                      && pane.y > -0.222 && pane.y < 0.315;
            if (outside) {
                for (int i = 0; i < min(int(glass_x.w), 64); ++i) {
                    vec4 bead = beads[i];
                    vec2 delta = pane - bead.xy;
                    if (abs(delta.x) > bead.z) continue;
                    vec2 q = delta / (bead.z * vec2(1.0, 1.0 + min(0.62, bead.w * 0.8)));
                    float d = dot(q, q);
                    if (d > 1.0) continue;
                    vec2 lens = q * vec2(-0.008, 0.012) * (0.5 + 0.5 * sqrt(1.0 - d));
                    vec3 refracted = textureLod(hdr_tex, clamp(v_uv + lens, vec2(0.0), vec2(1.0)), 0.0).rgb;
                    float glint = exp(-28.0 * dot(q - vec2(-0.28, 0.48), q - vec2(-0.28, 0.48)));
                    float rim = smoothstep(0.32, 0.92, d);
                    vec3 wet = refracted * (1.05 - rim * 0.53) + vec3(0.67, 0.79, 0.91) * (glint + 0.14 * rim);
                    hdr = mix(hdr, wet, 1.0 - smoothstep(0.7, 1.0, d));
                }
            }
        }
        // Driving storm rain sheets in Overcast Storm preset
        vec3 rain_add = vec3(0.0);
        if (weather == 1 && outside) {
            float t = screen_info.w;
            for (int layer = 0; layer < 2; layer++) {
                float sc = (layer == 0) ? 1.0 : 1.75;
                vec2 ruv = vec2(v_uv.x * 88.0 * sc + v_uv.y * 16.0 * sc, v_uv.y * 10.0 * sc - t * (14.0 + layer * 6.0));
                vec2 cell = floor(ruv);
                vec2 f = fract(ruv);
                float h = rain_sample(ivec2(cell), layer);
                if (h > 0.84) {
                    float x_d = abs(f.x - fract(h * 17.3));
                    float streak = (1.0 - smoothstep(0.0, 0.10, x_d)) * smoothstep(0.0, 0.25, f.y) * (1.0 - smoothstep(0.55, 1.0, f.y));
                    rain_add += vec3(0.55, 0.66, 0.78) * streak * ((layer == 0) ? 0.30 : 0.16);
                }
            }
        }

        // Optional Velocity-Buffer Per-Object Motion Blur (opt-in via grade_cfg.w > 0.001, zero impact when disabled!)
        if (grade_cfg.w > 0.001) {
            vec2 vel = textureLod(vel_tex, v_uv, 0.0).xy * grade_cfg.w;
            float vlen = length(vel);
            float max_v = max(px.x, px.y) * 24.0;
            if (vlen > max(px.x, px.y) * 0.35) {
                vec2 vdir = vel * min(1.0, max_v / max(vlen, 0.00001));
                vec3 mb_acc = hdr;
                for (int k = 1; k <= 7; k++) {
                    float t_s = (float(k) / 7.0 - 0.5);
                    mb_acc += textureLod(hdr_tex, clamp(v_uv + vdir * t_s, vec2(0.001), vec2(0.999)), 0.0).rgb;
                }
                hdr = mb_acc * 0.125;
            }
        }

        // Subtle radial lens chromatic dispersion (+ opt-in CineCamera optical dispersion via cine_cfg.x) + warm film halation!
        float ca_px = 0.36 + max(0.0, cine_cfg.x) * 8.0;
        float ca_mix = (cine_cfg.x > 0.001) ? clamp(0.45 + cine_cfg.x * 0.55, 0.45, 1.0) : 0.45;
        vec2 ca_off = centered * r2 * px * ca_px;
        // Apply only the lens displacement to the filtered result. Blending
        // in unfiltered radiance undoes AA and motion blur in red and blue
        // even at the optical center, tinting neutral edges green.
        vec2 displaced = vec2(textureLod(hdr_tex, clamp(uv_s + ca_off, vec2(0.001), vec2(0.999)), 0.0).r,
                              textureLod(hdr_tex, clamp(uv_s - ca_off, vec2(0.001), vec2(0.999)), 0.0).b);
        hdr.rb = mix(hdr.rb, max(vec2(0.0), hdr.rb + (displaced - cM.rb)), ca_mix);
        vec3 bloom = textureLod(bloom_tex, uv_s, 0.0).rgb;
        vec3 halation = bloom * vec3(1.18, 0.94, 0.78);
        vec3 lens_flare = vec3(0.0);
        if (cine_cfg.w > 0.001) {
            // Wave 12 X1: Zero-handle 5-ghost symmetric chromatic flare + 7-tap horizontal anamorphic streak from bloom_tex
            vec2 ghost_vec = (vec2(0.5) - uv_s) * 0.36;
            vec2 ghost_dir = normalize(ghost_vec + vec2(1e-5, 0.0));
            vec3 ghosts = vec3(0.0);
            for (int g = 0; g < 5; g++) {
                float gf = float(g) + 0.65;
                vec2 g_uv = clamp(uv_s + ghost_vec * gf, vec2(0.002), vec2(0.998));
                float gw = pow(clamp(1.0 - length(vec2(0.5) - g_uv) * 1.35, 0.0, 1.0), 1.8);
                vec3 gc;
                gc.r = textureLod(bloom_tex, clamp(g_uv + ghost_dir * px * 5.0, vec2(0.002), vec2(0.998)), 0.0).r;
                gc.g = textureLod(bloom_tex, g_uv, 0.0).g;
                gc.b = textureLod(bloom_tex, clamp(g_uv - ghost_dir * px * 5.0, vec2(0.002), vec2(0.998)), 0.0).b;
                vec3 tint = mix(vec3(0.75, 0.95, 1.30), vec3(1.25, 0.92, 0.68), float(g) * 0.25);
                ghosts += max(gc - vec3(0.05), vec3(0.0)) * gw * tint;
            }
            vec3 streak = vec3(0.0);
            for (int s = -3; s <= 3; s++) {
                vec2 s_uv = clamp(uv_s + vec2(float(s) * 0.045, 0.0), vec2(0.002), vec2(0.998));
                float sw = exp(-abs(float(s)) * 0.42);
                streak += max(textureLod(bloom_tex, s_uv, 0.0).rgb - vec3(0.04), vec3(0.0)) * sw;
            }
            lens_flare = (ghosts * 0.55 + streak * vec3(0.58, 0.92, 1.38) * 0.28) * cine_cfg.w;
        }
        float exp_mult = params.x + params.z * 0.30;
        vec3 col = (hdr + mix(bloom, halation, 0.38) * params.y + lens_flare + rain_add) * exp_mult;

        if (grade_gain.w > 0.5) {
            // Wave 13 Y1: Zero-handle Filmic Color Grading (White Balance + ACEScc 0.18 Pivot Contrast + Luma Saturation + Color Wheel Gain)
            vec3 wb = vec3(1.0 + grade_bal.x * 0.32 + grade_bal.y * 0.12,
                           1.0 - grade_bal.y * 0.18,
                           1.0 - grade_bal.x * 0.32 + grade_bal.y * 0.12);
            col = max(vec3(0.0), col * max(wb, vec3(0.25)));
            col = max(vec3(0.0), (col - vec3(0.18)) * grade_bal.w + vec3(0.18));
            float gluma = luma_of(col);
            col = max(vec3(0.0), mix(vec3(gluma), col, grade_bal.z));
            col *= max(grade_gain.xyz, vec3(0.1));
        }

        int tm = int(grade_cfg.x + 0.5);
        if (tm == 1) { col = pbr_neutral_tonemap(col); }
        else if (tm == 2) { col = aces_tonemap(col); }
        else { col = agx_tonemap(col); }

        // Subtle physical camera vignette + blue-noise anti-banding dither (zero lifted blacks!)
        float vig = 1.0 - r2 * (grade_cfg.z + params.z * 0.10);
        col *= clamp(vig, 0.55, 1.0);
        float grain_amp = 0.0028 + max(0.0, cine_cfg.z) * 0.085;
        float grain = (film_sample(ivec2(gl_FragCoord.xy), screen_info.w) - 0.5) * grain_amp;
        col = clamp(pow(max(col, vec3(0.0)), vec3(1.0 / 2.2)) + grain, 0.0, 1.0);

        // Wave 18 AD1: Zero-handle Post-Process Depth Sobel Outline + Viénot/Machado CVD Colorblind Accessibility (0 when disabled!)
        if (access_cfg.z > 0.001) {
            float dc = textureLod(depth_tex, uv_s, 0.0).r;
            float dl = textureLod(depth_tex, clamp(uv_s - vec2(px.x, 0.0), vec2(0.001), vec2(0.999)), 0.0).r;
            float dr = textureLod(depth_tex, clamp(uv_s + vec2(px.x, 0.0), vec2(0.001), vec2(0.999)), 0.0).r;
            float du = textureLod(depth_tex, clamp(uv_s - vec2(0.0, px.y), vec2(0.001), vec2(0.999)), 0.0).r;
            float dd = textureLod(depth_tex, clamp(uv_s + vec2(0.0, px.y), vec2(0.001), vec2(0.999)), 0.0).r;
            float grad = max(max(abs(dc - dl), abs(dc - dr)), max(abs(dc - du), abs(dc - dd)));
            float edge = smoothstep(access_cfg.w, access_cfg.w * 2.5, grad);
            col = mix(col, vec3(0.15, 0.95, 1.0), edge * access_cfg.z);
        }
        if (access_cfg.x >= 0.5 && access_cfg.y > 0.001) {
            int cm = int(access_cfg.x + 0.5);
            vec3 sim = col;
            if (cm == 1) {
                sim = vec3(col.r * 0.625 + col.g * 0.375, col.r * 0.700 + col.g * 0.300, col.g * 0.300 + col.b * 0.700);
            } else if (cm == 2) {
                sim = vec3(col.r * 0.567 + col.g * 0.433, col.r * 0.558 + col.g * 0.442, col.g * 0.242 + col.b * 0.758);
            } else {
                sim = vec3(col.r * 0.950 + col.g * 0.050, col.g * 0.433 + col.b * 0.567, col.g * 0.475 + col.b * 0.525);
            }
            col = clamp(mix(col, sim, access_cfg.y), 0.0, 1.0);
        }
        out_ldr = display_color(col);
    }
""";

// --- 9. GPU 64-Bin Log-Luminance Histogram + Exponential Eye Adaptation (Auto-Exposure) ---
let AUTO_EXPOSURE_HIST_CS = """
    layout(local_size_x = 8, local_size_y = 8, local_size_z = 1) in;

    layout(set = 0, binding = 0) uniform sampler2D u_hdr;
    layout(set = 1, binding = 0) buffer HistBuf { uint bins[]; }; // 64 bins
    layout(set = 2, binding = 0) uniform AutoExpHistUBO {
        vec4 cfg; // x: w, y: h, z: min_log2 (-8.0), w: inv_log_range (1/14.0)
    };

    void main() {
        ivec2 px = ivec2(gl_GlobalInvocationID.xy) * 2;
        int w = int(cfg.x + 0.5);
        int h = int(cfg.y + 0.5);
        if (px.x >= w || px.y >= h) return;
        vec2 uv = (vec2(px) + 0.5) / vec2(float(w), float(h));
        vec3 c = textureLod(u_hdr, uv, 0.0).rgb;
        float lum = dot(c, vec3(0.2126, 0.7152, 0.0722));
        uint bin = 0u;
        if (lum > 0.0005) {
            float log_l = clamp((log2(lum) - cfg.z) * cfg.w, 0.0, 1.0);
            bin = min(63u, 1u + uint(log_l * 62.0));
        }
        atomicAdd(bins[bin], 1u);
    }
""";

let AUTO_EXPOSURE_ADAPT_CS = """
    layout(local_size_x = 1, local_size_y = 1, local_size_z = 1) in;

    layout(set = 0, binding = 0) readonly buffer HistBuf { uint bins[]; };
    layout(set = 1, binding = 0) buffer ExpState { vec4 state[]; }; // [0]: x=ev, y=mult, z=avg_lum, w=frames
    layout(set = 2, binding = 0) uniform AutoExpAdaptUBO {
        vec4 cfg;   // x: min_log2, y: log_range, z: dt, w: adapt_speed
        vec4 clamp_cfg; // x: min_ev, y: max_ev, z: key_val (0.18), w: unused
    };

    void main() {
        float w_sum = 0.0;
        float bin_sum = 0.0;
        for (uint i = 1u; i < 64u; i++) {
            float cnt = float(bins[i]);
            w_sum += cnt * float(i);
            bin_sum += cnt;
        }
        // Safe all-black fallback (never divides by zero!)
        float avg_lum = (bin_sum > 0.5)
                      ? exp2(((w_sum / bin_sum) - 1.0) / 62.0 * cfg.y + cfg.x)
                      : clamp_cfg.z;
        float target_mult = clamp_cfg.z / max(avg_lum, 0.001);
        float target_ev = clamp(log2(max(target_mult, 0.001)), clamp_cfg.x, clamp_cfg.y);

        vec4 prev = state[0u];
        float cur_ev = (prev.w < 0.5)
                     ? target_ev
                     : mix(prev.x, target_ev, clamp(1.0 - exp(-cfg.z * cfg.w), 0.02, 1.0));
        cur_ev = clamp(cur_ev, clamp_cfg.x, clamp_cfg.y);
        state[0u] = vec4(cur_ev, exp2(cur_ev), avg_lum, prev.w + 1.0);
    }
""";

// --- 10. Separable Screen-Space Burley Subsurface Scattering (SSSS Skin Diffusion Profile, Q1) ---
let SSSS_BURLEY_CS = """
    layout(local_size_x = 8, local_size_y = 8, local_size_z = 1) in;

    layout(set = 0, binding = 0) uniform sampler2D u_hdr;
    layout(set = 0, binding = 1) uniform sampler2D u_depth;
    layout(rgba16f, set = 1, binding = 0) writeonly uniform image2D u_out_hdr;
    layout(set = 2, binding = 0) uniform SsssUBO {
        vec4 cfg; // x: w, y: h, z: dir_x (1/0), w: dir_y (0/1)
    };

    void main() {
        ivec2 px = ivec2(gl_GlobalInvocationID.xy);
        int w = int(cfg.x + 0.5);
        int h = int(cfg.y + 0.5);
        if (px.x >= w || px.y >= h) return;

        vec2 inv = vec2(1.0 / float(w), 1.0 / float(h));
        vec2 uv = (vec2(px) + 0.5) * inv;
        vec4 c0 = textureLod(u_hdr, uv, 0.0);
        float d0 = textureLod(u_depth, uv, 0.0).r;
        if (d0 >= 0.999) {
            imageStore(u_out_hdr, px, c0);
            return;
        }
        // Burley skin diffusion profile: wider red channel falloff than green/blue!
        vec3 acc = c0.rgb * vec3(0.42, 0.54, 0.66);
        vec3 wsum = vec3(0.42, 0.54, 0.66);
        vec2 step_uv = vec2(cfg.z, cfg.w) * inv;
        for (int k = -3; k <= 3; k++) {
            if (k == 0) continue;
            vec2 suv = clamp(uv + step_uv * (float(k) * 1.5), vec2(0.001), vec2(0.999));
            float ds = textureLod(u_depth, suv, 0.0).r;
            if (abs(ds - d0) > 0.004) continue; // Strict depth-edge guard prevents silhouette bleed!
            float ak = abs(float(k));
            vec3 bk = exp(-vec3(0.55, 1.05, 1.65) * ak);
            acc += textureLod(u_hdr, suv, 0.0).rgb * bk;
            wsum += bk;
        }
        imageStore(u_out_hdr, px, vec4(acc / max(wsum, vec3(0.0001)), c0.a));
    }
""";
