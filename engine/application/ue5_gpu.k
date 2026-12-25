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
import engine.domain.ktx2;
import engine.domain.morph_target;
import engine.domain.skeleton;
import engine.domain.niagara_fx;
import engine.application.shaders_nanite;
import engine.application.shaders_lumen;
import engine.application.shaders_vsm;
import engine.application.shaders_niagara;
import engine.application.shaders_deform;
import engine.application.shaders_svt;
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

// ============================================================================
// PRODUCTION UNIFIED UE5 PIPELINES (Wired into `render3d::render`!)
// ============================================================================

// --- 6. NaniteScenePipe: Multi-Instance Cluster DAG + 2-Pass Hi-Z + 4-MRT G-Buffer ---

struct NaniteMultiCullUBO {
    view_proj: gfx::mat4,
    hiz_vp:    gfx::mat4,
    planes:    float4[6],
    eye_proj:  float4,
    params:    float4,
    pass_info: float4,
}

struct NaniteGbufUBO {
    view_proj:      gfx::mat4,
    prev_view_proj: gfx::mat4,
    sun_dir_dbg:    float4,
    eye_pos:        float4,
}

struct NaniteGbufFragUBO {
    sun_dir_dbg: float4,
    eye_pos:     float4,
}

struct NaniteSwRastUBO {
    view_proj:   gfx::mat4,
    screen_info: float4,
}

struct NaniteVisResolveUBO {
    view_proj:      gfx::mat4,
    prev_view_proj: gfx::mat4,
    sun_dir_dbg:    float4,
    eye_pos:        float4,
    screen_info:    float4,
}

struct NaniteScenePipe {
    cull_cp:          gfx::ComputePipeline = gfx::ComputePipeline { 0 },
    clear_cp:         gfx::ComputePipeline = gfx::ComputePipeline { 0 },
    sw_rast_cp:       gfx::ComputePipeline = gfx::ComputePipeline { 0 },
    gbuf_pipe:        gfx::Pipeline        = gfx::Pipeline { 0 },
    vis_resolve_pipe: gfx::Pipeline        = gfx::Pipeline { 0 },
    cluster_buf:      gfx::Buffer          = gfx::Buffer { 0 },
    vert_buf:         gfx::Buffer          = gfx::Buffer { 0 },
    compact_vert_buf: gfx::Buffer          = gfx::Buffer { 0 },
    idx_buf:          gfx::Buffer          = gfx::Buffer { 0 },
    inst_buf:         gfx::Buffer          = gfx::Buffer { 0 },
    work_buf:         gfx::Buffer          = gfx::Buffer { 0 },
    hw_cmd_buf:       gfx::Buffer          = gfx::Buffer { 0 },
    sw_queue_buf:     gfx::Buffer          = gfx::Buffer { 0 },
    sw_disp_buf:      gfx::Buffer          = gfx::Buffer { 0 },
    occ_buf:          gfx::Buffer          = gfx::Buffer { 0 },
    vis_buf:          gfx::Buffer          = gfx::Buffer { 0 },
    near_samp:        gfx::Sampler         = gfx::Sampler { 0 },
    vis_w:            i64                  = 0,
    vis_h:            i64                  = 0,
    work_count:       i64                  = 0,
    last_dag_sel:     i64                  = 0,
    last_hw_cnt:      i64                  = 0,
    last_sw_cnt:      i64                  = 0,
    last_occ_cnt:     i64                  = 0,
    last_p2_rec:      i64                  = 0,
    ready:            bool                 = false,
}

fn nanite_scene_ensure_vis(ns: NaniteScenePipe&, w: i64, h: i64) {
    let tw = max(64, w);
    let th = max(64, h);
    if ns.vis_buf.id != 0 && ns.vis_w == tw && ns.vis_h == th { return; }
    if ns.vis_buf.id != 0 { gfx::release(ns.vis_buf); ns.vis_buf = gfx::Buffer { 0 }; }
    var z_vis: u32[>..] = [];
    z_vis.resize(tw * th, 4294967295);
    ns.vis_buf = gfx::buffer(gfx::BUFFER_COMPUTE_READ | gfx::BUFFER_COMPUTE_WRITE | gfx::BUFFER_STORAGE, bytes_of(z_vis));
    ns.vis_w = tw;
    ns.vis_h = th;
}

fn nanite_scene_init(ns: NaniteScenePipe&, pool: const meshlet::ClusterDagPool&,
                     insts: const meshlet::NaniteInstance[:]) -> bool {
    if pool.clusters.len == 0 || pool.verts.len == 0 || pool.indices.len == 0 || insts.len == 0 {
        return false;
    }
    var work: meshlet::NaniteWorkItem[>..] = [];
    let nw = meshlet::build_work_queue(pool, insts, work);
    if nw <= 0 { return false; }
    ns.work_count = nw;

    ns.cull_cp    = gfx::compute_pipeline(embed_shader("comp", shaders_nanite::NANITE_MULTI_CULL_CS));
    ns.clear_cp   = gfx::compute_pipeline(embed_shader("comp", shaders_nanite::NANITE_VIS_CLEAR_CS));
    ns.sw_rast_cp = gfx::compute_pipeline(embed_shader("comp", shaders_nanite::NANITE_MULTI_SW_RAST_CS));
    var pdesc = gfx::PipelineDesc { cull: gfx::CULL_BACK, depth_test: true, depth_write: true };
    pdesc.formats[4] = gfx::VERTEX_UBYTE4_NORM;
    ns.gbuf_pipe = gfx::pipeline(embed_shader("vert", shaders_nanite::NANITE_MULTI_GBUF_VS),
                                 embed_shader("frag", shaders_nanite::NANITE_MULTI_GBUF_FS), pdesc);
    let rdesc = gfx::PipelineDesc { cull: gfx::CULL_NONE, depth_test: true, depth_write: true };
    ns.vis_resolve_pipe = gfx::pipeline(embed_shader("vert", shaders_nanite::NANITE_MULTI_VIS_RESOLVE_VS),
                                        embed_shader("frag", shaders_nanite::NANITE_MULTI_VIS_RESOLVE_FS), rdesc);
    ns.cluster_buf  = gfx::buffer(gfx::BUFFER_COMPUTE_READ | gfx::BUFFER_STORAGE, bytes_of(pool.clusters));
    ns.vert_buf     = gfx::buffer(gfx::BUFFER_VERTEX | gfx::BUFFER_COMPUTE_READ, bytes_of(pool.verts));
    // Compact vec4-aligned vertex table (3 vec4s/vert: pos, norm, uv) for SW micro-rasterizer & VisBuffer resolve!
    var cv: float4[>..] = [];
    cv.resize(pool.verts.len * 3, float4 { 0.0, 0.0, 0.0, 0.0 });
    for vi in pool.verts.len {
        let v = pool.verts[vi];
        cv[vi * 3 + 0] = float4 { v.pos.x, v.pos.y, v.pos.z, 1.0 };
        cv[vi * 3 + 1] = float4 { v.normal.x, v.normal.y, v.normal.z, 0.0 };
        cv[vi * 3 + 2] = float4 { v.uv.x, v.uv.y, 0.0, 0.0 };
    }
    ns.compact_vert_buf = gfx::buffer(gfx::BUFFER_COMPUTE_READ | gfx::BUFFER_STORAGE, bytes_of(cv));
    ns.idx_buf      = gfx::buffer(gfx::BUFFER_INDEX | gfx::BUFFER_COMPUTE_READ | gfx::BUFFER_STORAGE, bytes_of(pool.indices));
    ns.inst_buf     = gfx::buffer(gfx::BUFFER_COMPUTE_READ | gfx::BUFFER_STORAGE, bytes_of(insts));
    ns.work_buf     = gfx::buffer(gfx::BUFFER_COMPUTE_READ | gfx::BUFFER_STORAGE, bytes_of(work));
    var z_hw: u32[>..] = []; z_hw.resize(nw * 5, 0);
    ns.hw_cmd_buf   = gfx::buffer(gfx::BUFFER_INDIRECT | gfx::BUFFER_COMPUTE_WRITE, bytes_of(z_hw));
    var z_sw: u32[>..] = []; z_sw.resize(16392, 0);
    ns.sw_queue_buf = gfx::buffer(gfx::BUFFER_COMPUTE_READ | gfx::BUFFER_COMPUTE_WRITE, bytes_of(z_sw));
    let z_dp: u32[4] = [0, 1, 1, 0];
    ns.sw_disp_buf  = gfx::buffer(gfx::BUFFER_INDIRECT | gfx::BUFFER_COMPUTE_WRITE, bytes_of(z_dp));
    var z_oc: u32[>..] = []; z_oc.resize(max(64, nw), 0);
    ns.occ_buf      = gfx::buffer(gfx::BUFFER_COMPUTE_READ | gfx::BUFFER_COMPUTE_WRITE, bytes_of(z_oc));
    ns.near_samp    = gfx::sampler(gfx::NEAREST, gfx::CLAMP);
    ns.ready = ns.cull_cp.id != 0 && ns.gbuf_pipe.id != 0 && ns.sw_rast_cp.id != 0 && ns.vis_resolve_pipe.id != 0;
    return ns.ready;
}

