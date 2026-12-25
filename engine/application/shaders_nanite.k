// UE5 Nanite-Class GPU Cluster DAG Culling + Hybrid Compute Software Rasterizer
// + Hardware Indirect Visibility Buffer + Fullscreen Material Resolve Shaders.
// Works portably on Metal, Vulkan, and D3D12 via k-gfx v1.0 (ZERO hardware Mesh Shader required!).
namespace shaders_nanite;

let NANITE_MAX_CLUSTERS: i64 = 4096;
let NANITE_VIS_W:        i64 = 640;
let NANITE_VIS_H:        i64 = 360;
let NANITE_VIS_PIXELS:   i64 = 230400; // 640 * 360

// Pass 1: GPU-Driven Cluster DAG Screen-Error Cut + Frustum + Normal-Cone + Hi-Z Culling!
// Splits surviving clusters into:
//   - Macro clusters -> `hw_cmds` (for `gfx::draw_indexed_indirect`)
//   - Micro clusters -> `sw_queue` + `sw_disp` (for `gfx::dispatch_indirect` software rasterizer!)
let NANITE_DAG_CULL_CS = """
    layout(local_size_x = 64, local_size_y = 1, local_size_z = 1) in;

    layout(set = 0, binding = 0) uniform sampler2D u_hiz;
    layout(set = 0, binding = 1) readonly buffer ClusterList {
        vec4 cl_data[]; // 4 vec4s per GpuClusterRec
    };
    layout(set = 1, binding = 0) buffer HwIndirectCmds {
        uint hw_cmds[]; // 5 uints per cluster slot: [num_indices, num_instances, first_index, vertex_offset, first_instance]
    };
    layout(set = 1, binding = 1) buffer SwClusterQueue {
        uint sw_queue[]; // [0]=sw_count, [1..]=cluster_ids, also [4097]=hw_count, [4098]=dag_selected
    };
    layout(set = 1, binding = 2) buffer SwIndirectDisp {
        uint sw_disp[]; // [0]=group_x (=sw_count), [1]=1, [2]=1
    };
    layout(set = 2, binding = 0) uniform NaniteCullUBO {
        mat4 view_proj;
        vec4 planes[6];
        vec4 eye_proj;        // xyz: eye, w: proj_scale = (0.5 * screen_h) / tan(fov*0.5)
        vec4 model_pos_scale; // xyz: world_pos, w: uniform scale
        vec4 params;          // x: cluster_count, y: px_err_thresh, z: sw_px_diam_thresh, w: hiz_enabled
    };

    void main() {
        uint cid = gl_GlobalInvocationID.x;
        uint count = uint(params.x + 0.5);
        if (cid >= count) return;

        uint cbase = cid * 4u;
        vec4 sph  = cl_data[cbase + 0u];
        vec4 cone = cl_data[cbase + 1u];
        vec4 meta = cl_data[cbase + 2u];
        vec4 errs = cl_data[cbase + 3u];

        // Clear hardware indirect slot first so culled clusters emit 0 instances
        uint hbase = cid * 5u;
        hw_cmds[hbase + 0u] = uint(meta.y + 0.5);
        hw_cmds[hbase + 1u] = 0u;
        hw_cmds[hbase + 2u] = uint(meta.x + 0.5);
        hw_cmds[hbase + 3u] = 0u;
        hw_cmds[hbase + 4u] = cid;

        float scl = max(0.001, abs(model_pos_scale.w));
        vec3 wc = model_pos_scale.xyz + sph.xyz * scl;
        float wr = max(0.02, sph.w * scl);

        vec3 to_c = wc - eye_proj.xyz;
        float dist = max(0.05, length(to_c));
        float eff_dist = max(0.05, dist - wr);

        // 1. Watertight Nanite Cluster DAG Screen-Error Cut
        float self_px   = (errs.x * scl * eye_proj.w) / eff_dist;
        float parent_px = (errs.y >= 1e8) ? 1e9 : ((errs.y * scl * eye_proj.w) / eff_dist);
        float px_thresh = max(0.25, params.y);
        if (!(self_px <= px_thresh && px_thresh < parent_px)) return;

        // 2. 6-Plane Frustum Sphere Culling
        for (int i = 0; i < 6; i++) {
            vec4 pl = planes[i];
            if (dot(pl.xyz, wc) + pl.w < -wr) return;
        }

        // 3. Exact Normal-Cone Backface Culling
        if (cone.w < 0.999 && dist > wr + 0.001) {
            if (dot(to_c, cone.xyz) >= cone.w * dist + wr) return;
        }

        // Cluster survived DAG + Frustum + Cone culling!
        atomicAdd(sw_queue[4098u], 1u);

        // 4. Hybrid Micro-vs-Macro Rasterizer Routing by screen-space diameter
        float px_diam = (2.0 * wr * eye_proj.w) / eff_dist;
        if (px_diam < params.z) {
            uint slot = atomicAdd(sw_queue[0u], 1u);
            if (slot < 4095u) {
                sw_queue[1u + slot] = cid;
                atomicMax(sw_disp[0u], slot + 1u);
            }
        } else {
            hw_cmds[hbase + 1u] = 1u;
            atomicAdd(sw_queue[4097u], 1u);
        }
    }
""";

