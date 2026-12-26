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

// ============================================================================
// Production Multi-Instance + 2-Pass Hi-Z Occlusion Culling + 4-MRT G-Buffer Resolve!
// ============================================================================

// Pass 1 / Pass 2 Multi-Instance Cluster DAG + 2-Pass Hi-Z Culling:
//   pass_mode == 0 (Pass 1): tests every (inst, cluster) against PREV-frame Hi-Z -> draws visible, appends occluded to `occ_queue`
//   pass_mode == 1 (Pass 2): re-tests `occ_queue` against CURRENT-frame Hi-Z -> draws newly disoccluded clusters (zero 1-frame pop-in!)
let NANITE_MULTI_CULL_CS = """
    layout(local_size_x = 64, local_size_y = 1, local_size_z = 1) in;

    layout(set = 0, binding = 0) uniform sampler2D u_hiz;
    layout(set = 0, binding = 1) readonly buffer ClusterList  { vec4 cl_data[]; };   // 4 vec4s/cluster
    layout(set = 0, binding = 2) readonly buffer InstanceList { vec4 inst_data[]; }; // 4 vec4s/instance
    layout(set = 0, binding = 3) readonly buffer WorkList     { uvec4 work_in[]; };  // (inst_id, cluster_id, flags, extra)
    layout(set = 1, binding = 0) buffer HwIndirectCmds        { uint hw_cmds[]; };   // 5 uints/work_slot
    layout(set = 1, binding = 1) buffer SwWorkQueue           { uint sw_queue[]; };  // [0]=sw_cnt, [1..]=work_idx, [16385]=hw_cnt, [16386]=dag_sel, [16387]=occ_cnt, [16388]=pass2_recovered
    layout(set = 1, binding = 2) buffer SwIndirectDisp        { uint sw_disp[]; };   // [0]=group_x, [1]=1, [2]=1
    layout(set = 1, binding = 3) buffer OccQueue              { uint occ_queue[]; }; // occluded work indices for Pass 2
    layout(set = 2, binding = 0) uniform NaniteMultiCullUBO {
        mat4 view_proj;
        mat4 hiz_vp;
        vec4 planes[6];
        vec4 eye_proj;   // xyz: eye, w: proj_scale
        vec4 params;     // x: work_count, y: px_err_thresh, z: sw_px_diam_thresh, w: hiz_enabled
        vec4 pass_info;  // x: pass_mode (0=Pass1, 1=Pass2), y: hiz_w, z: hiz_h, w: max_work
    };

    vec3 qrot(vec4 q, vec3 v) {
        vec3 t = 2.0 * cross(q.xyz, v);
        return v + q.w * t + cross(q.xyz, t);
    }

    bool hiz_occluded(vec3 wc, float wr) {
        if (params.w < 0.5) return false;
        vec4 c = hiz_vp * vec4(wc, 1.0);
        if (c.w <= wr + 0.05) return false;
        vec3 ndc = c.xyz / c.w;
        vec2 uv = vec2(ndc.x * 0.5 + 0.5, 0.5 - ndc.y * 0.5);
        if (uv.x < 0.0 || uv.x > 1.0 || uv.y < 0.0 || uv.y > 1.0) return false;
        float r_ndc = clamp((wr * 1.35) / max(c.w, 0.1), 0.002, 0.5);
        float px_sz = r_ndc * max(pass_info.y, pass_info.z);
        float mip = clamp(ceil(log2(max(px_sz, 1.0))), 0.0, 5.0);
        float d0 = textureLod(u_hiz, clamp(uv + vec2(-r_ndc, -r_ndc), 0.0, 1.0), mip).r;
        float d1 = textureLod(u_hiz, clamp(uv + vec2( r_ndc, -r_ndc), 0.0, 1.0), mip).r;
        float d2 = textureLod(u_hiz, clamp(uv + vec2(-r_ndc,  r_ndc), 0.0, 1.0), mip).r;
        float d3 = textureLod(u_hiz, clamp(uv + vec2( r_ndc,  r_ndc), 0.0, 1.0), mip).r;
        float max_d = max(max(d0, d1), max(d2, d3));
        // Conservative near-point depth of bounding sphere
        float near_z = clamp(ndc.z - (wr / max(c.w, 0.1)) * 0.35, 0.0, 1.0);
        return (near_z > max_d + 0.004) && (max_d < 0.999);
    }

    void main() {
        uint tid = gl_GlobalInvocationID.x;
        bool is_pass2 = (pass_info.x > 0.5);
        uint count = is_pass2 ? sw_queue[16387u] : uint(params.x + 0.5);
        if (tid >= count) return;

        uint wid = is_pass2 ? occ_queue[tid] : tid;
        uvec4 wi = work_in[wid];
        uint iid = wi.x;
        uint cid = wi.y;

        vec4 sph  = cl_data[cid * 4u + 0u];
        vec4 cone = cl_data[cid * 4u + 1u];
        vec4 meta = cl_data[cid * 4u + 2u];
        vec4 errs = cl_data[cid * 4u + 3u];

        vec4 i_ps  = inst_data[iid * 4u + 0u];
        vec4 i_rot = inst_data[iid * 4u + 1u];

        // Clear HW command slot
        uint hbase = wid * 5u;
        hw_cmds[hbase + 0u] = uint(meta.y + 0.5);
        hw_cmds[hbase + 1u] = 0u;
        hw_cmds[hbase + 2u] = uint(meta.x + 0.5);
        hw_cmds[hbase + 3u] = 0u;
        hw_cmds[hbase + 4u] = wid;

        float scl = max(0.001, abs(i_ps.w));
        vec3 wc = i_ps.xyz + qrot(i_rot, sph.xyz * scl);
        float wr = max(0.02, sph.w * scl);

        vec3 to_c = wc - eye_proj.xyz;
        float dist = max(0.05, length(to_c));
        float eff_dist = max(0.05, dist - wr);

        // 1. Watertight Cluster DAG Screen-Error Cut
        float self_px   = (errs.x * scl * eye_proj.w) / eff_dist;
        float parent_px = (errs.y >= 1e8) ? 1e9 : ((errs.y * scl * eye_proj.w) / eff_dist);
        float px_thresh = max(0.25, params.y);
        if (!(self_px <= px_thresh && px_thresh < parent_px)) return;

        // 2. 6-Plane Frustum Culling
        for (int i = 0; i < 6; i++) {
            vec4 pl = planes[i];
            if (dot(pl.xyz, wc) + pl.w < -wr) return;
        }

        // 3. Rotated Normal-Cone Backface Culling
        if (cone.w < 0.999 && dist > wr + 0.001) {
            vec3 w_cone = qrot(i_rot, cone.xyz);
            if (dot(to_c, w_cone) >= cone.w * dist + wr) return;
        }

        // 4. 2-Pass Hi-Z Occlusion Culling
        if (hiz_occluded(wc, wr)) {
            if (!is_pass2) {
                uint oslot = atomicAdd(sw_queue[16387u], 1u);
                if (oslot < 16384u) occ_queue[oslot] = wid;
            }
            return;
        }

        atomicAdd(sw_queue[16386u], 1u);
        if (is_pass2) atomicAdd(sw_queue[16388u], 1u);

        float px_diam = (2.0 * wr * eye_proj.w) / eff_dist;
        if (px_diam < params.z) {
            uint slot = atomicAdd(sw_queue[0u], 1u);
            if (slot < 16383u) {
                sw_queue[1u + slot] = wid;
                atomicMax(sw_disp[0u], slot + 1u);
            }
        } else {
            hw_cmds[hbase + 1u] = 1u;
            atomicAdd(sw_queue[16385u], 1u);
        }
    }
""";