fn nanite_scene_cull_pass(ns: NaniteScenePipe&, pass_mode: i32,
                          view_proj: gfx::mat4, hiz_vp: gfx::mat4, hiz_tex: gfx::Texture,
                          hiz_w: i64, hiz_h: i64, eye: float3, fov_rad: f32, screen_h: f32,
                          px_err_thresh: f32 = 1.0, use_hiz: bool = true, sw_px_thresh: f32 = 24.0) {
    if !ns.ready || ns.work_count <= 0 { return; }
    if pass_mode == 0 {
        let z4: u32[4] = [0, 0, 0, 0];
        let _ = gfx::update_buffer(ns.sw_queue_buf, 0, bytes_of(z4));
        let _ = gfx::update_buffer(ns.sw_queue_buf, 16385 * 4, bytes_of(z4));
        let zd: u32[3] = [0, 1, 1];
        let _ = gfx::update_buffer(ns.sw_disp_buf, 0, bytes_of(zd));
    }
    let frust = culling::extract_frustum(view_proj.c0, view_proj.c1, view_proj.c2, view_proj.c3);
    var pl6: float4[6] = [float4 { 0.0, 0.0, 0.0, 0.0 }; 6];
    for i in 6 {
        let p = frust.planes[i];
        pl6[i] = float4 { p.n.x, p.n.y, p.n.z, p.d };
    }
    let proj_sc = (0.5 * screen_h) / max(0.05, tan(fov_rad * 0.5));
    let rw: gfx::Buffer[4] = [ns.hw_cmd_buf, ns.sw_queue_buf, ns.sw_disp_buf, ns.occ_buf];
    if gfx::begin_compute(rw) {
        gfx::bind(ns.cull_cp);
        gfx::bind_texture(gfx::COMPUTE, 0, hiz_tex, ns.near_samp);
        gfx::bind_storage_buffer(gfx::COMPUTE, 0, ns.cluster_buf);
        gfx::bind_storage_buffer(gfx::COMPUTE, 1, ns.inst_buf);
        gfx::bind_storage_buffer(gfx::COMPUTE, 2, ns.work_buf);
        gfx::uniforms(gfx::COMPUTE, 0, NaniteMultiCullUBO {
            view_proj: view_proj,
            hiz_vp:    hiz_vp,
            planes:    pl6,
            eye_proj:  float4 { eye.x, eye.y, eye.z, proj_sc },
            params:    float4 { ns.work_count, px_err_thresh, sw_px_thresh, if use_hiz { 1.0 } else { 0.0 } },
            pass_info: float4 { pass_mode, hiz_w, hiz_h, ns.work_count },
        });
        gfx::dispatch((ns.work_count + 63) / 64, 1, 1);
        gfx::end_compute();
    }
}

// Clear Visibility Buffer and dispatch SW Micro-Triangle Compute Rasterizer via `gfx::dispatch_indirect`!
fn nanite_scene_sw_rasterize(ns: NaniteScenePipe&, view_proj: gfx::mat4, w: i64, h: i64, clear_vis: bool = true) {
    if !ns.ready || ns.work_count <= 0 { return; }
    nanite_scene_ensure_vis(ns, w, h);
    let rw_vis: gfx::Buffer[1] = [ns.vis_buf];
    if clear_vis {
        if gfx::begin_compute(rw_vis[..]) {
            gfx::bind(ns.clear_cp);
            gfx::uniforms(gfx::COMPUTE, 0, Vec4UBO { info: float4 { ns.vis_w * ns.vis_h, 0.0, 0.0, 0.0 } });
            gfx::dispatch((ns.vis_w * ns.vis_h + 63) / 64, 1, 1);
            gfx::end_compute();
        }
    }
    if gfx::begin_compute(rw_vis[..]) {
        gfx::bind(ns.sw_rast_cp);
        gfx::bind_storage_buffer(gfx::COMPUTE, 0, ns.cluster_buf);
        gfx::bind_storage_buffer(gfx::COMPUTE, 1, ns.inst_buf);
        gfx::bind_storage_buffer(gfx::COMPUTE, 2, ns.work_buf);
        gfx::bind_storage_buffer(gfx::COMPUTE, 3, ns.sw_queue_buf);
        gfx::bind_storage_buffer(gfx::COMPUTE, 4, ns.compact_vert_buf);
        gfx::bind_storage_buffer(gfx::COMPUTE, 5, ns.idx_buf);
        gfx::uniforms(gfx::COMPUTE, 0, NaniteSwRastUBO {
            view_proj: view_proj,
            screen_info: float4 { ns.vis_w, ns.vis_h, 16383.0, 0.0 },
        });
        gfx::dispatch_indirect(ns.sw_disp_buf, 0);
        gfx::end_compute();
    }
}

// Resolve SW Micro-Triangle Visibility Buffer into the ACTIVE 4-Target MRT G-Buffer + Depth!
fn nanite_scene_resolve_vis_into_active_gbuf(ns: const NaniteScenePipe&, mat_buf: gfx::Buffer,
                                             view_proj: gfx::mat4, prev_vp: gfx::mat4,
                                             sun_dir: float3, eye: float3, dbg_mode: f32 = 0.0) {
    if !ns.ready || ns.vis_buf.id == 0 || ns.work_count <= 0 { return; }
    gfx::bind(ns.vis_resolve_pipe);
    gfx::bind_storage_buffer(gfx::FRAGMENT, 0, ns.vis_buf);
    gfx::bind_storage_buffer(gfx::FRAGMENT, 1, ns.cluster_buf);
    gfx::bind_storage_buffer(gfx::FRAGMENT, 2, ns.inst_buf);
    gfx::bind_storage_buffer(gfx::FRAGMENT, 3, ns.work_buf);
    gfx::bind_storage_buffer(gfx::FRAGMENT, 4, ns.compact_vert_buf);
    gfx::bind_storage_buffer(gfx::FRAGMENT, 5, ns.idx_buf);
    gfx::bind_storage_buffer(gfx::FRAGMENT, 6, mat_buf);
    gfx::uniforms(gfx::FRAGMENT, 0, NaniteVisResolveUBO {
        view_proj: view_proj,
        prev_view_proj: prev_vp,
        sun_dir_dbg: float4 { sun_dir.x, sun_dir.y, sun_dir.z, dbg_mode },
        eye_pos: float4 { eye.x, eye.y, eye.z, 0.0 },
        screen_info: float4 { ns.vis_w, ns.vis_h, ns.work_count, 0.0 },
    });
    gfx::draw(3);
}

// Draw surviving Multi-Instance Nanite clusters directly into the ACTIVE 4-Target MRT G-Buffer render pass!
fn nanite_scene_draw_into_active_gbuf(ns: const NaniteScenePipe&, mat_buf: gfx::Buffer,
                                      view_proj: gfx::mat4, prev_vp: gfx::mat4,
                                      sun_dir: float3, eye: float3, dbg_mode: f32 = 0.0) {
    if !ns.ready || ns.work_count <= 0 { return; }
    gfx::bind(ns.gbuf_pipe);
    gfx::bind_vertex_buffer(0, ns.vert_buf, 0);
    gfx::bind_index_buffer(ns.idx_buf, 4);
    gfx::bind_storage_buffer(gfx::VERTEX, 0, ns.inst_buf);
    gfx::bind_storage_buffer(gfx::VERTEX, 1, ns.work_buf);
    gfx::bind_storage_buffer(gfx::FRAGMENT, 0, mat_buf);
    gfx::uniforms(gfx::VERTEX, 0, NaniteGbufUBO {
        view_proj: view_proj,
        prev_view_proj: prev_vp,
        sun_dir_dbg: float4 { sun_dir.x, sun_dir.y, sun_dir.z, dbg_mode },
        eye_pos: float4 { eye.x, eye.y, eye.z, 0.0 },
    });
    gfx::uniforms(gfx::FRAGMENT, 0, NaniteGbufFragUBO {
        sun_dir_dbg: float4 { sun_dir.x, sun_dir.y, sun_dir.z, dbg_mode },
        eye_pos: float4 { eye.x, eye.y, eye.z, 0.0 },
    });
    gfx::draw_indexed_indirect(ns.hw_cmd_buf, 0, ns.work_count);
}

fn decode_u32_le(raw: const u8[:], off: i64) -> u32 {
    if off < 0 || off + 4 > raw.len { return 0; }
    let b0: u32 = raw[off + 0];
    let b1: u32 = raw[off + 1];
    let b2: u32 = raw[off + 2];
    let b3: u32 = raw[off + 3];
    return b0 | (b1 << 8) | (b2 << 16) | (b3 << 24);
}

fn nanite_scene_read_stats(ns: NaniteScenePipe&) {
    if !ns.ready { return; }
    var raw0: u8[4] = [0; 4];
    let _ = gfx::read_buffer(ns.sw_queue_buf, 0, raw0[..]);
    ns.last_sw_cnt = decode_u32_le(raw0[..], 0);
    var raw: u8[16] = [0; 16];
    let _ = gfx::read_buffer(ns.sw_queue_buf, 16385 * 4, raw[..]);
    ns.last_hw_cnt  = decode_u32_le(raw[..], 0);
    ns.last_dag_sel = decode_u32_le(raw[..], 4);
    ns.last_occ_cnt = decode_u32_le(raw[..], 8);
    ns.last_p2_rec  = decode_u32_le(raw[..], 12);
}

fn nanite_scene_live_handles(ns: const NaniteScenePipe&) -> i64 {
    var n: i64 = 0;
    if ns.cull_cp.id != 0 { n += 1; }          if ns.clear_cp.id != 0 { n += 1; }
    if ns.sw_rast_cp.id != 0 { n += 1; }       if ns.gbuf_pipe.id != 0 { n += 1; }
    if ns.vis_resolve_pipe.id != 0 { n += 1; } if ns.cluster_buf.id != 0 { n += 1; }
    if ns.vert_buf.id != 0 { n += 1; }         if ns.compact_vert_buf.id != 0 { n += 1; }
    if ns.idx_buf.id != 0 { n += 1; }          if ns.inst_buf.id != 0 { n += 1; }
    if ns.work_buf.id != 0 { n += 1; }         if ns.hw_cmd_buf.id != 0 { n += 1; }
    if ns.sw_queue_buf.id != 0 { n += 1; }     if ns.sw_disp_buf.id != 0 { n += 1; }
    if ns.occ_buf.id != 0 { n += 1; }          if ns.vis_buf.id != 0 { n += 1; }
    if ns.near_samp.id != 0 { n += 1; }
    return n;
}

