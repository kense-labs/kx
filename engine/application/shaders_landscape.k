// UE5-Class CDLOD Landscape Terrain Shader with 4-Layer Height-Blended PBR Splatting (Q3).
// Renders seamless displaced terrain patches with Grass / Granite Rock / Wet Mud / Alpine Snow height-blending!
namespace shaders_landscape;

let LANDSCAPE_GRID_N: i64 = 32;

let LANDSCAPE_CDLOD_VS = """
    layout(set = 1, binding = 0) uniform LandscapeVertUBO {
        mat4 view_proj;
        vec4 origin_span; // xyz: origin (y=base_y), w: half_extent
        vec4 height_cfg;  // x: hill_amp, y: hill_freq, z: grid_n, w: morph_factor
    };

    layout(location = 0) out vec3 v_world;
    layout(location = 1) out vec3 v_normal;
    layout(location = 2) out vec4 v_splat; // R=grass, G=rock, B=mud, A=snow

    float eval_h(vec2 xz, float amp, float freq) {
        float h1 = sin(xz.x * freq) * cos(xz.y * freq) * amp;
        float h2 = sin(xz.x * freq * 2.3 + 1.1) * sin(xz.y * freq * 1.9 - 0.7) * (amp * 0.35);
        return h1 + h2;
    }

    void main() {
        int gn = max(2, int(height_cfg.z + 0.5));
        int cell = gl_VertexIndex / 6;
        int c = gl_VertexIndex - cell * 6;
        int cz = cell / gn;
        int cx = cell - cz * gn;
        int ox = (c == 1 || c == 2 || c == 4) ? 1 : 0;
        int oz = (c == 2 || c == 3 || c == 4) ? 1 : 0;

        vec2 uv = vec2(float(cx + ox), float(cz + oz)) / float(gn);
        float ext = max(4.0, origin_span.w);
        vec2 xz = vec2(
            origin_span.x + (uv.x * 2.0 - 1.0) * ext,
            origin_span.z + (uv.y * 2.0 - 1.0) * ext
        );
        float amp = height_cfg.x;
        float frq = height_cfg.y;
        float h0 = eval_h(xz, amp, frq);
        float hx = eval_h(xz + vec2(0.25, 0.0), amp, frq);
        float hz = eval_h(xz + vec2(0.0, 0.25), amp, frq);
        vec3 nrm = normalize(vec3(h0 - hx, 0.25, h0 - hz));
        vec3 wp = vec3(xz.x, origin_span.y + h0, xz.y);

        // Compute normalized 4-layer biome splat weights (Grass / Rock / Mud / Snow) from slope & altitude!
        float slope = 1.0 - clamp(nrm.y, 0.0, 1.0);
        float w_rock  = smoothstep(0.14, 0.42, slope);
        float w_snow  = smoothstep(amp * 0.45, amp * 0.95, h0) * (1.0 - w_rock * 0.65);
        float w_mud   = (1.0 - smoothstep(-amp * 0.55, 0.05, h0)) * (1.0 - w_rock);
        float w_grass = max(0.05, 1.0 - w_rock - w_snow - w_mud);
        float w_sum   = w_grass + w_rock + w_mud + w_snow;

        gl_Position = view_proj * vec4(wp, 1.0);
        v_world = wp;
        v_normal = nrm;
        v_splat = vec4(w_grass, w_rock, w_mud, w_snow) / max(0.001, w_sum);
    }
""";

let LANDSCAPE_CDLOD_FS = """
    layout(location = 0) in vec3 v_world;
    layout(location = 1) in vec3 v_normal;
    layout(location = 2) in vec4 v_splat;

    layout(location = 0) out vec4 out_hdr;

    layout(set = 3, binding = 0) uniform LandscapeFragUBO {
        vec4 eye_pos; // xyz: eye, w: time_sec
        vec4 sun_dir; // xyz: sun, w: sun_intensity
    };

    float h_pat(vec2 p) {
        return 0.5 + 0.25 * sin(p.x * 3.7) * cos(p.y * 4.1) + 0.25 * sin(p.x * 8.3 - p.y * 7.1);
    }

    void main() {
        vec3 N = normalize(v_normal);
        vec3 L = normalize(sun_dir.xyz);
        vec3 V = normalize(eye_pos.xyz - v_world);

        // 4-layer Height-Blended PBR Splatting (crisp rock crevices & snow pockets!)
        float g_h = h_pat(v_world.xz * 1.4);
        float r_h = h_pat(v_world.xz * 2.6 + vec2(3.1, -1.7));
        float m_h = h_pat(v_world.xz * 1.9 - vec2(2.3, 4.2));
        float s_h = h_pat(v_world.xz * 1.1 + vec2(5.4, 2.8));

        vec4 hb = vec4(v_splat.r + g_h * 0.25, v_splat.g + r_h * 0.35, v_splat.b + m_h * 0.20, v_splat.a + s_h * 0.30);
        float ma = max(max(hb.r, hb.g), max(hb.b, hb.a)) - 0.18;
        vec4 bw = max(hb - vec4(ma), vec4(0.0));
        bw /= max(0.0001, bw.r + bw.g + bw.b + bw.a);

        vec3 c_grass = mix(vec3(0.11, 0.25, 0.08), vec3(0.19, 0.34, 0.11), g_h);
        vec3 c_rock  = mix(vec3(0.24, 0.23, 0.22), vec3(0.42, 0.40, 0.38), r_h);
        vec3 c_mud   = mix(vec3(0.16, 0.12, 0.08), vec3(0.24, 0.18, 0.12), m_h);
        vec3 c_snow  = mix(vec3(0.78, 0.84, 0.90), vec3(0.95, 0.97, 1.00), s_h);
        vec3 albedo  = c_grass * bw.r + c_rock * bw.g + c_mud * bw.b + c_snow * bw.a;

        float ndl = max(dot(N, L), 0.0);
        vec3 H = normalize(L + V);
        float spec = pow(max(dot(N, H), 0.0), 32.0) * (bw.b * 0.35 + bw.a * 0.25);
        vec3 col = albedo * (vec3(0.22, 0.26, 0.34) + vec3(1.15, 1.08, 0.96) * ndl * max(0.4, sun_dir.w)) + vec3(spec);
        out_hdr = vec4(col, 1.0);
    }
""";