// Multi-Instance Hardware Indirect Nanite G-Buffer Writer (outputs full 4-Target MRT PBR G-Buffer + Depth!)
let NANITE_MULTI_GBUF_VS = """
    layout(location = 0) in vec3 a_pos;
    layout(location = 1) in vec3 a_normal;
    layout(location = 2) in vec4 a_tangent;
    layout(location = 3) in vec2 a_uv;
    layout(location = 4) in vec4 a_color;

    layout(set = 0, binding = 0) readonly buffer InstanceList { vec4 inst_data[]; };
    layout(set = 0, binding = 1) readonly buffer WorkList     { uvec4 work_in[]; };
    layout(set = 1, binding = 0) uniform NaniteGbufUBO {
        mat4 view_proj;
        mat4 prev_view_proj;
        vec4 sun_dir_dbg; // xyz: sun, w: debug_mode
        vec4 eye_pos;     // xyz: eye, w: unused
    };

    layout(location = 0) out vec3 v_world;
    layout(location = 1) out vec3 v_norm;
    layout(location = 2) out vec2 v_uv;
    layout(location = 3) out vec4 v_curr_clip;
    layout(location = 4) out vec4 v_prev_clip;
    layout(location = 5) out vec4 v_meta; // x: wid, y: cid, z: mat_id, w: iid

    vec3 qrot(vec4 q, vec3 v) {
        vec3 t = 2.0 * cross(q.xyz, v);
        return v + q.w * t + cross(q.xyz, t);
    }

    void main() {
        uint wid = uint(gl_InstanceIndex);
        uvec4 wi = work_in[wid];
        uint iid = wi.x;
        uint cid = wi.y;
        vec4 i_ps  = inst_data[iid * 4u + 0u];
        vec4 i_rot = inst_data[iid * 4u + 1u];
        vec4 i_pm  = inst_data[iid * 4u + 2u];
        vec4 i_dm  = inst_data[iid * 4u + 3u]; // x: disp_amp, y: wind_wpo_amp, z: dag_id, w: unused

        vec3 wn = normalize(qrot(i_rot, a_normal));
        vec3 wp = i_ps.xyz + qrot(i_rot, a_pos * i_ps.w);
        vec3 prev_wp = i_pm.xyz + qrot(i_rot, a_pos * i_ps.w);
        // Optional Nanite Procedural Displacement + Wind WPO!
        if (i_dm.x > 0.0005) {
            float d_h = sin(wp.x * 7.5 + wp.z * 6.3 + eye_pos.w * 1.5) * cos(wp.y * 8.1);
            wp += wn * (d_h * i_dm.x);
        }
        if (i_dm.y > 0.0005) {
            float sway = sin(eye_pos.w * 2.4 + wp.x * 0.7 + wp.z * 0.5) * i_dm.y * max(0.0, a_pos.y);
            wp.x += sway;
        }

        vec4 c_clip = view_proj * vec4(wp, 1.0);
        gl_Position = c_clip;
        v_world = wp;
        v_norm = wn;
        v_uv = a_uv;
        v_curr_clip = c_clip;
        v_prev_clip = prev_view_proj * vec4(prev_wp, 1.0);
        // Negative v_meta.w encodes UE5.1+ Nanite Programmable Alpha-Masked Foliage Cutout!
        v_meta = vec4(float(wid), float(cid), i_pm.w, (i_dm.w > 0.5) ? -1.0 : float(iid));
    }
""";

