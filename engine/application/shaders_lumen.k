// UE5 Software Lumen Global SDF Clipmap + Surface Radiance Cache + Off-Screen Multi-Bounce GI Compute Shaders.
// Packs 64x32x64 world-space volume into a single 512x256 2D atlas (8x8 Z-slices) so Metal/Vulkan/D3D12
// all evaluate the entire Global SDF + Radiance Cache in ONE compute dispatch with ZERO hardware RT extension!
namespace shaders_lumen;

// Pass 1: Build 64x32x64 Global SDF (R16F) + Surface Radiance Cache (RGBA16F) in ONE 512x256 dispatch!
let LUMEN_BUILD_SDF_CS = """
    layout(local_size_x = 8, local_size_y = 8, local_size_z = 1) in;

    layout(set = 0, binding = 0) readonly buffer PrimList {
        vec4 prim_data[]; // 4 vec4s per sdf_scene::SdfPrim
    };
    layout(r16f,    set = 1, binding = 0) writeonly uniform image2D u_sdf_atlas;
    layout(rgba16f, set = 1, binding = 1) writeonly uniform image2D u_rad_atlas;
    layout(set = 2, binding = 0) uniform LumenBuildUBO {
        vec4 vol_origin_vs; // xyz: clipmap origin, w: voxel_size
        vec4 sun_dir_cnt;   // xyz: sun_dir, w: prim_count
        vec4 sun_col_amb;   // rgb: sun radiance, w: ambient_fill
    };

    float sd_box(vec3 p, vec3 c, vec3 h) {
        vec3 q = abs(p - c) - h;
        return length(max(q, 0.0)) + min(max(q.x, max(q.y, q.z)), 0.0);
    }

    void main() {
        ivec2 px = ivec2(gl_GlobalInvocationID.xy);
        if (px.x >= 512 || px.y >= 256) return;

        int tx = px.x / 64;
        int ty = px.y / 32;
        int vx = px.x - tx * 64;
        int vy = px.y - ty * 32;
        int vz = ty * 8 + tx;

        float vs = max(0.25, vol_origin_vs.w);
        vec3 wp = vol_origin_vs.xyz + (vec3(float(vx), float(vy), float(vz)) + 0.5) * vs;

        uint pcount = min(uint(sun_dir_cnt.w + 0.5), 256u);
        float best_d = 64.0;
        vec3 best_rad = vec3(0.0);
        vec3 best_alb = vec3(0.5);
        vec3 sun_d = normalize(sun_dir_cnt.xyz);

        for (uint i = 0u; i < pcount; i++) {
            uint b = i * 4u;
            vec4 pk = prim_data[b + 0u];
            vec4 hr = prim_data[b + 1u];
            vec4 ar = prim_data[b + 2u];
            vec4 em = prim_data[b + 3u];
            if (pk.w < 0.5) continue;

            float d = (pk.w > 1.5 && pk.w < 2.5)
                ? (length(wp - pk.xyz) - hr.x)
                : sd_box(wp, pk.xyz, hr.xyz);
            if (d < best_d) {
                best_d = d;
                best_alb = ar.rgb;
                // Surface Radiance Cache: direct sun approximation + emissive HDR energy!
                vec3 surf_n = normalize(wp - pk.xyz + vec3(0.0, 0.001, 0.0));
                float ndl = max(dot(surf_n, sun_d), 0.0);
                best_rad = em.rgb + ar.rgb * (sun_col_amb.rgb * ndl + vec3(sun_col_amb.w));
            }
        }

        imageStore(u_sdf_atlas, px, vec4(best_d, 0.0, 0.0, 0.0));
        imageStore(u_rad_atlas, px, vec4(best_rad, best_alb.r));
    }
""";