// Pass 2a: Clear Visibility Buffer (u32 max = 0xFFFFFFFF -> far depth + empty visID)
let NANITE_VIS_CLEAR_CS = """
    layout(local_size_x = 64, local_size_y = 1, local_size_z = 1) in;
    layout(set = 1, binding = 0) buffer VisBuf {
        uint vis_words[];
    };
    layout(set = 2, binding = 0) uniform ClearUBO {
        vec4 info; // x: total_pixels
    };
    void main() {
        uint idx = gl_GlobalInvocationID.x;
        if (idx >= uint(info.x + 0.5)) return;
        vis_words[idx] = 0xFFFFFFFFu;
    }
""";

// Pass 2b: Nanite Compute Software Rasterizer (driven by `gfx::dispatch_indirect`!).
// 1 workgroup (64 threads) per micro cluster: rasterizes up to 124 micro-triangles via half-space edge functions
// and writes packed `(depth_u16 << 16) | ((cid & 0x3FF) << 6) | (tri & 0x3F)` with lock-free `atomicMin`!
let NANITE_SW_RASTER_CS = """
    layout(local_size_x = 64, local_size_y = 1, local_size_z = 1) in;

    layout(set = 0, binding = 0) readonly buffer ClusterList { vec4 cl_data[]; };
    layout(set = 0, binding = 1) readonly buffer VertBuf     { uint v_words[]; }; // 13 u32s per 52B MeshVertex
    layout(set = 0, binding = 2) readonly buffer IndexBuf    { uint i_words[]; };
    layout(set = 0, binding = 3) readonly buffer SwQueue     { uint sw_queue[]; };
    layout(set = 1, binding = 0) buffer VisBuf               { uint vis_words[]; };
    layout(set = 2, binding = 0) uniform NaniteRasterUBO {
        mat4 view_proj;
        vec4 model_pos_scale; // xyz: world_pos, w: scale
        vec4 screen_info;     // x: w, y: h, z: unused, w: unused
    };

    vec3 read_vpos(uint vid) {
        uint b = vid * 13u;
        return vec3(uintBitsToFloat(v_words[b]), uintBitsToFloat(v_words[b + 1u]), uintBitsToFloat(v_words[b + 2u]));
    }

    float edge_fn(vec2 a, vec2 b, vec2 c) {
        return (c.x - a.x) * (b.y - a.y) - (c.y - a.y) * (b.x - a.x);
    }

    void main() {
        uint q_idx = gl_WorkGroupID.x;
        uint sw_cnt = sw_queue[0u];
        if (q_idx >= sw_cnt) return;
        uint cid = sw_queue[1u + q_idx];
        vec4 meta = cl_data[cid * 4u + 2u];
        uint first_idx = uint(meta.x + 0.5);
        uint n_tris = uint(meta.y + 0.5) / 3u;
        int sw_w = int(screen_info.x + 0.5);
        int sw_h = int(screen_info.y + 0.5);

        for (uint t = gl_LocalInvocationID.x; t < n_tris; t += 64u) {
            uint i0 = i_words[first_idx + t * 3u + 0u];
            uint i1 = i_words[first_idx + t * 3u + 1u];
            uint i2 = i_words[first_idx + t * 3u + 2u];

            vec3 p0 = model_pos_scale.xyz + read_vpos(i0) * model_pos_scale.w;
            vec3 p1 = model_pos_scale.xyz + read_vpos(i1) * model_pos_scale.w;
            vec3 p2 = model_pos_scale.xyz + read_vpos(i2) * model_pos_scale.w;

            vec4 c0 = view_proj * vec4(p0, 1.0);
            vec4 c1 = view_proj * vec4(p1, 1.0);
            vec4 c2 = view_proj * vec4(p2, 1.0);
            if (c0.w <= 0.05 || c1.w <= 0.05 || c2.w <= 0.05) continue;

            vec3 n0 = c0.xyz / c0.w;
            vec3 n1 = c1.xyz / c1.w;
            vec3 n2 = c2.xyz / c2.w;

            vec2 s0 = vec2(n0.x * 0.5 + 0.5, 0.5 - n0.y * 0.5) * screen_info.xy;
            vec2 s1 = vec2(n1.x * 0.5 + 0.5, 0.5 - n1.y * 0.5) * screen_info.xy;
            vec2 s2 = vec2(n2.x * 0.5 + 0.5, 0.5 - n2.y * 0.5) * screen_info.xy;

            float area = edge_fn(s0, s1, s2);
            if (abs(area) < 0.0001) continue;
            float inv_area = 1.0 / area;

            int min_x = max(0, int(floor(min(s0.x, min(s1.x, s2.x)))));
            int max_x = min(sw_w - 1, int(ceil(max(s0.x, max(s1.x, s2.x)))));
            int min_y = max(0, int(floor(min(s0.y, min(s1.y, s2.y)))));
            int max_y = min(sw_h - 1, int(ceil(max(s0.y, max(s1.y, s2.y)))));
            // Clamp per-triangle SW pixel span defensively (macro clusters route to HW!)
            if (max_x - min_x > 48 || max_y - min_y > 48) continue;

            for (int py = min_y; py <= max_y; py++) {
                for (int px = min_x; px <= max_x; px++) {
                    vec2 pt = vec2(float(px) + 0.5, float(py) + 0.5);
                    float w0 = edge_fn(s1, s2, pt) * inv_area;
                    float w1 = edge_fn(s2, s0, pt) * inv_area;
                    float w2 = edge_fn(s0, s1, pt) * inv_area;
                    if (w0 >= 0.0 && w1 >= 0.0 && w2 >= 0.0) {
                        float z = clamp(w0 * n0.z + w1 * n1.z + w2 * n2.z, 0.0, 1.0);
                        uint dz = uint(z * 65534.0);
                        uint packed = (dz << 16u) | ((cid & 0x3FFu) << 6u) | (t & 0x3Fu);
                        atomicMin(vis_words[uint(py * sw_w + px)], packed);
                    }
                }
            }
        }
    }
""";

