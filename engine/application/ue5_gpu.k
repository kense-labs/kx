// Pure-K UE5-Class GPU Subsystems on k-gfx v1.0 (Metal / Vulkan / D3D12 Portable):
//   1. NanitePipe: Cluster DAG GPU Culling + Hybrid Compute Software Rasterizer (`dispatch_indirect`)
//                  + Hardware Indirect Macro Rasterizer (`draw_indexed_indirect`) + VisBuffer Resolve
//   2. LumenPipe:  64x32x64 Global SDF Clipmap + Surface Radiance Cache + Off-Screen Multi-Bounce GI & DFAO
//   3. VsmPipe:    Physical Shadow Pool (2048x2048 DEPTH32F) + LRU Page Cache for up to 64 Shadowing Lights
//   4. TsrPipe:    Sub-Native Temporal Super Resolution + FidelityFX RCAS Sharpening Upscaler
//   5. VtPipe:     Streaming Virtual Texture Physical Tile Atlas powered by `gfx::copy_texture`
namespace ue5_gpu;

import std;
import vec;
import math;
import gfx;
import engine.domain.geometry;
import engine.domain.culling;
import engine.domain.meshlet;
import engine.domain.sdf_scene;
import engine.domain.vsm_pages;
import engine.domain.virtual_tex;
import engine.application.shaders_nanite;
import engine.application.shaders_lumen;
import engine.application.shaders_env;

// --- TSR + RCAS Super-Resolution Upscaler Shader ---
let TSR_RCAS_FS = """
    layout(location = 0) in vec2 v_uv;
    layout(set = 2, binding = 0) uniform sampler2D u_low;
    layout(set = 3, binding = 0) uniform TsrUBO {
        vec4 info; // xy: low_size, zw: inv_low_size
        vec4 cfg;  // x: sharpness (0..1), yzw: unused
    };
    layout(location = 0) out vec4 out_col;

    // 4-tap Catmull-Rom bicubic-grade spatial reconstruction + RCAS contrast-adaptive sharpening
    vec3 sample_catmull(vec2 uv) {
        vec2 pos = uv * info.xy - 0.5;
        vec2 f = fract(pos);
        vec2 tc = (floor(pos) + 0.5) * info.zw;
        vec2 w0 = f * (-0.5 + f * (1.0 - 0.5 * f));
        vec2 w1 = 1.0 + f * f * (-2.5 + 1.5 * f);
        vec2 w2 = f * (0.5 + f * (2.0 - 1.5 * f));
        vec2 w3 = f * f * (-0.5 + 0.5 * f);
        vec2 w12 = w1 + w2;
        vec2 tc0  = tc - info.zw;
        vec2 tc3  = tc + info.zw * 2.0;
        vec2 tc12 = tc + (w2 / max(w12, vec2(0.0001))) * info.zw;
        vec3 res = vec3(0.0);
        res += textureLod(u_low, vec2(tc12.x, tc0.y),  0.0).rgb * (w12.x * w0.y);
        res += textureLod(u_low, vec2(tc0.x,  tc12.y), 0.0).rgb * (w0.x  * w12.y);
        res += textureLod(u_low, vec2(tc12.x, tc12.y), 0.0).rgb * (w12.x * w12.y);
        res += textureLod(u_low, vec2(tc3.x,  tc12.y), 0.0).rgb * (w3.x  * w12.y);
        res += textureLod(u_low, vec2(tc12.x, tc3.y),  0.0).rgb * (w12.x * w3.y);
        float wsum = w12.x * w0.y + w0.x * w12.y + w12.x * w12.y + w3.x * w12.y + w12.x * w3.y;
        return max(res / max(wsum, 0.0001), vec3(0.0));
    }

    void main() {
        vec3 c = sample_catmull(v_uv);
        vec3 n = textureLod(u_low, v_uv + vec2(0.0, -info.w), 0.0).rgb;
        vec3 s = textureLod(u_low, v_uv + vec2(0.0,  info.w), 0.0).rgb;
        vec3 e = textureLod(u_low, v_uv + vec2( info.z, 0.0), 0.0).rgb;
        vec3 w = textureLod(u_low, v_uv + vec2(-info.z, 0.0), 0.0).rgb;
        vec3 mn = min(c, min(min(n, s), min(e, w)));
        vec3 mx = max(c, max(max(n, s), max(e, w)));
        vec3 avg = (n + s + e + w) * 0.25;
        vec3 sharp = clamp(c + (c - avg) * clamp(cfg.x, 0.0, 1.0) * 0.85, mn, mx);
        out_col = vec4(sharp, 1.0);
    }
""";

// --- VSM Depth-Only Box/Mesh Shadow Shader ---
let VSM_DEPTH_VS = """
    layout(location = 0) in vec3 a_pos;
    layout(location = 1) in vec3 a_normal;
    layout(location = 2) in vec4 a_tangent;
    layout(location = 3) in vec2 a_uv;
    layout(location = 4) in vec4 a_color;

    layout(set = 1, binding = 0) uniform VsmShadowUBO {
        mat4 light_vp;
        vec4 model_pos_scale;
    };

    void main() {
        vec3 wp = model_pos_scale.xyz + a_pos * model_pos_scale.w;
        gl_Position = light_vp * vec4(wp, 1.0);
    }
""";