fn nanite_scene_shutdown(ns: NaniteScenePipe&) {
    if ns.cull_cp.id != 0 { gfx::release(ns.cull_cp); ns.cull_cp = gfx::ComputePipeline { 0 }; }
    if ns.clear_cp.id != 0 { gfx::release(ns.clear_cp); ns.clear_cp = gfx::ComputePipeline { 0 }; }
    if ns.sw_rast_cp.id != 0 { gfx::release(ns.sw_rast_cp); ns.sw_rast_cp = gfx::ComputePipeline { 0 }; }
    if ns.gbuf_pipe.id != 0 { gfx::release(ns.gbuf_pipe); ns.gbuf_pipe = gfx::Pipeline { 0 }; }
    if ns.vis_resolve_pipe.id != 0 { gfx::release(ns.vis_resolve_pipe); ns.vis_resolve_pipe = gfx::Pipeline { 0 }; }
    if ns.cluster_buf.id != 0 { gfx::release(ns.cluster_buf); ns.cluster_buf = gfx::Buffer { 0 }; }
    if ns.vert_buf.id != 0 { gfx::release(ns.vert_buf); ns.vert_buf = gfx::Buffer { 0 }; }
    if ns.compact_vert_buf.id != 0 { gfx::release(ns.compact_vert_buf); ns.compact_vert_buf = gfx::Buffer { 0 }; }
    if ns.idx_buf.id != 0 { gfx::release(ns.idx_buf); ns.idx_buf = gfx::Buffer { 0 }; }
    if ns.inst_buf.id != 0 { gfx::release(ns.inst_buf); ns.inst_buf = gfx::Buffer { 0 }; }
    if ns.work_buf.id != 0 { gfx::release(ns.work_buf); ns.work_buf = gfx::Buffer { 0 }; }
    if ns.hw_cmd_buf.id != 0 { gfx::release(ns.hw_cmd_buf); ns.hw_cmd_buf = gfx::Buffer { 0 }; }
    if ns.sw_queue_buf.id != 0 { gfx::release(ns.sw_queue_buf); ns.sw_queue_buf = gfx::Buffer { 0 }; }
    if ns.sw_disp_buf.id != 0 { gfx::release(ns.sw_disp_buf); ns.sw_disp_buf = gfx::Buffer { 0 }; }
    if ns.occ_buf.id != 0 { gfx::release(ns.occ_buf); ns.occ_buf = gfx::Buffer { 0 }; }
    if ns.vis_buf.id != 0 { gfx::release(ns.vis_buf); ns.vis_buf = gfx::Buffer { 0 }; }
    if ns.near_samp.id != 0 { gfx::release(ns.near_samp); ns.near_samp = gfx::Sampler { 0 }; }
    ns.vis_w = 0; ns.vis_h = 0; ns.work_count = 0;
    ns.ready = false;
}

// --- 7. LumenMultiPipe: 2-Tier Cascaded Global SDF + Screen-Space First Hybrid + Local Light Radiance Cache ---

struct LumenMultiBuildUBO {
    vol_origin_vs: float4,
    sun_dir_cnt:   float4,
    sun_col_amb:   float4,
    bounce_cfg:    float4,
}

struct LumenHybridTraceUBO {
    view_proj:     gfx::mat4,
    cam_fwd:       float4,
    cam_right:     float4,
    cam_up:        float4,
    eye_near:      float4,
    vol_origin_vs: float4,
    far_origin_vs: float4,
    screen_far:    float4,
}

struct LumenMultiPipe {
    build_cp:   gfx::ComputePipeline = gfx::ComputePipeline { 0 },
    trace_cp:   gfx::ComputePipeline = gfx::ComputePipeline { 0 },
    prim_buf:   gfx::Buffer          = gfx::Buffer { 0 },
    dummy_lbuf: gfx::Buffer          = gfx::Buffer { 0 },
    sdf_atlas:  gfx::Texture         = gfx::Texture { 0 },
    rad_a:      gfx::Texture         = gfx::Texture { 0 },
    rad_b:      gfx::Texture         = gfx::Texture { 0 },
    sdf_far:    gfx::Texture         = gfx::Texture { 0 },
    rad_far_a:  gfx::Texture         = gfx::Texture { 0 },
    rad_far_b:  gfx::Texture         = gfx::Texture { 0 },
    gi_tex:     gfx::Texture         = gfx::Texture { 0 },
    refl_tex:   gfx::Texture         = gfx::Texture { 0 },
    lin_samp:   gfx::Sampler         = gfx::Sampler { 0 },
    near_samp:  gfx::Sampler         = gfx::Sampler { 0 },
    out_w:      i64                  = 0,
    out_h:      i64                  = 0,
    bounce_idx: i64                  = 0,
    flip:       bool                 = false,
    ready:      bool                 = false,
}

fn lumen_multi_init(lm: LumenMultiPipe&, out_w: i64, out_h: i64) {
    lm.out_w = max(64, out_w);
    lm.out_h = max(64, out_h);
    lm.build_cp = gfx::compute_pipeline(embed_shader("comp", shaders_lumen::LUMEN_BUILD_MULTI_CS));
    lm.trace_cp = gfx::compute_pipeline(embed_shader("comp", shaders_lumen::LUMEN_HYBRID_TRACE_CS));
    var z_prims: sdf_scene::SdfPrim[>..] = [];
    z_prims.resize(sdf_scene::SDF_MAX_PRIMS, sdf_scene::SdfPrim { .. });
    lm.prim_buf  = gfx::buffer(gfx::BUFFER_COMPUTE_READ, bytes_of(z_prims));
    let z_l: float4[6] = [float4 { 0.0, 0.0, 0.0, 0.0 }; 6];
    lm.dummy_lbuf = gfx::buffer(gfx::BUFFER_COMPUTE_READ, bytes_of(z_l));
    lm.sdf_atlas = gfx::texture2d(sdf_scene::SDF_ATLAS_W, sdf_scene::SDF_ATLAS_H, gfx::R16F, gfx::SAMPLED | gfx::COMPUTE_WRITE);
    lm.rad_a     = gfx::texture2d(sdf_scene::SDF_ATLAS_W, sdf_scene::SDF_ATLAS_H, gfx::RGBA16F, gfx::SAMPLED | gfx::COMPUTE_WRITE);
    lm.rad_b     = gfx::texture2d(sdf_scene::SDF_ATLAS_W, sdf_scene::SDF_ATLAS_H, gfx::RGBA16F, gfx::SAMPLED | gfx::COMPUTE_WRITE);
    lm.sdf_far   = gfx::texture2d(sdf_scene::SDF_ATLAS_W, sdf_scene::SDF_ATLAS_H, gfx::R16F, gfx::SAMPLED | gfx::COMPUTE_WRITE);
    lm.rad_far_a = gfx::texture2d(sdf_scene::SDF_ATLAS_W, sdf_scene::SDF_ATLAS_H, gfx::RGBA16F, gfx::SAMPLED | gfx::COMPUTE_WRITE);
    lm.rad_far_b = gfx::texture2d(sdf_scene::SDF_ATLAS_W, sdf_scene::SDF_ATLAS_H, gfx::RGBA16F, gfx::SAMPLED | gfx::COMPUTE_WRITE);
    lm.gi_tex    = gfx::texture2d(lm.out_w, lm.out_h, gfx::RGBA16F, gfx::SAMPLED | gfx::COMPUTE_WRITE);
    lm.refl_tex  = gfx::texture2d(lm.out_w, lm.out_h, gfx::RGBA16F, gfx::SAMPLED | gfx::COMPUTE_WRITE);
    lm.lin_samp  = gfx::sampler(gfx::LINEAR, gfx::CLAMP);
    lm.near_samp = gfx::sampler(gfx::NEAREST, gfx::CLAMP);
    lm.bounce_idx = 0;
    lm.flip = false;
    lm.ready = lm.build_cp.id != 0 && lm.trace_cp.id != 0;
}

fn lumen_multi_ensure_size(lm: LumenMultiPipe&, out_w: i64, out_h: i64) {
    let w = max(64, out_w);
    let h = max(64, out_h);
    if !lm.ready { lumen_multi_init(lm, w, h); return; }
    if lm.out_w == w && lm.out_h == h { return; }
    if lm.gi_tex.id != 0 { gfx::release(lm.gi_tex); }
    if lm.refl_tex.id != 0 { gfx::release(lm.refl_tex); }
    lm.out_w = w;
    lm.out_h = h;
    lm.gi_tex   = gfx::texture2d(w, h, gfx::RGBA16F, gfx::SAMPLED | gfx::COMPUTE_WRITE);
    lm.refl_tex = gfx::texture2d(w, h, gfx::RGBA16F, gfx::SAMPLED | gfx::COMPUTE_WRITE);
}

