// GPU-Driven 6-Mip Hierarchical-Z (Hi-Z) Depth Pyramid + Compute Frustum/Hi-Z Indirect Culling Shaders.
// Powered by k-gfx v0.9.0 (`begin_compute_targets`, `draw_indexed_indirect`).
namespace shaders_hiz;

let HIZ_W:                 i64 = 256;
let HIZ_H:                 i64 = 128;
let HIZ_MIPS:              i64 = 6;     // 256x128 -> 128x64 -> 64x32 -> 32x16 -> 16x8 -> 8x4
let MESH_INST_UINTS:       i64 = 22;    // sizeof(MeshInstance) == 88 bytes == 22 u32 words
let MAX_INDIRECT_BATCHES:  i64 = 64;    // 64 batches * 20 bytes = 1,280 bytes indirect cmd buffer

// Pass A: Downsample viewport depth (`hdr_depth`, 0=near, 1=far) into Hi-Z Mip 0 (256x128 R32F) using max depth.
let HIZ_COPY_DEPTH_CS = """
    layout(local_size_x = 8, local_size_y = 8, local_size_z = 1) in;

    layout(set = 0, binding = 0) uniform sampler2D u_depth;
    layout(r32f, set = 1, binding = 0) writeonly uniform image2D u_hiz_out;
    layout(set = 2, binding = 0) uniform HizCopyUBO {
        vec4 info; // x: dst_w, y: dst_h, z: inv_dst_w, w: inv_dst_h
    };

    void main() {
        ivec2 p = ivec2(gl_GlobalInvocationID.xy);
        int dw = int(info.x + 0.5);
        int dh = int(info.y + 0.5);
        if (p.x >= dw || p.y >= dh) return;
        vec2 inv = info.zw;
        vec2 uv = (vec2(p) + 0.5) * inv;
        vec2 q = inv * 0.25;
        float d0 = textureLod(u_depth, clamp(uv + vec2(-q.x, -q.y), 0.0, 1.0), 0.0).r;
        float d1 = textureLod(u_depth, clamp(uv + vec2( q.x, -q.y), 0.0, 1.0), 0.0).r;
        float d2 = textureLod(u_depth, clamp(uv + vec2(-q.x,  q.y), 0.0, 1.0), 0.0).r;
        float d3 = textureLod(u_depth, clamp(uv + vec2( q.x,  q.y), 0.0, 1.0), 0.0).r;
        float dmax = max(max(d0, d1), max(d2, d3));
        imageStore(u_hiz_out, p, vec4(dmax, 0.0, 0.0, 0.0));
    }
""";

// Pass B: Build Hi-Z Mips 1..5 in-place via `begin_compute_targets` (conservative 2x2 max depth).
let HIZ_DOWNSAMPLE_CS = """
    layout(local_size_x = 8, local_size_y = 8, local_size_z = 1) in;

    layout(set = 0, binding = 0) uniform sampler2D u_hiz_in;
    layout(r32f, set = 1, binding = 0) writeonly uniform image2D u_hiz_out;
    layout(set = 2, binding = 0) uniform HizDownUBO {
        vec4 info; // x: dst_w, y: dst_h, z: src_mip, w: unused
    };

    void main() {
        ivec2 p = ivec2(gl_GlobalInvocationID.xy);
        int dw = int(info.x + 0.5);
        int dh = int(info.y + 0.5);
        if (p.x >= dw || p.y >= dh) return;
        int smip = int(info.z + 0.5);
        ivec2 ssz = max(ivec2(1), textureSize(u_hiz_in, smip));
        ivec2 smax = ssz - ivec2(1);
        ivec2 base = p * 2;
        float d0 = texelFetch(u_hiz_in, clamp(base + ivec2(0, 0), ivec2(0), smax), smip).r;
        float d1 = texelFetch(u_hiz_in, clamp(base + ivec2(1, 0), ivec2(0), smax), smip).r;
        float d2 = texelFetch(u_hiz_in, clamp(base + ivec2(0, 1), ivec2(0), smax), smip).r;
        float d3 = texelFetch(u_hiz_in, clamp(base + ivec2(1, 1), ivec2(0), smax), smip).r;
        float dmax = max(max(d0, d1), max(d2, d3));
        imageStore(u_hiz_out, p, vec4(dmax, 0.0, 0.0, 0.0));
    }
""";