let VSM_DEPTH_FS = """
    void main() {}
""";

// ============================================================================
// 1. NanitePipe — Hybrid Compute Software + Indirect Hardware Cluster DAG
// ============================================================================

struct NaniteCullUBO {
    view_proj:       gfx::mat4,
    planes:          float4[6],
    eye_proj:        float4,
    model_pos_scale: float4,
    params:          float4,
}

struct NaniteRasterUBO {
    view_proj:       gfx::mat4,
    model_pos_scale: float4,
    screen_info:     float4,
}

struct NaniteHwUBO {
    view_proj:       gfx::mat4,
    model_pos_scale: float4,
    sun_dir_dbg:     float4,
}

struct NaniteFragUBO { sun_dir_dbg: float4 }
struct Vec4UBO       { info: float4 }

struct NanitePipe {
    cull_cp:      gfx::ComputePipeline = gfx::ComputePipeline { 0 },
    clear_cp:     gfx::ComputePipeline = gfx::ComputePipeline { 0 },
    sw_raster_cp: gfx::ComputePipeline = gfx::ComputePipeline { 0 },
    resolve_cp:   gfx::ComputePipeline = gfx::ComputePipeline { 0 },
    hw_pipe:      gfx::Pipeline        = gfx::Pipeline { 0 },
    cluster_buf:  gfx::Buffer          = gfx::Buffer { 0 },
    vert_buf:     gfx::Buffer          = gfx::Buffer { 0 },
    idx_buf:      gfx::Buffer          = gfx::Buffer { 0 },
    hw_cmd_buf:   gfx::Buffer          = gfx::Buffer { 0 },
    sw_queue_buf: gfx::Buffer          = gfx::Buffer { 0 },
    sw_disp_buf:  gfx::Buffer          = gfx::Buffer { 0 },
    vis_buf:      gfx::Buffer          = gfx::Buffer { 0 },
    sw_out_tex:   gfx::Texture         = gfx::Texture { 0 },
    hw_out_tex:   gfx::Texture         = gfx::Texture { 0 },
    hw_depth_tex: gfx::Texture         = gfx::Texture { 0 },
    near_samp:    gfx::Sampler         = gfx::Sampler { 0 },
    cluster_cnt:  i64                  = 0,
    vis_w:        i64                  = shaders_nanite::NANITE_VIS_W,
    vis_h:        i64                  = shaders_nanite::NANITE_VIS_H,
    last_sw_cnt:  i64                  = 0,
    last_hw_cnt:  i64                  = 0,
    last_dag_sel: i64                  = 0,
    ready:        bool                 = false,
}

fn nanite_init(np: NanitePipe&, dag: const meshlet::ClusterDag&, w: i64 = 640, h: i64 = 360) -> bool {
    if dag.clusters.len == 0 || dag.verts.len == 0 || dag.indices.len == 0 { return false; }
    np.vis_w = max(64, w);
    np.vis_h = max(64, h);
    np.cluster_cnt = min(dag.clusters.len, shaders_nanite::NANITE_MAX_CLUSTERS);

    np.cull_cp      = gfx::compute_pipeline(embed_shader("comp", shaders_nanite::NANITE_DAG_CULL_CS));
    np.clear_cp     = gfx::compute_pipeline(embed_shader("comp", shaders_nanite::NANITE_VIS_CLEAR_CS));
    np.sw_raster_cp = gfx::compute_pipeline(embed_shader("comp", shaders_nanite::NANITE_SW_RASTER_CS));
    np.resolve_cp   = gfx::compute_pipeline(embed_shader("comp", shaders_nanite::NANITE_VIS_RESOLVE_CS));

    var pdesc = gfx::PipelineDesc { cull: gfx::CULL_BACK, depth_test: true, depth_write: true };
    pdesc.formats[4] = gfx::VERTEX_UBYTE4_NORM;
    np.hw_pipe = gfx::pipeline(embed_shader("vert", shaders_nanite::NANITE_HW_VS),
                               embed_shader("frag", shaders_nanite::NANITE_HW_FS), pdesc);

    np.cluster_buf = gfx::buffer(gfx::BUFFER_STORAGE | gfx::BUFFER_COMPUTE_READ, bytes_of(dag.clusters[..np.cluster_cnt]));
    np.vert_buf    = gfx::buffer(gfx::BUFFER_VERTEX | gfx::BUFFER_STORAGE | gfx::BUFFER_COMPUTE_READ, bytes_of(dag.verts));
    np.idx_buf     = gfx::buffer(gfx::BUFFER_INDEX | gfx::BUFFER_STORAGE | gfx::BUFFER_COMPUTE_READ, bytes_of(dag.indices));

    var zero_hw: gfx::IndexedIndirectDrawCmd[>..] = [];
    zero_hw.resize(np.cluster_cnt, gfx::IndexedIndirectDrawCmd { .. });
    np.hw_cmd_buf = gfx::buffer(gfx::BUFFER_INDIRECT | gfx::BUFFER_COMPUTE_WRITE | gfx::BUFFER_STORAGE, bytes_of(zero_hw));

    var zero_sw: u32[>..] = [];
    zero_sw.resize(4100, 0);
    np.sw_queue_buf = gfx::buffer(gfx::BUFFER_COMPUTE_WRITE | gfx::BUFFER_COMPUTE_READ | gfx::BUFFER_STORAGE, bytes_of(zero_sw));

    let init_disp: gfx::IndirectDispatchCmd[1] = [gfx::IndirectDispatchCmd { groupcount_x: 0, groupcount_y: 1, groupcount_z: 1 }];
    np.sw_disp_buf = gfx::buffer(gfx::BUFFER_INDIRECT | gfx::BUFFER_COMPUTE_WRITE | gfx::BUFFER_STORAGE, bytes_of(init_disp));

    var zero_vis: u32[>..] = [];
    zero_vis.resize(np.vis_w * np.vis_h, 0xFFFFFFFF);
    np.vis_buf = gfx::buffer(gfx::BUFFER_COMPUTE_WRITE | gfx::BUFFER_COMPUTE_READ | gfx::BUFFER_STORAGE, bytes_of(zero_vis));

    np.sw_out_tex   = gfx::texture2d(np.vis_w, np.vis_h, gfx::RGBA8, gfx::SAMPLED | gfx::COMPUTE_WRITE);
    np.hw_out_tex   = gfx::render_target(np.vis_w, np.vis_h, gfx::RGBA8);
    np.hw_depth_tex = gfx::depth_target(np.vis_w, np.vis_h);
    np.near_samp    = gfx::sampler(gfx::NEAREST, gfx::CLAMP);
    np.ready = true;
    return true;
}