fn lumen_multi_update_and_trace_prims(lm: LumenMultiPipe&, prims: const sdf_scene::SdfPrim[:],
                                      sdf_origin: float3, sdf_voxel_size: f32,
                                      sun_dir: float3, depth_tex: gfx::Texture, norm_rough_tex: gfx::Texture,
                                      eye: float3, fwd: float3, right: float3, up: float3,
                                      tan_hf: f32, aspect: f32, near_z: f32, far_z: f32,
                                      time_sec: f32, gi_boost: f32 = 1.6,
                                      view_proj: gfx::mat4 = gfx::mat4_identity,
                                      prev_hdr_tex: gfx::Texture = gfx::Texture { 0 },
                                      light_buf: gfx::Buffer = gfx::Buffer { 0 },
                                      light_count: i64 = 0) {
    if !lm.ready { return; }
    let pcnt = min(prims.len, sdf_scene::SDF_MAX_PRIMS);
    if pcnt > 0 { let _ = gfx::update_buffer(lm.prim_buf, 0, bytes_of(prims[..pcnt])); }

    let prev_rad     = if lm.flip { lm.rad_b } else { lm.rad_a };
    let curr_rad     = if lm.flip { lm.rad_a } else { lm.rad_b };
    let prev_rad_far = if lm.flip { lm.rad_far_b } else { lm.rad_far_a };
    let curr_rad_far = if lm.flip { lm.rad_far_a } else { lm.rad_far_b };
    let bounce_gain: f32 = if lm.bounce_idx == 0 { 0.0 } else { 0.42 };
    let hist_blend: f32  = if lm.bounce_idx == 0 { 0.0 } else { 0.65 };
    let lbuf = if light_buf.id != 0 { light_buf } else { lm.dummy_lbuf };
    let lcnt = if light_buf.id != 0 { min(light_count, 32) } else { 0 };

    // Compute Far Clipmap origin & voxel size (strictly nested >= 2x Near!)
    let far_vs = max(1.6, sdf_voxel_size * 2.5);
    let far_org = float3 {
        floor((eye.x - 32.0 * far_vs) / far_vs) * far_vs,
        floor((eye.y - 16.0 * far_vs) / far_vs) * far_vs,
        floor((eye.z - 32.0 * far_vs) / far_vs) * far_vs,
    };

    gfx::push_debug_group("Lumen_2Tier_Cascaded_SDF");
    let no_bufs: gfx::Buffer[>..] = [];
    // Tier 0 (Near Fine Clipmap)
    let w_near: gfx::Texture[2] = [lm.sdf_atlas, curr_rad];
    if gfx::begin_compute(no_bufs, w_near) {
        gfx::bind(lm.build_cp);
        gfx::bind_texture(gfx::COMPUTE, 0, prev_rad, lm.lin_samp);
        gfx::bind_storage_buffer(gfx::COMPUTE, 0, lm.prim_buf);
        gfx::bind_storage_buffer(gfx::COMPUTE, 1, lbuf);
        gfx::uniforms(gfx::COMPUTE, 0, LumenMultiBuildUBO {
            vol_origin_vs: float4 { sdf_origin.x, sdf_origin.y, sdf_origin.z, sdf_voxel_size },
            sun_dir_cnt:   float4 { sun_dir.x, sun_dir.y, sun_dir.z, pcnt },
            sun_col_amb:   float4 { 2.8, 2.6, 2.3, 0.08 },
            bounce_cfg:    float4 { bounce_gain, hist_blend, lcnt, 0.0 },
        });
        gfx::dispatch((sdf_scene::SDF_ATLAS_W + 7) / 8, (sdf_scene::SDF_ATLAS_H + 7) / 8, 1);
        gfx::end_compute();
    }
    // Tier 1 (Far World Clipmap)
    let w_far: gfx::Texture[2] = [lm.sdf_far, curr_rad_far];
    if gfx::begin_compute(no_bufs, w_far) {
        gfx::bind(lm.build_cp);
        gfx::bind_texture(gfx::COMPUTE, 0, prev_rad_far, lm.lin_samp);
        gfx::bind_storage_buffer(gfx::COMPUTE, 0, lm.prim_buf);
        gfx::bind_storage_buffer(gfx::COMPUTE, 1, lbuf);
        gfx::uniforms(gfx::COMPUTE, 0, LumenMultiBuildUBO {
            vol_origin_vs: float4 { far_org.x, far_org.y, far_org.z, far_vs },
            sun_dir_cnt:   float4 { sun_dir.x, sun_dir.y, sun_dir.z, pcnt },
            sun_col_amb:   float4 { 2.8, 2.6, 2.3, 0.08 },
            bounce_cfg:    float4 { bounce_gain, hist_blend, lcnt, 0.0 },
        });
        gfx::dispatch((sdf_scene::SDF_ATLAS_W + 7) / 8, (sdf_scene::SDF_ATLAS_H + 7) / 8, 1);
        gfx::end_compute();
    }

    let phdr = if prev_hdr_tex.id != 0 { prev_hdr_tex } else { curr_rad };
    let out_texs: gfx::Texture[2] = [lm.gi_tex, lm.refl_tex];
    if gfx::begin_compute(no_bufs, out_texs) {
        gfx::bind(lm.trace_cp);
        gfx::bind_texture(gfx::COMPUTE, 0, depth_tex, lm.near_samp);
        gfx::bind_texture(gfx::COMPUTE, 1, norm_rough_tex, lm.near_samp);
        gfx::bind_texture(gfx::COMPUTE, 2, lm.sdf_atlas, lm.lin_samp);
        gfx::bind_texture(gfx::COMPUTE, 3, curr_rad, lm.lin_samp);
        gfx::bind_texture(gfx::COMPUTE, 4, phdr, lm.lin_samp);
        gfx::bind_texture(gfx::COMPUTE, 5, lm.sdf_far, lm.lin_samp);
        gfx::bind_texture(gfx::COMPUTE, 6, curr_rad_far, lm.lin_samp);
        gfx::uniforms(gfx::COMPUTE, 0, LumenHybridTraceUBO {
            view_proj:     view_proj,
            cam_fwd:       float4 { fwd.x, fwd.y, fwd.z, tan_hf },
            cam_right:     float4 { right.x, right.y, right.z, aspect },
            cam_up:        float4 { up.x, up.y, up.z, time_sec },
            eye_near:      float4 { eye.x, eye.y, eye.z, near_z },
            vol_origin_vs: float4 { sdf_origin.x, sdf_origin.y, sdf_origin.z, sdf_voxel_size },
            far_origin_vs: float4 { far_org.x, far_org.y, far_org.z, far_vs },
            screen_far:    float4 { lm.out_w, lm.out_h, far_z, gi_boost },
        });
        gfx::dispatch((lm.out_w + 7) / 8, (lm.out_h + 7) / 8, 1);
        gfx::end_compute();
    }
    gfx::pop_debug_group();
    lm.flip = !lm.flip;
    lm.bounce_idx += 1;
}

fn lumen_multi_update_and_trace(lm: LumenMultiPipe&, scene: const sdf_scene::Scene&,
                                sun_dir: float3, depth_tex: gfx::Texture, norm_rough_tex: gfx::Texture,
                                eye: float3, fwd: float3, right: float3, up: float3,
                                tan_hf: f32, aspect: f32, near_z: f32, far_z: f32,
                                time_sec: f32, gi_boost: f32 = 1.6) {
    lumen_multi_update_and_trace_prims(lm, scene.prims[..], scene.origin, scene.voxel_size,
                                       sun_dir, depth_tex, norm_rough_tex, eye, fwd, right, up,
                                       tan_hf, aspect, near_z, far_z, time_sec, gi_boost);
}

fn lumen_multi_live_handles(lm: const LumenMultiPipe&) -> i64 {
    var n: i64 = 0;
    if lm.build_cp.id != 0 { n += 1; }   if lm.trace_cp.id != 0 { n += 1; }
    if lm.prim_buf.id != 0 { n += 1; }   if lm.dummy_lbuf.id != 0 { n += 1; }
    if lm.sdf_atlas.id != 0 { n += 1; }  if lm.rad_a.id != 0 { n += 1; }
    if lm.rad_b.id != 0 { n += 1; }      if lm.sdf_far.id != 0 { n += 1; }
    if lm.rad_far_a.id != 0 { n += 1; }  if lm.rad_far_b.id != 0 { n += 1; }
    if lm.gi_tex.id != 0 { n += 1; }     if lm.refl_tex.id != 0 { n += 1; }
    if lm.lin_samp.id != 0 { n += 1; }   if lm.near_samp.id != 0 { n += 1; }
    return n;
}

fn lumen_multi_shutdown(lm: LumenMultiPipe&) {
    if lm.build_cp.id != 0 { gfx::release(lm.build_cp); lm.build_cp = gfx::ComputePipeline { 0 }; }
    if lm.trace_cp.id != 0 { gfx::release(lm.trace_cp); lm.trace_cp = gfx::ComputePipeline { 0 }; }
    if lm.prim_buf.id != 0 { gfx::release(lm.prim_buf); lm.prim_buf = gfx::Buffer { 0 }; }
    if lm.dummy_lbuf.id != 0 { gfx::release(lm.dummy_lbuf); lm.dummy_lbuf = gfx::Buffer { 0 }; }
    if lm.sdf_atlas.id != 0 { gfx::release(lm.sdf_atlas); lm.sdf_atlas = gfx::Texture { 0 }; }
    if lm.rad_a.id != 0 { gfx::release(lm.rad_a); lm.rad_a = gfx::Texture { 0 }; }
    if lm.rad_b.id != 0 { gfx::release(lm.rad_b); lm.rad_b = gfx::Texture { 0 }; }
    if lm.sdf_far.id != 0 { gfx::release(lm.sdf_far); lm.sdf_far = gfx::Texture { 0 }; }
    if lm.rad_far_a.id != 0 { gfx::release(lm.rad_far_a); lm.rad_far_a = gfx::Texture { 0 }; }
    if lm.rad_far_b.id != 0 { gfx::release(lm.rad_far_b); lm.rad_far_b = gfx::Texture { 0 }; }
    if lm.gi_tex.id != 0 { gfx::release(lm.gi_tex); lm.gi_tex = gfx::Texture { 0 }; }
    if lm.refl_tex.id != 0 { gfx::release(lm.refl_tex); lm.refl_tex = gfx::Texture { 0 }; }
    if lm.lin_samp.id != 0 { gfx::release(lm.lin_samp); lm.lin_samp = gfx::Sampler { 0 }; }
    if lm.near_samp.id != 0 { gfx::release(lm.near_samp); lm.near_samp = gfx::Sampler { 0 }; }
    lm.ready = false;
}

// --- 8. VsmGpuPipe: End-to-End GPU Page-Marking + Sub-Frustum Tile Raster + 16-Tap Shadow Resolve ---

struct VsmMarkUBO {
    cam_fwd:    float4,
    cam_right:  float4,
    cam_up:     float4,
    eye_near:   float4,
    screen_far: float4,
}

struct VsmPageUBO {
    page_vp:   gfx::mat4,
    tile_crop: float4,
}

struct VsmBatchRef {
    vb:          gfx::Buffer = gfx::Buffer { 0 },
    ib:          gfx::Buffer = gfx::Buffer { 0 },
    index_count: i64         = 0,
    inst_start:  i64         = 0,
    inst_count:  i64         = 0,
}

struct VsmGpuPipe {
    mark_cp:        gfx::ComputePipeline = gfx::ComputePipeline { 0 },
    resolve_cp:     gfx::ComputePipeline = gfx::ComputePipeline { 0 },
    depth_pipe:     gfx::Pipeline        = gfx::Pipeline { 0 },
    light_vp_buf:   gfx::Buffer          = gfx::Buffer { 0 },
    req_bits_buf:   gfx::Buffer          = gfx::Buffer { 0 },
    page_table_buf: gfx::Buffer          = gfx::Buffer { 0 },
    pool_tex:       gfx::Texture         = gfx::Texture { 0 },
    shadow_tex:     gfx::Texture         = gfx::Texture { 0 },
    near_samp:      gfx::Sampler         = gfx::Sampler { 0 },
    pages:          vsm_pages::Pool      = vsm_pages::Pool { .. },
    out_w:          i64                  = 0,
    out_h:          i64                  = 0,
    last_req_cnt:   i64                  = 0,
    last_rendered:  i64                  = 0,
    ready:          bool                 = false,
}