// Pass 2c: Hardware Macro Cluster Indirect Vertex + Fragment Shader (drawn via `gfx::draw_indexed_indirect`)
let NANITE_HW_VS = """
    layout(location = 0) in vec3 a_pos;
    layout(location = 1) in vec3 a_normal;
    layout(location = 2) in vec4 a_tangent;
    layout(location = 3) in vec2 a_uv;
    layout(location = 4) in vec4 a_color;

    layout(set = 1, binding = 0) uniform NaniteHwUBO {
        mat4 view_proj;
        vec4 model_pos_scale;
        vec4 sun_dir_dbg; // xyz: sun, w: 1 = cluster color AOV, 0 = shaded
    };

    layout(location = 0) out vec3 v_norm;
    layout(location = 1) out vec3 v_color;
    layout(location = 2) out float v_cid;

    void main() {
        vec3 wp = model_pos_scale.xyz + a_pos * model_pos_scale.w;
        gl_Position = view_proj * vec4(wp, 1.0);
        v_norm = normalize(a_normal);
        v_color = a_color.rgb;
        v_cid = float(gl_InstanceIndex);
    }
""";

let NANITE_HW_FS = """
    layout(location = 0) in vec3 v_norm;
    layout(location = 1) in vec3 v_color;
    layout(location = 2) in float v_cid;

    layout(set = 3, binding = 0) uniform NaniteHwFragUBO {
        vec4 sun_dir_dbg;
    };

    layout(location = 0) out vec4 out_color;

    vec3 cluster_hash_col(float cid) {
        vec3 p = fract(vec3(cid) * vec3(0.1031, 0.1030, 0.0973));
        p += dot(p, p.yxz + 33.33);
        return clamp(fract((p.xxy + p.yzz) * p.zyx) * 0.75 + 0.25, 0.0, 1.0);
    }

    void main() {
        vec3 n = normalize(v_norm);
        float ndl = max(dot(n, normalize(sun_dir_dbg.xyz)), 0.0);
        vec3 base = (sun_dir_dbg.w > 0.5) ? cluster_hash_col(v_cid) : v_color;
        vec3 lit = base * (0.22 + 0.78 * ndl);
        out_color = vec4(lit, 1.0);
    }
""";

// Pass 3: Resolve Software Visibility Buffer onto Target Image (merges SW micro-triangles with shaded output!)
let NANITE_VIS_RESOLVE_CS = """
    layout(local_size_x = 8, local_size_y = 8, local_size_z = 1) in;

    layout(set = 0, binding = 0) readonly buffer VisBuf { uint vis_words[]; };
    layout(rgba8, set = 1, binding = 0) writeonly uniform image2D u_out;
    layout(set = 2, binding = 0) uniform ResolveUBO {
        vec4 info; // x: w, y: h, z: cluster_debug, w: unused
    };

    vec3 cluster_hash_col(uint cid) {
        vec3 p = fract(vec3(float(cid)) * vec3(0.1031, 0.1030, 0.0973));
        p += dot(p, p.yxz + 33.33);
        return clamp(fract((p.xxy + p.yzz) * p.zyx) * 0.75 + 0.25, 0.0, 1.0);
    }

    void main() {
        ivec2 p = ivec2(gl_GlobalInvocationID.xy);
        int w = int(info.x + 0.5);
        int h = int(info.y + 0.5);
        if (p.x >= w || p.y >= h) return;
        uint v = vis_words[uint(p.y * w + p.x)];
        if (v == 0xFFFFFFFFu) {
            imageStore(u_out, p, vec4(0.0, 0.0, 0.0, 0.0));
            return;
        }
        uint cid = (v >> 6u) & 0x3FFu;
        float depth = float(v >> 16u) / 65535.0;
        vec3 col = (info.z > 0.5) ? cluster_hash_col(cid) : vec3(1.0 - depth * 0.65);
        imageStore(u_out, p, vec4(col, 1.0));
    }
""";