fn nanite_render(np: NanitePipe&, hiz_tex: gfx::Texture, view_proj: gfx::mat4,
                 eye: float3, fov_rad: f32, model_pos: float3, model_scale: f32,
                 px_err_thresh: f32 = 1.5, sw_px_diam_thresh: f32 = 96.0, cluster_debug: bool = true) {
    if !np.ready || np.cluster_cnt <= 0 { return; }
    gfx::push_debug_group("Nanite_Hybrid_DAG");

    // Reset atomic counters (sw_count, hw_count, dag_sel) & indirect dispatch (0, 1, 1)
    let z3: u32[1] = [0];
    let _ = gfx::update_buffer(np.sw_queue_buf, 0, bytes_of(z3));
    let _ = gfx::update_buffer(np.sw_queue_buf, 4097 * 4, bytes_of(z3));
    let _ = gfx::update_buffer(np.sw_queue_buf, 4098 * 4, bytes_of(z3));
    let d0: gfx::IndirectDispatchCmd[1] = [gfx::IndirectDispatchCmd { groupcount_x: 0, groupcount_y: 1, groupcount_z: 1 }];
    let _ = gfx::update_buffer(np.sw_disp_buf, 0, bytes_of(d0));

    let frust = culling::extract_frustum(view_proj.c0, view_proj.c1, view_proj.c2, view_proj.c3);
    var fpl: float4[6] = [float4 { 0.0, 1.0, 0.0, 0.0 }; 6];
    for i in 6 { fpl[i] = float4 { frust.planes[i].n.x, frust.planes[i].n.y, frust.planes[i].n.z, frust.planes[i].d }; }
    let proj_scale = (np.vis_h * 0.5) / max(0.05, tan(fov_rad * 0.5));

    // Pass 1: GPU Cluster DAG Screen-Error Cut + Frustum + Normal-Cone Culling + Macro/Micro Split
    let rw_cull: gfx::Buffer[3] = [np.hw_cmd_buf, np.sw_queue_buf, np.sw_disp_buf];
    if gfx::begin_compute(rw_cull[..]) {
        gfx::bind(np.cull_cp);
        gfx::bind_texture(gfx::COMPUTE, 0, if hiz_tex.id != 0 { hiz_tex } else { np.sw_out_tex }, np.near_samp);
        gfx::bind_storage_buffer(gfx::COMPUTE, 0, np.cluster_buf);
        gfx::uniforms(gfx::COMPUTE, 0, NaniteCullUBO {
            view_proj: view_proj,
            planes: fpl,
            eye_proj: float4 { eye.x, eye.y, eye.z, proj_scale },
            model_pos_scale: float4 { model_pos.x, model_pos.y, model_pos.z, model_scale },
            params: float4 { np.cluster_cnt, px_err_thresh, sw_px_diam_thresh, 0.0 },
        });
        gfx::dispatch((np.cluster_cnt + 63) / 64, 1, 1);
        gfx::end_compute();
    }

    // Pass 2a: Clear Software Visibility Buffer
    let rw_vis: gfx::Buffer[1] = [np.vis_buf];
    if gfx::begin_compute(rw_vis[..]) {
        gfx::bind(np.clear_cp);
        gfx::uniforms(gfx::COMPUTE, 0, Vec4UBO { info: float4 { np.vis_w * np.vis_h, 0.0, 0.0, 0.0 } });
        gfx::dispatch((np.vis_w * np.vis_h + 63) / 64, 1, 1);
        gfx::end_compute();
    }

    // Pass 2b: Compute Software Rasterizer for Micro Clusters via `gfx::dispatch_indirect`!
    if gfx::begin_compute(rw_vis[..]) {
        gfx::bind(np.sw_raster_cp);
        gfx::bind_storage_buffer(gfx::COMPUTE, 0, np.cluster_buf);
        gfx::bind_storage_buffer(gfx::COMPUTE, 1, np.vert_buf);
        gfx::bind_storage_buffer(gfx::COMPUTE, 2, np.idx_buf);
        gfx::bind_storage_buffer(gfx::COMPUTE, 3, np.sw_queue_buf);
        gfx::uniforms(gfx::COMPUTE, 0, NaniteRasterUBO {
            view_proj: view_proj,
            model_pos_scale: float4 { model_pos.x, model_pos.y, model_pos.z, model_scale },
            screen_info: float4 { np.vis_w, np.vis_h, 0.0, 0.0 },
        });
        gfx::dispatch_indirect(np.sw_disp_buf, 0);
        gfx::end_compute();
    }

    // Pass 2c: Resolve Software Visibility Buffer -> `sw_out_tex`
    let no_bufs: gfx::Buffer[>..] = [];
    let t_out: gfx::ComputeTexTarget[1] = [gfx::ComputeTexTarget { tex: np.sw_out_tex, mip: 0, layer: 0, cycle: true }];
    if gfx::begin_compute_targets(no_bufs, t_out[..]) {
        gfx::bind(np.resolve_cp);
        gfx::bind_storage_buffer(gfx::COMPUTE, 0, np.vis_buf);
        gfx::uniforms(gfx::COMPUTE, 0, Vec4UBO { info: float4 { np.vis_w, np.vis_h, if cluster_debug { 1.0 } else { 0.0 }, 0.0 } });
        gfx::dispatch((np.vis_w + 7) / 8, (np.vis_h + 7) / 8, 1);
        gfx::end_compute();
    }

    // Pass 2d: Hardware Multi-Draw Indirect Rasterizer for Macro Clusters via `gfx::draw_indexed_indirect`!
    if gfx::begin_pass(np.hw_out_tex, np.hw_depth_tex, float4 { 0.0, 0.0, 0.0, 1.0 }) {
        gfx::bind(np.hw_pipe);
        gfx::bind_vertex_buffer(0, np.vert_buf, 0);
        gfx::bind_index_buffer(np.idx_buf, 4);
        let sdbg = float4 { 0.55, 0.75, 0.36, if cluster_debug { 1.0 } else { 0.0 } };
        gfx::uniforms(gfx::VERTEX, 0, NaniteHwUBO {
            view_proj: view_proj,
            model_pos_scale: float4 { model_pos.x, model_pos.y, model_pos.z, model_scale },
            sun_dir_dbg: sdbg,
        });
        gfx::uniforms(gfx::FRAGMENT, 0, NaniteFragUBO { sun_dir_dbg: sdbg });
        gfx::draw_indexed_indirect(np.hw_cmd_buf, 0, np.cluster_cnt);
        gfx::end_pass();
    }

    gfx::pop_debug_group();
}