fn vsm_gpu_ensure_size(vg: VsmGpuPipe&, w: i64, h: i64) {
    let tw = max(64, w);
    let th = max(64, h);
    if vg.shadow_tex.id != 0 && vg.out_w == tw && vg.out_h == th { return; }
    if vg.shadow_tex.id != 0 { gfx::release(vg.shadow_tex); vg.shadow_tex = gfx::Texture { 0 }; }
    vg.shadow_tex = gfx::texture2d(tw, th, gfx::RGBA8, gfx::SAMPLED | gfx::COMPUTE_WRITE);
    vg.out_w = tw;
    vg.out_h = th;
}

fn vsm_gpu_init(vg: VsmGpuPipe&) {
    vg.mark_cp    = gfx::compute_pipeline(embed_shader("comp", shaders_vsm::VSM_MARK_PAGES_CS));
    vg.resolve_cp = gfx::compute_pipeline(embed_shader("comp", shaders_vsm::VSM_RESOLVE_SHADOW_CS));
    var pdesc = gfx::PipelineDesc {
        cull: gfx::CULL_BACK, depth_test: true, depth_write: true,
        instance_location: 5, depth_bias: 1.2, depth_bias_slope: 2.0,
    };
    pdesc.formats[4] = gfx::VERTEX_UBYTE4_NORM;
    pdesc.formats[8] = gfx::VERTEX_UBYTE4_NORM;
    vg.depth_pipe = gfx::pipeline(embed_shader("vert", shaders_vsm::VSM_MESH_DEPTH_VS),
                                  embed_shader("frag", shaders_vsm::VSM_MESH_DEPTH_FS), pdesc);
    var z_vps: gfx::mat4[64] = [gfx::mat4_identity; 64];
    vg.light_vp_buf = gfx::buffer(gfx::BUFFER_COMPUTE_READ, bytes_of(z_vps));
    var z_bits: u32[512] = [0; 512];
    vg.req_bits_buf = gfx::buffer(gfx::BUFFER_COMPUTE_WRITE, bytes_of(z_bits));
    var z_pt: u32[>..] = []; z_pt.resize(17 * 256, 0);
    vg.page_table_buf = gfx::buffer(gfx::BUFFER_COMPUTE_READ, bytes_of(z_pt));
    vg.pool_tex     = gfx::depth_target(vsm_pages::VSM_ATLAS_PX, vsm_pages::VSM_ATLAS_PX);
    vg.near_samp    = gfx::sampler(gfx::NEAREST, gfx::CLAMP);
    vsm_pages::reset(vg.pages);
    vg.ready = vg.mark_cp.id != 0 && vg.resolve_cp.id != 0 && vg.depth_pipe.id != 0;
}

// End-to-End VSM: GPU Page-Marking -> Sub-Frustum Cropped Multi-Batch Tile Render -> GPU Page Table -> 16-Tap Shadow Mask!
fn vsm_gpu_mark_and_shade_batches(vg: VsmGpuPipe&, depth_tex: gfx::Texture, depth_w: i64, depth_h: i64,
                                  eye: float3, fwd: float3, right: float3, up: float3,
                                  tan_hf: f32, aspect: f32, near_z: f32, far_z: f32,
                                  light_vps: const gfx::mat4[:],
                                  batches: const VsmBatchRef[:], inst_vb: gfx::Buffer,
                                  time_sec: f32 = 0.0) -> i64, i64 {
    if !vg.ready || light_vps.len == 0 { return 0, 0; }
    vsm_gpu_ensure_size(vg, depth_w, depth_h);
    let lcnt = min(light_vps.len, 17);
    let _ = gfx::update_buffer(vg.light_vp_buf, 0, bytes_of(light_vps[..lcnt]));
    var z_bits: u32[512] = [0; 512];
    let _ = gfx::update_buffer(vg.req_bits_buf, 0, bytes_of(z_bits));

    gfx::push_debug_group("VSM_GPU_PageMark");
    let rw: gfx::Buffer[1] = [vg.req_bits_buf];
    let stride: i64 = 4;
    if gfx::begin_compute(rw) {
        gfx::bind(vg.mark_cp);
        gfx::bind_texture(gfx::COMPUTE, 0, depth_tex, vg.near_samp);
        gfx::bind_storage_buffer(gfx::COMPUTE, 0, vg.light_vp_buf);
        gfx::uniforms(gfx::COMPUTE, 0, VsmMarkUBO {
            cam_fwd:    float4 { fwd.x, fwd.y, fwd.z, tan_hf },
            cam_right:  float4 { right.x, right.y, right.z, aspect },
            cam_up:     float4 { up.x, up.y, up.z, lcnt },
            eye_near:   float4 { eye.x, eye.y, eye.z, near_z },
            screen_far: float4 { depth_w, depth_h, far_z, stride },
        });
        let gx = ((depth_w + stride - 1) / stride + 7) / 8;
        let gy = ((depth_h + stride - 1) / stride + 7) / 8;
        gfx::dispatch(max(1, gx), max(1, gy), 1);
        gfx::end_compute();
    }
    gfx::pop_debug_group();

    var raw_bits: u8[2048] = [0; 2048];
    let _ = gfx::read_buffer(vg.req_bits_buf, 0, raw_bits[..]);
    var req_words: u32[512] = [0; 512];
    for wi in 512 { req_words[wi] = decode_u32_le(raw_bits[..], wi * 4); }
    vsm_pages::begin_frame(vg.pages);
    var jobs: vsm_pages::VsmRenderJob[>..] = [];
    let dirty_n = vsm_pages::process_gpu_request_bitset(vg.pages, req_words[..], jobs);
    let total_req = vg.pages.cache_hits + vg.pages.cache_miss;
    vg.last_req_cnt = total_req;
    vg.last_rendered = dirty_n;

    if dirty_n > 0 && inst_vb.id != 0 && batches.len > 0 {
        gfx::push_debug_group("VSM_DirtyPages_Cropped_Render");
        let pdesc = gfx::PassDesc { depth: vg.pool_tex, clear_color: false, clear_depth: vg.pages.frame_idx == 1 };
        if gfx::begin_pass(pdesc) {
            gfx::bind(vg.depth_pipe);
            gfx::bind_vertex_buffer(1, inst_vb, 0);
            // Render ALL shadow-casting batches into exact sub-frustum cropped 128x128 tiles!
            let render_n = min(dirty_n, 256);
            for ji in render_n {
                let jb = jobs[ji];
                let pid = jb.phys_page as i64;
                let tx = vsm_pages::phys_tile_x(pid);
                let ty = vsm_pages::phys_tile_y(pid);
                gfx::viewport(tx, ty, 128.0, 128.0);
                gfx::scissor(tx, ty, 128, 128);
                gfx::uniforms(gfx::VERTEX, 0, VsmPageUBO {
                    page_vp:   light_vps[jb.light_id],
                    tile_crop: vsm_pages::page_crop_ndc(jb.vx, jb.vy),
                });
                for bi in batches.len {
                    let b = batches[bi];
                    if b.vb.id == 0 || b.ib.id == 0 || b.index_count <= 0 || b.inst_count <= 0 { continue; }
                    gfx::bind_vertex_buffer(0, b.vb, 0);
                    gfx::bind_index_buffer(b.ib, 4);
                    gfx::draw_indexed(b.index_count, b.inst_count, 0, 0, b.inst_start);
                }
            }
            gfx::end_pass();
        }
        gfx::pop_debug_group();
    }

    // Upload GPU Page Table + Resolve 16-Tap Vogel PCF Multi-Light VSM Shadow Mask!
    var pt_cpu: u32[>..] = [];
    pt_cpu.resize(17 * 256, 0);
    let _ = vsm_pages::build_gpu_page_table(vg.pages, lcnt, pt_cpu[..]);
    let _ = gfx::update_buffer(vg.page_table_buf, 0, bytes_of(pt_cpu));

    gfx::push_debug_group("VSM_Resolve_16Tap_PCF");
    let no_bufs: gfx::Buffer[>..] = [];
    let out_sh: gfx::Texture[1] = [vg.shadow_tex];
    if gfx::begin_compute(no_bufs, out_sh) {
        gfx::bind(vg.resolve_cp);
        gfx::bind_texture(gfx::COMPUTE, 0, depth_tex, vg.near_samp);
        gfx::bind_texture(gfx::COMPUTE, 1, vg.pool_tex, vg.near_samp);
        gfx::bind_storage_buffer(gfx::COMPUTE, 0, vg.light_vp_buf);
        gfx::bind_storage_buffer(gfx::COMPUTE, 1, vg.page_table_buf);
        gfx::uniforms(gfx::COMPUTE, 0, VsmMarkUBO {
            cam_fwd:    float4 { fwd.x, fwd.y, fwd.z, tan_hf },
            cam_right:  float4 { right.x, right.y, right.z, aspect },
            cam_up:     float4 { up.x, up.y, up.z, lcnt },
            eye_near:   float4 { eye.x, eye.y, eye.z, near_z },
            screen_far: float4 { depth_w, depth_h, far_z, time_sec },
        });
        gfx::dispatch((depth_w + 7) / 8, (depth_h + 7) / 8, 1);
        gfx::end_compute();
    }
    gfx::pop_debug_group();
    return dirty_n, total_req;
}