// R2: GPU-Driven Landscape Foliage / 4,096 Wind-Swaying Grass Blade Clumps Conforming to Heightfield!
let LANDSCAPE_GRASS_COUNT: i64 = 4096;

let LANDSCAPE_GRASS_VS = """
    layout(set = 1, binding = 0) uniform LandscapeGrassUBO {
        mat4 view_proj;
        vec4 origin_span; // xyz: origin (y=base_y), w: half_extent
        vec4 height_cfg;  // x: hill_amp, y: hill_freq, z: time_sec, w: blade_height
    };

    layout(location = 0) out vec3 v_world;
    layout(location = 1) out float v_tip;
    layout(location = 2) out float v_var;

    float eval_h(vec2 xz, float amp, float freq) {
        float h1 = sin(xz.x * freq) * cos(xz.y * freq) * amp;
        float h2 = sin(xz.x * freq * 2.3 + 1.1) * sin(xz.y * freq * 1.9 - 0.7) * (amp * 0.35);
        return h1 + h2;
    }

    float hash11(float p) {
        p = fract(p * 0.1031);
        p *= p + 33.33;
        return fract(p * (p + p));
    }

    void main() {
        int gi = gl_VertexIndex / 3;
        int c  = gl_VertexIndex - gi * 3;
        int gx = gi & 63;
        int gz = gi >> 6;

        float ext = max(4.0, origin_span.w * 0.85);
        float jx = hash11(float(gi) * 1.37 + 0.13) - 0.5;
        float jz = hash11(float(gi) * 2.91 + 0.71) - 0.5;
        vec2 xz = vec2(
            origin_span.x + (((float(gx) + 0.5 + jx * 0.85) / 64.0) * 2.0 - 1.0) * ext,
            origin_span.z + (((float(gz) + 0.5 + jz * 0.85) / 64.0) * 2.0 - 1.0) * ext
        );
        float by = origin_span.y + eval_h(xz, height_cfg.x, height_cfg.y);
        float ang = hash11(float(gi) * 4.17) * 6.2831853;
        vec2 side_d = vec2(cos(ang), sin(ang));
        float bw = 0.055;
        float bh = max(0.18, height_cfg.w) * (0.7 + 0.6 * hash11(float(gi) * 7.31));
        float wind = sin(height_cfg.z * 2.6 + xz.x * 0.45 + xz.y * 0.35) * 0.14;

        vec3 wp = vec3(xz.x, by, xz.y);
        float tip = 0.0;
        if (c == 0) {
            wp.xz -= side_d * bw;
        } else if (c == 1) {
            wp.xz += side_d * bw;
        } else {
            wp.y += bh;
            wp.x += wind;
            wp.z += wind * 0.6;
            tip = 1.0;
        }
        gl_Position = view_proj * vec4(wp, 1.0);
        v_world = wp;
        v_tip = tip;
        v_var = hash11(float(gi) * 3.11);
    }
""";

let LANDSCAPE_GRASS_FS = """
    layout(location = 0) in vec3 v_world;
    layout(location = 1) in float v_tip;
    layout(location = 2) in float v_var;

    layout(location = 0) out vec4 out_hdr;

    layout(set = 3, binding = 0) uniform LandscapeFragUBO {
        vec4 eye_pos;
        vec4 sun_dir;
    };

    void main() {
        vec3 root_c = vec3(0.05, 0.14, 0.03);
        vec3 tip_c  = mix(vec3(0.16, 0.38, 0.08), vec3(0.28, 0.44, 0.11), v_var);
        vec3 col = mix(root_c, tip_c, v_tip);
        vec3 V = normalize(eye_pos.xyz - v_world);
        vec3 L = normalize(sun_dir.xyz);
        // Backlit subsurface translucency on sunlit grass tips!
        float sss = pow(clamp(dot(-V, L), 0.0, 1.0), 3.0) * v_tip * 0.45;
        out_hdr = vec4(col * (0.35 + 0.85 * max(L.y, 0.1)) + vec3(0.32, 0.52, 0.14) * sss, 1.0);
    }
""";