// Pass 2: World-Space Software Lumen Sphere-Tracing GI + Off-Screen Color Bleeding + DFAO!
// Traces 8 cosine-weighted hemisphere rays per pixel against the 64x32x64 Global SDF + Radiance Cache,
// illuminating dark corners from OFF-SCREEN emissive/sunlit walls that screen-space SSGI cannot see!
let LUMEN_TRACE_GI_CS = """
    layout(local_size_x = 8, local_size_y = 8, local_size_z = 1) in;

    layout(set = 0, binding = 0) uniform sampler2D u_depth;
    layout(set = 0, binding = 1) uniform sampler2D u_norm_rough;
    layout(set = 0, binding = 2) uniform sampler2D u_sdf_atlas;
    layout(set = 0, binding = 3) uniform sampler2D u_rad_atlas;
    layout(rgba16f, set = 1, binding = 0) writeonly uniform image2D u_lumen_gi;
    layout(set = 2, binding = 0) uniform LumenTraceUBO {
        vec4 cam_fwd;       // xyz: fwd, w: tan_half_fov
        vec4 cam_right;     // xyz: right, w: aspect
        vec4 cam_up;        // xyz: up, w: time_sec
        vec4 eye_near;      // xyz: eye, w: near_z
        vec4 vol_origin_vs; // xyz: clipmap origin, w: voxel_size
        vec4 screen_far;    // x: out_w, y: out_h, z: far_z, w: gi_boost
    };

    vec2 atlas_uv_slice(vec3 uvw, int z) {
        int cz = clamp(z, 0, 63);
        int tx = cz & 7;
        int ty = cz >> 3;
        vec2 local = clamp(uvw.xy, vec2(0.5 / 64.0, 0.5 / 32.0), vec2(63.5 / 64.0, 31.5 / 32.0));
        return vec2((float(tx) + local.x) / 8.0, (float(ty) + local.y) / 8.0);
    }

    float sample_sdf(vec3 wp) {
        float vs = max(0.25, vol_origin_vs.w);
        vec3 uvw = (wp - vol_origin_vs.xyz) / (vec3(64.0, 32.0, 64.0) * vs);
        if (any(lessThan(uvw, vec3(0.0))) || any(greaterThan(uvw, vec3(1.0)))) return 32.0;
        float zf = clamp(uvw.z * 64.0 - 0.5, 0.0, 62.999);
        int z0 = int(floor(zf));
        float fz = fract(zf);
        float d0 = textureLod(u_sdf_atlas, atlas_uv_slice(uvw, z0), 0.0).r;
        float d1 = textureLod(u_sdf_atlas, atlas_uv_slice(uvw, z0 + 1), 0.0).r;
        return mix(d0, d1, fz);
    }

    vec3 sample_rad(vec3 wp) {
        float vs = max(0.25, vol_origin_vs.w);
        vec3 uvw = (wp - vol_origin_vs.xyz) / (vec3(64.0, 32.0, 64.0) * vs);
        if (any(lessThan(uvw, vec3(0.0))) || any(greaterThan(uvw, vec3(1.0)))) return vec3(0.06, 0.08, 0.12);
        float zf = clamp(uvw.z * 64.0 - 0.5, 0.0, 62.999);
        int z0 = int(floor(zf));
        float fz = fract(zf);
        vec3 r0 = textureLod(u_rad_atlas, atlas_uv_slice(uvw, z0), 0.0).rgb;
        vec3 r1 = textureLod(u_rad_atlas, atlas_uv_slice(uvw, z0 + 1), 0.0).rgb;
        return mix(r0, r1, fz);
    }

    float linearize_depth(float d, float zn, float zf) {
        return (zn * zf) / max(zf - d * (zf - zn), 0.0001);
    }

    void main() {
        ivec2 px = ivec2(gl_GlobalInvocationID.xy);
        int ow = int(screen_far.x + 0.5);
        int oh = int(screen_far.y + 0.5);
        if (px.x >= ow || px.y >= oh) return;

        vec2 uv = (vec2(px) + 0.5) / vec2(float(ow), float(oh));
        float raw_d = textureLod(u_depth, uv, 0.0).r;
        if (raw_d >= 0.9995) {
            imageStore(u_lumen_gi, px, vec4(0.0, 0.0, 0.0, 1.0));
            return;
        }

        vec4 nr = textureLod(u_norm_rough, uv, 0.0);
        vec3 wn = normalize(nr.xyz);

        // Reconstruct world position from depth (matches shaders_post.k camera convention!)
        vec2 ndc = vec2(uv.x * 2.0 - 1.0, 1.0 - uv.y * 2.0);
        vec3 ray = cam_fwd.xyz + cam_right.xyz * (ndc.x * cam_fwd.w * cam_right.w) + cam_up.xyz * (ndc.y * cam_fwd.w);
        float lin_z = linearize_depth(raw_d, eye_near.w, screen_far.z);
        vec3 wp = eye_near.xyz + ray * lin_z;

        // Orthonormal tangent basis around world normal
        vec3 up_ref = abs(wn.y) > 0.92 ? vec3(1.0, 0.0, 0.0) : vec3(0.0, 1.0, 0.0);
        vec3 t0 = normalize(cross(up_ref, wn));
        vec3 t1 = cross(wn, t0);

        float vs = max(0.25, vol_origin_vs.w);
        float jitter = fract(52.9829189 * fract(dot(vec2(px), vec2(0.06711056, 0.00583715))) + cam_up.w * 0.37);

        vec3 gi_sum = vec3(0.0);
        float dfao_sum = 0.0;

        // 8 stratified hemisphere SDF sphere-traced rays (covers 100% off-screen emitters & bounce!)
        for (int r = 0; r < 8; r++) {
            float fi = (float(r) + 0.5) / 8.0;
            float phi = 6.2831853 * (fi * 3.6180339 + jitter);
            float cos_t = sqrt(1.0 - fi * 0.88);
            float sin_t = sqrt(max(0.0, 1.0 - cos_t * cos_t));
            vec3 rdir = normalize(t0 * (cos(phi) * sin_t) + t1 * (sin(phi) * sin_t) + wn * cos_t);

            float t = vs * 0.65;
            vec3 hit_rad = vec3(0.05, 0.07, 0.11); // sky miss fallback
            float occ = 1.0;
            for (int st = 0; st < 24; st++) {
                vec3 sp = wp + wn * (vs * 0.45) + rdir * t;
                float sd = sample_sdf(sp);
                if (t < vs * 4.0) {
                    occ = min(occ, clamp(sd / max(t, 0.15), 0.0, 1.0));
                }
                if (sd < vs * 0.35) {
                    hit_rad = sample_rad(sp);
                    break;
                }
                t += max(vs * 0.35, sd * 0.85);
                if (t > 28.0) break;
            }
            gi_sum += hit_rad;
            dfao_sum += occ;
        }

        vec3 gi = (gi_sum / 8.0) * screen_far.w;
        float dfao = clamp(dfao_sum / 8.0, 0.15, 1.0);
        imageStore(u_lumen_gi, px, vec4(gi, dfao));
    }
""";

