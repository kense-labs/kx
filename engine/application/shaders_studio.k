// Robot cameras are deterministic snapshots with a single HDR target.
// No geometry changes, reprojection or scene history between cameras.
namespace shaders_studio;

let FULLSCREEN_VS = """
    layout(location = 0) out vec2 v_uv;
    void main() {
        vec2 uv = vec2(float((gl_VertexIndex << 1) & 2), float(gl_VertexIndex & 2));
        v_uv = uv;
        gl_Position = vec4(uv.x * 2.0 - 1.0, 1.0 - uv.y * 2.0, 0.0, 1.0);
    }
""";
let BOX_INPUT_VS = """
    layout(location = 0) in vec3 a_pos;
    layout(location = 1) in vec3 a_normal;
    layout(location = 2) in vec3 i_position;
    layout(location = 3) in vec3 i_half;
    layout(location = 4) in vec4 i_rotation;
    layout(location = 5) in vec4 i_color;
    layout(location = 6) in vec4 i_material;
    layout(set = 1, binding = 0) uniform Scene {
        mat4 view_proj;
        mat4 light_near_vp;
        mat4 light_far_vp;
        vec4 env_time;
    };

    vec3 rotate_q(vec4 q, vec3 v) {
        vec3 t = 2.0 * cross(q.xyz, v);
        return v + q.w * t + cross(q.xyz, t);
    }

    vec3 world_corner() {
        vec3 w = i_position + rotate_q(i_rotation, a_pos * i_half);
        int mat_id = int(floor(i_color.a * 255.0 / 16.0 + 0.5));
        if (mat_id == 9) {
            // Subtle wind-driven sway on conifer crowns and 3D tactical grass tufts
            float h_w = clamp((a_pos.y + 0.95) * 0.5, 0.0, 1.0);
            float ph = env_time.x * (1.8 + env_time.y * 1.4) + i_position.x * 0.31 + i_position.z * 0.27;
            float sway = (sin(ph) + 0.4 * sin(ph * 2.3)) * h_w * h_w * env_time.y * 0.22;
            w.x += sway;
            w.z += sway * 0.55;
        }
        return w;
    }
""";

let NEUTRAL_FS = """
    layout(location = 0) in vec2 v_uv;
    layout(location = 0) out vec4 out_hdr;
    void main() {
        vec2 d = (v_uv - vec2(0.52, 0.51)) * vec2(1.17, 1.45);
        float light = exp(-3.2 * dot(d, d));
        out_hdr = vec4(mix(vec3(0.012, 0.022, 0.040), vec3(0.12, 0.18, 0.24), light), 1.0);
    }
""";

let SSAO_FS = """
    layout(location = 0) in vec2 v_uv;
    layout(location = 0) out vec4 out_ao;
    layout(set = 2, binding = 0) uniform sampler2D depth_tex;
    layout(set = 3, binding = 0) uniform Ssao { vec4 params; };

    float linear_depth(float d) {
        float n = params.z;
        float f = params.w;
        return (n * f) / max(f - d * (f - n), 0.0001);
    }

    void main() {
        float d0 = texture(depth_tex, v_uv).r;
        if (d0 >= mix(1.0, 0.9999, min(params.z / 0.12, 1.0))) { out_ao = vec4(1.0); return; }
        float z0 = linear_depth(d0);
        // Interleaved Gradient Noise (IGN) eliminates salt-and-pepper SSAO stippling on hills!
        float angle = fract(52.9829189 * fract(dot(gl_FragCoord.xy, vec2(0.06711056, 0.00583715)))) * 6.283185;
        float ca = cos(angle), sa = sin(angle);
        mat2 rot = mat2(ca, -sa, sa, ca);

        const vec2 taps[16] = vec2[16](
            vec2( 0.28,  0.00), vec2(-0.28,  0.00), vec2( 0.00,  0.28), vec2( 0.00, -0.28),
            vec2( 0.44,  0.44), vec2(-0.44,  0.44), vec2( 0.44, -0.44), vec2(-0.44, -0.44),
            vec2( 0.85,  0.22), vec2(-0.85, -0.22), vec2( 0.22, -0.85), vec2(-0.22,  0.85),
            vec2( 0.96, -0.28), vec2(-0.96,  0.28), vec2(-0.28, -0.96), vec2( 0.28,  0.96)
        );
        float occ = 0.0;
        float radius_px = clamp(28.0 / max(z0 * 0.09, 0.50), 4.5, 30.0);
        for (int i = 0; i < 16; i++) {
            vec2 suv = clamp(v_uv + (rot * taps[i]) * params.xy * radius_px, vec2(0.001), vec2(0.999));
            float zs = linear_depth(texture(depth_tex, suv).r);
            float diff = z0 - zs;
            if (diff > 0.025 && diff < 2.2) {
                occ += smoothstep(2.2, 0.025, diff);
            }
        }
        // Fade SSAO gracefully at distant hills (> 95m) so fogged mountains stay silky clean
        float dist_fade = 1.0 - smoothstep(65.0, 125.0, z0);
        float ao = clamp(1.0 - (occ / 16.0) * 1.48 * dist_fade, 0.16, 1.0);
        out_ao = vec4(ao, d0, 0.0, 1.0);
    }
""";