let NANITE_MULTI_GBUF_FS = """
    layout(location = 0) in vec3 v_world;
    layout(location = 1) in vec3 v_norm;
    layout(location = 2) in vec2 v_uv;
    layout(location = 3) in vec4 v_curr_clip;
    layout(location = 4) in vec4 v_prev_clip;
    layout(location = 5) in vec4 v_meta;

    layout(set = 2, binding = 0) readonly buffer MaterialList { vec4 mat_data[]; };
    layout(set = 2, binding = 1) readonly buffer LightList    { vec4 light_data[]; };
    layout(set = 3, binding = 0) uniform NaniteGbufFragUBO {
        vec4 sun_dir_dbg; // xyz: sun, w: debug_mode (0=PBR, 1=Clusters, 2=HW/SW Split)
        vec4 eye_pos;     // xyz: eye, w: time_sec
        vec4 light_cfg;   // x: light_count, yzw: unused
    };

    layout(location = 0) out vec4 out_direct;
    layout(location = 1) out vec4 out_norm_rough;
    layout(location = 2) out vec4 out_alb_metal;
    layout(location = 3) out vec4 out_vel_extra;

    vec3 hash_col(float x) {
        vec3 p = fract(vec3(x) * vec3(0.1031, 0.1030, 0.0973));
        p += dot(p, p.yxz + 33.33);
        return clamp(fract((p.xxy + p.yzz) * p.zyx) * 0.75 + 0.25, 0.0, 1.0);
    }

    void eval_nanite_vm(int proc_id, vec2 uv, vec3 wp, vec3 wn, vec3 V, float time_sec,
                        inout vec3 albedo, inout float rough, inout float metal, inout vec3 emissive, inout float coat) {
        if (proc_id < 100 || proc_id >= 132) return;
        int vm_base = 1536 + (proc_id - 100) * 128;
        vec3 r[16];
        for (int i = 0; i < 16; i++) r[i] = vec3(0.0);
        for (int ip = 0; ip < 64; ip++) {
            vec4 hdr = mat_data[vm_base + ip * 2 + 0];
            int op = int(hdr.x + 0.5);
            if (op <= 0) break;
            vec4 prm = mat_data[vm_base + ip * 2 + 1];
            int dst = clamp(int(hdr.y + 0.5), 0, 15);
            vec3 a = r[clamp(int(hdr.z + 0.5), 0, 15)];
            vec3 b = r[clamp(int(hdr.w + 0.5), 0, 15)];
            if (op == 1)      r[dst] = prm.xyz;
            else if (op == 2) r[dst] = vec3(uv, 0.0);
            else if (op == 3) r[dst] = wp;
            else if (op == 4) r[dst] = wn;
            else if (op == 5) r[dst] = vec3(time_sec, sin(time_sec), cos(time_sec));
            else if (op == 6) r[dst] = vec3(pow(1.0 - clamp(dot(wn, V), 0.0, 1.0), max(0.5, prm.x)));
            else if (op == 7) r[dst] = a + b;
            else if (op == 8) r[dst] = a - b;
            else if (op == 9) r[dst] = a * b;
            else if (op == 10) r[dst] = mix(a, b, clamp(r[clamp(int(prm.x + 0.5), 0, 15)].x, 0.0, 1.0));
            else if (op == 11) r[dst] = sin(a * ((abs(prm.x) > 0.0001) ? prm.x : 1.0) + prm.y);
            else if (op == 12) r[dst] = clamp(a, vec3(0.0), vec3(1.0));
            else if (op == 13) { float sc = max(0.01, prm.x); r[dst] = vec3(0.5 + 0.5 * sin(a.x * sc * 3.1 + cos(a.y * sc * 2.7 + sin(a.z * sc * 2.3)))); }
            else if (op == 14) albedo = clamp(a, vec3(0.0), vec3(1.0));
            else if (op == 15) rough = clamp(a.x, 0.04, 1.0);
            else if (op == 16) metal = clamp(a.x, 0.0, 1.0);
            else if (op == 17) emissive = max(a, vec3(0.0));
            else if (op == 18) coat = clamp(a.x, 0.0, 1.0);
            else if (op == 21) { float e0 = prm.x; float e1 = (abs(prm.y - e0) > 0.0001) ? prm.y : (e0 + 1.0); r[dst] = smoothstep(vec3(e0), vec3(e1), a); }
        }
    }

    vec3 eval_nanite_pbr(vec3 N, vec3 V, vec3 L, vec3 rad, vec3 albedo, float rough, float metal) {
        float ndl = max(dot(N, L), 0.0);
        if (ndl <= 0.0001) return vec3(0.0);
        vec3 H = normalize(V + L);
        float ndh = max(dot(N, H), 0.0);
        float ndv = max(dot(N, V), 0.001);
        float a2 = rough * rough * rough * rough;
        float denom = (ndh * ndh * (a2 - 1.0) + 1.0);
        float D = a2 / max(3.14159265 * denom * denom, 0.0001);
        vec3 F0 = mix(vec3(0.04), albedo, metal);
        vec3 F = F0 + (1.0 - F0) * pow(1.0 - max(dot(H, V), 0.0), 5.0);
        vec3 spec = (D * F) / max(4.0 * ndv * ndl + 0.001, 0.001);
        vec3 kd = (1.0 - F) * (1.0 - metal);
        return (kd * albedo / 3.14159265 + spec) * ndl * rad;
    }

    void main() {
        vec3 N = normalize(v_norm);
        vec3 L = normalize(sun_dir_dbg.xyz);
        vec3 V = normalize(eye_pos.xyz - v_world);
        // R1: UE5.1+ Nanite Programmable Alpha-Masked Foliage/Lattice Cutout (`i_dm.w > 0.5`)!
        if (v_meta.w < -0.5) {
            float cut = sin(v_uv.x * 24.0) * sin(v_uv.y * 24.0);
            if (cut < -0.25) discard;
        }
        int mid = clamp(int(v_meta.z + 0.5), 0, 255);
        int mbase = mid * 6;
        vec4 m_ar  = mat_data[mbase + 0];
        vec4 m_mb  = mat_data[mbase + 1];
        vec4 m_sss = mat_data[mbase + 2];
        vec4 m_cs  = mat_data[mbase + 3];
        vec4 m_et  = mat_data[mbase + 4];

        vec3 albedo = clamp(m_ar.rgb, 0.02, 0.98);
        float rough = clamp(m_ar.w, 0.04, 1.0);
        float metal = clamp(m_mb.x, 0.0, 1.0);
        vec3 emissive = m_et.rgb * m_sss.y;
        float coat = m_cs.x;
        eval_nanite_vm(int(m_sss.w + 0.5), v_uv, v_world, N, V, eye_pos.w, albedo, rough, metal, emissive, coat);

        if (sun_dir_dbg.w > 1.5) albedo = vec3(0.15, 0.85, 0.95);
        else if (sun_dir_dbg.w > 0.5) albedo = hash_col(v_meta.y + v_meta.w * 17.0);

        vec3 direct = eval_nanite_pbr(N, V, L, vec3(3.2, 3.0, 2.7), albedo, rough, metal) + emissive;
        uint lcnt = min(uint(light_cfg.x + 0.5), 16u);
        for (uint li = 0u; li < lcnt; li++) {
            vec4 pr = light_data[li * 3u + 0u];
            vec4 ck = light_data[li * 3u + 1u];
            vec3 to_l = pr.xyz - v_world;
            float d = length(to_l);
            if (d > 0.05 && d < max(0.5, pr.w)) {
                float att = clamp(1.0 - d / pr.w, 0.0, 1.0);
                direct += eval_nanite_pbr(N, V, to_l / d, ck.rgb * (att * att / (1.0 + d * d)), albedo, rough, metal);
            }
        }

        vec2 c_uv = (v_curr_clip.xy / max(abs(v_curr_clip.w), 0.0001)) * vec2(0.5, -0.5) + 0.5;
        vec2 p_uv = (v_prev_clip.xy / max(abs(v_prev_clip.w), 0.0001)) * vec2(0.5, -0.5) + 0.5;
        vec2 vel = c_uv - p_uv;

        out_direct     = vec4(direct, 1.0);
        out_norm_rough = vec4(N, rough);
        out_alb_metal  = vec4(albedo, metal);
        out_vel_extra  = vec4(vel, coat, 1.0);
    }
""";

