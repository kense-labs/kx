// Pure-K UE5 Streaming Virtual Texturing (SVT) GPU Feedback Emission + Physical Tile Atlas Sampling Shaders.
// Works portably across Metal, Vulkan, and D3D12 via k-gfx v1.0.
namespace shaders_svt;

// Pass 1: GPU Virtual Texture Feedback Pass:
// Projects visible depth pixels into virtual UV space, estimates required Mip & Tile `(tex_id, mip, tx, ty)`,
// and atomically emits packed feedback words into `fb_words[1..4095]` (`fb_words[0]` = count) for CPU LRU streaming!
let SVT_FEEDBACK_CS = """
    layout(local_size_x = 8, local_size_y = 8, local_size_z = 1) in;

    layout(set = 0, binding = 0) uniform sampler2D u_depth;
    layout(set = 1, binding = 0) buffer SvtFeedbackBuf {
        uint fb_words[]; // [0]=count, [1..4095]=packed (tex_id<<24 | mip<<16 | ty<<8 | tx)
    };
    layout(set = 2, binding = 0) uniform SvtFeedbackUBO {
        vec4 cam_fwd;    // xyz: fwd, w: tan_half_fov
        vec4 cam_right;  // xyz: right, w: aspect
        vec4 cam_up;     // xyz: up, w: grid_dim (16)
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

        // World-space planar virtual UV tiled across scene; distance selects mip level 0..3!
        vec2 vuv = fract(wp.xz * 0.0625 + 0.5);
        uint mip = clamp(uint(floor(log2(max(1.0, lin_z * 0.25)))), 0u, 3u);
        uint gdim = max(1u, uint(cam_up.w + 0.5) >> mip);
        uint tx = clamp(uint(vuv.x * float(gdim)), 0u, gdim - 1u);
        uint ty = clamp(uint(vuv.y * float(gdim)), 0u, gdim - 1u);
        uint tex_id = 1u;
        uint packed = (tex_id << 24u) | (mip << 16u) | (ty << 8u) | tx;

        uint slot = atomicAdd(fb_words[0u], 1u);
        if (slot < 4095u) {
            fb_words[1u + slot] = packed;
        }
    }
""";

// Pass 2: SVT Physical Tile Atlas Sampler (uses Indirection RGBA8 texture -> Physical Atlas with border clamp!):
// Demonstrates full GPU indirection lookup + border-safe bilinear tile sampling on resident/fallback tiles.
let SVT_SAMPLE_CS = """
    layout(local_size_x = 8, local_size_y = 8, local_size_z = 1) in;

    layout(set = 0, binding = 0) uniform sampler2D u_indirection;
    layout(set = 0, binding = 1) uniform sampler2D u_phys_atlas;
    layout(rgba8, set = 1, binding = 0) writeonly uniform image2D u_out_vis;
    layout(set = 2, binding = 0) uniform SvtSampleUBO {
        vec4 info; // x: out_w, y: out_h, z: grid_dim (16), w: phys_dim (32)
    };

    void main() {
        ivec2 px = ivec2(gl_GlobalInvocationID.xy);
        int ow = int(info.x + 0.5);
        int oh = int(info.y + 0.5);
        if (px.x >= ow || px.y >= oh) return;

        vec2 vuv = (vec2(px) + 0.5) / vec2(float(ow), float(oh));
        vec4 ind = textureLod(u_indirection, vuv, 0.0);
        if (ind.a < 0.1) {
            imageStore(u_out_vis, px, vec4(0.08, 0.08, 0.12, 1.0));
            return;
        }
        float ptx = floor(ind.r * 255.0 + 0.5);
        float pty = floor(ind.g * 255.0 + 0.5);
        float gdim = max(1.0, info.z);
        float pdim = max(1.0, info.w);
        vec2 local_uv = clamp(fract(vuv * gdim), vec2(0.04), vec2(0.96)); // 2px border-safe clamp!
        vec2 atlas_uv = (vec2(ptx, pty) + local_uv) / pdim;
        vec4 col = textureLod(u_phys_atlas, atlas_uv, 0.0);
        imageStore(u_out_vis, px, vec4(col.rgb, 1.0));
    }
""";
