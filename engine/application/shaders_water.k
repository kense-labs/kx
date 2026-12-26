// UE5-Class Single-Layer Physical Water Shader (Portable Metal / Vulkan / D3D12 via k-gfx v1.0).
// Features:
//   - 4-direction procedural Gerstner vertex waves (32x32 subdivided grid generated via gl_VertexIndex!)
//   - Scene-depth Beer-Lambert optical absorption + depth-weighted screen-space underwater refraction
//   - Animated underwater caustic projection + shallow shoreline contact foam
//   - Schlick Fresnel physical sky-cubemap reflection + crisp sun GGX specular sparkle
namespace shaders_water;

let WATER_GRID_N: i64 = 32;

let WATER_VS = """
    layout(set = 1, binding = 0) uniform WaterVertUBO {
        mat4 view_proj;
        vec4 origin_scale; // xyz: center (y = water_level), w: half_extent
        vec4 time_cfg;     // x: time_sec, y: wave_amp, z: grid_n, w: unused
    };

    layout(location = 0) out vec3 v_world;
    layout(location = 1) out vec3 v_normal;
    layout(location = 2) out vec4 v_clip;

    void main() {
        int gn = max(2, int(time_cfg.z + 0.5));
        int vid = gl_VertexIndex;
        int cell = vid / 6;
        int corner = vid - cell * 6;
        int cz = cell / gn;
        int cx = cell - cz * gn;
        int ox = (corner == 1 || corner == 2 || corner == 4) ? 1 : 0;
        int oz = (corner == 2 || corner == 3 || corner == 4) ? 1 : 0;

        vec2 uv = vec2(float(cx + ox), float(cz + oz)) / float(gn);
        float ext = max(2.0, origin_scale.w);
        vec3 wp = vec3(
            origin_scale.x + (uv.x * 2.0 - 1.0) * ext,
            origin_scale.y,
            origin_scale.z + (uv.y * 2.0 - 1.0) * ext
        );

        float t = time_cfg.x;
        float amp = clamp(time_cfg.y, 0.0, 0.35);
        // 4-direction sum of Gerstner waves with exact analytical surface derivatives!
        vec2 d0 = normalize(vec2( 0.85,  0.52));
        vec2 d1 = normalize(vec2(-0.62,  0.78));
        vec2 d2 = normalize(vec2( 0.35, -0.93));
        vec2 d3 = normalize(vec2(-0.91, -0.41));

        float p0 = dot(wp.xz, d0) * 1.15 + t * 1.65;
        float p1 = dot(wp.xz, d1) * 1.85 + t * 2.15;
        float p2 = dot(wp.xz, d2) * 3.10 + t * 2.85;
        float p3 = dot(wp.xz, d3) * 4.70 + t * 3.40;

        float h = (sin(p0) * 0.45 + sin(p1) * 0.28 + sin(p2) * 0.16 + sin(p3) * 0.11) * amp;
        vec2 grad = (d0 * cos(p0) * 1.15 * 0.45
                   + d1 * cos(p1) * 1.85 * 0.28
                   + d2 * cos(p2) * 3.10 * 0.16
                   + d3 * cos(p3) * 4.70 * 0.11) * amp;

        wp.y += h;
        vec4 cp = view_proj * vec4(wp, 1.0);
        gl_Position = cp;
        v_world = wp;
        v_normal = normalize(vec3(-grad.x, 1.0, -grad.y));
        v_clip = cp;
    }
""";