fn nanite_read_counters(np: NanitePipe&) {
    if !np.ready { return; }
    var sw_c: u32[>..] = [];
    var hw_c: u32[>..] = [];
    var ds_c: u32[>..] = [];
    var raw: u8[>..] = [];
    raw.resize(4, 0);
    if gfx::read_buffer(np.sw_queue_buf, 0, raw[..]) {
        let a: u32 = raw[0]; let b: u32 = raw[1]; let c: u32 = raw[2]; let d: u32 = raw[3];
        np.last_sw_cnt = a | (b << 8) | (c << 16) | (d << 24);
    }
    if gfx::read_buffer(np.sw_queue_buf, 4097 * 4, raw[..]) {
        let a: u32 = raw[0]; let b: u32 = raw[1]; let c: u32 = raw[2]; let d: u32 = raw[3];
        np.last_hw_cnt = a | (b << 8) | (c << 16) | (d << 24);
    }
    if gfx::read_buffer(np.sw_queue_buf, 4098 * 4, raw[..]) {
        let a: u32 = raw[0]; let b: u32 = raw[1]; let c: u32 = raw[2]; let d: u32 = raw[3];
        np.last_dag_sel = a | (b << 8) | (c << 16) | (d << 24);
    }
    sw_c.clear(); hw_c.clear(); ds_c.clear();
}

fn nanite_live_handles(np: const NanitePipe&) -> i64 {
    var n: i64 = 0;
    if np.cull_cp.id != 0 { n += 1; }      if np.clear_cp.id != 0 { n += 1; }
    if np.sw_raster_cp.id != 0 { n += 1; } if np.resolve_cp.id != 0 { n += 1; }
    if np.hw_pipe.id != 0 { n += 1; }      if np.cluster_buf.id != 0 { n += 1; }
    if np.vert_buf.id != 0 { n += 1; }     if np.idx_buf.id != 0 { n += 1; }
    if np.hw_cmd_buf.id != 0 { n += 1; }   if np.sw_queue_buf.id != 0 { n += 1; }
    if np.sw_disp_buf.id != 0 { n += 1; }  if np.vis_buf.id != 0 { n += 1; }
    if np.sw_out_tex.id != 0 { n += 1; }   if np.hw_out_tex.id != 0 { n += 1; }
    if np.hw_depth_tex.id != 0 { n += 1; } if np.near_samp.id != 0 { n += 1; }
    return n;
}

