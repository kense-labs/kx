// UE5 Virtual Shadow Maps (VSM) GPU Depth Page-Marking + Physical Tile Depth Shaders.
// Works across Metal, Vulkan, and D3D12 via k-gfx v1.0.
namespace shaders_vsm;

// GPU Depth-Buffer Page-Marking Compute Pass:
// Projects every visible G-Buffer pixel into up to 17 shadowing lights (0 = directional clipmap, 1..16 = local lights)
// and atomically sets its required `(light_slot, vx, vy)` bit in a 512 x u32 (16,384-bit) request bitset!
let VSM_MARK_PAGES_CS = """
    layout(local_size_x = 8, local_size_y = 8, local_size_z = 1) in;

    layout(set = 0, binding = 0) uniform sampler2D u_depth;
    layout(set = 0, binding = 1) readonly buffer VsmLightMats {
        vec4 light_vps[]; // Up to 64 light view-projection matrices (4 vec4 columns each)
    };
    layout(set = 1, binding = 0) buffer VsmReqBits {
        uint req_bits[]; // 512 u32 words = 16,384 virtual page request bits
    };
    layout(set = 2, binding = 0) uniform VsmMarkUBO {
        vec4 cam_fwd;    // xyz: fwd, w: tan_half_fov
        vec4 cam_right;  // xyz: right, w: aspect
        vec4 cam_up;     // xyz: up, w: light_count
        vec4 eye_near;   // xyz: eye, w: near_z
        vec4 screen_far; // x: w, y: h, z: far_z, w: stride_px
    };

    float linearize_depth(float d, float zn, float zf) {
        return (zn * zf) / max(zf - d * (zf - zn), 0.0001);
    }

    void main() {
        int stride = max(1, int(screen_far.w + 0.5));
        ivec2 px = ivec2(gl_GlobalInvocationID.xy) * stride;
        int w = int(screen_far.x + 0.5);
        int h = int(screen_far.y + 0.5);
        if (px.x >= w || px.y >= h) return;

        vec2 uv = (vec2(px) + 0.5) / vec2(float(w), float(h));
        float raw_d = textureLod(u_depth, uv, 0.0).r;
        if (raw_d >= 0.9995) return;

        vec2 ndc = vec2(uv.x * 2.0 - 1.0, 1.0 - uv.y * 2.0);
        vec3 ray = cam_fwd.xyz + cam_right.xyz * (ndc.x * cam_fwd.w * cam_right.w) + cam_up.xyz * (ndc.y * cam_fwd.w);
        float lin_z = linearize_depth(raw_d, eye_near.w, screen_far.z);
        vec3 wp = eye_near.xyz + ray * lin_z;

        uint lcnt = min(uint(cam_up.w + 0.5), 17u);
        for (uint li = 0u; li < lcnt; li++) {
            uint lb = li * 4u;
            mat4 lvp = mat4(light_vps[lb + 0u], light_vps[lb + 1u], light_vps[lb + 2u], light_vps[lb + 3u]);
            vec4 lp = lvp * vec4(wp, 1.0);
            if (lp.w <= 0.001) continue;
            vec3 lndc = lp.xyz / lp.w;
            if (lndc.z < 0.0 || lndc.z > 1.0) continue;
            vec2 luv = vec2(lndc.x * 0.5 + 0.5, 0.5 - lndc.y * 0.5);
            if (luv.x < 0.0 || luv.x >= 1.0 || luv.y < 0.0 || luv.y >= 1.0) continue;
            uint vx = clamp(uint(luv.x * 16.0), 0u, 15u);
            uint vy = clamp(uint(luv.y * 16.0), 0u, 15u);
            uint vk = (li * 16u + vy) * 16u + vx;
            atomicOr(req_bits[vk >> 5u], 1u << (vk & 31u));
        }
    }
""";