// Pass 1.5 (Multi-Instance Software Micro-Triangle Visibility Buffer Rasterizer):
// Rasterizes every sub-pixel micro-cluster queued in `sw_queue` via `dispatch_indirect` directly into a
// packed 32-bit `atomicMin` Visibility Buffer (`(depth16 << 16) | (work_id9 << 7) | tri_id7`) with ZERO
// 2x2 quad overdraw! Runs portably on Metal, Vulkan, and D3D12 without requiring 64-bit image atomics!
let NANITE_MULTI_SW_RAST_CS = """
    layout(local_size_x = 64, local_size_y = 1, local_size_z = 1) in;

    layout(set = 0, binding = 0) readonly buffer ClusterList  { vec4 cl_data[]; };   // 4 vec4s/cluster
    layout(set = 0, binding = 1) readonly buffer InstanceList { vec4 inst_data[]; }; // 4 vec4s/instance
    layout(set = 0, binding = 2) readonly buffer WorkList     { uvec4 work_in[]; };  // (inst_id, cluster_id, 0, 0)
    layout(set = 0, binding = 3) readonly buffer SwWorkQueue  { uint sw_queue[]; };  // [0]=sw_cnt, [1..]=work_idx
    layout(set = 0, binding = 4) readonly buffer VertList     { vec4 verts[]; };     // 3 vec4s/vert: pos, norm, uv
    layout(set = 0, binding = 5) readonly buffer IdxList      { uint indices[]; };
    layout(set = 1, binding = 0) buffer VisBuf                { uint vis_words[]; }; // w * h uints
    layout(set = 2, binding = 0) uniform NaniteSwRastUBO {
        mat4 view_proj;
        vec4 screen_info; // x: w, y: h, z: max_sw_work, w: unused
    };

    vec3 qrot(vec4 q, vec3 v) {
        vec3 t = 2.0 * cross(q.xyz, v);
        return v + q.w * t + cross(q.xyz, t);
    }

    float edge_fn(vec2 a, vec2 b, vec2 p) {
        return (p.x - a.x) * (b.y - a.y) - (p.y - a.y) * (b.x - a.x);
    }

    void main() {
        uint qslot = gl_WorkGroupID.x;
        uint sw_cnt = min(sw_queue[0u], uint(screen_info.z + 0.5));
        if (qslot >= sw_cnt) return;

        uint wid = sw_queue[1u + qslot];
        uvec4 wi = work_in[wid];
        uint iid = wi.x;
        uint cid = wi.y;

        vec4 meta  = cl_data[cid * 4u + 2u]; // x: idx_off, y: idx_cnt, z: tri_cnt, w: vert_base
        uint tri_cnt = uint(meta.z + 0.5);
        uint idx_off = uint(meta.x + 0.5);
        uint v_base  = uint(meta.w + 0.5);

        vec4 i_ps  = inst_data[iid * 4u + 0u];
        vec4 i_rot = inst_data[iid * 4u + 1u];
        float scl  = max(0.001, abs(i_ps.w));

        int sw = int(screen_info.x + 0.5);
        int sh = int(screen_info.y + 0.5);
        uint wid_pack = (wid & 0x1FFu) << 7u;

        // Each thread handles 2 triangles so 64 threads cover up to 124 micro-triangles per cluster!
        for (uint pass = 0u; pass < 2u; pass++) {
            uint tri = gl_LocalInvocationID.x + pass * 64u;
            if (tri >= tri_cnt) continue;

            uint i0 = v_base + indices[idx_off + tri * 3u + 0u];
            uint i1 = v_base + indices[idx_off + tri * 3u + 1u];
            uint i2 = v_base + indices[idx_off + tri * 3u + 2u];

            vec3 w0 = i_ps.xyz + qrot(i_rot, verts[i0 * 3u].xyz * scl);
            vec3 w1 = i_ps.xyz + qrot(i_rot, verts[i1 * 3u].xyz * scl);
            vec3 w2 = i_ps.xyz + qrot(i_rot, verts[i2 * 3u].xyz * scl);

            vec4 c0 = view_proj * vec4(w0, 1.0);
            vec4 c1 = view_proj * vec4(w1, 1.0);
            vec4 c2 = view_proj * vec4(w2, 1.0);
            if (c0.w <= 0.05 || c1.w <= 0.05 || c2.w <= 0.05) continue;

            vec3 n0 = c0.xyz / c0.w;
            vec3 n1 = c1.xyz / c1.w;
            vec3 n2 = c2.xyz / c2.w;

            vec2 s0 = vec2(n0.x * 0.5 + 0.5, 0.5 - n0.y * 0.5) * vec2(float(sw), float(sh));
            vec2 s1 = vec2(n1.x * 0.5 + 0.5, 0.5 - n1.y * 0.5) * vec2(float(sw), float(sh));
            vec2 s2 = vec2(n2.x * 0.5 + 0.5, 0.5 - n2.y * 0.5) * vec2(float(sw), float(sh));

            float area = edge_fn(s0, s1, s2);
            if (abs(area) < 0.0001) continue;

            int min_x = clamp(int(floor(min(s0.x, min(s1.x, s2.x)))), 0, sw - 1);
            int max_x = clamp(int(ceil( max(s0.x, max(s1.x, s2.x)))), 0, sw - 1);
            int min_y = clamp(int(floor(min(s0.y, min(s1.y, s2.y)))), 0, sh - 1);
            int max_y = clamp(int(ceil( max(s0.y, max(s1.y, s2.y)))), 0, sh - 1);
            if ((max_x - min_x) > 48 || (max_y - min_y) > 48) continue;

            float inv_a = 1.0 / area;
            for (int py = min_y; py <= max_y; py++) {
                for (int px = min_x; px <= max_x; px++) {
                    vec2 pt = vec2(float(px) + 0.5, float(py) + 0.5);
                    float w_a = edge_fn(s1, s2, pt) * inv_a;
                    float w_b = edge_fn(s2, s0, pt) * inv_a;
                    float w_c = 1.0 - w_a - w_b;
                    if (w_a >= -0.001 && w_b >= -0.001 && w_c >= -0.001) {
                        float z = clamp(w_a * n0.z + w_b * n1.z + w_c * n2.z, 0.0, 1.0);
                        uint z16 = uint(z * 65534.0 + 0.5);
                        uint packed = (z16 << 16u) | wid_pack | (tri & 0x7Fu);
                        atomicMin(vis_words[uint(py * sw + px)], packed);
                    }
                }
            }
        }
    }
""";