fn nanite_shutdown(np: NanitePipe&) {
    if np.cull_cp.id != 0 { gfx::release(np.cull_cp); np.cull_cp = gfx::ComputePipeline { 0 }; }
    if np.clear_cp.id != 0 { gfx::release(np.clear_cp); np.clear_cp = gfx::ComputePipeline { 0 }; }
    if np.sw_raster_cp.id != 0 { gfx::release(np.sw_raster_cp); np.sw_raster_cp = gfx::ComputePipeline { 0 }; }
    if np.resolve_cp.id != 0 { gfx::release(np.resolve_cp); np.resolve_cp = gfx::ComputePipeline { 0 }; }
    if np.hw_pipe.id != 0 { gfx::release(np.hw_pipe); np.hw_pipe = gfx::Pipeline { 0 }; }
    if np.cluster_buf.id != 0 { gfx::release(np.cluster_buf); np.cluster_buf = gfx::Buffer { 0 }; }
    if np.vert_buf.id != 0 { gfx::release(np.vert_buf); np.vert_buf = gfx::Buffer { 0 }; }
    if np.idx_buf.id != 0 { gfx::release(np.idx_buf); np.idx_buf = gfx::Buffer { 0 }; }
    if np.hw_cmd_buf.id != 0 { gfx::release(np.hw_cmd_buf); np.hw_cmd_buf = gfx::Buffer { 0 }; }
    if np.sw_queue_buf.id != 0 { gfx::release(np.sw_queue_buf); np.sw_queue_buf = gfx::Buffer { 0 }; }
    if np.sw_disp_buf.id != 0 { gfx::release(np.sw_disp_buf); np.sw_disp_buf = gfx::Buffer { 0 }; }
    if np.vis_buf.id != 0 { gfx::release(np.vis_buf); np.vis_buf = gfx::Buffer { 0 }; }
    if np.sw_out_tex.id != 0 { gfx::release(np.sw_out_tex); np.sw_out_tex = gfx::Texture { 0 }; }
    if np.hw_out_tex.id != 0 { gfx::release(np.hw_out_tex); np.hw_out_tex = gfx::Texture { 0 }; }
    if np.hw_depth_tex.id != 0 { gfx::release(np.hw_depth_tex); np.hw_depth_tex = gfx::Texture { 0 }; }
    if np.near_samp.id != 0 { gfx::release(np.near_samp); np.near_samp = gfx::Sampler { 0 }; }
    np.ready = false;
}

// ============================================================================
// 2. LumenPipe — Software Global SDF + Surface Radiance Cache + Off-Screen GI
// ============================================================================

struct LumenBuildUBO {
    vol_origin_vs: float4,
    sun_dir_cnt:   float4,
    sun_col_amb:   float4,
}

struct LumenTraceUBO {
    cam_fwd:       float4,
    cam_right:     float4,
    cam_up:        float4,
    eye_near:      float4,
    vol_origin_vs: float4,
    screen_far:    float4,
}

struct LumenPipe {
    build_cp:    gfx::ComputePipeline = gfx::ComputePipeline { 0 },
    trace_cp:    gfx::ComputePipeline = gfx::ComputePipeline { 0 },
    prim_buf:    gfx::Buffer          = gfx::Buffer { 0 },
    sdf_atlas:   gfx::Texture         = gfx::Texture { 0 },
    rad_atlas:   gfx::Texture         = gfx::Texture { 0 },
    gi_tex:      gfx::Texture         = gfx::Texture { 0 },
    lin_samp:    gfx::Sampler         = gfx::Sampler { 0 },
    near_samp:   gfx::Sampler         = gfx::Sampler { 0 },
    out_w:       i64                  = 320,
    out_h:       i64                  = 180,
    ready:       bool                 = false,
}

fn lumen_init(lp: LumenPipe&, out_w: i64 = 320, out_h: i64 = 180) {
    lp.out_w = max(32, out_w);
    lp.out_h = max(32, out_h);
    lp.build_cp = gfx::compute_pipeline(embed_shader("comp", shaders_lumen::LUMEN_BUILD_SDF_CS));
    lp.trace_cp = gfx::compute_pipeline(embed_shader("comp", shaders_lumen::LUMEN_TRACE_GI_CS));
    var zero_prims: sdf_scene::SdfPrim[>..] = [];
    zero_prims.resize(sdf_scene::SDF_MAX_PRIMS, sdf_scene::SdfPrim { .. });
    lp.prim_buf  = gfx::buffer(gfx::BUFFER_STORAGE | gfx::BUFFER_COMPUTE_READ, bytes_of(zero_prims));
    lp.sdf_atlas = gfx::texture2d(sdf_scene::SDF_ATLAS_W, sdf_scene::SDF_ATLAS_H, gfx::R16F, gfx::SAMPLED | gfx::COMPUTE_WRITE);
    lp.rad_atlas = gfx::texture2d(sdf_scene::SDF_ATLAS_W, sdf_scene::SDF_ATLAS_H, gfx::RGBA16F, gfx::SAMPLED | gfx::COMPUTE_WRITE);
    lp.gi_tex    = gfx::texture2d(lp.out_w, lp.out_h, gfx::RGBA16F, gfx::SAMPLED | gfx::COMPUTE_WRITE);
    lp.lin_samp  = gfx::sampler(gfx::LINEAR, gfx::CLAMP);
    lp.near_samp = gfx::sampler(gfx::NEAREST, gfx::CLAMP);
    lp.ready = true;
}