fn vsm_gpu_mark_and_update(vg: VsmGpuPipe&, depth_tex: gfx::Texture, depth_w: i64, depth_h: i64,
                           eye: float3, fwd: float3, right: float3, up: float3,
                           tan_hf: f32, aspect: f32, near_z: f32, far_z: f32,
                           light_vps: const gfx::mat4[:],
                           mesh_vb: gfx::Buffer, mesh_ib: gfx::Buffer, inst_vb: gfx::Buffer,
                           index_count: i64, inst_count: i64) -> i64, i64 {
    var b1: VsmBatchRef[1] = [VsmBatchRef {
        vb: mesh_vb, ib: mesh_ib, index_count: index_count, inst_start: 0, inst_count: inst_count,
    }];
    return vsm_gpu_mark_and_shade_batches(vg, depth_tex, depth_w, depth_h, eye, fwd, right, up,
                                          tan_hf, aspect, near_z, far_z, light_vps, b1[..], inst_vb);
}

fn vsm_gpu_live_handles(vg: const VsmGpuPipe&) -> i64 {
    var n: i64 = 0;
    if vg.mark_cp.id != 0 { n += 1; }        if vg.resolve_cp.id != 0 { n += 1; }
    if vg.depth_pipe.id != 0 { n += 1; }     if vg.light_vp_buf.id != 0 { n += 1; }
    if vg.req_bits_buf.id != 0 { n += 1; }   if vg.page_table_buf.id != 0 { n += 1; }
    if vg.pool_tex.id != 0 { n += 1; }       if vg.shadow_tex.id != 0 { n += 1; }
    if vg.near_samp.id != 0 { n += 1; }
    return n;
}

fn vsm_gpu_shutdown(vg: VsmGpuPipe&) {
    if vg.mark_cp.id != 0 { gfx::release(vg.mark_cp); vg.mark_cp = gfx::ComputePipeline { 0 }; }
    if vg.resolve_cp.id != 0 { gfx::release(vg.resolve_cp); vg.resolve_cp = gfx::ComputePipeline { 0 }; }
    if vg.depth_pipe.id != 0 { gfx::release(vg.depth_pipe); vg.depth_pipe = gfx::Pipeline { 0 }; }
    if vg.light_vp_buf.id != 0 { gfx::release(vg.light_vp_buf); vg.light_vp_buf = gfx::Buffer { 0 }; }
    if vg.req_bits_buf.id != 0 { gfx::release(vg.req_bits_buf); vg.req_bits_buf = gfx::Buffer { 0 }; }
    if vg.page_table_buf.id != 0 { gfx::release(vg.page_table_buf); vg.page_table_buf = gfx::Buffer { 0 }; }
    if vg.pool_tex.id != 0 { gfx::release(vg.pool_tex); vg.pool_tex = gfx::Texture { 0 }; }
    if vg.shadow_tex.id != 0 { gfx::release(vg.shadow_tex); vg.shadow_tex = gfx::Texture { 0 }; }
    if vg.near_samp.id != 0 { gfx::release(vg.near_samp); vg.near_samp = gfx::Sampler { 0 }; }
    vg.out_w = 0; vg.out_h = 0;
    vg.ready = false;
}

// --- 9. NiagaraGpuPipe: 16k GPU Compute Particle Sim + Lumen SDF Collision + Indirect Draw ---

struct NiagaraSimUBO {
    origin_dt:     float4,
    params0:       float4,
    params1:       float4,
    vol_origin_vs: float4,
    col_start:     float4,
    col_end:       float4,
}

struct NiagaraDrawUBO {
    view_proj: gfx::mat4,
    cam_right: float4,
    cam_up:    float4,
}

struct NiagaraGpuPipe {
    sim_cp:       gfx::ComputePipeline = gfx::ComputePipeline { 0 },
    draw_pipe:    gfx::Pipeline        = gfx::Pipeline { 0 },
    part_buf:     gfx::Buffer          = gfx::Buffer { 0 },
    cmd_buf:      gfx::Buffer          = gfx::Buffer { 0 },
    alive_buf:    gfx::Buffer          = gfx::Buffer { 0 },
    lin_samp:     gfx::Sampler         = gfx::Sampler { 0 },
    count:        i64                  = 0,
    last_alive:   i64                  = 0,
    last_bounces: i64                  = 0,
    ready:        bool                 = false,
}

fn niagara_gpu_init(ng: NiagaraGpuPipe&, particle_count: i64 = 4096) {
    let n = clamp(particle_count, 64, shaders_niagara::MAX_GPU_PARTICLES);
    ng.count = n;
    ng.sim_cp = gfx::compute_pipeline(embed_shader("comp", shaders_niagara::NIAGARA_SIM_CS));
    let pdesc = gfx::PipelineDesc {
        cull: gfx::CULL_NONE, depth_test: true, depth_write: false, blend: gfx::BLEND_ADD,
    };
    ng.draw_pipe = gfx::pipeline(embed_shader("vert", shaders_niagara::NIAGARA_DRAW_VS),
                                 embed_shader("frag", shaders_niagara::NIAGARA_DRAW_FS), pdesc);
    var zp: float4[>..] = []; zp.resize(n * 3, float4 { 0.0, 0.0, 0.0, 0.0 });
    ng.part_buf  = gfx::buffer(gfx::BUFFER_COMPUTE_WRITE | gfx::BUFFER_STORAGE, bytes_of(zp));
    let zc: u32[6] = [0, 1, 0, 0, 0, 0];
    ng.cmd_buf   = gfx::buffer(gfx::BUFFER_INDIRECT | gfx::BUFFER_COMPUTE_WRITE, bytes_of(zc));
    var za: u32[>..] = []; za.resize(n, 0);
    ng.alive_buf = gfx::buffer(gfx::BUFFER_COMPUTE_WRITE | gfx::BUFFER_STORAGE, bytes_of(za));
    ng.lin_samp  = gfx::sampler(gfx::LINEAR, gfx::CLAMP);
    ng.ready = ng.sim_cp.id != 0 && ng.draw_pipe.id != 0;
}

fn niagara_gpu_step(ng: NiagaraGpuPipe&, desc: niagara_fx::EmitterDesc, dt: f32, time_sec: f32,
                    sdf_atlas: gfx::Texture, sdf_origin: float3, sdf_voxel_size: f32) {
    if !ng.ready { return; }
    let zc: u32[6] = [0, 1, 0, 0, 0, 0];
    let _ = gfx::update_buffer(ng.cmd_buf, 0, bytes_of(zc));
    let rw: gfx::Buffer[3] = [ng.part_buf, ng.cmd_buf, ng.alive_buf];
    gfx::push_debug_group("Niagara_GPU_SDF_Sim");
    if gfx::begin_compute(rw) {
        gfx::bind(ng.sim_cp);
        gfx::bind_texture(gfx::COMPUTE, 0, sdf_atlas, ng.lin_samp);
        gfx::uniforms(gfx::COMPUTE, 0, NiagaraSimUBO {
            origin_dt:     float4 { desc.origin.x, desc.origin.y, desc.origin.z, dt },
            params0:       float4 { ng.count, desc.gravity, desc.curl_strength, desc.drag },
            params1:       float4 { desc.bounce_rest, desc.ground_y, desc.init_speed, time_sec },
            vol_origin_vs: float4 { sdf_origin.x, sdf_origin.y, sdf_origin.z, sdf_voxel_size },
            col_start:     desc.colors.c0,
            col_end:       desc.colors.c2,
        });
        gfx::dispatch((ng.count + 63) / 64, 1, 1);
        gfx::end_compute();
    }
    gfx::pop_debug_group();
}

// Indirect draw inside an active HDR color+depth pass (zero CPU readback!)
fn niagara_gpu_draw_active(ng: const NiagaraGpuPipe&, view_proj: gfx::mat4,
                           cam_right: float3, cam_up: float3, size_start: f32 = 0.16, size_end: f32 = 0.04) {
    if !ng.ready { return; }
    gfx::bind(ng.draw_pipe);
    gfx::bind_storage_buffer(gfx::VERTEX, 0, ng.part_buf);
    gfx::bind_storage_buffer(gfx::VERTEX, 1, ng.alive_buf);
    gfx::uniforms(gfx::VERTEX, 0, NiagaraDrawUBO {
        view_proj: view_proj,
        cam_right: float4 { cam_right.x, cam_right.y, cam_right.z, size_start },
        cam_up:    float4 { cam_up.x, cam_up.y, cam_up.z, size_end },
    });
    gfx::draw_indirect(ng.cmd_buf, 0, 1);
}

fn niagara_gpu_read_stats(ng: NiagaraGpuPipe&) {
    if !ng.ready { return; }
    var raw: u8[24] = [0; 24];
    let _ = gfx::read_buffer(ng.cmd_buf, 0, raw[..]);
    ng.last_alive   = decode_u32_le(raw[..], 16);
    ng.last_bounces = decode_u32_le(raw[..], 20);
}

fn niagara_gpu_live_handles(ng: const NiagaraGpuPipe&) -> i64 {
    var n: i64 = 0;
    if ng.sim_cp.id != 0 { n += 1; }    if ng.draw_pipe.id != 0 { n += 1; }
    if ng.part_buf.id != 0 { n += 1; }  if ng.cmd_buf.id != 0 { n += 1; }
    if ng.alive_buf.id != 0 { n += 1; } if ng.lin_samp.id != 0 { n += 1; }
    return n;
}

fn niagara_gpu_shutdown(ng: NiagaraGpuPipe&) {
    if ng.sim_cp.id != 0 { gfx::release(ng.sim_cp); ng.sim_cp = gfx::ComputePipeline { 0 }; }
    if ng.draw_pipe.id != 0 { gfx::release(ng.draw_pipe); ng.draw_pipe = gfx::Pipeline { 0 }; }
    if ng.part_buf.id != 0 { gfx::release(ng.part_buf); ng.part_buf = gfx::Buffer { 0 }; }
    if ng.cmd_buf.id != 0 { gfx::release(ng.cmd_buf); ng.cmd_buf = gfx::Buffer { 0 }; }
    if ng.alive_buf.id != 0 { gfx::release(ng.alive_buf); ng.alive_buf = gfx::Buffer { 0 }; }
    if ng.lin_samp.id != 0 { gfx::release(ng.lin_samp); ng.lin_samp = gfx::Sampler { 0 }; }
    ng.ready = false;
}