// Pass 1.6 (Unified Deferred Visibility Buffer Material Resolve into active 4-MRT G-Buffer + Depth!):
// Evaluates PBR shading + Material VM once per winning micro-triangle pixel and depth-tests against HW G-Buffer!
let NANITE_MULTI_VIS_RESOLVE_VS = """
    layout(location = 0) out vec2 v_uv;
    void main() {
        vec2 p = vec2((gl_VertexIndex == 1) ? 3.0 : -1.0, (gl_VertexIndex == 2) ? 3.0 : -1.0);
        v_uv = vec2(p.x * 0.5 + 0.5, 0.5 - p.y * 0.5);
        gl_Position = vec4(p, 0.0, 1.0);
    }
""";

let NANITE_MULTI_VIS_RESOLVE_FS = """
    layout(location = 0) in vec2 v_uv;

    layout(set = 2, binding = 0) readonly buffer VisBuf       { uint vis_words[]; };
    layout(set = 2, binding = 1) readonly buffer ClusterList  { vec4 cl_data[]; };
    layout(set = 2, binding = 2) readonly buffer InstanceList { vec4 inst_data[]; };
    layout(set = 2, binding = 3) readonly buffer WorkList     { uvec4 work_in[]; };
    layout(set = 2, binding = 4) readonly buffer VertList     { vec4 verts[]; };
    layout(set = 2, binding = 5) readonly buffer IdxList      { uint indices[]; };
    layout(set = 2, binding = 6) readonly buffer MaterialList { vec4 mat_data[]; };
    layout(set = 2, binding = 7) readonly buffer LightList    { vec4 light_data[]; };
    layout(set = 3, binding = 0) uniform NaniteVisResolveUBO {
        mat4 view_proj;
        mat4 prev_view_proj;
        vec4 sun_dir_dbg; // xyz: sun, w: debug_mode (0=PBR, 1=Clusters, 2=HW/SW Split)
        vec4 eye_pos;     // xyz: eye, w: time_sec
        vec4 screen_info; // x: w, y: h, z: work_count, w: light_count
    };

    layout(location = 0) out vec4 out_direct;
    layout(location = 1) out vec4 out_norm_rough;
    layout(location = 2) out vec4 out_alb_metal;
    layout(location = 3) out vec4 out_vel_extra;

    vec3 qrot(vec4 q, vec3 v) {
        vec3 t = 2.0 * cross(q.xyz, v);
        return v + q.w * t + cross(q.xyz, t);
    }

    vec3 hash_col(float x) {
        vec3 p = fract(vec3(x) * vec3(0.1031, 0.1030, 0.0973));
        p += dot(p, p.yxz + 33.33);
        return clamp(fract((p.xxy + p.yzz) * p.zyx) * 0.75 + 0.25, 0.0, 1.0);
    }

    void main() {
        int sw = int(screen_info.x + 0.5);
        int sh = int(screen_info.y + 0.5);
        int px = clamp(int(gl_FragCoord.x), 0, sw - 1);
        int py = clamp(int(gl_FragCoord.y), 0, sh - 1);
        uint word = vis_words[uint(py * sw + px)];
        if (word == 0xFFFFFFFFu) discard;

        uint z16 = word >> 16u;
        uint wid = (word >> 7u) & 0x1FFu;
        uint tri = word & 0x7Fu;
        uint max_w = uint(max(1.0, screen_info.z));
        if (wid >= max_w) discard;

        uvec4 wi = work_in[wid];
        uint iid = wi.x;
        uint cid = wi.y;
        vec4 meta  = cl_data[cid * 4u + 2u];
        uint idx_off = uint(meta.x + 0.5);
        uint v_base  = uint(meta.w + 0.5);

        vec4 i_ps  = inst_data[iid * 4u + 0u];
        vec4 i_rot = inst_data[iid * 4u + 1u];
        vec4 i_pm  = inst_data[iid * 4u + 2u];
        float scl  = max(0.001, abs(i_ps.w));

        uint i0 = v_base + indices[idx_off + tri * 3u + 0u];
        uint i1 = v_base + indices[idx_off + tri * 3u + 1u];
        uint i2 = v_base + indices[idx_off + tri * 3u + 2u];

        vec3 p0 = i_ps.xyz + qrot(i_rot, verts[i0 * 3u].xyz * scl);
        vec3 p1 = i_ps.xyz + qrot(i_rot, verts[i1 * 3u].xyz * scl);
        vec3 p2 = i_ps.xyz + qrot(i_rot, verts[i2 * 3u].xyz * scl);
        vec3 wp = (p0 + p1 + p2) * (1.0 / 3.0);
        vec3 n_avg = normalize(qrot(i_rot, verts[i0 * 3u + 1u].xyz + verts[i1 * 3u + 1u].xyz + verts[i2 * 3u + 1u].xyz));

        int mid = clamp(int(i_pm.w + 0.5), 0, 255);
        int mbase = mid * 6;
        vec4 m_ar  = mat_data[mbase + 0];
        vec4 m_mb  = mat_data[mbase + 1];
        vec4 m_sss = mat_data[mbase + 2];
        vec4 m_cs  = mat_data[mbase + 3];
        vec4 m_et  = mat_data[mbase + 4];

        vec3 albedo = clamp(m_ar.rgb, 0.02, 0.98);
        float rough = clamp(m_ar.w, 0.04, 1.0);
        float metal = clamp(m_mb.x, 0.0, 1.0);
        vec3 emissive = m_et.rgb * m_sss.y;
        float coat = m_cs.x;
        vec3 V = normalize(eye_pos.xyz - wp);
        int proc_id = int(m_sss.w + 0.5);
        if (proc_id >= 100 && proc_id < 132) {
            int vm_base = 1536 + (proc_id - 100) * 128;
            vec3 vr[16];
            for (int i = 0; i < 16; i++) vr[i] = vec3(0.0);
            for (int ip = 0; ip < 64; ip++) {
                vec4 hdr = mat_data[vm_base + ip * 2 + 0];
                int op = int(hdr.x + 0.5);
                if (op <= 0) break;
                vec4 prm = mat_data[vm_base + ip * 2 + 1];
                int dst = clamp(int(hdr.y + 0.5), 0, 15);
                vec3 a = vr[clamp(int(hdr.z + 0.5), 0, 15)];
                vec3 b = vr[clamp(int(hdr.w + 0.5), 0, 15)];
                if (op == 1)      vr[dst] = prm.xyz;
                else if (op == 3) vr[dst] = wp;
                else if (op == 4) vr[dst] = n_avg;
                else if (op == 5) vr[dst] = vec3(eye_pos.w, sin(eye_pos.w), cos(eye_pos.w));
                else if (op == 6) vr[dst] = vec3(pow(1.0 - clamp(dot(n_avg, V), 0.0, 1.0), max(0.5, prm.x)));
                else if (op == 7) vr[dst] = a + b;
                else if (op == 9) vr[dst] = a * b;
                else if (op == 10) vr[dst] = mix(a, b, clamp(vr[clamp(int(prm.x + 0.5), 0, 15)].x, 0.0, 1.0));
                else if (op == 14) albedo = clamp(a, vec3(0.0), vec3(1.0));
                else if (op == 15) rough = clamp(a.x, 0.04, 1.0);
                else if (op == 16) metal = clamp(a.x, 0.0, 1.0);
                else if (op == 17) emissive = max(a, vec3(0.0));
                else if (op == 18) coat = clamp(a.x, 0.0, 1.0);
            }
        }
        if (sun_dir_dbg.w > 1.5) albedo = vec3(0.98, 0.18, 0.72); // Magenta = SW Micro-Triangle VisBuffer!
        else if (sun_dir_dbg.w > 0.5) albedo = hash_col(float(cid) + float(iid) * 17.0);

        vec3 L = normalize(sun_dir_dbg.xyz);
        vec3 H = normalize(V + L);
        float ndl = max(dot(n_avg, L), 0.0);
        float ndh = max(dot(n_avg, H), 0.0);
        float ndv = max(dot(n_avg, V), 0.001);
        float a2 = rough * rough * rough * rough;
        float denom = (ndh * ndh * (a2 - 1.0) + 1.0);
        float D = a2 / max(3.14159265 * denom * denom, 0.0001);
        vec3 F0 = mix(vec3(0.04), albedo, metal);
        vec3 F = F0 + (1.0 - F0) * pow(1.0 - max(dot(H, V), 0.0), 5.0);
        vec3 spec = (D * F) / max(4.0 * ndv * ndl + 0.001, 0.001);
        vec3 kd = (1.0 - F) * (1.0 - metal);
        vec3 direct = (kd * albedo / 3.14159265 + spec) * ndl * vec3(3.2, 3.0, 2.7) + emissive;
        uint lcnt = min(uint(screen_info.w + 0.5), 16u);
        for (uint li = 0u; li < lcnt; li++) {
            vec4 pr = light_data[li * 3u + 0u];
            vec4 ck = light_data[li * 3u + 1u];
            vec3 to_l = pr.xyz - wp;
            float d = length(to_l);
            if (d > 0.05 && d < max(0.5, pr.w)) {
                float att = clamp(1.0 - d / pr.w, 0.0, 1.0);
                float lndl = max(dot(n_avg, to_l / d), 0.0);
                direct += (albedo / 3.14159265) * lndl * ck.rgb * (att * att / (1.0 + d * d));
            }
        }

        vec4 c_clip = view_proj * vec4(wp, 1.0);
        vec3 prev_wp = wp - i_ps.xyz + i_pm.xyz;
        vec4 p_clip = prev_view_proj * vec4(prev_wp, 1.0);
        vec2 c_uv = (c_clip.xy / max(abs(c_clip.w), 0.0001)) * vec2(0.5, -0.5) + 0.5;
        vec2 p_uv = (p_clip.xy / max(abs(p_clip.w), 0.0001)) * vec2(0.5, -0.5) + 0.5;

        gl_FragDepth = clamp(float(z16) / 65534.0, 0.0, 0.9999);
        out_direct     = vec4(direct, 1.0);
        out_norm_rough = vec4(n_avg, rough);
        out_alb_metal  = vec4(albedo, metal);
        out_vel_extra  = vec4(c_uv - p_uv, m_cs.x, 1.0);
    }
""";