// VSM Page Depth Renderer for Instanced MeshVertex + MeshInstance (supports quaternion rotation & scale!)
let VSM_MESH_DEPTH_VS = """
    layout(location = 0) in vec3 a_pos;
    layout(location = 1) in vec3 a_normal;
    layout(location = 2) in vec4 a_tangent;
    layout(location = 3) in vec2 a_uv;
    layout(location = 4) in vec4 a_color;

    layout(location = 5) in vec3 i_pos;
    layout(location = 6) in vec3 i_scale;
    layout(location = 7) in vec4 i_rot;
    layout(location = 8) in vec4 i_color;
    layout(location = 9) in vec4 i_mat_flags;
    layout(location = 10) in vec3 i_prev_pos;
    layout(location = 11) in vec4 i_prev_rot;

    layout(set = 1, binding = 0) uniform VsmPageUBO {
        mat4 page_vp;   // Light view-projection matrix
        vec4 tile_crop; // x: sx(16), y: sy(16), z: ox, w: oy -> zooms exact 1/16x1/16 virtual page!
    };

    vec3 qrot(vec4 q, vec3 v) {
        vec3 t = 2.0 * cross(q.xyz, v);
        return v + q.w * t + cross(q.xyz, t);
    }

    void main() {
        vec3 wp = i_pos + qrot(i_rot, a_pos * i_scale);
        vec4 cp = page_vp * vec4(wp, 1.0);
        cp.xy = cp.xy * tile_crop.xy + tile_crop.zw * cp.w;
        gl_Position = cp;
    }
""";

let VSM_MESH_DEPTH_FS = """
    void main() {}
""";