// --- 10. DeformGpuPipe: GPU Compute 4-Bone Skinning + 16-Channel Morph Targets ---

struct DeformUBO {
    counts:  float4,
    weights: float4[4],
}

struct DeformGpuPipe {
    deform_cp:   gfx::ComputePipeline = gfx::ComputePipeline { 0 },
    src_vb:      gfx::Buffer          = gfx::Buffer { 0 },
    skin_jw_buf: gfx::Buffer          = gfx::Buffer { 0 },
    bone_buf:    gfx::Buffer          = gfx::Buffer { 0 },
    morph_buf:   gfx::Buffer          = gfx::Buffer { 0 },
    dst_vb:      gfx::Buffer          = gfx::Buffer { 0 },
    ib:          gfx::Buffer          = gfx::Buffer { 0 },
    vert_count:  i64                  = 0,
    index_count: i64                  = 0,
    morph_ch:    i64                  = 0,
    bone_count:  i64                  = 0,
    ready:       bool                 = false,
}

fn deform_gpu_init(dg: DeformGpuPipe&, base_mesh: const geometry::MeshData&,
                   ms: const morph_target::MorphSet&, bone_count: i64 = 4) -> bool {
    if base_mesh.verts.len == 0 || base_mesh.indices.len == 0 { return false; }
    let vcnt = base_mesh.verts.len;
    let mch = clamp(ms.channels.len, 1, shaders_deform::MAX_MORPH_CHANNELS);
    dg.vert_count = vcnt;
    dg.index_count = base_mesh.indices.len;
    dg.morph_ch = ms.channels.len;
    dg.bone_count = clamp(bone_count, 1, 64);

    dg.deform_cp = gfx::compute_pipeline(embed_shader("comp", shaders_deform::GPU_DEFORM_CS));
    dg.src_vb = gfx::buffer(gfx::BUFFER_COMPUTE_READ, bytes_of(base_mesh.verts));
    dg.dst_vb = gfx::buffer(gfx::BUFFER_VERTEX | gfx::BUFFER_COMPUTE_WRITE, bytes_of(base_mesh.verts));
    dg.ib     = gfx::index_buffer(bytes_of(base_mesh.indices));

    // Default rigid-root skin weights (bone 0 = 1.0, or height-blended between bone 0 and bone 1)
    var jw: float4[>..] = [];
    jw.resize(vcnt * 2, float4 { 0.0, 0.0, 0.0, 0.0 });
    for vi in vcnt {
        let h_blend = clamp(base_mesh.verts[vi].pos.y * 0.5 + 0.5, 0.0, 1.0);
        jw[vi * 2 + 0] = float4 { 0.0, 1.0, 0.0, 0.0 };
        jw[vi * 2 + 1] = float4 { 1.0 - h_blend, h_blend, 0.0, 0.0 };
    }
    dg.skin_jw_buf = gfx::buffer(gfx::BUFFER_COMPUTE_READ, bytes_of(jw));

    var id_bones: skeleton::Mat4[64] = [skeleton::mat4_identity(); 64];
    dg.bone_buf = gfx::buffer(gfx::BUFFER_COMPUTE_READ, bytes_of(id_bones));

    // Pack sparse MorphSet deltas into dense GPU channel buffer [ch * vcnt + vi] * 2 vec4s
    var md: float4[>..] = [];
    md.resize(mch * vcnt * 2, float4 { 0.0, 0.0, 0.0, 0.0 });
    for ci in min(ms.channels.len, shaders_deform::MAX_MORPH_CHANNELS) {
        let ch = ms.channels[ci];
        let end = min(ms.deltas.len, ch.delta_start + ch.delta_count);
        for di in ch.delta_start..end {
            let d = ms.deltas[di];
            let vi = d.vert_idx as i64;
            if vi >= 0 && vi < vcnt {
                let off = (ci * vcnt + vi) * 2;
                md[off + 0] = float4 { d.delta_pos.x, d.delta_pos.y, d.delta_pos.z, 0.0 };
                md[off + 1] = float4 { d.delta_normal.x, d.delta_normal.y, d.delta_normal.z, 0.0 };
            }
        }
    }
    dg.morph_buf = gfx::buffer(gfx::BUFFER_COMPUTE_READ, bytes_of(md));
    dg.ready = dg.deform_cp.id != 0 && dg.dst_vb.id != 0;
    return dg.ready;
}

fn deform_gpu_dispatch(dg: const DeformGpuPipe&, bones: const skeleton::Mat4[:],
                       morph_weights: const f32[:], use_skin: bool = true) {
    if !dg.ready { return; }
    if bones.len > 0 {
        let nb = min(bones.len, 64);
        let _ = gfx::update_buffer(dg.bone_buf, 0, bytes_of(bones[..nb]));
    }
    var w4: float4[4] = [float4 { 0.0, 0.0, 0.0, 0.0 }; 4];
    let nw = min(morph_weights.len, 16);
    for i in nw {
        let g = i / 4;
        let l = i % 4;
        if l == 0 { w4[g].x = morph_weights[i]; }
        else if l == 1 { w4[g].y = morph_weights[i]; }
        else if l == 2 { w4[g].z = morph_weights[i]; }
        else { w4[g].w = morph_weights[i]; }
    }
    let rw: gfx::Buffer[1] = [dg.dst_vb];
    gfx::push_debug_group("GPU_Skin_Morph_Deform");
    if gfx::begin_compute(rw) {
        gfx::bind(dg.deform_cp);
        gfx::bind_storage_buffer(gfx::COMPUTE, 0, dg.src_vb);
        gfx::bind_storage_buffer(gfx::COMPUTE, 1, dg.skin_jw_buf);
        gfx::bind_storage_buffer(gfx::COMPUTE, 2, dg.bone_buf);
        gfx::bind_storage_buffer(gfx::COMPUTE, 3, dg.morph_buf);
        gfx::uniforms(gfx::COMPUTE, 0, DeformUBO {
            counts: float4 { dg.vert_count, dg.morph_ch, if use_skin { 1.0 } else { 0.0 }, dg.bone_count },
            weights: w4,
        });
        gfx::dispatch((dg.vert_count + 63) / 64, 1, 1);
        gfx::end_compute();
    }
    gfx::pop_debug_group();
}

fn deform_gpu_live_handles(dg: const DeformGpuPipe&) -> i64 {
    var n: i64 = 0;
    if dg.deform_cp.id != 0 { n += 1; }   if dg.src_vb.id != 0 { n += 1; }
    if dg.skin_jw_buf.id != 0 { n += 1; } if dg.bone_buf.id != 0 { n += 1; }
    if dg.morph_buf.id != 0 { n += 1; }   if dg.dst_vb.id != 0 { n += 1; }
    if dg.ib.id != 0 { n += 1; }
    return n;
}

fn deform_gpu_shutdown(dg: DeformGpuPipe&) {
    if dg.deform_cp.id != 0 { gfx::release(dg.deform_cp); dg.deform_cp = gfx::ComputePipeline { 0 }; }
    if dg.src_vb.id != 0 { gfx::release(dg.src_vb); dg.src_vb = gfx::Buffer { 0 }; }
    if dg.skin_jw_buf.id != 0 { gfx::release(dg.skin_jw_buf); dg.skin_jw_buf = gfx::Buffer { 0 }; }
    if dg.bone_buf.id != 0 { gfx::release(dg.bone_buf); dg.bone_buf = gfx::Buffer { 0 }; }
    if dg.morph_buf.id != 0 { gfx::release(dg.morph_buf); dg.morph_buf = gfx::Buffer { 0 }; }
    if dg.dst_vb.id != 0 { gfx::release(dg.dst_vb); dg.dst_vb = gfx::Buffer { 0 }; }
    if dg.ib.id != 0 { gfx::release(dg.ib); dg.ib = gfx::Buffer { 0 }; }
    dg.ready = false;
}

// --- 11. Hardware-Compressed KTX2 (BC7 / ASTC_4x4 / RGBA8) Native GPU Uploader ---

// Upload a validated KTX2 container directly onto Metal/Vulkan/D3D12 using native hardware block compression
// when supported (`gfx::format_supported`), returning `(Texture, used_hardware_compressed)`.
fn upload_ktx2_gpu(bytes: const u8[:]) -> gfx::Texture, bool {
    let hdr = ktx2::parse_ktx2(bytes);
    if !hdr.valid || hdr.mip_count <= 0 { return gfx::Texture { 0 }, false; }
    let gpu_fmt: i32 = if hdr.format == ktx2::FMT_BC7 { gfx::BC7 }
                       else if hdr.format == ktx2::FMT_ASTC_4x4 { gfx::ASTC_4x4 }
                       else if hdr.format == ktx2::FMT_BC3 { gfx::BC3 }
                       else if hdr.format == ktx2::FMT_BC1 { gfx::BC1 }
                       else { gfx::RGBA8 };
    let is_bc = gpu_fmt != gfx::RGBA8;
    if is_bc && !gfx::format_supported(gpu_fmt, gfx::SAMPLED) {
        return gfx::Texture { 0 }, false;
    }
    let tex = gfx::texture(gfx::TextureDesc {
        kind: gfx::TEXTURE_2D, format: gpu_fmt, usage: gfx::SAMPLED,
        width: hdr.width, height: hdr.height, depth: 1, mips: hdr.mip_count, samples: 1,
    });
    if tex.id == 0 { return tex, false; }
    for m in hdr.mip_count {
        let ml = hdr.mips[m];
        let reg = gfx::Region { mip: m, layer: 0, x: 0, y: 0, z: 0, w: 0, h: 0, d: 0 };
        if !gfx::update_texture(tex, reg, bytes[ml.offset..(ml.offset + ml.byte_len)]) {
            gfx::release(tex);
            return gfx::Texture { 0 }, false;
        }
    }
    return tex, is_bc;
}

// --- 12. SvtGpuPipe: Closed-Loop Streaming Virtual Texturing (GPU Feedback -> Budgeted copy_texture -> Indirection Atlas) ---