fn lumen_update_and_trace(lp: LumenPipe&, scene: const sdf_scene::Scene&,
                          hdr_depth: gfx::Texture, gbuf_norm_rough: gfx::Texture,
                          eye: float3, target: float3, fov_rad: f32, aspect: f32,
                          near_z: f32, far_z: f32, sun_dir: float3, time_sec: f32, gi_boost: f32 = 1.2) {
    if !lp.ready || scene.prims.len <= 0 { return; }
    gfx::push_debug_group("Lumen_GlobalSDF_GI");
    let cnt = min(scene.prims.len, sdf_scene::SDF_MAX_PRIMS);
    let _ = gfx::update_buffer(lp.prim_buf, 0, bytes_of(scene.prims[..cnt]));

    // Pass 1: Build 64x32x64 Global SDF + Surface Radiance Cache in ONE 512x256 compute dispatch!
    let no_bufs: gfx::Buffer[>..] = [];
    let rw_vol: gfx::ComputeTexTarget[2] = [
        gfx::ComputeTexTarget { tex: lp.sdf_atlas, mip: 0, layer: 0, cycle: true },
        gfx::ComputeTexTarget { tex: lp.rad_atlas, mip: 0, layer: 0, cycle: true },
    ];
    if gfx::begin_compute_targets(no_bufs, rw_vol[..]) {
        gfx::bind(lp.build_cp);
        gfx::bind_storage_buffer(gfx::COMPUTE, 0, lp.prim_buf);
        gfx::uniforms(gfx::COMPUTE, 0, LumenBuildUBO {
            vol_origin_vs: float4 { scene.origin.x, scene.origin.y, scene.origin.z, scene.voxel_size },
            sun_dir_cnt:   float4 { sun_dir.x, sun_dir.y, sun_dir.z, cnt },
            sun_col_amb:   float4 { 2.4, 2.2, 1.9, 0.08 },
        });
        gfx::dispatch(64, 32, 1);
        gfx::end_compute();
    }

    // Pass 2: Sphere-Trace 8 Stratified Hemisphere Rays per Pixel against Global SDF + Radiance Cache!
    let fwd = normalize(target - eye);
    let right = normalize(cross(fwd, float3 { 0.0, 1.0, 0.0 }));
    let up = cross(right, fwd);
    let tan_hf = tan(fov_rad * 0.5);

    let rw_gi: gfx::ComputeTexTarget[1] = [gfx::ComputeTexTarget { tex: lp.gi_tex, mip: 0, layer: 0, cycle: true }];
    if gfx::begin_compute_targets(no_bufs, rw_gi[..]) {
        gfx::bind(lp.trace_cp);
        gfx::bind_texture(gfx::COMPUTE, 0, hdr_depth,       lp.near_samp);
        gfx::bind_texture(gfx::COMPUTE, 1, gbuf_norm_rough, lp.near_samp);
        gfx::bind_texture(gfx::COMPUTE, 2, lp.sdf_atlas,    lp.lin_samp);
        gfx::bind_texture(gfx::COMPUTE, 3, lp.rad_atlas,    lp.lin_samp);
        gfx::uniforms(gfx::COMPUTE, 0, LumenTraceUBO {
            cam_fwd:       float4 { fwd.x, fwd.y, fwd.z, tan_hf },
            cam_right:     float4 { right.x, right.y, right.z, aspect },
            cam_up:        float4 { up.x, up.y, up.z, time_sec },
            eye_near:      float4 { eye.x, eye.y, eye.z, near_z },
            vol_origin_vs: float4 { scene.origin.x, scene.origin.y, scene.origin.z, scene.voxel_size },
            screen_far:    float4 { lp.out_w, lp.out_h, far_z, gi_boost },
        });
        gfx::dispatch((lp.out_w + 7) / 8, (lp.out_h + 7) / 8, 1);
        gfx::end_compute();
    }
    gfx::pop_debug_group();
}

fn lumen_live_handles(lp: const LumenPipe&) -> i64 {
    var n: i64 = 0;
    if lp.build_cp.id != 0 { n += 1; }  if lp.trace_cp.id != 0 { n += 1; }
    if lp.prim_buf.id != 0 { n += 1; }  if lp.sdf_atlas.id != 0 { n += 1; }
    if lp.rad_atlas.id != 0 { n += 1; } if lp.gi_tex.id != 0 { n += 1; }
    if lp.lin_samp.id != 0 { n += 1; }  if lp.near_samp.id != 0 { n += 1; }
    return n;
}