let SSAO_BLUR_FS = """
    layout(location = 0) in vec2 v_uv;
    layout(location = 0) out vec4 out_ao;
    layout(set = 2, binding = 0) uniform sampler2D src_tex;
    layout(set = 3, binding = 0) uniform Blur { vec4 texel_dir; };
    void main() {
        vec2 c0 = texture(src_tex, v_uv).rg;
        float d0 = c0.g;
        float sum = c0.r * 0.24;
        float wsum = 0.24;
        const float offs[6] = float[6](-3.0, -2.0, -1.0, 1.0, 2.0, 3.0);
        const float wts[6]  = float[6](0.06, 0.12, 0.20, 0.20, 0.12, 0.06);
        for (int i = 0; i < 6; i++) {
            vec2 s = texture(src_tex, clamp(v_uv + texel_dir.xy * offs[i], vec2(0.001), vec2(0.999))).rg;
            float edge = exp(-abs(s.g - d0) * 520.0);
            float w = wts[i] * edge;
            sum += s.r * w;
            wsum += w;
        }
        out_ao = vec4(sum / max(wsum, 0.001), d0, 0.0, 1.0);
    }
""";

let BLOOM_EXTRACT_FS = """
    layout(location = 0) in vec2 v_uv;
    layout(location = 0) out vec4 out_bloom;
    layout(set = 2, binding = 0) uniform sampler2D hdr_tex;
    layout(set = 3, binding = 0) uniform Blur { vec4 texel_dir; };
    void main() {
        vec3 c = texture(hdr_tex, v_uv).rgb;
        float luma = dot(c, vec3(0.2126, 0.7152, 0.0722));
        float soft = clamp(luma - texel_dir.z + 0.25, 0.0, 0.5);
        soft = soft * soft / 1.0;
        float contrib = max(luma - texel_dir.z, soft) / max(luma, 0.001);
        out_bloom = vec4(c * contrib, 1.0);
    }
""";

let BLOOM_BLUR_FS = """
    layout(location = 0) in vec2 v_uv;
    layout(location = 0) out vec4 out_bloom;
    layout(set = 2, binding = 0) uniform sampler2D src_tex;
    layout(set = 3, binding = 0) uniform Blur { vec4 texel_dir; };
    void main() {
        vec2 step_uv = texel_dir.xy;
        vec3 sum = texture(src_tex, v_uv).rgb * 0.227027;
        sum += texture(src_tex, v_uv + step_uv * 1.3846).rgb * 0.316216;
        sum += texture(src_tex, v_uv - step_uv * 1.3846).rgb * 0.316216;
        sum += texture(src_tex, v_uv + step_uv * 3.2308).rgb * 0.070270;
        sum += texture(src_tex, v_uv - step_uv * 3.2308).rgb * 0.070270;
        out_bloom = vec4(sum, 1.0);
    }
""";