// Pass C: GPU-Driven Frustum + Previous-Frame Hi-Z Occlusion Culling + Compaction -> `IndexedIndirectDrawCmd`!
// Zero CPU readback: atomically appends surviving 22-uint `MeshInstance` records and increments `cmd.num_instances`.
let GPU_CULL_INDIRECT_CS = """
    layout(local_size_x = 64, local_size_y = 1, local_size_z = 1) in;

    layout(set = 0, binding = 0) uniform sampler2D u_hiz;
    layout(set = 0, binding = 1) readonly buffer SrcInsts {
        uint src_words[];
    };
    layout(set = 1, binding = 0) buffer DstInsts {
        uint dst_words[];
    };
    layout(set = 1, binding = 1) buffer IndirectCmds {
        uint cmd_words[]; // 5 uints per batch: [num_indices, num_instances, first_index, vertex_offset, first_instance]
    };
    layout(set = 2, binding = 0) uniform GpuCullUBO {
        mat4 hiz_vp;
        vec4 planes[6];
        vec4 batch_info; // x: src_start, y: inst_count, z: cmd_slot, w: dst_start
        vec4 cull_info;  // x: mesh_radius, y: hiz_enabled, z: hiz_w, w: hiz_h
        vec4 aabb_min;   // xyz: local center offset, w: hiz_max_mip
        vec4 aabb_max;   // xyz: local half extents, w: near_z
    };

    void main() {
        uint tid = gl_GlobalInvocationID.x;
        uint inst_count = uint(batch_info.y + 0.5);
        if (tid >= inst_count) return;

        uint src_idx = uint(batch_info.x + 0.5) + tid;
        uint sbase = src_idx * 22u;
        vec3 pos = vec3(
            uintBitsToFloat(src_words[sbase + 0u]),
            uintBitsToFloat(src_words[sbase + 1u]),
            uintBitsToFloat(src_words[sbase + 2u])
        );
        vec3 scl = abs(vec3(
            uintBitsToFloat(src_words[sbase + 3u]),
            uintBitsToFloat(src_words[sbase + 4u]),
            uintBitsToFloat(src_words[sbase + 5u])
        ));

        float max_s = max(scl.x, max(scl.y, scl.z));
        vec3 center = pos + aabb_min.xyz * scl;
        float radius = max(0.05, cull_info.x * max_s);

        // 1. 6-Plane Frustum Sphere Test (matches engine/domain/culling.k Gribb-Hartmann planes)
        for (int i = 0; i < 6; i++) {
            vec4 pl = planes[i];
            if (dot(pl.xyz, center) + pl.w < -radius) {
                return;
            }
        }

        // 2. Conservative Previous-Frame GPU Hi-Z Occlusion Test (only when Hi-Z pyramid is valid)
        if (cull_info.y > 0.5) {
            vec3 ext = max(vec3(radius), aabb_max.xyz * scl);
            vec2 uv_min = vec2(1.0);
            vec2 uv_max = vec2(0.0);
            float z_min = 1.0;
            bool in_front = true;

            for (int c = 0; c < 8; c++) {
                vec3 ofs = vec3(
                    ((c & 1) != 0) ? ext.x : -ext.x,
                    ((c & 2) != 0) ? ext.y : -ext.y,
                    ((c & 4) != 0) ? ext.z : -ext.z
                );
                vec4 clip_p = hiz_vp * vec4(center + ofs, 1.0);
                if (clip_p.w <= max(0.05, aabb_max.w)) {
                    in_front = false;
                    break;
                }
                vec3 ndc = clip_p.xyz / clip_p.w;
                vec2 uv = vec2(ndc.x * 0.5 + 0.5, 0.5 - ndc.y * 0.5);
                uv_min = min(uv_min, uv);
                uv_max = max(uv_max, uv);
                z_min = min(z_min, ndc.z);
            }

            if (in_front && z_min > 0.0 && uv_min.x >= 0.0 && uv_max.x <= 1.0 && uv_min.y >= 0.0 && uv_max.y <= 1.0) {
                vec2 px_sz = max(vec2(1.0), (uv_max - uv_min) * vec2(cull_info.z, cull_info.w));
                float max_dim = max(px_sz.x, px_sz.y);
                float mip = clamp(ceil(log2(max_dim)), 0.0, aabb_min.w);
                float h0 = textureLod(u_hiz, uv_min, mip).r;
                float h1 = textureLod(u_hiz, vec2(uv_max.x, uv_min.y), mip).r;
                float h2 = textureLod(u_hiz, vec2(uv_min.x, uv_max.y), mip).r;
                float h3 = textureLod(u_hiz, uv_max, mip).r;
                float hiz_z = max(max(h0, h1), max(h2, h3));
                if (z_min > hiz_z + 0.0025) {
                    return;
                }
            }
        }

        // 3. Survive: atomically allocate compacted instance slot & copy 22 uints (88B MeshInstance) verbatim
        uint cmd_slot = uint(batch_info.z + 0.5);
        uint local_dst = atomicAdd(cmd_words[cmd_slot * 5u + 1u], 1u);
        uint dst_idx = uint(batch_info.w + 0.5) + local_dst;
        uint dbase = dst_idx * 22u;
        for (uint k = 0u; k < 22u; k++) {
            dst_words[dbase + k] = src_words[sbase + k];
        }
    }
""";