// End-to-End VSM Multi-Light Shadow Resolver (16-tap Vogel Disk PCF against 4096^2 Physical Pool + GPU Page Table!):
// Writes screen-space shadow mask: R = directional VSM shadow, G = local-lights aggregate VSM shadow,
// B = page mapped debug (1=resident), A = fresh dirty render debug (1=rendered this frame).
let VSM_RESOLVE_SHADOW_CS = """
    layout(local_size_x = 8, local_size_y = 8, local_size_z = 1) in;

    layout(set = 0, binding = 0) uniform sampler2D u_depth;
    layout(set = 0, binding = 1) uniform sampler2D u_vsm_pool;
    layout(set = 0, binding = 2) readonly buffer VsmLightMats { vec4 light_vps[]; };
    layout(set = 0, binding = 3) readonly buffer VsmPageTable { uint page_table[]; }; // 17 * 256 entries
    layout(rgba8, set = 1, binding = 0) writeonly uniform image2D u_vsm_shadow;
    layout(set = 2, binding = 0) uniform VsmResolveUBO {
        vec4 cam_fwd;    // xyz: fwd, w: tan_half_fov
        vec4 cam_right;  // xyz: right, w: aspect
        vec4 cam_up;     // xyz: up, w: light_count
        vec4 eye_near;   // xyz: eye, w: near_z
        vec4 screen_far; // x: w, y: h, z: far_z, w: time_sec
    };

    float linearize_depth(float d, float zn, float zf) {
        return (zn * zf) / max(zf - d * (zf - zn), 0.0001);
    }

    // Sample a single light's VSM virtual page table -> 4096^2 physical 128x128 tile with 16-tap Vogel PCF!
    vec3 eval_vsm_light(uint li, vec3 wp, float rot_angle) {
        uint lb = li * 4u;
        mat4 lvp = mat4(light_vps[lb + 0u], light_vps[lb + 1u], light_vps[lb + 2u], light_vps[lb + 3u]);
        vec4 lp = lvp * vec4(wp, 1.0);
        if (lp.w <= 0.001) return vec3(1.0, 0.0, 0.0);
        vec3 lndc = lp.xyz / lp.w;
        if (lndc.z <= 0.0001 || lndc.z >= 0.9995) return vec3(1.0, 0.0, 0.0);
        vec2 luv = vec2(lndc.x * 0.5 + 0.5, 0.5 - lndc.y * 0.5);
        if (luv.x <= 0.001 || luv.x >= 0.999 || luv.y <= 0.001 || luv.y >= 0.999) return vec3(1.0, 0.0, 0.0);

        vec2 page_f = luv * 16.0;
        uint vx = clamp(uint(floor(page_f.x)), 0u, 15u);
        uint vy = clamp(uint(floor(page_f.y)), 0u, 15u);
        uint vk = (li * 16u + vy) * 16u + vx;
        uint entry = page_table[vk];
        if ((entry & 65536u) == 0u) return vec3(1.0, 0.0, 0.0);

        uint ptx = entry & 255u;
        uint pty = (entry >> 8u) & 255u;
        float is_fresh = ((entry & 131072u) != 0u) ? 1.0 : 0.0;

        vec2 local_uv = fract(page_f);
        // Clamp strictly inside [1.5/128 .. 126.5/128] so 16-tap PCF never bleeds across adjacent physical tiles!
        vec2 tile_min = (vec2(float(ptx), float(pty)) * 128.0 + 1.5) / 4096.0;
        vec2 tile_max = (vec2(float(ptx) + 1.0, float(pty) + 1.0) * 128.0 - 1.5) / 4096.0;
        vec2 base_uv  = (vec2(float(ptx), float(pty)) + local_uv) / 32.0;

        float bias = (li == 0u) ? 0.0022 : 0.0016;
        float radius = 1.6 / 4096.0;
        float lit_sum = 0.0;
        for (int k = 0; k < 16; k++) {
            float r = sqrt((float(k) + 0.5) / 16.0) * radius;
            float theta = float(k) * 2.3999632 + rot_angle;
            vec2 off = vec2(cos(theta), sin(theta)) * r;
            vec2 suv = clamp(base_uv + off, tile_min, tile_max);
            float sd = textureLod(u_vsm_pool, suv, 0.0).r;
            lit_sum += ((lndc.z - bias) <= sd) ? 1.0 : 0.0;
        }
        return vec3(lit_sum / 16.0, 1.0, is_fresh);
    }

    void main() {
        ivec2 px = ivec2(gl_GlobalInvocationID.xy);
        int w = int(screen_far.x + 0.5);
        int h = int(screen_far.y + 0.5);
        if (px.x >= w || px.y >= h) return;

        vec2 uv = (vec2(px) + 0.5) / vec2(float(w), float(h));
        float raw_d = textureLod(u_depth, uv, 0.0).r;
        if (raw_d >= 0.9995) {
            imageStore(u_vsm_shadow, px, vec4(1.0, 1.0, 0.0, 0.0));
            return;
        }

        vec2 ndc = vec2(uv.x * 2.0 - 1.0, 1.0 - uv.y * 2.0);
        vec3 ray = cam_fwd.xyz + cam_right.xyz * (ndc.x * cam_fwd.w * cam_right.w) + cam_up.xyz * (ndc.y * cam_fwd.w);
        float lin_z = linearize_depth(raw_d, eye_near.w, screen_far.z);
        vec3 wp = eye_near.xyz + ray * lin_z;

        float rot = fract(52.9829189 * fract(dot(vec2(px), vec2(0.06711056, 0.00583715)))) * 6.2831853;
        uint lcnt = min(uint(cam_up.w + 0.5), 17u);

        vec3 sun_res = (lcnt > 0u) ? eval_vsm_light(0u, wp, rot) : vec3(1.0, 0.0, 0.0);
        float loc_sh = 1.0;
        float any_map = sun_res.y;
        float any_fresh = sun_res.z;
        for (uint li = 1u; li < lcnt; li++) {
            vec3 lr = eval_vsm_light(li, wp, rot);
            if (lr.y > 0.5) {
                loc_sh = min(loc_sh, lr.x);
                any_map = 1.0;
                any_fresh = max(any_fresh, lr.z);
            }
        }
        imageStore(u_vsm_shadow, px, vec4(sun_res.x, loc_sh, any_map, any_fresh));
    }
""";