let TONEMAP_FS = """
    layout(location = 0) in vec2 v_uv;
    layout(location = 0) out vec4 out_ldr;
    layout(set = 2, binding = 0) uniform sampler2D hdr_tex;
    layout(set = 2, binding = 1) uniform sampler2D bloom_tex;
    layout(set = 2, binding = 2) uniform sampler2D ssao_tex;
    layout(set = 3, binding = 0) uniform Post {
        vec4 screen_info;
    };
    float luma_of(vec3 c) { return dot(c, vec3(0.2126, 0.7152, 0.0722)); }

    vec3 aces(vec3 x) {
        return clamp((x * (2.51 * x + 0.03)) / (x * (2.43 * x + 0.59) + 0.14), 0.0, 1.0);
    }

    float hash12(vec2 p) {
        vec3 p3 = fract(vec3(p.xyx) * 0.1031);
        p3 += dot(p3, p3.yzx + 33.33);
        return fract((p3.x + p3.y) * p3.z);
    }
    void main() {
        float ao = texture(ssao_tex, v_uv).r;
        vec2 px = screen_info.xy;
        vec2 centered = v_uv * 2.0 - 1.0;
        float r2 = dot(centered, centered);

        // 1. FXAA-lite edge anti-aliasing + AMD FidelityFX CAS contrast-adaptive sharpening
        vec3 cM = texture(hdr_tex, v_uv).rgb;
        vec3 hdr = cM;
        {
            vec3 cN = texture(hdr_tex, v_uv + vec2( 0.0, -px.y)).rgb;
            vec3 cS = texture(hdr_tex, v_uv + vec2( 0.0,  px.y)).rgb;
            vec3 cW = texture(hdr_tex, v_uv + vec2(-px.x,  0.0)).rgb;
            vec3 cE = texture(hdr_tex, v_uv + vec2( px.x,  0.0)).rgb;

            // Log-compressed luma so HDR fireballs don't blow out edge detection
            float lM = luma_of(cM / (1.0 + cM));
            float lN = luma_of(cN / (1.0 + cN));
            float lS = luma_of(cS / (1.0 + cS));
            float lW = luma_of(cW / (1.0 + cW));
            float lE = luma_of(cE / (1.0 + cE));
            float lMin = min(lM, min(min(lN, lS), min(lW, lE)));
            float lMax = max(lM, max(max(lN, lS), max(lW, lE)));
            float contrast = lMax - lMin;

            // FXAA directional blur on sharp aliased silhouette edges
            if (contrast > max(0.055, lMax * 0.14)) {
                vec3 cNW = texture(hdr_tex, v_uv + vec2(-px.x, -px.y)).rgb;
                vec3 cNE = texture(hdr_tex, v_uv + vec2( px.x, -px.y)).rgb;
                vec3 cSW = texture(hdr_tex, v_uv + vec2(-px.x,  px.y)).rgb;
                vec3 cSE = texture(hdr_tex, v_uv + vec2( px.x,  px.y)).rgb;
                float lNW = luma_of(cNW / (1.0 + cNW));
                float lNE = luma_of(cNE / (1.0 + cNE));
                float lSW = luma_of(cSW / (1.0 + cSW));
                float lSE = luma_of(cSE / (1.0 + cSE));
                vec2 dir = vec2(
                    -((lNW + lNE) - (lSW + lSE)),
                     ((lNW + lSW) - (lNE + lSE))
                );
                float dir_red = max((lNW + lNE + lSW + lSE) * 0.03125, 0.0078125);
                float rcp_min = 1.0 / (min(abs(dir.x), abs(dir.y)) + dir_red);
                dir = clamp(dir * rcp_min, vec2(-4.0), vec2(4.0)) * px;
                vec3 rgbA = 0.5 * (texture(hdr_tex, v_uv + dir * (1.0/3.0 - 0.5)).rgb
                                 + texture(hdr_tex, v_uv + dir * (2.0/3.0 - 0.5)).rgb);
                vec3 rgbB = rgbA * 0.5 + 0.25 * (texture(hdr_tex, v_uv + dir * -0.5).rgb
                                               + texture(hdr_tex, v_uv + dir *  0.5).rgb);
                float lB = luma_of(rgbB / (1.0 + rgbB));
                hdr = (lB < lMin || lB > lMax) ? rgbA : rgbB;
            } else {
                // FidelityFX CAS sharpening gated away from low-contrast distant fog so hills stay silky smooth!
                float cas_gate = smoothstep(0.018, 0.055, contrast);
                vec3 mn = min(cM, min(min(cN, cS), min(cW, cE)));
                vec3 mx = max(cM, max(max(cN, cS), max(cW, cE)));
                vec3 amp = clamp(min(mn, 2.0 - mx) / max(mx, vec3(0.001)), 0.0, 1.0);
                vec3 w = -sqrt(amp) * (0.12 * cas_gate);
                hdr = max(vec3(0.0), (cM + (cN + cS + cW + cE) * w) / (1.0 + 4.0 * w));
            }
        }
        vec3 bloom = texture(bloom_tex, v_uv).rgb;
        vec3 streak = (texture(bloom_tex, clamp(v_uv + vec2(0.016, 0.0), vec2(0.001), vec2(0.999))).rgb
                     + texture(bloom_tex, clamp(v_uv - vec2(0.016, 0.0), vec2(0.001), vec2(0.999))).rgb)
                     * vec3(0.55, 0.74, 1.15) * 0.06;

        float luma = luma_of(hdr);
        float ao_w = (1.0 - smoothstep(1.2, 3.0, luma)) * 0.88;
        vec3 col = (hdr * mix(1.0, ao, ao_w) + (bloom + streak) * 0.48) * 1.06;
        col = aces(col);
        float gl = dot(col, vec3(0.299, 0.587, 0.114));
        col *= mix(vec3(0.94, 0.98, 1.05), vec3(1.04, 1.00, 0.94), smoothstep(0.16, 0.78, gl));
        col = clamp(mix(col, col * col * (3.0 - 2.0 * col), 0.16), 0.0, 1.0);
        float vig = 1.0 - r2 * 0.14;
        col *= clamp(vig, 0.48, 1.0);
        float grain = (hash12(gl_FragCoord.xy + fract(screen_info.w) * 97.0) - 0.5) * 0.003;
        col = clamp(pow(col, vec3(1.0 / 2.2)) + grain, 0.0, 1.0);
        out_ldr = vec4(col, 1.0);
    }
""";
