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
        mat4 page_vp; // Light VP cropped to exact 128x128 virtual page sub-frustum!
    };

    vec3 qrot(vec4 q, vec3 v) {
        vec3 t = 2.0 * cross(q.xyz, v);
        return v + q.w * t + cross(q.xyz, t);
    }

    void main() {
        vec3 wp = i_pos + qrot(i_rot, a_pos * i_scale);
        gl_Position = page_vp * vec4(wp, 1.0);
    }
""";

let VSM_MESH_DEPTH_FS = """
    void main() {}
""";