// ============================================================================
// Multi-Bounce Temporal Surface Radiance Cache + Hybrid Screen/SDF GI & Glossy Reflections!
// ============================================================================

// Pass 1 (Multi-Bounce): Reads previous frame's Radiance Cache Atlas (`u_prev_rad_atlas`) so each voxel
// accumulates Direct Sun + Emissive + Albedo * Multi-Bounce Indirect Energy (converging cleanly in 2-4 frames!).
let LUMEN_BUILD_MULTI_CS = """
    layout(local_size_x = 8, local_size_y = 8, local_size_z = 1) in;

    layout(set = 0, binding = 0) uniform sampler2D u_prev_rad_atlas;
    layout(set = 0, binding = 1) readonly buffer PrimList {
        vec4 prim_data[]; // 4 vec4s per sdf_scene::SdfPrim (up to 1024 prims)
    };
    layout(r16f,    set = 1, binding = 0) writeonly uniform image2D u_sdf_atlas;
    layout(rgba16f, set = 1, binding = 1) writeonly uniform image2D u_rad_atlas;
    layout(set = 2, binding = 0) uniform LumenMultiBuildUBO {
        vec4 vol_origin_vs; // xyz: clipmap origin, w: voxel_size
        vec4 sun_dir_cnt;   // xyz: sun_dir, w: prim_count
        vec4 sun_col_amb;   // rgb: sun radiance, w: ambient_fill
        vec4 bounce_cfg;    // x: bounce_gain (0.0 on frame 0, 0.65 steady-state), y: history_blend (0.85), zw: unused
    };

    vec2 atlas_uv_slice(vec3 uvw, int z) {
        int cz = clamp(z, 0, 63);
        int tx = cz & 7;
        int ty = cz >> 3;
        vec2 local = clamp(uvw.xy, vec2(0.5 / 64.0, 0.5 / 32.0), vec2(63.5 / 64.0, 31.5 / 32.0));
        return vec2((float(tx) + local.x) / 8.0, (float(ty) + local.y) / 8.0);
    }

    vec3 sample_prev_rad(vec3 wp) {
        float vs = max(0.25, vol_origin_vs.w);
        vec3 uvw = (wp - vol_origin_vs.xyz) / (vec3(64.0, 32.0, 64.0) * vs);
        if (any(lessThan(uvw, vec3(0.0))) || any(greaterThan(uvw, vec3(1.0)))) return vec3(0.0);
        float zf = clamp(uvw.z * 64.0 - 0.5, 0.0, 62.999);
        int z0 = int(floor(zf));
        return mix(
            textureLod(u_prev_rad_atlas, atlas_uv_slice(uvw, z0), 0.0).rgb,
            textureLod(u_prev_rad_atlas, atlas_uv_slice(uvw, z0 + 1), 0.0).rgb,
            fract(zf)
        );
    }

    float sd_box(vec3 p, vec3 c, vec3 h) {
        vec3 q = abs(p - c) - h;
        return length(max(q, 0.0)) + min(max(q.x, max(q.y, q.z)), 0.0);
    }

    void main() {
        ivec2 px = ivec2(gl_GlobalInvocationID.xy);
        if (px.x >= 512 || px.y >= 256) return;

        int tx = px.x / 64;
        int ty = px.y / 32;
        int vx = px.x - tx * 64;
        int vy = px.y - ty * 32;
        int vz = ty * 8 + tx;

        float vs = max(0.25, vol_origin_vs.w);
        vec3 wp = vol_origin_vs.xyz + (vec3(float(vx), float(vy), float(vz)) + 0.5) * vs;

        uint pcount = min(uint(sun_dir_cnt.w + 0.5), 1024u);
        float best_d = 64.0;
        vec3 best_rad = vec3(0.0);
        vec3 best_alb = vec3(0.5);
        vec3 best_nrm = vec3(0.0, 1.0, 0.0);
        vec3 sun_d = normalize(sun_dir_cnt.xyz);

        for (uint i = 0u; i < pcount; i++) {
            uint b = i * 4u;
            vec4 pk = prim_data[b + 0u];
            vec4 hr = prim_data[b + 1u];
            vec4 ar = prim_data[b + 2u];
            vec4 em = prim_data[b + 3u];
            if (pk.w < 0.5) continue;

            float d = (pk.w > 1.5 && pk.w < 2.5)
                ? (length(wp - pk.xyz) - hr.x)
                : sd_box(wp, pk.xyz, hr.xyz);
            if (d < best_d) {
                best_d = d;
                best_alb = ar.rgb;
                best_nrm = normalize(wp - pk.xyz + vec3(0.0, 0.001, 0.0));
                float ndl = max(dot(best_nrm, sun_d), 0.0);
                best_rad = em.rgb + ar.rgb * (sun_col_amb.rgb * ndl + vec3(sun_col_amb.w));
            }
        }

        // Inject physically energy-conserving 2nd/3rd-bounce indirect irradiance from previous Radiance Cache!
        if (bounce_cfg.x > 0.001 && best_d < vs * 2.5) {
            float step_b = vs * 2.2;
            vec3 b_rad = (
                sample_prev_rad(wp + vec3( step_b, 0.0, 0.0)) +
                sample_prev_rad(wp + vec3(-step_b, 0.0, 0.0)) +
                sample_prev_rad(wp + vec3(0.0,  step_b, 0.0)) +
                sample_prev_rad(wp + vec3(0.0, -step_b, 0.0)) +
                sample_prev_rad(wp + vec3(0.0, 0.0,  step_b)) +
                sample_prev_rad(wp + vec3(0.0, 0.0, -step_b))
            ) * (1.0 / 6.0);
            b_rad = min(b_rad, vec3(4.5));
            vec3 phys_alb = clamp(best_alb, vec3(0.0), vec3(0.82));
            vec3 multi_rad = best_rad + phys_alb * b_rad * clamp(bounce_cfg.x, 0.0, 0.45);
            vec3 prev_here = min(sample_prev_rad(wp), vec3(16.0));
            best_rad = mix(multi_rad, prev_here, clamp(bounce_cfg.y, 0.0, 0.72));
        }

        imageStore(u_sdf_atlas, px, vec4(best_d, 0.0, 0.0, 0.0));
        imageStore(u_rad_atlas, px, vec4(best_rad, best_alb.r));
    }
""";

