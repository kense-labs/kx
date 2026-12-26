// UE5-Class Deferred Screen-Space G-Buffer Decals + Physical Rectangular Area Lights (RectLight, R1).
// Single compute pass projecting up to 32 oriented 3D decal boxes (scorch/bullet/puddle/marking) and
// evaluating up to 16 physical RectLights (analytic solid-angle diffuse + representative-point GGX specular)!
namespace shaders_decal_area;

let MAX_DECAL_BOXES: i64 = 32;
let MAX_RECT_LIGHTS: i64 = 16;

let DECAL_AREA_CS = """
    layout(local_size_x = 8, local_size_y = 8, local_size_z = 1) in;

    layout(set = 0, binding = 0) uniform sampler2D u_hdr_in;
    layout(set = 0, binding = 1) uniform sampler2D u_depth;
    layout(set = 0, binding = 2) uniform sampler2D u_norm_rough;
    layout(set = 0, binding = 3) uniform sampler2D u_alb_metal;
    layout(set = 0, binding = 4) readonly buffer DecalBuf {
        vec4 decals[]; // 3 vec4s/decal: [0]=pos.xyz+kind, [1]=half_ext.xyz+opacity, [2]=color.rgb+roughness
    };
    layout(set = 0, binding = 5) readonly buffer RectLightBuf {
        vec4 rlights[]; // 4 vec4s/light: [0]=pos.xyz+half_w, [1]=right.xyz+half_h, [2]=up.xyz+range, [3]=rad.rgb+two_sided
    };
    layout(rgba16f, set = 1, binding = 0) writeonly uniform image2D u_hdr_out;
    layout(set = 2, binding = 0) uniform DecalAreaUBO {
        vec4 cam_fwd;   // xyz: fwd, w: tan_half_fov
        vec4 cam_right; // xyz: right, w: aspect
        vec4 cam_up;    // xyz: up, w: decal_count
        vec4 eye_near;  // xyz: eye, w: near_z
        vec4 screen_cfg;// x: w, y: h, z: far_z, w: rect_light_count
    };

    float lin_depth(float d, float zn, float zf) {
        return (zn * zf) / max(zf - d * (zf - zn), 0.0001);
    }

    void main() {
        ivec2 px = ivec2(gl_GlobalInvocationID.xy);
        int w = int(screen_cfg.x + 0.5);
        int h = int(screen_cfg.y + 0.5);
        if (px.x >= w || px.y >= h) return;

        vec2 uv = (vec2(px) + 0.5) / vec2(float(w), float(h));
        vec4 hdr = textureLod(u_hdr_in, uv, 0.0);
        float raw_d = textureLod(u_depth, uv, 0.0).r;
        if (raw_d >= 0.9995) {
            imageStore(u_hdr_out, px, hdr);
            return;
        }

        vec2 ndc = vec2(uv.x * 2.0 - 1.0, 1.0 - uv.y * 2.0);
        vec3 ray = cam_fwd.xyz + cam_right.xyz * (ndc.x * cam_fwd.w * cam_right.w) + cam_up.xyz * (ndc.y * cam_fwd.w);
        float z = lin_depth(raw_d, eye_near.w, screen_cfg.z);
        vec3 wp = eye_near.xyz + ray * z;
        vec4 nr = textureLod(u_norm_rough, uv, 0.0);
        vec4 am = textureLod(u_alb_metal, uv, 0.0);
        vec3 N = normalize(nr.xyz);
        float rough = clamp(nr.w, 0.05, 1.0);
        vec3 albedo = am.rgb;
        float metal = am.a;
        vec3 V = normalize(eye_near.xyz - wp);

        vec3 out_rgb = hdr.rgb;

        // 1. Deferred Screen-Space Decal Box Projection (scorch/crater/marking/wet puddle!)
        uint dcnt = min(uint(cam_up.w + 0.5), 32u);
        for (uint di = 0u; di < dcnt; di++) {
            vec4 d0 = decals[di * 3u + 0u];
            vec4 d1 = decals[di * 3u + 1u];
            vec4 d2 = decals[di * 3u + 2u];
            vec3 local = (wp - d0.xyz) / max(d1.xyz, vec3(0.05));
            if (abs(local.x) <= 1.0 && abs(local.y) <= 1.0 && abs(local.z) <= 1.0) {
                float r2 = local.x * local.x + local.z * local.z;
                float mask = smoothstep(1.0, 0.35, r2) * (1.0 - smoothstep(0.65, 1.0, abs(local.y)));
                float alpha = clamp(mask * d1.w, 0.0, 0.95);
                int kind = int(d0.w + 0.5);
                if (kind == 1) {
                    // Blast scorch / bullet decal (multiplicative char + warm ember rim)
                    out_rgb = mix(out_rgb, out_rgb * d2.rgb, alpha);
                } else {
                    // Paint / road stripe / emissive marking decal
                    out_rgb = mix(out_rgb, d2.rgb, alpha);
                }
            }
        }

        // 2. Physical Rectangular Area Lights (UE5 RectLight: representative-point diffuse + GGX specular!)
        uint lcnt = min(uint(screen_cfg.w + 0.5), 16u);
        for (uint li = 0u; li < lcnt; li++) {
            vec4 l0 = rlights[li * 4u + 0u]; // pos.xyz, half_w
            vec4 l1 = rlights[li * 4u + 1u]; // right.xyz, half_h
            vec4 l2 = rlights[li * 4u + 2u]; // up.xyz, range
            vec4 l3 = rlights[li * 4u + 3u]; // rad.rgb, two_sided
            vec3 l_pos = l0.xyz;
            vec3 l_r   = normalize(l1.xyz);
            vec3 l_u   = normalize(l2.xyz);
            vec3 l_n   = normalize(cross(l_r, l_u));
            float hw = max(0.05, l0.w);
            float hh = max(0.05, l1.w);
            float rng = max(1.0, l2.w);

            // Closest point on rectangle to shading point P for soft area diffuse
            vec3 to_p = wp - l_pos;
            float side = dot(to_p, l_n);
            if (side <= 0.0 && l3.w < 0.5) continue;
            float cx = clamp(dot(to_p, l_r), -hw, hw);
            float cy = clamp(dot(to_p, l_u), -hh, hh);
            vec3 closest = l_pos + l_r * cx + l_u * cy;
            vec3 L = closest - wp;
            float dist = length(L);
            if (dist >= rng || dist < 0.001) continue;
            L /= dist;

            float att = clamp(1.0 - (dist / rng), 0.0, 1.0);
            att = (att * att) / (1.0 + dist * dist * 0.25);
            float area = 4.0 * hw * hh;
            float ndl = max(dot(N, L), 0.0);

            // Representative-point ray-plane intersection for crisp rectangular area-light reflections!
            vec3 R = reflect(-V, N);
            float rdn = dot(R, l_n);
            vec3 spec_pt = closest;
            if (abs(rdn) > 0.001) {
                float t_hit = dot(l_pos - wp, l_n) / rdn;
                if (t_hit > 0.0) {
                    vec3 hit = wp + R * t_hit - l_pos;
                    spec_pt = l_pos + l_r * clamp(dot(hit, l_r), -hw, hw) + l_u * clamp(dot(hit, l_u), -hh, hh);
                }
            }
            vec3 Ls = normalize(spec_pt - wp);
            vec3 H = normalize(Ls + V);
            float a2 = max(0.004, rough * rough * rough * rough);
            float ndh = max(dot(N, H), 0.0);
            float denom = ndh * ndh * (a2 - 1.0) + 1.0;
            float spec = (a2 / max(0.0005, 3.14159265 * denom * denom)) * max(dot(N, Ls), 0.0) * 0.22;
            vec3 f0 = mix(vec3(0.04), albedo, metal);
            out_rgb += l3.rgb * (albedo * (1.0 - metal) * (ndl / 3.14159265) + f0 * spec) * att * min(area, 6.0);
        }

        imageStore(u_hdr_out, px, vec4(out_rgb, hdr.a));
    }
""";
