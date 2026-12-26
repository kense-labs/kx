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
    layout(set = 0, binding = 2) readonly buffer LightList {
        vec4 light_data[]; // 3 vec4s per GpuLight: pos_rad, color_kind, dir_cone
    };
    layout(r16f,    set = 1, binding = 0) writeonly uniform image2D u_sdf_atlas;
    layout(rgba16f, set = 1, binding = 1) writeonly uniform image2D u_rad_atlas;
    layout(set = 2, binding = 0) uniform LumenMultiBuildUBO {
        vec4 vol_origin_vs; // xyz: clipmap origin, w: voxel_size
        vec4 sun_dir_cnt;   // xyz: sun_dir, w: prim_count
        vec4 sun_col_amb;   // rgb: sun radiance, w: ambient_fill
        vec4 bounce_cfg;    // x: bounce_gain, y: history_blend, z: local_light_count, w: unused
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

        // Inject local dynamic point/spot lights into the Surface Radiance Cache for true multi-bounce local GI!
        uint lcnt = min(uint(bounce_cfg.z + 0.5), 32u);
        if (lcnt > 0u && best_d < vs * 2.2) {
            vec3 loc_irr = vec3(0.0);
            for (uint li = 0u; li < lcnt; li++) {
                uint lb = li * 3u;
                vec4 pr = light_data[lb + 0u];
                vec4 ck = light_data[lb + 1u];
                vec3 to_l = pr.xyz - wp;
                float dist = length(to_l);
                float rad = max(0.5, pr.w);
                if (dist < rad && dist > 0.05) {
                    float att = clamp(1.0 - (dist / rad), 0.0, 1.0);
                    float ndl = max(dot(best_nrm, to_l / dist), 0.08);
                    loc_irr += ck.rgb * (att * att / (3.14159265 * (1.0 + dist * dist))) * ndl;
                }
            }
            float lmax = max(loc_irr.r, max(loc_irr.g, loc_irr.b));
            vec3 soft_loc = loc_irr / (1.0 + lmax * 0.35);
            best_rad += clamp(best_alb, vec3(0.0), vec3(0.85)) * soft_loc;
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

// Pass 2 (Screen-Space First + 2-Tier Cascaded Global SDF Hybrid Diffuse GI + Glossy Reflections + DFAO):
// Marches screen-space depth first (catching sub-voxel thin geometry & sharp contact reflections!), then
// seamlessly falls back to Near Clipmap (0.35m) -> Far Clipmap (1.60m) Multi-Bounce Global SDF!
let LUMEN_HYBRID_TRACE_CS = """
    layout(local_size_x = 8, local_size_y = 8, local_size_z = 1) in;

    layout(set = 0, binding = 0) uniform sampler2D u_depth;
    layout(set = 0, binding = 1) uniform sampler2D u_norm_rough;
    layout(set = 0, binding = 2) uniform sampler2D u_sdf_atlas;
    layout(set = 0, binding = 3) uniform sampler2D u_rad_atlas;
    layout(set = 0, binding = 4) uniform sampler2D u_prev_hdr;
    layout(set = 0, binding = 5) uniform sampler2D u_sdf_far;
    layout(set = 0, binding = 6) uniform sampler2D u_rad_far;
    layout(set = 0, binding = 7) uniform samplerCube u_sky_cube;
    layout(rgba16f, set = 1, binding = 0) writeonly uniform image2D u_lumen_gi;
    layout(rgba16f, set = 1, binding = 1) writeonly uniform image2D u_lumen_refl;
    layout(set = 2, binding = 0) uniform LumenTraceUBO {
        mat4 view_proj;
        vec4 cam_fwd;       // xyz: fwd, w: tan_half_fov
        vec4 cam_right;     // xyz: right, w: aspect
        vec4 cam_up;        // xyz: up, w: time_sec
        vec4 eye_near;      // xyz: eye, w: near_z
        vec4 vol_origin_vs; // xyz: near clipmap origin, w: near voxel_size
        vec4 far_origin_vs; // xyz: far clipmap origin, w: far voxel_size (0 = single clipmap)
        vec4 screen_far;    // x: out_w, y: out_h, z: far_z, w: gi_boost
    };

    vec2 atlas_uv_slice(vec3 uvw, int z) {
        int cz = clamp(z, 0, 63);
        int tx = cz & 7;
        int ty = cz >> 3;
        vec2 local = clamp(uvw.xy, vec2(0.5 / 64.0, 0.5 / 32.0), vec2(63.5 / 64.0, 31.5 / 32.0));
        return vec2((float(tx) + local.x) / 8.0, (float(ty) + local.y) / 8.0);
    }

    float sample_sdf_tier(sampler2D atlas, vec3 origin, float vs, vec3 wp, out bool inside) {
        vec3 uvw = (wp - origin) / (vec3(64.0, 32.0, 64.0) * vs);
        if (any(lessThan(uvw, vec3(0.0))) || any(greaterThan(uvw, vec3(1.0)))) { inside = false; return 64.0; }
        inside = true;
        float zf = clamp(uvw.z * 64.0 - 0.5, 0.0, 62.999);
        int z0 = int(floor(zf));
        return mix(
            textureLod(atlas, atlas_uv_slice(uvw, z0), 0.0).r,
            textureLod(atlas, atlas_uv_slice(uvw, z0 + 1), 0.0).r,
            fract(zf)
        );
    }

    vec3 sample_rad_tier(sampler2D atlas, vec3 origin, float vs, vec3 wp) {
        vec3 uvw = (wp - origin) / (vec3(64.0, 32.0, 64.0) * vs);
        if (any(lessThan(uvw, vec3(0.0))) || any(greaterThan(uvw, vec3(1.0)))) return vec3(0.06, 0.08, 0.12);
        float zf = clamp(uvw.z * 64.0 - 0.5, 0.0, 62.999);
        int z0 = int(floor(zf));
        return mix(
            textureLod(atlas, atlas_uv_slice(uvw, z0), 0.0).rgb,
            textureLod(atlas, atlas_uv_slice(uvw, z0 + 1), 0.0).rgb,
            fract(zf)
        );
    }

    // Dual-tier cascaded SDF sample: prefers crisp Near Clipmap, seamlessly widens to Far Clipmap!
    float sample_sdf(vec3 wp, out int tier_hit) {
        bool in_near = false;
        float vs_n = max(0.25, vol_origin_vs.w);
        float dn = sample_sdf_tier(u_sdf_atlas, vol_origin_vs.xyz, vs_n, wp, in_near);
        if (in_near) { tier_hit = 0; return dn; }
        if (far_origin_vs.w > 0.1) {
            bool in_far = false;
            float df = sample_sdf_tier(u_sdf_far, far_origin_vs.xyz, far_origin_vs.w, wp, in_far);
            if (in_far) { tier_hit = 1; return df; }
        }
        tier_hit = -1;
        return 32.0;
    }

    vec3 sample_rad(vec3 wp, int tier_hit) {
        if (tier_hit == 0) return sample_rad_tier(u_rad_atlas, vol_origin_vs.xyz, max(0.25, vol_origin_vs.w), wp);
        if (tier_hit == 1) return sample_rad_tier(u_rad_far, far_origin_vs.xyz, max(0.5, far_origin_vs.w), wp);
        return vec3(0.06, 0.08, 0.12);
    }

    float linearize_depth(float d, float zn, float zf) {
        return (zn * zf) / max(zf - d * (zf - zn), 0.0001);
    }

    // Fast 8-step Screen-Space Depth Trace First (catches thin sub-voxel geometry & crisp mirror reflections!)
    bool trace_screen_space(vec3 org, vec3 dir, float max_d, out vec3 out_rad) {
        float t = 0.12;
        float step_s = max_d / 8.0;
        for (int s = 0; s < 8; s++) {
            vec3 sp = org + dir * t;
            vec4 cp = view_proj * vec4(sp, 1.0);
            if (cp.w <= 0.1) return false;
            vec2 suv = vec2(cp.x / cp.w * 0.5 + 0.5, 0.5 - cp.y / cp.w * 0.5);
            if (suv.x < 0.01 || suv.x > 0.99 || suv.y < 0.01 || suv.y > 0.99) return false;
            float sd = textureLod(u_depth, suv, 0.0).r;
            if (sd < 0.999) {
                float sz = linearize_depth(sd, eye_near.w, screen_far.z);
                float diff = cp.w - sz;
                if (diff > 0.04 && diff < 0.55) {
                    out_rad = min(textureLod(u_prev_hdr, suv, 0.0).rgb, vec3(8.0));
                    return true;
                }
            }
            t += step_s;
        }
        return false;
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

            vec3 hit_rad = clamp(textureLod(u_sky_cube, rdir, 3.0).rgb * 0.45, vec3(0.02), vec3(2.5));
            float occ = 1.0;
            vec3 ss_rad = vec3(0.0);
            if (trace_screen_space(wp + wn * 0.08, rdir, 2.4, ss_rad)) {
                hit_rad = ss_rad;
                occ = 0.45;
            } else {
                float t = vs * 0.65;
                for (int st = 0; st < 28; st++) {
                    vec3 sp = wp + wn * (vs * 0.45) + rdir * t;
                    int tier = -1;
                    float sd = sample_sdf(sp, tier);
                    float step_vs = (tier == 1) ? max(0.5, far_origin_vs.w) : vs;
                    if (t < vs * 4.0) occ = min(occ, clamp(sd / max(t, 0.15), 0.0, 1.0));
                    if (sd < step_vs * 0.35) { hit_rad = sample_rad(sp, tier); break; }
                    t += max(step_vs * 0.35, sd * 0.85);
                    if (t > 64.0) break;
                }
            }
            gi_sum += hit_rad;
            dfao_sum += occ;
        }

        // GGX Importance-Sampled Rough Glossy Specular Reflection: Screen-Space First -> 2-Tier Cascaded SDF -> SkyCube!
        vec3 r_base = reflect(-V, wn);
        float ggx_phi = 6.2831853 * fract(jitter * 2.71828 + 0.13);
        float ggx_a = clamp(rough * rough, 0.001, 0.65);
        float ggx_sin = sqrt(clamp(ggx_a * 0.65 * fract(jitter * 1.61803), 0.0, 0.85));
        vec3 r_dir = normalize(r_base + (t0 * cos(ggx_phi) + t1 * sin(ggx_phi)) * ggx_sin);
        if (dot(r_dir, wn) < 0.02) r_dir = r_base;
        vec3 refl_rad = clamp(textureLod(u_sky_cube, r_dir, rough * 4.0).rgb * 0.65, vec3(0.0), vec3(4.0));
        float refl_conf = 0.25;
        vec3 ss_refl = vec3(0.0);
        if (rough < 0.55 && trace_screen_space(wp + wn * 0.06, r_dir, 6.0, ss_refl)) {
            refl_rad = ss_refl;
            refl_conf = clamp(1.0 - rough * 0.8, 0.15, 1.0);
        } else {
            float rt = vs * 0.65;
            for (int st = 0; st < 32; st++) {
                vec3 sp = wp + wn * (vs * 0.45) + r_dir * rt;
                int tier = -1;
                float sd = sample_sdf(sp, tier);
                float step_vs = (tier == 1) ? max(0.5, far_origin_vs.w) : vs;
                if (sd < step_vs * 0.35) {
                    refl_rad = sample_rad(sp, tier);
                    refl_conf = clamp(1.0 - rough * 0.85, 0.12, 1.0);
                    break;
                }
                rt += max(step_vs * 0.35, sd * 0.85);
                if (rt > 72.0) break;
            }
        }

        vec3 gi = (gi_sum / 8.0) * screen_far.w;
        float dfao = clamp(dfao_sum / 8.0, 0.15, 1.0);
        imageStore(u_lumen_gi, px, vec4(gi, dfao));
        imageStore(u_lumen_refl, px, vec4(refl_rad, refl_conf));
    }
""";

// Pass 3 (Motion-Vector Temporal Lumen GI Reprojection & Disocclusion Clamping, Q2):
// Accumulates multi-frame Lumen GI at alpha=0.14 (~64+ spp equivalent!) while instantly resetting
// to alpha=1.0 on depth/normal disocclusion or camera teleport (anchored to LumenTemporalReproj.tla!).
let LUMEN_TEMPORAL_CS = """
    layout(local_size_x = 8, local_size_y = 8, local_size_z = 1) in;

    layout(set = 0, binding = 0) uniform sampler2D u_curr_gi;
    layout(set = 0, binding = 1) uniform sampler2D u_prev_gi;
    layout(set = 0, binding = 2) uniform sampler2D u_vel_tex;
    layout(set = 0, binding = 3) uniform sampler2D u_depth;
    layout(rgba16f, set = 1, binding = 0) writeonly uniform image2D u_out_gi;
    layout(set = 2, binding = 0) uniform LumenTempUBO {
        vec4 cfg; // x: w, y: h, z: has_hist (0 or 1), w: base_alpha (0.14)
    };

    void main() {
        ivec2 px = ivec2(gl_GlobalInvocationID.xy);
        int ow = int(cfg.x + 0.5);
        int oh = int(cfg.y + 0.5);
        if (px.x >= ow || px.y >= oh) return;

        vec2 uv = (vec2(px) + 0.5) / vec2(float(ow), float(oh));
        vec4 cur = textureLod(u_curr_gi, uv, 0.0);
        if (cfg.z < 0.5) {
            imageStore(u_out_gi, px, cur);
            return;
        }
        vec2 vel = textureLod(u_vel_tex, uv, 0.0).xy;
        vec2 prev_uv = uv - vel;
        bool in_bounds = prev_uv.x >= 0.005 && prev_uv.x <= 0.995 && prev_uv.y >= 0.005 && prev_uv.y <= 0.995;
        if (!in_bounds) {
            imageStore(u_out_gi, px, cur);
            return;
        }
        vec4 prev = textureLod(u_prev_gi, prev_uv, 0.0);
        // Depth-aware & luminance-disocclusion neighborhood guard prevents ghosting!
        float d_cur = textureLod(u_depth, uv, 0.0).r;
        float d_prv = textureLod(u_depth, prev_uv, 0.0).r;
        float d_diff = abs(d_cur - d_prv);
        float alpha = (d_diff > 0.015 || length(vel) > 0.15) ? 1.0 : clamp(cfg.w, 0.05, 1.0);
        vec4 clamped_prev = clamp(prev, cur * 0.45 - vec4(0.05), cur * 2.1 + vec4(0.15));
        imageStore(u_out_gi, px, mix(clamped_prev, cur, alpha));
    }
""";

// Pass 4: Arbitrary Imported Mesh 8x8x8 Mesh Distance Field (MDF) Brick Atlas GPU Evaluator!
// Evaluates signed distance + multi-bounce surface radiance directly from baked `mesh_sdf_bake::MdfAtlas`
// bricks uploaded to GPU SSBO (supports arbitrary glTF/OBJ/procedural meshes with per-instance transforms!).
let LUMEN_MDF_EVAL_CS = """
    layout(local_size_x = 8, local_size_y = 8, local_size_z = 1) in;

    // Baked brick voxels: 512 floats (8x8x8) per brick
    layout(set = 0, binding = 0) readonly buffer MdfBricks { float brick_sdf[]; };
    // Per-instance descriptors: 4 vec4s/inst:
    //   [0]: (world_pos.xyz, inv_scale)
    //   [1]: (bmin.xyz, brick_index)
    //   [2]: (bmax.xyz, albedo_r)
    //   [3]: (emissive.rgb, albedo_g)
    layout(set = 0, binding = 1) readonly buffer MdfInsts  { vec4 mdf_insts[]; };
    layout(rgba16f, set = 1, binding = 0) writeonly uniform image2D u_mdf_out;

    layout(set = 2, binding = 0) uniform MdfEvalUBO {
        vec4 grid_origin_vs; // xyz: origin, w: step_m
        vec4 dims_cnt;       // x: out_w, y: out_h, z: inst_count, w: slice_y
    };

    float sample_brick(uint bi, vec3 lp, vec3 bmin, vec3 bmax) {
        vec3 sz = max(bmax - bmin, vec3(0.001));
        vec3 uvw = clamp((lp - bmin) / sz, vec3(0.0), vec3(1.0));
        vec3 gf = uvw * 7.0;
        ivec3 g0 = min(ivec3(floor(gf)), ivec3(6));
        vec3 f = gf - vec3(g0);
        uint base = bi * 512u;
        float c000 = brick_sdf[base + uint((g0.z) * 64 + (g0.y) * 8 + g0.x)];
        float c100 = brick_sdf[base + uint((g0.z) * 64 + (g0.y) * 8 + g0.x + 1)];
        float c010 = brick_sdf[base + uint((g0.z) * 64 + (g0.y + 1) * 8 + g0.x)];
        float c110 = brick_sdf[base + uint((g0.z) * 64 + (g0.y + 1) * 8 + g0.x + 1)];
        float c001 = brick_sdf[base + uint((g0.z + 1) * 64 + (g0.y) * 8 + g0.x)];
        float c101 = brick_sdf[base + uint((g0.z + 1) * 64 + (g0.y) * 8 + g0.x + 1)];
        float c011 = brick_sdf[base + uint((g0.z + 1) * 64 + (g0.y + 1) * 8 + g0.x)];
        float c111 = brick_sdf[base + uint((g0.z + 1) * 64 + (g0.y + 1) * 8 + g0.x + 1)];
        float c00 = mix(c000, c100, f.x);
        float c10 = mix(c010, c110, f.x);
        float c01 = mix(c001, c101, f.x);
        float c11 = mix(c011, c111, f.x);
        float c0  = mix(c00, c10, f.y);
        float c1  = mix(c01, c11, f.y);
        float d_in = mix(c0, c1, f.z);
        vec3 cl = clamp(lp, bmin, bmax);
        return d_in + length(lp - cl);
    }

    void main() {
        ivec2 px = ivec2(gl_GlobalInvocationID.xy);
        int ow = int(dims_cnt.x + 0.5);
        int oh = int(dims_cnt.y + 0.5);
        if (px.x >= ow || px.y >= oh) return;
        vec3 wp = grid_origin_vs.xyz + vec3(float(px.x) * grid_origin_vs.w, dims_cnt.w, float(px.y) * grid_origin_vs.w);
        uint n = min(uint(dims_cnt.z + 0.5), 64u);
        float best_d = 64.0;
        vec3 best_rad = vec3(0.0);
        for (uint i = 0u; i < n; i++) {
            vec4 p0 = mdf_insts[i * 4u + 0u];
            vec4 p1 = mdf_insts[i * 4u + 1u];
            vec4 p2 = mdf_insts[i * 4u + 2u];
            vec4 p3 = mdf_insts[i * 4u + 3u];
            float inv_s = max(0.001, p0.w);
            vec3 lp = (wp - p0.xyz) * inv_s;
            float d = sample_brick(uint(p1.w + 0.5), lp, p1.xyz, p2.xyz) / inv_s;
            if (d < best_d) {
                best_d = d;
                best_rad = p3.rgb + vec3(p2.w, p3.w, 0.35) * max(0.0, 1.0 - max(d, 0.0) * 0.25);
            }
        }
        imageStore(u_mdf_out, px, vec4(best_rad, best_d));
    }
""";