let WATER_FS = """
    layout(location = 0) in vec3 v_world;
    layout(location = 1) in vec3 v_normal;
    layout(location = 2) in vec4 v_clip;

    layout(location = 0) out vec4 out_hdr;

    layout(set = 2, binding = 0) uniform sampler2D u_scene_hdr;
    layout(set = 2, binding = 1) uniform sampler2D u_scene_depth;
    layout(set = 2, binding = 2) uniform samplerCube u_sky_cube;
    layout(set = 3, binding = 0) uniform WaterFragUBO {
        vec4 eye_near;     // xyz: eye, w: near_z
        vec4 sun_dir_far;  // xyz: sun_dir, w: far_z
        vec4 water_color;  // rgb: deep scatter tint, a: time_sec
        vec4 absorb_cfg;   // rgb: Beer-Lambert absorption coeffs, a: clarity
    };

    float lin_depth(float d, float zn, float zf) {
        return (zn * zf) / max(zf - d * (zf - zn), 0.0001);
    }

    float caustic_pat(vec2 p, float t) {
        float a = sin(p.x * 3.1 + t * 1.7 + sin(p.y * 2.7 - t * 1.3));
        float b = sin(p.y * 3.5 - t * 1.5 + cos(p.x * 2.9 + t * 1.9));
        return pow(clamp(0.5 + 0.5 * a * b, 0.0, 1.0), 4.0);
    }

    void main() {
        vec2 ndc = v_clip.xy / max(v_clip.w, 0.0001);
        vec2 suv = clamp(vec2(ndc.x * 0.5 + 0.5, 0.5 - ndc.y * 0.5), vec2(0.002), vec2(0.998));

        float zn = eye_near.w;
        float zf = sun_dir_far.w;
        float scene_raw_d = textureLod(u_scene_depth, suv, 0.0).r;
        float scene_z = lin_depth(scene_raw_d, zn, zf);
        float water_z = v_clip.w;
        float water_depth = max(0.0, scene_z - water_z);

        // Dual-octave animated micro-ripple normal perturbation!
        float t = water_color.w;
        vec2 rp1 = v_world.xz * 2.4 + vec2(t * 0.45, t * 0.31);
        vec2 rp2 = v_world.xz * 4.8 - vec2(t * 0.38, -t * 0.52);
        vec3 ripple = vec3(
            cos(rp1.x) * sin(rp1.y) * 0.06 + cos(rp2.x) * sin(rp2.y) * 0.035,
            0.0,
            sin(rp1.x) * cos(rp1.y) * 0.06 + sin(rp2.x) * cos(rp2.y) * 0.035
        );
        vec3 N = normalize(v_normal + ripple);
        vec3 V = normalize(eye_near.xyz - v_world);
        vec3 L = normalize(sun_dir_far.xyz);

        // Depth-weighted screen-space underwater refraction + Beer-Lambert optical absorption!
        float refr_amp = clamp(water_depth * 0.015, 0.0, 0.025);
        vec2 refr_uv = clamp(suv + N.xz * refr_amp, vec2(0.002), vec2(0.998));
        vec3 bg_hdr = textureLod(u_scene_hdr, refr_uv, 0.0).rgb;
        vec3 trans = exp(-water_depth * absorb_cfg.rgb);
        float caust = caustic_pat(v_world.xz * 0.85, t) * exp(-water_depth * 0.35) * max(L.y, 0.1);
        vec3 underwater = bg_hdr * trans + water_color.rgb * (vec3(1.0) - trans) + vec3(0.45, 0.72, 0.85) * caust * 0.38;

        // Physical Schlick Fresnel (water F0 = 0.02) + SkyCube reflection + Sun GGX sparkle!
        float ndv = max(dot(N, V), 0.001);
        float fresnel = 0.02 + 0.98 * pow(1.0 - ndv, 5.0);
        vec3 R = reflect(-V, N);
        vec3 sky_refl = clamp(textureLod(u_sky_cube, R, 0.5).rgb, vec3(0.02), vec3(6.0));
        vec3 H = normalize(L + V);
        float ndh = max(dot(N, H), 0.0);
        float spec = pow(ndh, 240.0) * 6.5 * max(L.y, 0.05);

        // Shallow shoreline contact foam!
        float shore_foam = (1.0 - smoothstep(0.02, 0.42, water_depth))
                         * (0.55 + 0.45 * sin(v_world.x * 5.0 + v_world.z * 4.5 + t * 3.0));
        vec3 col = mix(underwater, sky_refl, clamp(fresnel, 0.04, 0.95)) + vec3(1.0, 0.95, 0.85) * spec;
        col = mix(col, vec3(0.92, 0.96, 1.0), clamp(shore_foam * 0.75, 0.0, 0.85));

        float alpha = smoothstep(0.0, 0.08, water_depth);
        out_hdr = vec4(col, clamp(alpha, 0.15, 0.98));
    }
""";