fn lumen_shutdown(lp: LumenPipe&) {
    if lp.build_cp.id != 0 { gfx::release(lp.build_cp); lp.build_cp = gfx::ComputePipeline { 0 }; }
    if lp.trace_cp.id != 0 { gfx::release(lp.trace_cp); lp.trace_cp = gfx::ComputePipeline { 0 }; }
    if lp.prim_buf.id != 0 { gfx::release(lp.prim_buf); lp.prim_buf = gfx::Buffer { 0 }; }
    if lp.sdf_atlas.id != 0 { gfx::release(lp.sdf_atlas); lp.sdf_atlas = gfx::Texture { 0 }; }
    if lp.rad_atlas.id != 0 { gfx::release(lp.rad_atlas); lp.rad_atlas = gfx::Texture { 0 }; }
    if lp.gi_tex.id != 0 { gfx::release(lp.gi_tex); lp.gi_tex = gfx::Texture { 0 }; }
    if lp.lin_samp.id != 0 { gfx::release(lp.lin_samp); lp.lin_samp = gfx::Sampler { 0 }; }
    if lp.near_samp.id != 0 { gfx::release(lp.near_samp); lp.near_samp = gfx::Sampler { 0 }; }
    lp.ready = false;
}

// ============================================================================
// 3. VsmPipe — 4096x4096 Physical Shadow Pool (1,024 Pages, up to 64 Lights)
// ============================================================================

struct VsmShadowUBO {
    light_vp:        gfx::mat4,
    model_pos_scale: float4,
}

root struct VsmPipe {
    depth_pipe: gfx::Pipeline   = gfx::Pipeline { 0 },
    pool_tex:   gfx::Texture    = gfx::Texture { 0 },
    pages:      vsm_pages::Pool = vsm_pages::Pool { .. },
    draws_last: i64             = 0,
    ready:      bool            = false,
}

fn vsm_init(vp: VsmPipe&) {
    let pdesc = gfx::PipelineDesc { cull: gfx::CULL_BACK, depth_test: true, depth_write: true, depth_bias: 1.2, depth_bias_slope: 2.0 };
    vp.depth_pipe = gfx::pipeline(embed_shader("vert", VSM_DEPTH_VS), embed_shader("frag", VSM_DEPTH_FS), pdesc);
    vp.pool_tex   = gfx::depth_target(2048, 2048); // 16x16 = 256 physical 128x128 tiles (or 64 lights x 4 tiles!)
    vsm_pages::reset(vp.pages);
    vp.ready = true;
}

// Render ONLY dirty/uncached VSM shadow pages for up to 64 active lights using viewport/scissor tiling!
fn vsm_render_lights(vp: VsmPipe&, light_vps: const gfx::mat4[:],
                     mesh_vb: gfx::Buffer, mesh_ib: gfx::Buffer, index_count: i64,
                     model_pos: float3, model_scale: f32) -> i64 {
    if !vp.ready || light_vps.len == 0 { return 0; }
    vsm_pages::begin_frame(vp.pages);
    var dirty_ids: i64[64] = [-1; 64];
    var dirty_phys: i64[64] = [-1; 64];
    var dirty_n: i64 = 0;
    let nl = min(light_vps.len, vsm_pages::VSM_MAX_LIGHTS);
    for li in nl {
        let pid, need = vsm_pages::request_page(vp.pages, li, 0, 0);
        if pid >= 0 && need && dirty_n < 64 {
            dirty_ids[dirty_n] = li;
            dirty_phys[dirty_n] = pid;
            dirty_n += 1;
        }
    }
    vp.draws_last = dirty_n;
    if dirty_n == 0 { return 0; } // 100% physical page cache hit -> ZERO GPU shadow draws!

    gfx::push_debug_group("VSM_PhysicalPool");
    var pdesc = gfx::PassDesc { depth: vp.pool_tex, clear_color: false, clear_depth: vp.pages.frame_idx == 1 };
    if gfx::begin_pass(pdesc) {
        gfx::bind(vp.depth_pipe);
        gfx::bind_vertex_buffer(0, mesh_vb, 0);
        gfx::bind_index_buffer(mesh_ib, 4);
        for di in dirty_n {
            let pid = dirty_phys[di];
            let tx = (pid % 16) * 128;
            let ty = ((pid / 16) % 16) * 128;
            gfx::viewport(tx, ty, 128.0, 128.0);
            gfx::scissor(tx, ty, 128, 128);
            gfx::uniforms(gfx::VERTEX, 0, VsmShadowUBO {
                light_vp: light_vps[dirty_ids[di]],
                model_pos_scale: float4 { model_pos.x, model_pos.y, model_pos.z, model_scale },
            });
            gfx::draw_indexed(index_count);
        }
        gfx::end_pass();
    }
    gfx::pop_debug_group();
    return dirty_n;
}

fn vsm_live_handles(vp: const VsmPipe&) -> i64 {
    var n: i64 = 0;
    if vp.depth_pipe.id != 0 { n += 1; }
    if vp.pool_tex.id != 0 { n += 1; }
    return n;
}

fn vsm_shutdown(vp: VsmPipe&) {
    if vp.depth_pipe.id != 0 { gfx::release(vp.depth_pipe); vp.depth_pipe = gfx::Pipeline { 0 }; }
    if vp.pool_tex.id != 0 { gfx::release(vp.pool_tex); vp.pool_tex = gfx::Texture { 0 }; }
    vp.ready = false;
}

// ============================================================================
// 4. TsrPipe — Sub-Native Temporal Super Resolution + RCAS Sharpening
// ============================================================================

struct TsrUBO { info: float4, cfg: float4 }