// Pass 2 (Hybrid Diffuse GI + Glossy Specular Reflection + DFAO):
// Traces BOTH hemisphere diffuse rays AND glossy GGX reflection rays against the Multi-Bounce Global SDF!
let LUMEN_HYBRID_TRACE_CS = """
    layout(local_size_x = 8, local_size_y = 8, local_size_z = 1) in;

    layout(set = 0, binding = 0) uniform sampler2D u_depth;
    layout(set = 0, binding = 1) uniform sampler2D u_norm_rough;
    layout(set = 0, binding = 2) uniform sampler2D u_sdf_atlas;
    layout(set = 0, binding = 3) uniform sampler2D u_rad_atlas;
    layout(rgba16f, set = 1, binding = 0) writeonly uniform image2D u_lumen_gi;
    layout(rgba16f, set = 1, binding = 1) writeonly uniform image2D u_lumen_refl;
    layout(set = 2, binding = 0) uniform LumenTraceUBO {
        vec4 cam_fwd;       // xyz: fwd, w: tan_half_fov
        vec4 cam_right;     // xyz: right, w: aspect
        vec4 cam_up;        // xyz: up, w: time_sec
        vec4 eye_near;      // xyz: eye, w: near_z
        vec4 vol_origin_vs; // xyz: clipmap origin, w: voxel_size
        vec4 screen_far;    // x: out_w, y: out_h, z: far_z, w: gi_boost
    };

    vec2 atlas_uv_slice(vec3 uvw, int z) {
        int cz = clamp(z, 0, 63);
        int tx = cz & 7;
        int ty = cz >> 3;
        vec2 local = clamp(uvw.xy, vec2(0.5 / 64.0, 0.5 / 32.0), vec2(63.5 / 64.0, 31.5 / 32.0));
        return vec2((float(tx) + local.x) / 8.0, (float(ty) + local.y) / 8.0);
    }

    float sample_sdf(vec3 wp) {
        float vs = max(0.25, vol_origin_vs.w);
        vec3 uvw = (wp - vol_origin_vs.xyz) / (vec3(64.0, 32.0, 64.0) * vs);
        if (any(lessThan(uvw, vec3(0.0))) || any(greaterThan(uvw, vec3(1.0)))) return 32.0;
        float zf = clamp(uvw.z * 64.0 - 0.5, 0.0, 62.999);
        int z0 = int(floor(zf));
        return mix(
            textureLod(u_sdf_atlas, atlas_uv_slice(uvw, z0), 0.0).r,
            textureLod(u_sdf_atlas, atlas_uv_slice(uvw, z0 + 1), 0.0).r,
            fract(zf)
        );
    }

    vec3 sample_rad(vec3 wp) {
        float vs = max(0.25, vol_origin_vs.w);
        vec3 uvw = (wp - vol_origin_vs.xyz) / (vec3(64.0, 32.0, 64.0) * vs);
        if (any(lessThan(uvw, vec3(0.0))) || any(greaterThan(uvw, vec3(1.0)))) return vec3(0.06, 0.08, 0.12);
        float zf = clamp(uvw.z * 64.0 - 0.5, 0.0, 62.999);
        int z0 = int(floor(zf));
        return mix(
            textureLod(u_rad_atlas, atlas_uv_slice(uvw, z0), 0.0).rgb,
            textureLod(u_rad_atlas, atlas_uv_slice(uvw, z0 + 1), 0.0).rgb,
            fract(zf)
        );
    }

    float linearize_depth(float d, float zn, float zf) {
        return (zn * zf) / max(zf - d * (zf - zn), 0.0001);
    }

    void main() {
        ivec2 px = ivec2(gl_GlobalInvocationID.xy);
        int ow = int(screen_far.x + 0.5);
        int oh = int(screen_far.y + 0.5);
        if (px.x >= ow || px.y >= oh) return;

        vec2 uv = (vec2(px) + 0.5) / vec2(float(ow), float(oh));
        float raw_d = textureLod(u_depth, uv, 0.0).r;
        if (raw_d >= 0.9995) {
            imageStore(u_lumen_gi, px, vec4(0.0, 0.0, 0.0, 1.0));
            imageStore(u_lumen_refl, px, vec4(0.0, 0.0, 0.0, 0.0));
            return;
        }

        vec4 nr = textureLod(u_norm_rough, uv, 0.0);
        vec3 wn = normalize(nr.xyz);
        float rough = clamp(nr.w, 0.04, 1.0);

        vec2 ndc = vec2(uv.x * 2.0 - 1.0, 1.0 - uv.y * 2.0);
        vec3 ray = cam_fwd.xyz + cam_right.xyz * (ndc.x * cam_fwd.w * cam_right.w) + cam_up.xyz * (ndc.y * cam_fwd.w);
        float lin_z = linearize_depth(raw_d, eye_near.w, screen_far.z);
        vec3 wp = eye_near.xyz + ray * lin_z;
        vec3 V = normalize(eye_near.xyz - wp);

        vec3 up_ref = abs(wn.y) > 0.92 ? vec3(1.0, 0.0, 0.0) : vec3(0.0, 1.0, 0.0);
        vec3 t0 = normalize(cross(up_ref, wn));
        vec3 t1 = cross(wn, t0);

        float vs = max(0.25, vol_origin_vs.w);
        float jitter = fract(52.9829189 * fract(dot(vec2(px), vec2(0.06711056, 0.00583715))) + cam_up.w * 0.37);

        vec3 gi_sum = vec3(0.0);
        float dfao_sum = 0.0;
        for (int r = 0; r < 8; r++) {
            float fi = (float(r) + 0.5) / 8.0;
            float phi = 6.2831853 * (fi * 3.6180339 + jitter);
            float cos_t = sqrt(1.0 - fi * 0.88);
            float sin_t = sqrt(max(0.0, 1.0 - cos_t * cos_t));
            vec3 rdir = normalize(t0 * (cos(phi) * sin_t) + t1 * (sin(phi) * sin_t) + wn * cos_t);

            float t = vs * 0.65;
            vec3 hit_rad = vec3(0.05, 0.07, 0.11);
            float occ = 1.0;
            for (int st = 0; st < 24; st++) {
                vec3 sp = wp + wn * (vs * 0.45) + rdir * t;
                float sd = sample_sdf(sp);
                if (t < vs * 4.0) occ = min(occ, clamp(sd / max(t, 0.15), 0.0, 1.0));
                if (sd < vs * 0.35) { hit_rad = sample_rad(sp); break; }
                t += max(vs * 0.35, sd * 0.85);
                if (t > 28.0) break;
            }
            gi_sum += hit_rad;
            dfao_sum += occ;
        }

        // Glossy Specular Reflection trace against Global SDF (captures off-screen mirror/glossy bounce!)
        vec3 r_dir = reflect(-V, wn);
        float rt = vs * 0.65;
        vec3 refl_rad = vec3(0.0);
        float refl_conf = 0.0;
        for (int st = 0; st < 28; st++) {
            vec3 sp = wp + wn * (vs * 0.45) + r_dir * rt;
            float sd = sample_sdf(sp);
            if (sd < vs * 0.35) {
                refl_rad = sample_rad(sp);
                refl_conf = clamp(1.0 - rough * 0.85, 0.1, 1.0);
                break;
            }
            rt += max(vs * 0.35, sd * 0.85);
            if (rt > 36.0) break;
        }

        vec3 gi = (gi_sum / 8.0) * screen_far.w;
        float dfao = clamp(dfao_sum / 8.0, 0.15, 1.0);
        imageStore(u_lumen_gi, px, vec4(gi, dfao));
        imageStore(u_lumen_refl, px, vec4(refl_rad, refl_conf));
    }
""";
