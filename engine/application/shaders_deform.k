// Pure-K UE5 GPU Compute Vertex Deformation: 4-Bone Linear Blend Skinning + Sparse Morph Target Blendshapes!
// Writes deformed `geometry::MeshVertex` (52B = 13 u32s) directly into a GPU vertex buffer consumed by
// both Shadow/VSM passes and the main PBR G-Buffer pass with zero CPU vertex loop!
namespace shaders_deform;

let MAX_MORPH_CHANNELS: i64 = 16;

let GPU_DEFORM_CS = """
    layout(local_size_x = 64, local_size_y = 1, local_size_z = 1) in;

    // Rest MeshVertex buffer: 13 u32s per vertex [pos3, norm3, tan4, uv2, col1]
    layout(set = 0, binding = 0) readonly buffer BaseVerts { uint src_v[]; };
    // Per-vertex skinning weights: 2 vec4s per vertex ([j0..j3], [w0..w3])
    layout(set = 0, binding = 1) readonly buffer SkinJW    { vec4 skin_jw[]; };
    // Bone matrix palette: up to 64 mat4s (4 vec4 columns each)
    layout(set = 0, binding = 2) readonly buffer BoneMats  { vec4 bones[]; };
    // Dense per-channel morph deltas: [channel * vert_count + vid] -> 2 vec4s ([dpos.xyz, 0], [dnrm.xyz, 0])
    layout(set = 0, binding = 3) readonly buffer MorphDeltas { vec4 m_deltas[]; };
    // Output deformed MeshVertex buffer (same 52B = 13 u32s layout!)
    layout(set = 1, binding = 0) buffer DstVerts           { uint dst_v[]; };

    layout(set = 2, binding = 0) uniform DeformUBO {
        vec4 counts;      // x: vert_count, y: morph_channels (0..16), z: use_skin (0/1), w: bone_count
        vec4 weights[4];  // 16 float morph weights packed into 4 vec4s
    };

    float get_weight(uint ch) {
        vec4 g = weights[ch >> 2u];
        uint lane = ch & 3u;
        if (lane == 0u) return g.x;
        if (lane == 1u) return g.y;
        if (lane == 2u) return g.z;
        return g.w;
    }

    void main() {
        uint vid = gl_GlobalInvocationID.x;
        uint vcnt = uint(counts.x + 0.5);
        if (vid >= vcnt) return;

        uint b = vid * 13u;
        vec3 pos = vec3(uintBitsToFloat(src_v[b + 0u]), uintBitsToFloat(src_v[b + 1u]), uintBitsToFloat(src_v[b + 2u]));
        vec3 nrm = vec3(uintBitsToFloat(src_v[b + 3u]), uintBitsToFloat(src_v[b + 4u]), uintBitsToFloat(src_v[b + 5u]));
        vec4 tan_v = vec4(uintBitsToFloat(src_v[b + 6u]), uintBitsToFloat(src_v[b + 7u]),
                          uintBitsToFloat(src_v[b + 8u]), uintBitsToFloat(src_v[b + 9u]));

        // 1. Apply up to 16 weighted Morph Target blendshape deltas on GPU
        uint mch = min(uint(counts.y + 0.5), 16u);
        for (uint c = 0u; c < mch; c++) {
            float w = get_weight(c);
            if (abs(w) <= 0.0001) continue;
            uint di = (c * vcnt + vid) * 2u;
            pos += m_deltas[di + 0u].xyz * w;
            nrm += m_deltas[di + 1u].xyz * w;
        }
        float nl = length(nrm);
        if (nl > 0.0001) nrm /= nl;

        // 2. Apply 4-Bone Linear Blend Skinning on GPU
        if (counts.z > 0.5) {
            uint bcnt = max(1u, uint(counts.w + 0.5));
            vec4 jidx = skin_jw[vid * 2u + 0u];
            vec4 jw   = skin_jw[vid * 2u + 1u];
            float wsum = jw.x + jw.y + jw.z + jw.w;
            if (wsum > 0.0001) {
                jw /= wsum;
                uint j0 = min(uint(jidx.x + 0.5), bcnt - 1u);
                uint j1 = min(uint(jidx.y + 0.5), bcnt - 1u);
                uint j2 = min(uint(jidx.z + 0.5), bcnt - 1u);
                uint j3 = min(uint(jidx.w + 0.5), bcnt - 1u);
                mat4 b0 = mat4(bones[j0 * 4u + 0u], bones[j0 * 4u + 1u], bones[j0 * 4u + 2u], bones[j0 * 4u + 3u]);
                mat4 b1 = mat4(bones[j1 * 4u + 0u], bones[j1 * 4u + 1u], bones[j1 * 4u + 2u], bones[j1 * 4u + 3u]);
                mat4 b2 = mat4(bones[j2 * 4u + 0u], bones[j2 * 4u + 1u], bones[j2 * 4u + 2u], bones[j2 * 4u + 3u]);
                mat4 b3 = mat4(bones[j3 * 4u + 0u], bones[j3 * 4u + 1u], bones[j3 * 4u + 2u], bones[j3 * 4u + 3u]);
                mat4 sm = b0 * jw.x + b1 * jw.y + b2 * jw.z + b3 * jw.w;
                pos = (sm * vec4(pos, 1.0)).xyz;
                nrm = normalize((sm * vec4(nrm, 0.0)).xyz);
                tan_v.xyz = normalize((sm * vec4(tan_v.xyz, 0.0)).xyz);
            }
        }

        dst_v[b + 0u]  = floatBitsToUint(pos.x);
        dst_v[b + 1u]  = floatBitsToUint(pos.y);
        dst_v[b + 2u]  = floatBitsToUint(pos.z);
        dst_v[b + 3u]  = floatBitsToUint(nrm.x);
        dst_v[b + 4u]  = floatBitsToUint(nrm.y);
        dst_v[b + 5u]  = floatBitsToUint(nrm.z);
        dst_v[b + 6u]  = floatBitsToUint(tan_v.x);
        dst_v[b + 7u]  = floatBitsToUint(tan_v.y);
        dst_v[b + 8u]  = floatBitsToUint(tan_v.z);
        dst_v[b + 9u]  = floatBitsToUint(tan_v.w);
        dst_v[b + 10u] = src_v[b + 10u];
        dst_v[b + 11u] = src_v[b + 11u];
        dst_v[b + 12u] = src_v[b + 12u];
    }
""";