struct SvtGpuPipe {
    feedback_cp:     gfx::ComputePipeline   = gfx::ComputePipeline { 0 },
    sample_cp:       gfx::ComputePipeline   = gfx::ComputePipeline { 0 },
    fb_buf:          gfx::Buffer            = gfx::Buffer { 0 },
    indirection_tex: gfx::Texture           = gfx::Texture { 0 },
    phys_atlas_tex:  gfx::Texture           = gfx::Texture { 0 },
    staging_tile:    gfx::Texture           = gfx::Texture { 0 },
    vis_out_tex:     gfx::Texture           = gfx::Texture { 0 },
    near_samp:       gfx::Sampler           = gfx::Sampler { 0 },
    lin_samp:        gfx::Sampler           = gfx::Sampler { 0 },
    cache:           virtual_tex::PageCache = virtual_tex::PageCache { .. },
    last_fb_cnt:     i64                    = 0,
    last_uploaded:   i64                    = 0,
    ready:           bool                   = false,
}

fn svt_gpu_init(sv: SvtGpuPipe&) {
    sv.feedback_cp = gfx::compute_pipeline(embed_shader("comp", shaders_svt::SVT_FEEDBACK_CS));
    sv.sample_cp   = gfx::compute_pipeline(embed_shader("comp", shaders_svt::SVT_SAMPLE_CS));
    var z_fb: u32[>..] = []; z_fb.resize(4096, 0);
    sv.fb_buf          = gfx::buffer(gfx::BUFFER_COMPUTE_WRITE, bytes_of(z_fb));
    sv.indirection_tex = gfx::texture2d(16, 16, gfx::RGBA8, gfx::SAMPLED);
    // 32x32 grid of 64x64 physical tiles = 2048x2048 physical atlas (with 2px border clamp!)
    sv.phys_atlas_tex  = gfx::texture2d(2048, 2048, gfx::RGBA8, gfx::SAMPLED);
    sv.staging_tile    = gfx::texture2d(64, 64, gfx::RGBA8, gfx::SAMPLED);
    sv.vis_out_tex     = gfx::texture2d(128, 128, gfx::RGBA8, gfx::SAMPLED | gfx::COMPUTE_WRITE);
    sv.near_samp       = gfx::sampler(gfx::NEAREST, gfx::CLAMP);
    sv.lin_samp        = gfx::sampler(gfx::LINEAR, gfx::CLAMP);
    virtual_tex::reset(sv.cache);
    sv.ready = sv.feedback_cp.id != 0 && sv.sample_cp.id != 0 && sv.phys_atlas_tex.id != 0;
}

// Run GPU SVT Feedback Pass -> Readback -> Budgeted `gfx::copy_texture` Tile Upload -> Indirection Update + Sample Verify!
fn svt_gpu_step(sv: SvtGpuPipe&, depth_tex: gfx::Texture, depth_w: i64, depth_h: i64,
                eye: float3, fwd: float3, right: float3, up: float3,
                tan_hf: f32, aspect: f32, near_z: f32, far_z: f32) -> i64, i64 {
    if !sv.ready { return 0, 0; }
    let z1: u32[1] = [0];
    let _ = gfx::update_buffer(sv.fb_buf, 0, bytes_of(z1));

    gfx::push_debug_group("SVT_GPU_Feedback_Stream");
    let rw: gfx::Buffer[1] = [sv.fb_buf];
    let stride: i64 = 8;
    if gfx::begin_compute(rw) {
        gfx::bind(sv.feedback_cp);
        gfx::bind_texture(gfx::COMPUTE, 0, depth_tex, sv.near_samp);
        gfx::uniforms(gfx::COMPUTE, 0, VsmMarkUBO {
            cam_fwd:    float4 { fwd.x, fwd.y, fwd.z, tan_hf },
            cam_right:  float4 { right.x, right.y, right.z, aspect },
            cam_up:     float4 { up.x, up.y, up.z, 16.0 },
            eye_near:   float4 { eye.x, eye.y, eye.z, near_z },
            screen_far: float4 { depth_w, depth_h, far_z, stride },
        });
        let gx = ((depth_w + stride - 1) / stride + 7) / 8;
        let gy = ((depth_h + stride - 1) / stride + 7) / 8;
        gfx::dispatch(max(1, gx), max(1, gy), 1);
        gfx::end_compute();
    }

    var raw_hdr: u8[4] = [0; 4];
    let _ = gfx::read_buffer(sv.fb_buf, 0, raw_hdr[..]);
    let raw_cnt = min(decode_u32_le(raw_hdr[..], 0) as i64, 512);
    sv.last_fb_cnt = raw_cnt;
    var uploaded: i64 = 0;

    if raw_cnt > 0 {
        var raw_words: u8[>..] = [];
        raw_words.resize(raw_cnt * 4, 0);
        let _ = gfx::read_buffer(sv.fb_buf, 4, raw_words[..]);
        var fb_u32: u32[>..] = [];
        fb_u32.resize(raw_cnt, 0);
        for i in raw_cnt { fb_u32[i] = decode_u32_le(raw_words[..], i * 4); }
        virtual_tex::begin_frame(sv.cache);
        var tasks: virtual_tex::UploadTask[>..] = [];
        let n_up = virtual_tex::consume_gpu_feedback(sv.cache, fb_u32[..], tasks);

        // Stream requested tiles into 2048x2048 physical atlas via GPU-to-GPU `gfx::copy_texture`!
        var tile_px: u8[>..] = [];
        tile_px.resize(64 * 64 * 4, 255);
        for ti in n_up {
            let tk = tasks[ti];
            let slot = tk.slot;
            let dst_x = virtual_tex::svt_atlas_offset_x(slot);
            let dst_y = (slot / 32) * 64;
            let r_base = (((tk.key.tx * 53 + tk.key.ty * 97 + tk.key.mip * 37) & 127) + 96) as u8;
            let g_base = (((tk.key.ty * 71 + tk.key.mip * 61) & 127) + 80) as u8;
            let b_base = (((tk.key.tx * 83 + 120) & 127) + 70) as u8;
            for py in 64 {
                for px in 64 {
                    let chk = (((px >> 3) + (py >> 3)) & 1) == 0;
                    let o = (py * 64 + px) * 4;
                    tile_px[o + 0] = if chk { r_base } else { (r_base / 2) + 40 };
                    tile_px[o + 1] = if chk { g_base } else { (g_base / 2) + 40 };
                    tile_px[o + 2] = if chk { b_base } else { (b_base / 2) + 40 };
                    tile_px[o + 3] = 255;
                }
            }
            let _ = gfx::update_texture(sv.staging_tile, gfx::Region { w: 64, h: 64, d: 1, .. }, tile_px[..]);
            let _ = gfx::copy_texture(sv.staging_tile, gfx::Region { x: 0, y: 0, w: 64, h: 64, d: 1, .. },
                                      sv.phys_atlas_tex, gfx::Region { x: dst_x as i32, y: dst_y as i32, w: 64, h: 64, d: 1, .. });
            uploaded += 1;
        }
        var ind_rgba: u8[>..] = [];
        virtual_tex::build_indirection_rgba8(sv.cache, 1, 16, ind_rgba);
        let _ = gfx::update_texture(sv.indirection_tex, gfx::Region { w: 16, h: 16, d: 1, .. }, ind_rgba[..]);
    }

    // Run Indirection -> Physical Atlas sample verification pass
    let no_bufs: gfx::Buffer[>..] = [];
    let out_v: gfx::Texture[1] = [sv.vis_out_tex];
    if gfx::begin_compute(no_bufs, out_v) {
        gfx::bind(sv.sample_cp);
        gfx::bind_texture(gfx::COMPUTE, 0, sv.indirection_tex, sv.near_samp);
        gfx::bind_texture(gfx::COMPUTE, 1, sv.phys_atlas_tex, sv.lin_samp);
        gfx::uniforms(gfx::COMPUTE, 0, Vec4UBO { info: float4 { 128.0, 128.0, 16.0, 32.0 } });
        gfx::dispatch(16, 16, 1);
        gfx::end_compute();
    }
    gfx::pop_debug_group();
    sv.last_uploaded = uploaded;
    return uploaded, raw_cnt;
}

fn svt_gpu_live_handles(sv: const SvtGpuPipe&) -> i64 {
    var n: i64 = 0;
    if sv.feedback_cp.id != 0 { n += 1; }     if sv.sample_cp.id != 0 { n += 1; }
    if sv.fb_buf.id != 0 { n += 1; }          if sv.indirection_tex.id != 0 { n += 1; }
    if sv.phys_atlas_tex.id != 0 { n += 1; }  if sv.staging_tile.id != 0 { n += 1; }
    if sv.vis_out_tex.id != 0 { n += 1; }     if sv.near_samp.id != 0 { n += 1; }
    if sv.lin_samp.id != 0 { n += 1; }
    return n;
}

fn svt_gpu_shutdown(sv: SvtGpuPipe&) {
    if sv.feedback_cp.id != 0 { gfx::release(sv.feedback_cp); sv.feedback_cp = gfx::ComputePipeline { 0 }; }
    if sv.sample_cp.id != 0 { gfx::release(sv.sample_cp); sv.sample_cp = gfx::ComputePipeline { 0 }; }
    if sv.fb_buf.id != 0 { gfx::release(sv.fb_buf); sv.fb_buf = gfx::Buffer { 0 }; }
    if sv.indirection_tex.id != 0 { gfx::release(sv.indirection_tex); sv.indirection_tex = gfx::Texture { 0 }; }
    if sv.phys_atlas_tex.id != 0 { gfx::release(sv.phys_atlas_tex); sv.phys_atlas_tex = gfx::Texture { 0 }; }
    if sv.staging_tile.id != 0 { gfx::release(sv.staging_tile); sv.staging_tile = gfx::Texture { 0 }; }
    if sv.vis_out_tex.id != 0 { gfx::release(sv.vis_out_tex); sv.vis_out_tex = gfx::Texture { 0 }; }
    if sv.near_samp.id != 0 { gfx::release(sv.near_samp); sv.near_samp = gfx::Sampler { 0 }; }
    if sv.lin_samp.id != 0 { gfx::release(sv.lin_samp); sv.lin_samp = gfx::Sampler { 0 }; }
    sv.ready = false;
}