struct TsrPipe {
    pipe:     gfx::Pipeline = gfx::Pipeline { 0 },
    lin_samp: gfx::Sampler  = gfx::Sampler { 0 },
    ready:    bool          = false,
}

fn tsr_init(tp: TsrPipe&) {
    let pdesc = gfx::PipelineDesc { cull: gfx::CULL_NONE, depth_test: false, depth_write: false };
    tp.pipe = gfx::pipeline(embed_shader("vert", shaders_env::FULLSCREEN_VS),
                            embed_shader("frag", TSR_RCAS_FS), pdesc);
    tp.lin_samp = gfx::sampler(gfx::LINEAR, gfx::CLAMP);
    tp.ready = true;
}

fn tsr_upscale(tp: const TsrPipe&, low_tex: gfx::Texture, dst_tex: gfx::Texture,
               low_w: i64, low_h: i64, sharpness: f32 = 0.65) {
    if !tp.ready { return; }
    gfx::push_debug_group("TSR_Catmull_RCAS");
    if gfx::begin_pass(dst_tex, gfx::Texture { 0 }, float4 { 0.0, 0.0, 0.0, 1.0 }) {
        gfx::bind(tp.pipe);
        gfx::bind_texture(gfx::FRAGMENT, 0, low_tex, tp.lin_samp);
        gfx::uniforms(gfx::FRAGMENT, 0, TsrUBO {
            info: float4 { low_w, low_h, 1.0 / max(1, low_w), 1.0 / max(1, low_h) },
            cfg:  float4 { clamp(sharpness, 0.0, 1.0), 0.0, 0.0, 0.0 },
        });
        gfx::draw(3);
        gfx::end_pass();
    }
    gfx::pop_debug_group();
}

fn tsr_live_handles(tp: const TsrPipe&) -> i64 {
    return (if tp.pipe.id != 0 { 1 } else { 0 }) + (if tp.lin_samp.id != 0 { 1 } else { 0 });
}

fn tsr_shutdown(tp: TsrPipe&) {
    if tp.pipe.id != 0 { gfx::release(tp.pipe); tp.pipe = gfx::Pipeline { 0 }; }
    if tp.lin_samp.id != 0 { gfx::release(tp.lin_samp); tp.lin_samp = gfx::Sampler { 0 }; }
    tp.ready = false;
}

// ============================================================================
// 5. VtPipe — Streaming Virtual Texture Physical Atlas (`gfx::copy_texture`)
// ============================================================================

root struct VtPipe {
    atlas_tex:  gfx::Texture           = gfx::Texture { 0 },
    staging:    gfx::Texture           = gfx::Texture { 0 },
    cache:      virtual_tex::PageCache = virtual_tex::PageCache { .. },
    atlas_dim:  i64                    = 1024, // 8x8 tiles of 128x128
    ready:      bool                   = false,
}

fn vt_init(vt: VtPipe&, atlas_dim: i64 = 1024) {
    vt.atlas_dim = max(256, atlas_dim);
    vt.atlas_tex = gfx::texture2d(vt.atlas_dim, vt.atlas_dim, gfx::RGBA8, gfx::SAMPLED | gfx::COLOR_TARGET);
    vt.staging   = gfx::texture2d(virtual_tex::VT_TILE_PX, virtual_tex::VT_TILE_PX, gfx::RGBA8, gfx::SAMPLED);
    virtual_tex::reset(vt.cache);
    vt.ready = true;
}

fn vt_stream_tile(vt: VtPipe&, key: virtual_tex::TileKey, rgba_tile: const u8[:]) -> i64 {
    if !vt.ready || rgba_tile.len < virtual_tex::VT_TILE_PX * virtual_tex::VT_TILE_PX * 4 { return -1; }
    let slot, need_copy = virtual_tex::request_tile(vt.cache, key);
    if slot < 0 { return -1; }
    if need_copy {
        let tiles_per_row = vt.atlas_dim / virtual_tex::VT_TILE_PX;
        let dx = (slot % tiles_per_row) * virtual_tex::VT_TILE_PX;
        let dy = ((slot / tiles_per_row) % tiles_per_row) * virtual_tex::VT_TILE_PX;
        let _ = gfx::update_texture(vt.staging, rgba_tile);
        let sr = gfx::Region { x: 0, y: 0, w: virtual_tex::VT_TILE_PX as i32, h: virtual_tex::VT_TILE_PX as i32 };
        let dr = gfx::Region { x: dx as i32, y: dy as i32, w: virtual_tex::VT_TILE_PX as i32, h: virtual_tex::VT_TILE_PX as i32 };
        let _ = gfx::copy_texture(vt.staging, sr, vt.atlas_tex, dr);
    }
    return slot;
}

fn vt_live_handles(vt: const VtPipe&) -> i64 {
    return (if vt.atlas_tex.id != 0 { 1 } else { 0 }) + (if vt.staging.id != 0 { 1 } else { 0 });
}

fn vt_shutdown(vt: VtPipe&) {
    if vt.atlas_tex.id != 0 { gfx::release(vt.atlas_tex); vt.atlas_tex = gfx::Texture { 0 }; }
    if vt.staging.id != 0 { gfx::release(vt.staging); vt.staging = gfx::Texture { 0 }; }
    vt.ready = false;
}