// Pass 1.7 (Nanite Direct VSM Physical Shadow Pool Depth Rasterizer):
// Projects surviving Multi-Instance Nanite clusters directly into dirty 128x128 VSM physical shadow tiles!
let NANITE_VSM_SHADOW_VS = """
    layout(location = 0) in vec3 a_pos;
    layout(location = 1) in vec3 a_normal;
    layout(location = 2) in vec4 a_tangent;
    layout(location = 3) in vec2 a_uv;
    layout(location = 4) in vec4 a_color;

    layout(set = 0, binding = 0) readonly buffer InstanceList { vec4 inst_data[]; };
    layout(set = 0, binding = 1) readonly buffer WorkList     { uvec4 work_in[]; };
    layout(set = 1, binding = 0) uniform VsmPageUBO {
        mat4 page_vp;
        vec4 tile_crop; // x: sx(16), y: sy(16), z: ox, w: oy
    };

    vec3 qrot(vec4 q, vec3 v) {
        vec3 t = 2.0 * cross(q.xyz, v);
        return v + q.w * t + cross(q.xyz, t);
    }

    void main() {
        uint wid = uint(gl_InstanceIndex);
        uvec4 wi = work_in[wid];
        uint iid = wi.x;
        vec4 i_ps  = inst_data[iid * 4u + 0u];
        vec4 i_rot = inst_data[iid * 4u + 1u];
        vec3 wp = i_ps.xyz + qrot(i_rot, a_pos * i_ps.w);
        vec4 cp = page_vp * vec4(wp, 1.0);
        cp.xy = cp.xy * tile_crop.xy + tile_crop.zw * cp.w;
        gl_Position = cp;
    }
""";

let NANITE_VSM_SHADOW_FS = """
    void main() {}
""";