// Unified GPU Skin + Morph + Exact Per-Vertex Motion Vector Compute Pre-Pass (zero skeletal TSR ghosting!).
let GPU_DEFORM_MOTION_CS = """
    layout(local_size_x = 64, local_size_y = 1, local_size_z = 1) in;

    layout(set = 0, binding = 0) readonly buffer BaseVerts   { uint src_v[]; };
    layout(set = 0, binding = 1) readonly buffer SkinJW      { vec4 skin_jw[]; };
    layout(set = 0, binding = 2) readonly buffer BoneMats    { vec4 bones[]; };
    layout(set = 0, binding = 3) readonly buffer MorphDeltas { vec4 m_deltas[]; };
    layout(set = 1, binding = 0) buffer DstVerts             { uint dst_v[]; };
    layout(set = 1, binding = 1) buffer MotionVecs           { vec4 vel_v[]; };

    layout(set = 2, binding = 0) uniform DeformUBO {
        vec4 counts;      // x: vert_count, y: morph_channels (0..16), z: use_skin (0/1), w: bone_count
        vec4 weights[4];
    };

    float get_weight(uint ch) {
        vec4 g = weights[ch >> 2u];
        uint lane = ch & 3u;
        if (lane == 0u) return g.x;
        if (lane == 1u) return g.y;
        if (lane == 2u) return g.z;
        return g.w;
    }

    void main() {
        uint vid = gl_GlobalInvocationID.x;
        uint vcnt = uint(counts.x + 0.5);
        if (vid >= vcnt) return;

        uint b = vid * 13u;
        vec3 prev_pos = vec3(uintBitsToFloat(dst_v[b + 0u]), uintBitsToFloat(dst_v[b + 1u]), uintBitsToFloat(dst_v[b + 2u]));
        vec3 pos = vec3(uintBitsToFloat(src_v[b + 0u]), uintBitsToFloat(src_v[b + 1u]), uintBitsToFloat(src_v[b + 2u]));
        vec3 nrm = vec3(uintBitsToFloat(src_v[b + 3u]), uintBitsToFloat(src_v[b + 4u]), uintBitsToFloat(src_v[b + 5u]));
        vec4 tan_v = vec4(uintBitsToFloat(src_v[b + 6u]), uintBitsToFloat(src_v[b + 7u]),
                          uintBitsToFloat(src_v[b + 8u]), uintBitsToFloat(src_v[b + 9u]));

        uint mch = min(uint(counts.y + 0.5), 16u);
        for (uint c = 0u; c < mch; c++) {
            float w = get_weight(c);
            if (abs(w) <= 0.0001) continue;
            uint di = (c * vcnt + vid) * 2u;
            pos += m_deltas[di + 0u].xyz * w;
            nrm += m_deltas[di + 1u].xyz * w;
        }
        float nl = length(nrm);
        if (nl > 0.0001) nrm /= nl;

        if (counts.z > 0.5) {
            uint bcnt = max(1u, uint(counts.w + 0.5));
            vec4 jidx = skin_jw[vid * 2u + 0u];
            vec4 jw   = skin_jw[vid * 2u + 1u];
            float wsum = jw.x + jw.y + jw.z + jw.w;
            if (wsum > 0.0001) {
                jw /= wsum;
                uint j0 = min(uint(jidx.x + 0.5), bcnt - 1u);
                uint j1 = min(uint(jidx.y + 0.5), bcnt - 1u);
                uint j2 = min(uint(jidx.z + 0.5), bcnt - 1u);
                uint j3 = min(uint(jidx.w + 0.5), bcnt - 1u);
                mat4 b0 = mat4(bones[j0 * 4u + 0u], bones[j0 * 4u + 1u], bones[j0 * 4u + 2u], bones[j0 * 4u + 3u]);
                mat4 b1 = mat4(bones[j1 * 4u + 0u], bones[j1 * 4u + 1u], bones[j1 * 4u + 2u], bones[j1 * 4u + 3u]);
                mat4 b2 = mat4(bones[j2 * 4u + 0u], bones[j2 * 4u + 1u], bones[j2 * 4u + 2u], bones[j2 * 4u + 3u]);
                mat4 b3 = mat4(bones[j3 * 4u + 0u], bones[j3 * 4u + 1u], bones[j3 * 4u + 2u], bones[j3 * 4u + 3u]);
                mat4 sm = b0 * jw.x + b1 * jw.y + b2 * jw.z + b3 * jw.w;
                pos = (sm * vec4(pos, 1.0)).xyz;
                nrm = normalize((sm * vec4(nrm, 0.0)).xyz);
                tan_v.xyz = normalize((sm * vec4(tan_v.xyz, 0.0)).xyz);
            }
        }

        vec3 delta = pos - prev_pos;
        vel_v[vid] = vec4(delta, length(delta));
        dst_v[b + 0u]  = floatBitsToUint(pos.x);
        dst_v[b + 1u]  = floatBitsToUint(pos.y);
        dst_v[b + 2u]  = floatBitsToUint(pos.z);
        dst_v[b + 3u]  = floatBitsToUint(nrm.x);
        dst_v[b + 4u]  = floatBitsToUint(nrm.y);
        dst_v[b + 5u]  = floatBitsToUint(nrm.z);
        dst_v[b + 6u]  = floatBitsToUint(tan_v.x);
        dst_v[b + 7u]  = floatBitsToUint(tan_v.y);
        dst_v[b + 8u]  = floatBitsToUint(tan_v.z);
        dst_v[b + 9u]  = floatBitsToUint(tan_v.w);
        dst_v[b + 10u] = src_v[b + 10u];
        dst_v[b + 11u] = src_v[b + 11u];
        dst_v[b + 12u] = src_v[b + 12u];
    }
""";
