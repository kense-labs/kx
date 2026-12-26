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
import engine.domain.bvh_gpu;
import engine.domain.nanite_stream;
import engine.domain.mesh_sdf_bake;
import engine.domain.sky_lut;
import engine.application.shaders_nanite;
import engine.application.shaders_lumen;
import engine.application.shaders_vsm;
import engine.application.shaders_niagara;
import engine.application.shaders_niagara_fluid;
import engine.application.shaders_deform;
import engine.application.shaders_svt;
import engine.application.shaders_env;
import engine.application.shaders_water;
import engine.application.shaders_post;
import engine.application.shaders_groom;
import engine.application.shaders_landscape;
import engine.application.shaders_decal_area;
import engine.application.shaders_oit;
import engine.application.shaders_pathtrace;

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

fn lumen_init(lp: LumenPipe&, out_w: i64 = 320, out_h: i64 = 180) -> bool {
    lumen_shutdown(lp);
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
    if lumen_live_handles(lp) < 8 {
        lumen_shutdown(lp);
        return false;
    }
    lp.ready = true;
    return true;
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

fn vsm_init(vp: VsmPipe&) -> bool {
    vsm_shutdown(vp);
    let pdesc = gfx::PipelineDesc { cull: gfx::CULL_BACK, depth_test: true, depth_write: true, depth_bias: 1.2, depth_bias_slope: 2.0 };
    vp.depth_pipe = gfx::pipeline(embed_shader("vert", VSM_DEPTH_VS), embed_shader("frag", VSM_DEPTH_FS), pdesc);
    vp.pool_tex   = gfx::depth_target(2048, 2048); // 16x16 = 256 physical 128x128 tiles (or 64 lights x 4 tiles!)
    if vsm_live_handles(vp) < 2 {
        vsm_shutdown(vp);
        return false;
    }
    vsm_pages::reset(vp.pages);
    vp.ready = true;
    return true;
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

fn tsr_init(tp: TsrPipe&) -> bool {
    tsr_shutdown(tp);
    let pdesc = gfx::PipelineDesc { cull: gfx::CULL_NONE, depth_test: false, depth_write: false };
    tp.pipe = gfx::pipeline(embed_shader("vert", shaders_env::FULLSCREEN_VS),
                            embed_shader("frag", TSR_RCAS_FS), pdesc);
    tp.lin_samp = gfx::sampler(gfx::LINEAR, gfx::CLAMP);
    if tsr_live_handles(tp) < 2 {
        tsr_shutdown(tp);
        return false;
    }
    tp.ready = true;
    return true;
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

fn vt_init(vt: VtPipe&, atlas_dim: i64 = 1024) -> bool {
    vt_shutdown(vt);
    vt.atlas_dim = max(256, atlas_dim);
    vt.atlas_tex = gfx::texture2d(vt.atlas_dim, vt.atlas_dim, gfx::RGBA8, gfx::SAMPLED | gfx::COLOR_TARGET);
    vt.staging   = gfx::texture2d(virtual_tex::VT_TILE_PX, virtual_tex::VT_TILE_PX, gfx::RGBA8, gfx::SAMPLED);
    if vt_live_handles(vt) < 2 {
        vt_shutdown(vt);
        return false;
    }
    virtual_tex::reset(vt.cache);
    vt.ready = true;
    return true;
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
    light_cfg:   float4,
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
    vsm_pipe:         gfx::Pipeline        = gfx::Pipeline { 0 },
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
    var vdesc = gfx::PipelineDesc {
        cull: gfx::CULL_BACK, depth_test: true, depth_write: true, depth_bias: 1.2, depth_bias_slope: 2.0,
    };
    vdesc.formats[4] = gfx::VERTEX_UBYTE4_NORM;
    ns.vsm_pipe = gfx::pipeline(embed_shader("vert", shaders_nanite::NANITE_VSM_SHADOW_VS),
                                embed_shader("frag", shaders_nanite::NANITE_VSM_SHADOW_FS), vdesc);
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
                                             sun_dir: float3, eye: float3, dbg_mode: f32 = 0.0,
                                             light_buf: gfx::Buffer = gfx::Buffer { 0 }, light_count: i64 = 0,
                                             time_sec: f32 = 0.0) {
    if !ns.ready || ns.vis_buf.id == 0 || ns.work_count <= 0 { return; }
    let lbuf = if light_buf.id != 0 { light_buf } else { mat_buf };
    let lcnt: f32 = if light_buf.id != 0 { min(light_count, 16) } else { 0.0 };
    gfx::bind(ns.vis_resolve_pipe);
    gfx::bind_storage_buffer(gfx::FRAGMENT, 0, ns.vis_buf);
    gfx::bind_storage_buffer(gfx::FRAGMENT, 1, ns.cluster_buf);
    gfx::bind_storage_buffer(gfx::FRAGMENT, 2, ns.inst_buf);
    gfx::bind_storage_buffer(gfx::FRAGMENT, 3, ns.work_buf);
    gfx::bind_storage_buffer(gfx::FRAGMENT, 4, ns.compact_vert_buf);
    gfx::bind_storage_buffer(gfx::FRAGMENT, 5, ns.idx_buf);
    gfx::bind_storage_buffer(gfx::FRAGMENT, 6, mat_buf);
    gfx::bind_storage_buffer(gfx::FRAGMENT, 7, lbuf);
    gfx::uniforms(gfx::FRAGMENT, 0, NaniteVisResolveUBO {
        view_proj: view_proj,
        prev_view_proj: prev_vp,
        sun_dir_dbg: float4 { sun_dir.x, sun_dir.y, sun_dir.z, dbg_mode },
        eye_pos: float4 { eye.x, eye.y, eye.z, time_sec },
        screen_info: float4 { ns.vis_w, ns.vis_h, ns.work_count, lcnt },
    });
    gfx::draw(3);
}

// Draw surviving Multi-Instance Nanite clusters directly into the ACTIVE 4-Target MRT G-Buffer render pass!
fn nanite_scene_draw_into_active_gbuf(ns: const NaniteScenePipe&, mat_buf: gfx::Buffer,
                                      view_proj: gfx::mat4, prev_vp: gfx::mat4,
                                      sun_dir: float3, eye: float3, dbg_mode: f32 = 0.0,
                                      light_buf: gfx::Buffer = gfx::Buffer { 0 }, light_count: i64 = 0,
                                      time_sec: f32 = 0.0) {
    if !ns.ready || ns.work_count <= 0 { return; }
    let lbuf = if light_buf.id != 0 { light_buf } else { mat_buf };
    let lcnt: f32 = if light_buf.id != 0 { min(light_count, 16) } else { 0.0 };
    gfx::bind(ns.gbuf_pipe);
    gfx::bind_vertex_buffer(0, ns.vert_buf, 0);
    gfx::bind_index_buffer(ns.idx_buf, 4);
    gfx::bind_storage_buffer(gfx::VERTEX, 0, ns.inst_buf);
    gfx::bind_storage_buffer(gfx::VERTEX, 1, ns.work_buf);
    gfx::bind_storage_buffer(gfx::FRAGMENT, 0, mat_buf);
    gfx::bind_storage_buffer(gfx::FRAGMENT, 1, lbuf);
    gfx::uniforms(gfx::VERTEX, 0, NaniteGbufUBO {
        view_proj: view_proj,
        prev_view_proj: prev_vp,
        sun_dir_dbg: float4 { sun_dir.x, sun_dir.y, sun_dir.z, dbg_mode },
        eye_pos: float4 { eye.x, eye.y, eye.z, time_sec },
    });
    gfx::uniforms(gfx::FRAGMENT, 0, NaniteGbufFragUBO {
        sun_dir_dbg: float4 { sun_dir.x, sun_dir.y, sun_dir.z, dbg_mode },
        eye_pos: float4 { eye.x, eye.y, eye.z, time_sec },
        light_cfg: float4 { lcnt, 0.0, 0.0, 0.0 },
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
    if ns.vis_resolve_pipe.id != 0 { n += 1; } if ns.vsm_pipe.id != 0 { n += 1; }
    if ns.cluster_buf.id != 0 { n += 1; }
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
    if ns.vsm_pipe.id != 0 { gfx::release(ns.vsm_pipe); ns.vsm_pipe = gfx::Pipeline { 0 }; }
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

struct LumenTempUBO {
    cfg: float4,
}

struct LumenMultiPipe {
    build_cp:       gfx::ComputePipeline = gfx::ComputePipeline { 0 },
    trace_cp:       gfx::ComputePipeline = gfx::ComputePipeline { 0 },
    temporal_cp:    gfx::ComputePipeline = gfx::ComputePipeline { 0 },
    prim_buf:       gfx::Buffer          = gfx::Buffer { 0 },
    dummy_lbuf:     gfx::Buffer          = gfx::Buffer { 0 },
    sdf_atlas:      gfx::Texture         = gfx::Texture { 0 },
    rad_a:          gfx::Texture         = gfx::Texture { 0 },
    rad_b:          gfx::Texture         = gfx::Texture { 0 },
    sdf_far:        gfx::Texture         = gfx::Texture { 0 },
    rad_far_a:      gfx::Texture         = gfx::Texture { 0 },
    rad_far_b:      gfx::Texture         = gfx::Texture { 0 },
    dummy_cube:     gfx::Texture         = gfx::Texture { 0 },
    gi_raw_tex:     gfx::Texture         = gfx::Texture { 0 },
    gi_hist_tex:    gfx::Texture         = gfx::Texture { 0 },
    gi_tex:         gfx::Texture         = gfx::Texture { 0 },
    refl_tex:       gfx::Texture         = gfx::Texture { 0 },
    lin_samp:       gfx::Sampler         = gfx::Sampler { 0 },
    near_samp:      gfx::Sampler         = gfx::Sampler { 0 },
    out_w:          i64                  = 0,
    out_h:          i64                  = 0,
    bounce_idx:     i64                  = 0,
    temporal_steps: i64                  = 0,
    flip:           bool                 = false,
    ready:          bool                 = false,
}

fn lumen_multi_init(lm: LumenMultiPipe&, out_w: i64, out_h: i64) -> bool {
    lumen_multi_shutdown(lm);
    lm.out_w = max(64, out_w);
    lm.out_h = max(64, out_h);
    lm.build_cp    = gfx::compute_pipeline(embed_shader("comp", shaders_lumen::LUMEN_BUILD_MULTI_CS));
    lm.trace_cp    = gfx::compute_pipeline(embed_shader("comp", shaders_lumen::LUMEN_HYBRID_TRACE_CS));
    lm.temporal_cp = gfx::compute_pipeline(embed_shader("comp", shaders_lumen::LUMEN_TEMPORAL_CS));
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
    lm.dummy_cube = gfx::texture(gfx::TextureDesc {
        kind: gfx::TEXTURE_CUBE, format: gfx::RGBA8, usage: gfx::SAMPLED,
        width: 2, height: 2, depth: 6, mips: 1, samples: 1,
    });
    lm.gi_raw_tex  = gfx::texture2d(lm.out_w, lm.out_h, gfx::RGBA16F, gfx::SAMPLED | gfx::COMPUTE_WRITE);
    lm.gi_hist_tex = gfx::texture2d(lm.out_w, lm.out_h, gfx::RGBA16F, gfx::SAMPLED | gfx::COMPUTE_WRITE);
    lm.gi_tex      = gfx::texture2d(lm.out_w, lm.out_h, gfx::RGBA16F, gfx::SAMPLED | gfx::COMPUTE_WRITE);
    lm.refl_tex    = gfx::texture2d(lm.out_w, lm.out_h, gfx::RGBA16F, gfx::SAMPLED | gfx::COMPUTE_WRITE);
    lm.lin_samp  = gfx::sampler(gfx::LINEAR, gfx::CLAMP);
    lm.near_samp = gfx::sampler(gfx::NEAREST, gfx::CLAMP);
    lm.bounce_idx = 0;
    lm.temporal_steps = 0;
    lm.flip = false;
    if lumen_multi_live_handles(lm) < 18 {
        lumen_multi_shutdown(lm);
        return false;
    }
    lm.ready = true;
    return true;
}

fn lumen_multi_ensure_size(lm: LumenMultiPipe&, out_w: i64, out_h: i64) {
    let w = max(64, out_w);
    let h = max(64, out_h);
    if !lm.ready { let _ = lumen_multi_init(lm, w, h); return; }
    if lm.out_w == w && lm.out_h == h && lm.gi_raw_tex.id != 0 && lm.gi_hist_tex.id != 0
        && lm.gi_tex.id != 0 && lm.refl_tex.id != 0 { return; }
    if lm.gi_raw_tex.id != 0  { gfx::release(lm.gi_raw_tex);  lm.gi_raw_tex  = gfx::Texture { 0 }; }
    if lm.gi_hist_tex.id != 0 { gfx::release(lm.gi_hist_tex); lm.gi_hist_tex = gfx::Texture { 0 }; }
    if lm.gi_tex.id != 0      { gfx::release(lm.gi_tex);      lm.gi_tex      = gfx::Texture { 0 }; }
    if lm.refl_tex.id != 0    { gfx::release(lm.refl_tex);    lm.refl_tex    = gfx::Texture { 0 }; }
    lm.gi_raw_tex  = gfx::texture2d(w, h, gfx::RGBA16F, gfx::SAMPLED | gfx::COMPUTE_WRITE);
    lm.gi_hist_tex = gfx::texture2d(w, h, gfx::RGBA16F, gfx::SAMPLED | gfx::COMPUTE_WRITE);
    lm.gi_tex      = gfx::texture2d(w, h, gfx::RGBA16F, gfx::SAMPLED | gfx::COMPUTE_WRITE);
    lm.refl_tex    = gfx::texture2d(w, h, gfx::RGBA16F, gfx::SAMPLED | gfx::COMPUTE_WRITE);
    lm.temporal_steps = 0;
    if lm.gi_raw_tex.id == 0 || lm.gi_hist_tex.id == 0 || lm.gi_tex.id == 0 || lm.refl_tex.id == 0 {
        if lm.gi_raw_tex.id != 0  { gfx::release(lm.gi_raw_tex);  lm.gi_raw_tex  = gfx::Texture { 0 }; }
        if lm.gi_hist_tex.id != 0 { gfx::release(lm.gi_hist_tex); lm.gi_hist_tex = gfx::Texture { 0 }; }
        if lm.gi_tex.id != 0      { gfx::release(lm.gi_tex);      lm.gi_tex      = gfx::Texture { 0 }; }
        if lm.refl_tex.id != 0    { gfx::release(lm.refl_tex);    lm.refl_tex    = gfx::Texture { 0 }; }
        lm.out_w = 0; lm.out_h = 0;
        return;
    }
    lm.out_w = w;
    lm.out_h = h;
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
                                      light_count: i64 = 0,
                                      sky_cube: gfx::Texture = gfx::Texture { 0 },
                                      vel_tex: gfx::Texture = gfx::Texture { 0 }) {
    if !lm.ready || lm.gi_raw_tex.id == 0 || lm.gi_hist_tex.id == 0 || lm.gi_tex.id == 0 || lm.refl_tex.id == 0 { return; }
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
    let scube = if sky_cube.id != 0 { sky_cube } else { lm.dummy_cube };
    let use_temp = vel_tex.id != 0 && lm.temporal_cp.id != 0 && lm.gi_raw_tex.id != 0;
    let trace_gi_dst = if use_temp { lm.gi_raw_tex } else { lm.gi_tex };
    let out_texs: gfx::Texture[2] = [trace_gi_dst, lm.refl_tex];
    if gfx::begin_compute(no_bufs, out_texs) {
        gfx::bind(lm.trace_cp);
        gfx::bind_texture(gfx::COMPUTE, 0, depth_tex, lm.near_samp);
        gfx::bind_texture(gfx::COMPUTE, 1, norm_rough_tex, lm.near_samp);
        gfx::bind_texture(gfx::COMPUTE, 2, lm.sdf_atlas, lm.lin_samp);
        gfx::bind_texture(gfx::COMPUTE, 3, curr_rad, lm.lin_samp);
        gfx::bind_texture(gfx::COMPUTE, 4, phdr, lm.lin_samp);
        gfx::bind_texture(gfx::COMPUTE, 5, lm.sdf_far, lm.lin_samp);
        gfx::bind_texture(gfx::COMPUTE, 6, curr_rad_far, lm.lin_samp);
        gfx::bind_texture(gfx::COMPUTE, 7, scube, lm.lin_samp);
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
    // Q2: Motion-Vector Temporal Lumen GI Reprojection & Disocclusion Clamping!
    if use_temp {
        let has_h: f32 = if lm.temporal_steps > 0 { 1.0 } else { 0.0 };
        let out_t: gfx::Texture[1] = [lm.gi_tex];
        if gfx::begin_compute(no_bufs, out_t) {
            gfx::bind(lm.temporal_cp);
            gfx::bind_texture(gfx::COMPUTE, 0, lm.gi_raw_tex,  lm.near_samp);
            gfx::bind_texture(gfx::COMPUTE, 1, lm.gi_hist_tex, lm.lin_samp);
            gfx::bind_texture(gfx::COMPUTE, 2, vel_tex,        lm.near_samp);
            gfx::bind_texture(gfx::COMPUTE, 3, depth_tex,      lm.near_samp);
            gfx::uniforms(gfx::COMPUTE, 0, LumenTempUBO {
                cfg: float4 { lm.out_w, lm.out_h, has_h, 0.16 },
            });
            gfx::dispatch((lm.out_w + 7) / 8, (lm.out_h + 7) / 8, 1);
            gfx::end_compute();
        }
        let reg = gfx::Region { x: 0, y: 0, w: lm.out_w as i32, h: lm.out_h as i32, d: 1, .. };
        let _ = gfx::copy_texture(lm.gi_tex, reg, lm.gi_hist_tex, reg);
        lm.temporal_steps += 1;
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
    if lm.temporal_cp.id != 0 { n += 1; }
    if lm.prim_buf.id != 0 { n += 1; }   if lm.dummy_lbuf.id != 0 { n += 1; }
    if lm.sdf_atlas.id != 0 { n += 1; }  if lm.rad_a.id != 0 { n += 1; }
    if lm.rad_b.id != 0 { n += 1; }      if lm.sdf_far.id != 0 { n += 1; }
    if lm.rad_far_a.id != 0 { n += 1; }  if lm.rad_far_b.id != 0 { n += 1; }
    if lm.dummy_cube.id != 0 { n += 1; }
    if lm.gi_raw_tex.id != 0 { n += 1; } if lm.gi_hist_tex.id != 0 { n += 1; }
    if lm.gi_tex.id != 0 { n += 1; }     if lm.refl_tex.id != 0 { n += 1; }
    if lm.lin_samp.id != 0 { n += 1; }   if lm.near_samp.id != 0 { n += 1; }
    return n;
}

fn lumen_multi_shutdown(lm: LumenMultiPipe&) {
    if lm.build_cp.id != 0 { gfx::release(lm.build_cp); lm.build_cp = gfx::ComputePipeline { 0 }; }
    if lm.trace_cp.id != 0 { gfx::release(lm.trace_cp); lm.trace_cp = gfx::ComputePipeline { 0 }; }
    if lm.temporal_cp.id != 0 { gfx::release(lm.temporal_cp); lm.temporal_cp = gfx::ComputePipeline { 0 }; }
    if lm.prim_buf.id != 0 { gfx::release(lm.prim_buf); lm.prim_buf = gfx::Buffer { 0 }; }
    if lm.dummy_lbuf.id != 0 { gfx::release(lm.dummy_lbuf); lm.dummy_lbuf = gfx::Buffer { 0 }; }
    if lm.sdf_atlas.id != 0 { gfx::release(lm.sdf_atlas); lm.sdf_atlas = gfx::Texture { 0 }; }
    if lm.rad_a.id != 0 { gfx::release(lm.rad_a); lm.rad_a = gfx::Texture { 0 }; }
    if lm.rad_b.id != 0 { gfx::release(lm.rad_b); lm.rad_b = gfx::Texture { 0 }; }
    if lm.sdf_far.id != 0 { gfx::release(lm.sdf_far); lm.sdf_far = gfx::Texture { 0 }; }
    if lm.rad_far_a.id != 0 { gfx::release(lm.rad_far_a); lm.rad_far_a = gfx::Texture { 0 }; }
    if lm.rad_far_b.id != 0 { gfx::release(lm.rad_far_b); lm.rad_far_b = gfx::Texture { 0 }; }
    if lm.dummy_cube.id != 0 { gfx::release(lm.dummy_cube); lm.dummy_cube = gfx::Texture { 0 }; }
    if lm.gi_raw_tex.id != 0 { gfx::release(lm.gi_raw_tex); lm.gi_raw_tex = gfx::Texture { 0 }; }
    if lm.gi_hist_tex.id != 0 { gfx::release(lm.gi_hist_tex); lm.gi_hist_tex = gfx::Texture { 0 }; }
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
    if vg.shadow_tex.id == 0 {
        vg.out_w = 0;
        vg.out_h = 0;
        return;
    }
    vg.out_w = tw;
    vg.out_h = th;
}

fn vsm_gpu_init(vg: VsmGpuPipe&) -> bool {
    vsm_gpu_shutdown(vg);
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
    if vsm_gpu_live_handles(vg) < 8 {
        vsm_gpu_shutdown(vg);
        return false;
    }
    vsm_pages::reset(vg.pages);
    vg.ready = true;
    return true;
}

// End-to-End VSM: GPU Page-Marking -> Sub-Frustum Cropped Multi-Batch Tile Render -> GPU Page Table -> 16-Tap Shadow Mask!
fn vsm_gpu_mark_and_shade_impl(vg: VsmGpuPipe&, depth_tex: gfx::Texture, depth_w: i64, depth_h: i64,
                               eye: float3, fwd: float3, right: float3, up: float3,
                               tan_hf: f32, aspect: f32, near_z: f32, far_z: f32,
                               light_vps: const gfx::mat4[:],
                               batches: const VsmBatchRef[:], inst_vb: gfx::Buffer,
                               time_sec: f32, nanite: const NaniteScenePipe&, draw_nanite: bool) -> i64, i64 {
    if !vg.ready || light_vps.len == 0 { return 0, 0; }
    vsm_gpu_ensure_size(vg, depth_w, depth_h);
    if vg.shadow_tex.id == 0 { return 0, 0; }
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
            // P1: Direct Multi-Instance Nanite VSM Shadow Depth Rasterization into the same dirty 128x128 physical tiles!
            if draw_nanite && nanite.ready && nanite.vsm_pipe.id != 0 && nanite.work_count > 0 {
                gfx::bind(nanite.vsm_pipe);
                gfx::bind_vertex_buffer(0, nanite.vert_buf, 0);
                gfx::bind_index_buffer(nanite.idx_buf, 4);
                gfx::bind_storage_buffer(gfx::VERTEX, 0, nanite.inst_buf);
                gfx::bind_storage_buffer(gfx::VERTEX, 1, nanite.work_buf);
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
                    gfx::draw_indexed_indirect(nanite.hw_cmd_buf, 0, nanite.work_count);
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

fn vsm_gpu_mark_and_shade_batches(vg: VsmGpuPipe&, depth_tex: gfx::Texture, depth_w: i64, depth_h: i64,
                                  eye: float3, fwd: float3, right: float3, up: float3,
                                  tan_hf: f32, aspect: f32, near_z: f32, far_z: f32,
                                  light_vps: const gfx::mat4[:],
                                  batches: const VsmBatchRef[:], inst_vb: gfx::Buffer,
                                  time_sec: f32 = 0.0) -> i64, i64 {
    let empty_n = NaniteScenePipe { .. };
    return vsm_gpu_mark_and_shade_impl(vg, depth_tex, depth_w, depth_h, eye, fwd, right, up,
                                       tan_hf, aspect, near_z, far_z, light_vps, batches, inst_vb,
                                       time_sec, empty_n, false);
}

fn vsm_gpu_mark_and_shade_with_nanite(vg: VsmGpuPipe&, depth_tex: gfx::Texture, depth_w: i64, depth_h: i64,
                                      eye: float3, fwd: float3, right: float3, up: float3,
                                      tan_hf: f32, aspect: f32, near_z: f32, far_z: f32,
                                      light_vps: const gfx::mat4[:],
                                      batches: const VsmBatchRef[:], inst_vb: gfx::Buffer,
                                      time_sec: f32, nanite: const NaniteScenePipe&, draw_nanite: bool) -> i64, i64 {
    return vsm_gpu_mark_and_shade_impl(vg, depth_tex, depth_w, depth_h, eye, fwd, right, up,
                                       tan_hf, aspect, near_z, far_z, light_vps, batches, inst_vb,
                                       time_sec, nanite, draw_nanite);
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
    vf_min_str:    float4,
    vf_inv_size:   float4,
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
    vf_buf:       gfx::Buffer          = gfx::Buffer { 0 },
    lin_samp:     gfx::Sampler         = gfx::Sampler { 0 },
    vf_min:       float3               = float3 { -8.0, 0.0, -8.0 },
    vf_size:      float3               = float3 { 16.0, 8.0, 16.0 },
    vf_strength:  f32                  = 0.0,
    vf_tightness: f32                  = 0.0,
    count:        i64                  = 0,
    last_alive:   i64                  = 0,
    last_bounces: i64                  = 0,
    ready:        bool                 = false,
}

fn niagara_gpu_init(ng: NiagaraGpuPipe&, particle_count: i64 = 4096) -> bool {
    niagara_gpu_shutdown(ng);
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
    var zvf: float4[>..] = []; zvf.resize(shaders_niagara::VF_CELLS, float4 { 0.0, 0.0, 0.0, 0.0 });
    ng.vf_buf    = gfx::buffer(gfx::BUFFER_COMPUTE_READ, bytes_of(zvf));
    ng.lin_samp  = gfx::sampler(gfx::LINEAR, gfx::CLAMP);
    if niagara_gpu_live_handles(ng) < 7 {
        niagara_gpu_shutdown(ng);
        return false;
    }
    ng.ready = true;
    return true;
}

// Bake & upload a 16x8x16 3D tornado/vortex + radial inflow + updraft vector field volume to GPU SSBO (S3).
fn niagara_gpu_upload_vector_field_vortex(ng: NiagaraGpuPipe&, center: float3, size: float3,
                                          swirl_speed: f32, updraft: f32,
                                          strength: f32 = 4.5, tightness: f32 = 0.55) -> bool {
    if !ng.ready || ng.vf_buf.id == 0 { return false; }
    let sx = max(1.0, size.x); let sy = max(1.0, size.y); let sz = max(1.0, size.z);
    ng.vf_min = float3 { center.x - sx * 0.5, center.y - sy * 0.5, center.z - sz * 0.5 };
    ng.vf_size = float3 { sx, sy, sz };
    ng.vf_strength = max(0.0, strength);
    ng.vf_tightness = clamp(tightness, 0.0, 1.0);
    var cells: float4[>..] = [];
    cells.resize(shaders_niagara::VF_CELLS, float4 { 0.0, 0.0, 0.0, 1.0 });
    for iz in shaders_niagara::VF_NZ {
        let fz: f32 = iz;
        let wz = ng.vf_min.z + (fz / 15.0) * sz - center.z;
        for iy in shaders_niagara::VF_NY {
            let fy: f32 = iy;
            let h_norm = fy / 7.0;
            for ix in shaders_niagara::VF_NX {
                let fx: f32 = ix;
                let wx = ng.vf_min.x + (fx / 15.0) * sx - center.x;
                let r = sqrt(wx * wx + wz * wz + 0.05);
                let tx = -wz / r;
                let tz =  wx / r;
                let inflow = -0.35 * (1.0 - h_norm * 0.5);
                let vx = tx * swirl_speed + (wx / r) * inflow;
                let vz = tz * swirl_speed + (wz / r) * inflow;
                let vy = updraft * (0.65 + 0.7 * (1.0 - min(1.0, r / (sx * 0.5))));
                let idx = (iz * shaders_niagara::VF_NY + iy) * shaders_niagara::VF_NX + ix;
                cells[idx] = float4 { vx, vy, vz, 1.0 };
            }
        }
    }
    return gfx::update_buffer(ng.vf_buf, 0, bytes_of(cells));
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
        gfx::bind_storage_buffer(gfx::COMPUTE, 0, ng.vf_buf);
        gfx::uniforms(gfx::COMPUTE, 0, NiagaraSimUBO {
            origin_dt:     float4 { desc.origin.x, desc.origin.y, desc.origin.z, dt },
            params0:       float4 { ng.count, desc.gravity, desc.curl_strength, desc.drag },
            params1:       float4 { desc.bounce_rest, desc.ground_y, desc.init_speed, time_sec },
            vol_origin_vs: float4 { sdf_origin.x, sdf_origin.y, sdf_origin.z, sdf_voxel_size },
            col_start:     desc.colors.c0,
            col_end:       desc.colors.c2,
            vf_min_str:    float4 { ng.vf_min.x, ng.vf_min.y, ng.vf_min.z, ng.vf_strength },
            vf_inv_size:   float4 { 1.0 / max(1.0, ng.vf_size.x), 1.0 / max(1.0, ng.vf_size.y), 1.0 / max(1.0, ng.vf_size.z), ng.vf_tightness },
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
    if ng.alive_buf.id != 0 { n += 1; } if ng.vf_buf.id != 0 { n += 1; }
    if ng.lin_samp.id != 0 { n += 1; }
    return n;
}

fn niagara_gpu_shutdown(ng: NiagaraGpuPipe&) {
    if ng.sim_cp.id != 0 { gfx::release(ng.sim_cp); ng.sim_cp = gfx::ComputePipeline { 0 }; }
    if ng.draw_pipe.id != 0 { gfx::release(ng.draw_pipe); ng.draw_pipe = gfx::Pipeline { 0 }; }
    if ng.part_buf.id != 0 { gfx::release(ng.part_buf); ng.part_buf = gfx::Buffer { 0 }; }
    if ng.cmd_buf.id != 0 { gfx::release(ng.cmd_buf); ng.cmd_buf = gfx::Buffer { 0 }; }
    if ng.alive_buf.id != 0 { gfx::release(ng.alive_buf); ng.alive_buf = gfx::Buffer { 0 }; }
    if ng.vf_buf.id != 0 { gfx::release(ng.vf_buf); ng.vf_buf = gfx::Buffer { 0 }; }
    if ng.lin_samp.id != 0 { gfx::release(ng.lin_samp); ng.lin_samp = gfx::Sampler { 0 }; }
    ng.vf_strength = 0.0;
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
    if deform_gpu_live_handles(dg) < 7 {
        deform_gpu_shutdown(dg);
        return false;
    }
    dg.ready = true;
    return true;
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

fn svt_gpu_init(sv: SvtGpuPipe&) -> bool {
    svt_gpu_shutdown(sv);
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
    if svt_gpu_live_handles(sv) < 9 {
        svt_gpu_shutdown(sv);
        return false;
    }
    virtual_tex::reset(sv.cache);
    sv.ready = true;
    return true;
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

// --- 13. NiagaraFluidPipe: GPU Compute 64x64 Eulerian Smoke/Fire Fluid Solver + World-Space Plume Drawer ---

struct FluidSimUBO {
    params: float4,
    source: float4,
}

struct FluidDrawUBO {
    view_proj:       gfx::mat4,
    world_pos_scale: float4,
    cam_right:       float4,
    cam_up:          float4,
}

struct NiagaraFluidPipe {
    advect_cp:  gfx::ComputePipeline = gfx::ComputePipeline { 0 },
    project_cp: gfx::ComputePipeline = gfx::ComputePipeline { 0 },
    draw_pipe:  gfx::Pipeline        = gfx::Pipeline { 0 },
    tex_a:      gfx::Texture         = gfx::Texture { 0 },
    tex_b:      gfx::Texture         = gfx::Texture { 0 },
    lin_samp:   gfx::Sampler         = gfx::Sampler { 0 },
    flip:       bool                 = false,
    step_count: i64                  = 0,
    ready:      bool                 = false,
}

fn niagara_fluid_init(nf: NiagaraFluidPipe&) -> bool {
    niagara_fluid_shutdown(nf);
    nf.advect_cp  = gfx::compute_pipeline(embed_shader("comp", shaders_niagara_fluid::NIAGARA_FLUID_ADVECT_CS));
    nf.project_cp = gfx::compute_pipeline(embed_shader("comp", shaders_niagara_fluid::NIAGARA_FLUID_PROJECT_CS));
    let pdesc = gfx::PipelineDesc {
        cull: gfx::CULL_NONE, depth_test: true, depth_write: false, blend: gfx::BLEND_ALPHA,
    };
    nf.draw_pipe = gfx::pipeline(embed_shader("vert", shaders_niagara_fluid::NIAGARA_FLUID_DRAW_VS),
                                 embed_shader("frag", shaders_niagara_fluid::NIAGARA_FLUID_DRAW_FS), pdesc);
    nf.tex_a    = gfx::texture2d(shaders_niagara_fluid::GPU_FLUID_DIM, shaders_niagara_fluid::GPU_FLUID_DIM,
                                 gfx::RGBA16F, gfx::SAMPLED | gfx::COMPUTE_WRITE);
    nf.tex_b    = gfx::texture2d(shaders_niagara_fluid::GPU_FLUID_DIM, shaders_niagara_fluid::GPU_FLUID_DIM,
                                 gfx::RGBA16F, gfx::SAMPLED | gfx::COMPUTE_WRITE);
    nf.lin_samp = gfx::sampler(gfx::LINEAR, gfx::CLAMP);
    nf.flip = false;
    nf.step_count = 0;
    if niagara_fluid_live_handles(nf) < 6 {
        niagara_fluid_shutdown(nf);
        return false;
    }
    nf.ready = true;
    return true;
}

fn niagara_fluid_step(nf: NiagaraFluidPipe&, dt: f32, time_sec: f32,
                      buoyancy: f32 = 2.6, dissipation: f32 = 0.985) {
    if !nf.ready { return; }
    let src0 = if nf.flip { nf.tex_b } else { nf.tex_a };
    let dst0 = if nf.flip { nf.tex_a } else { nf.tex_b };
    let no_bufs: gfx::Buffer[>..] = [];
    gfx::push_debug_group("Niagara_GPU_Eulerian_Fluid");
    let out0: gfx::Texture[1] = [dst0];
    if gfx::begin_compute(no_bufs, out0) {
        gfx::bind(nf.advect_cp);
        gfx::bind_texture(gfx::COMPUTE, 0, src0, nf.lin_samp);
        gfx::uniforms(gfx::COMPUTE, 0, FluidSimUBO {
            params: float4 { dt, buoyancy, dissipation, time_sec },
            source: float4 { 0.5, 0.14, 0.16, 2.2 },
        });
        gfx::dispatch(8, 8, 1);
        gfx::end_compute();
    }
    let out1: gfx::Texture[1] = [src0];
    if gfx::begin_compute(no_bufs, out1) {
        gfx::bind(nf.project_cp);
        gfx::bind_texture(gfx::COMPUTE, 0, dst0, nf.lin_samp);
        gfx::dispatch(8, 8, 1);
        gfx::end_compute();
    }
    gfx::pop_debug_group();
    nf.step_count += 1;
}

fn niagara_fluid_draw_active(nf: const NiagaraFluidPipe&, view_proj: gfx::mat4,
                             base_pos: float3, half_size: f32, cam_right: float3, cam_up: float3,
                             opacity: f32 = 0.85) {
    if !nf.ready { return; }
    let cur_tex = if nf.flip { nf.tex_b } else { nf.tex_a };
    gfx::bind(nf.draw_pipe);
    gfx::bind_texture(gfx::FRAGMENT, 0, cur_tex, nf.lin_samp);
    gfx::uniforms(gfx::VERTEX, 0, FluidDrawUBO {
        view_proj:       view_proj,
        world_pos_scale: float4 { base_pos.x, base_pos.y, base_pos.z, half_size },
        cam_right:       float4 { cam_right.x, cam_right.y, cam_right.z, 1.35 },
        cam_up:          float4 { cam_up.x, cam_up.y, cam_up.z, opacity },
    });
    gfx::draw(6);
}

fn niagara_fluid_live_handles(nf: const NiagaraFluidPipe&) -> i64 {
    var n: i64 = 0;
    if nf.advect_cp.id != 0 { n += 1; }  if nf.project_cp.id != 0 { n += 1; }
    if nf.draw_pipe.id != 0 { n += 1; }  if nf.tex_a.id != 0 { n += 1; }
    if nf.tex_b.id != 0 { n += 1; }      if nf.lin_samp.id != 0 { n += 1; }
    return n;
}

fn niagara_fluid_shutdown(nf: NiagaraFluidPipe&) {
    if nf.advect_cp.id != 0 { gfx::release(nf.advect_cp); nf.advect_cp = gfx::ComputePipeline { 0 }; }
    if nf.project_cp.id != 0 { gfx::release(nf.project_cp); nf.project_cp = gfx::ComputePipeline { 0 }; }
    if nf.draw_pipe.id != 0 { gfx::release(nf.draw_pipe); nf.draw_pipe = gfx::Pipeline { 0 }; }
    if nf.tex_a.id != 0 { gfx::release(nf.tex_a); nf.tex_a = gfx::Texture { 0 }; }
    if nf.tex_b.id != 0 { gfx::release(nf.tex_b); nf.tex_b = gfx::Texture { 0 }; }
    if nf.lin_samp.id != 0 { gfx::release(nf.lin_samp); nf.lin_samp = gfx::Sampler { 0 }; }
    nf.ready = false;
}

// --- 12. WaterPipe: UE5 Single-Layer Physical Water (Gerstner + Beer-Lambert Refraction + Caustics + Fresnel) ---
struct WaterVertUBO {
    view_proj:    gfx::mat4 = gfx::mat4_identity,
    origin_scale: float4    = float4 { 0.0, 0.0, 0.0, 32.0 },
    time_cfg:     float4    = float4 { 0.0, 0.08, 32.0, 0.0 },
}

struct WaterFragUBO {
    eye_near:    float4 = float4 { 0.0, 2.0, 5.0, 0.1 },
    sun_dir_far: float4 = float4 { 0.4, 0.8, 0.4, 280.0 },
    water_color: float4 = float4 { 0.03, 0.14, 0.18, 0.0 },
    absorb_cfg:  float4 = float4 { 0.45, 0.14, 0.06, 1.0 },
}

struct WaterPipe {
    pipe:     gfx::Pipeline = gfx::Pipeline { 0 },
    lin_samp: gfx::Sampler  = gfx::Sampler { 0 },
    near_smp: gfx::Sampler  = gfx::Sampler { 0 },
    draws:    i64           = 0,
    ready:    bool          = false,
}

fn water_pipe_init(wp: WaterPipe&) -> bool {
    water_pipe_shutdown(wp);
    let pdesc = gfx::PipelineDesc {
        cull: gfx::CULL_NONE, depth_test: true, depth_write: false, blend: gfx::BLEND_ALPHA,
    };
    wp.pipe     = gfx::pipeline(embed_shader("vert", shaders_water::WATER_VS),
                                embed_shader("frag", shaders_water::WATER_FS), pdesc);
    wp.lin_samp = gfx::sampler(gfx::LINEAR, gfx::CLAMP);
    wp.near_smp = gfx::sampler(gfx::NEAREST, gfx::CLAMP);
    wp.draws    = 0;
    if water_pipe_live_handles(wp) < 3 {
        water_pipe_shutdown(wp);
        return false;
    }
    wp.ready    = true;
    return true;
}

fn water_pipe_draw_active(wp: WaterPipe&, view_proj: gfx::mat4,
                          center: float3, half_extent: f32, time_sec: f32,
                          eye: float3, sun_dir: float3, near_z: f32, far_z: f32,
                          scene_hdr: gfx::Texture, scene_depth: gfx::Texture, sky_cube: gfx::Texture) {
    if !wp.ready { return; }
    gfx::bind(wp.pipe);
    gfx::bind_texture(gfx::FRAGMENT, 0, scene_hdr,   wp.lin_samp);
    gfx::bind_texture(gfx::FRAGMENT, 1, scene_depth, wp.near_smp);
    gfx::bind_texture(gfx::FRAGMENT, 2, sky_cube,    wp.lin_samp);
    gfx::uniforms(gfx::VERTEX, 0, WaterVertUBO {
        view_proj:    view_proj,
        origin_scale: float4 { center.x, center.y, center.z, max(2.0, half_extent) },
        time_cfg:     float4 { time_sec, 0.06, shaders_water::WATER_GRID_N, 0.0 },
    });
    gfx::uniforms(gfx::FRAGMENT, 0, WaterFragUBO {
        eye_near:    float4 { eye.x, eye.y, eye.z, near_z },
        sun_dir_far: float4 { sun_dir.x, sun_dir.y, sun_dir.z, far_z },
        water_color: float4 { 0.03, 0.14, 0.18, time_sec },
        absorb_cfg:  float4 { 0.45, 0.14, 0.06, 1.0 },
    });
    gfx::draw(shaders_water::WATER_GRID_N * shaders_water::WATER_GRID_N * 6);
    wp.draws += 1;
}

fn water_pipe_live_handles(wp: const WaterPipe&) -> i64 {
    var n: i64 = 0;
    if wp.pipe.id != 0 { n += 1; }
    if wp.lin_samp.id != 0 { n += 1; }
    if wp.near_smp.id != 0 { n += 1; }
    return n;
}

fn water_pipe_shutdown(wp: WaterPipe&) {
    if wp.pipe.id != 0 { gfx::release(wp.pipe); wp.pipe = gfx::Pipeline { 0 }; }
    if wp.lin_samp.id != 0 { gfx::release(wp.lin_samp); wp.lin_samp = gfx::Sampler { 0 }; }
    if wp.near_smp.id != 0 { gfx::release(wp.near_smp); wp.near_smp = gfx::Sampler { 0 }; }
    wp.ready = false;
}

// --- 13. AutoExposurePipe: GPU 64-Bin Log-Luminance Histogram + Exponential Eye Adaptation ---
struct AutoExpHistUBO {
    cfg: float4 = float4 { 640.0, 360.0, -8.0, 1.0 / 14.0 },
}

struct AutoExpAdaptUBO {
    cfg:       float4 = float4 { -8.0, 14.0, 0.016, 2.8 },
    clamp_cfg: float4 = float4 { -3.0, 3.0, 0.18, 0.0 },
}

struct AutoExposurePipe {
    hist_cp:    gfx::ComputePipeline = gfx::ComputePipeline { 0 },
    adapt_cp:   gfx::ComputePipeline = gfx::ComputePipeline { 0 },
    hist_buf:   gfx::Buffer          = gfx::Buffer { 0 },
    state_buf:  gfx::Buffer          = gfx::Buffer { 0 },
    lin_samp:   gfx::Sampler         = gfx::Sampler { 0 },
    last_ev:    f32                  = 0.0,
    last_mult:  f32                  = 1.0,
    last_luma:  f32                  = 0.18,
    steps:      i64                  = 0,
    ready:      bool                 = false,
}

fn decode_f32_le_gpu(raw: const u8[:], off: i64) -> f32 {
    let bits = decode_u32_le(raw, off);
    let sign = (bits >> 31) & 1;
    let exp_u = ((bits >> 23) & 255) as i64;
    let frac = (bits & 8388607) as i64;
    if exp_u == 255 || (exp_u == 0 && frac == 0) { return 0.0; }
    let mant: f32 = 1.0 + frac / 8388608.0;
    let two_f: f32 = 2.0;
    let exp_f: f32 = exp_u - 127;
    let v = mant * pow(two_f, exp_f);
    return if sign != 0 { -v } else { v };
}

fn auto_exposure_init(ae: AutoExposurePipe&) -> bool {
    auto_exposure_shutdown(ae);
    ae.hist_cp  = gfx::compute_pipeline(embed_shader("comp", shaders_post::AUTO_EXPOSURE_HIST_CS));
    ae.adapt_cp = gfx::compute_pipeline(embed_shader("comp", shaders_post::AUTO_EXPOSURE_ADAPT_CS));
    let z_h: u32[64] = [0; 64];
    ae.hist_buf  = gfx::buffer(gfx::BUFFER_COMPUTE_READ | gfx::BUFFER_COMPUTE_WRITE, bytes_of(z_h));
    let init_s: float4[1] = [float4 { 0.0, 1.0, 0.18, 0.0 }];
    ae.state_buf = gfx::buffer(gfx::BUFFER_COMPUTE_READ | gfx::BUFFER_COMPUTE_WRITE, bytes_of(init_s));
    ae.lin_samp  = gfx::sampler(gfx::LINEAR, gfx::CLAMP);
    ae.last_ev   = 0.0;
    ae.last_mult = 1.0;
    ae.last_luma = 0.18;
    ae.steps     = 0;
    if auto_exposure_live_handles(ae) < 5 {
        auto_exposure_shutdown(ae);
        return false;
    }
    ae.ready     = true;
    return true;
}

fn auto_exposure_step(ae: AutoExposurePipe&, hdr_tex: gfx::Texture, w: i64, h: i64, dt: f32,
                      min_ev: f32 = -2.5, max_ev: f32 = 2.5) -> f32 {
    if !ae.ready { return 1.0; }
    let z_h: u32[64] = [0; 64];
    let _ = gfx::update_buffer(ae.hist_buf, 0, bytes_of(z_h));
    let rw_h: gfx::Buffer[1] = [ae.hist_buf];
    if gfx::begin_compute(rw_h) {
        gfx::bind(ae.hist_cp);
        gfx::bind_texture(gfx::COMPUTE, 0, hdr_tex, ae.lin_samp);
        gfx::uniforms(gfx::COMPUTE, 0, AutoExpHistUBO {
            cfg: float4 { w, h, -8.0, 1.0 / 14.0 },
        });
        let gx = max(1, ((w + 1) / 2 + 7) / 8);
        let gy = max(1, ((h + 1) / 2 + 7) / 8);
        gfx::dispatch(gx, gy, 1);
        gfx::end_compute();
    }
    let rw_s: gfx::Buffer[1] = [ae.state_buf];
    if gfx::begin_compute(rw_s) {
        gfx::bind(ae.adapt_cp);
        gfx::bind_storage_buffer(gfx::COMPUTE, 0, ae.hist_buf);
        gfx::uniforms(gfx::COMPUTE, 0, AutoExpAdaptUBO {
            cfg: float4 { -8.0, 14.0, clamp(dt, 0.001, 0.25), 3.0 },
            clamp_cfg: float4 { min_ev, max_ev, 0.18, 0.0 },
        });
        gfx::dispatch(1, 1, 1);
        gfx::end_compute();
    }
    var raw: u8[16] = [0; 16];
    if gfx::read_buffer(ae.state_buf, 0, raw[..]) {
        ae.last_ev   = clamp(decode_f32_le_gpu(raw[..], 0), min_ev, max_ev);
        ae.last_mult = clamp(decode_f32_le_gpu(raw[..], 4), 0.125, 8.0);
        ae.last_luma = max(0.0001, decode_f32_le_gpu(raw[..], 8));
    }
    ae.steps += 1;
    return ae.last_mult;
}

fn auto_exposure_live_handles(ae: const AutoExposurePipe&) -> i64 {
    var n: i64 = 0;
    if ae.hist_cp.id != 0 { n += 1; }   if ae.adapt_cp.id != 0 { n += 1; }
    if ae.hist_buf.id != 0 { n += 1; }  if ae.state_buf.id != 0 { n += 1; }
    if ae.lin_samp.id != 0 { n += 1; }
    return n;
}

fn auto_exposure_shutdown(ae: AutoExposurePipe&) {
    if ae.hist_cp.id != 0 { gfx::release(ae.hist_cp); ae.hist_cp = gfx::ComputePipeline { 0 }; }
    if ae.adapt_cp.id != 0 { gfx::release(ae.adapt_cp); ae.adapt_cp = gfx::ComputePipeline { 0 }; }
    if ae.hist_buf.id != 0 { gfx::release(ae.hist_buf); ae.hist_buf = gfx::Buffer { 0 }; }
    if ae.state_buf.id != 0 { gfx::release(ae.state_buf); ae.state_buf = gfx::Buffer { 0 }; }
    if ae.lin_samp.id != 0 { gfx::release(ae.lin_samp); ae.lin_samp = gfx::Sampler { 0 }; }
    ae.ready = false;
}

// --- 14. GroomHairPipe: UE5 Groom Strand Ribbon Expander + Marschner Dual-Lobe Specular (Q1) ---
struct GroomVertUBO {
    view_proj: gfx::mat4 = gfx::mat4_identity,
    eye_cnt:   float4    = float4 { 0.0, 2.0, 4.0, 0.0 },
}

struct GroomFragUBO {
    eye_pos:   float4 = float4 { 0.0, 2.0, 4.0, 0.35 },
    sun_dir:   float4 = float4 { 0.4, 0.8, 0.4, 0.08 },
    base_tint: float4 = float4 { 0.24, 0.14, 0.08, 1.0 },
}

struct GroomHairPipe {
    pipe:      gfx::Pipeline = gfx::Pipeline { 0 },
    seg_buf:   gfx::Buffer   = gfx::Buffer { 0 },
    seg_count: i64           = 0,
    draws:     i64           = 0,
    ready:     bool          = false,
}

fn groom_hair_init(gh: GroomHairPipe&, max_segs: i64 = 1024) -> bool {
    groom_hair_shutdown(gh);
    let pdesc = gfx::PipelineDesc {
        cull: gfx::CULL_NONE, depth_test: true, depth_write: true,
    };
    gh.pipe = gfx::pipeline(embed_shader("vert", shaders_groom::GROOM_HAIR_VS),
                            embed_shader("frag", shaders_groom::GROOM_HAIR_FS), pdesc);
    var z: float4[>..] = [];
    z.resize(max(64, max_segs) * 2, float4 { 0.0, 0.0, 0.0, 0.01 });
    gh.seg_buf   = gfx::buffer(gfx::BUFFER_STORAGE, bytes_of(z));
    gh.seg_count = 0;
    gh.draws     = 0;
    if groom_hair_live_handles(gh) < 2 {
        groom_hair_shutdown(gh);
        return false;
    }
    gh.ready     = true;
    return true;
}

fn groom_hair_upload(gh: GroomHairPipe&, seg_pts: const float4[:]) -> bool {
    if !gh.ready && !groom_hair_init(gh, 1024) { return false; }
    let n = min(seg_pts.len / 2, 1024);
    if n <= 0 { gh.seg_count = 0; return false; }
    let ok = gfx::update_buffer(gh.seg_buf, 0, bytes_of(seg_pts[..(n * 2)]));
    if ok { gh.seg_count = n; }
    return ok;
}

fn groom_hair_draw_active(gh: GroomHairPipe&, view_proj: gfx::mat4, eye: float3, sun: float3) {
    if !gh.ready || gh.seg_count <= 0 { return; }
    gfx::bind(gh.pipe);
    gfx::bind_storage_buffer(gfx::VERTEX, 0, gh.seg_buf);
    gfx::uniforms(gfx::VERTEX, 0, GroomVertUBO {
        view_proj: view_proj,
        eye_cnt:   float4 { eye.x, eye.y, eye.z, gh.seg_count },
    });
    gfx::uniforms(gfx::FRAGMENT, 0, GroomFragUBO {
        eye_pos:   float4 { eye.x, eye.y, eye.z, 0.35 },
        sun_dir:   float4 { sun.x, sun.y, sun.z, 0.08 },
        base_tint: float4 { 0.28, 0.16, 0.09, 1.0 },
    });
    gfx::draw(gh.seg_count * 6);
    gh.draws += 1;
}

fn groom_hair_live_handles(gh: const GroomHairPipe&) -> i64 {
    var n: i64 = 0;
    if gh.pipe.id != 0 { n += 1; }
    if gh.seg_buf.id != 0 { n += 1; }
    return n;
}

fn groom_hair_shutdown(gh: GroomHairPipe&) {
    if gh.pipe.id != 0 { gfx::release(gh.pipe); gh.pipe = gfx::Pipeline { 0 }; }
    if gh.seg_buf.id != 0 { gfx::release(gh.seg_buf); gh.seg_buf = gfx::Buffer { 0 }; }
    gh.seg_count = 0;
    gh.ready = false;
}

// --- 15. SsssPipe: Separable Screen-Space Burley Subsurface Scattering (Q1) ---
struct SsssUBO {
    cfg: float4 = float4 { 640.0, 360.0, 1.0, 0.0 },
}

struct SsssPipe {
    blur_cp:   gfx::ComputePipeline = gfx::ComputePipeline { 0 },
    tmp_tex:   gfx::Texture         = gfx::Texture { 0 },
    out_tex:   gfx::Texture         = gfx::Texture { 0 },
    lin_samp:  gfx::Sampler         = gfx::Sampler { 0 },
    near_samp: gfx::Sampler         = gfx::Sampler { 0 },
    w:         i64                  = 0,
    h:         i64                  = 0,
    passes:    i64                  = 0,
    ready:     bool                 = false,
}

fn ssss_ensure(sp: SsssPipe&, w: i64, h: i64) {
    let tw = max(64, w);
    let th = max(64, h);
    if !sp.ready {
        ssss_shutdown(sp);
        sp.blur_cp   = gfx::compute_pipeline(embed_shader("comp", shaders_post::SSSS_BURLEY_CS));
        sp.lin_samp  = gfx::sampler(gfx::LINEAR, gfx::CLAMP);
        sp.near_samp = gfx::sampler(gfx::NEAREST, gfx::CLAMP);
        if sp.blur_cp.id == 0 || sp.lin_samp.id == 0 || sp.near_samp.id == 0 {
            ssss_shutdown(sp);
            return;
        }
        sp.ready = true;
    }
    if sp.tmp_tex.id != 0 && sp.out_tex.id != 0 && sp.w == tw && sp.h == th { return; }
    if sp.tmp_tex.id != 0 { gfx::release(sp.tmp_tex); sp.tmp_tex = gfx::Texture { 0 }; }
    if sp.out_tex.id != 0 { gfx::release(sp.out_tex); sp.out_tex = gfx::Texture { 0 }; }
    sp.tmp_tex = gfx::texture2d(tw, th, gfx::RGBA16F, gfx::SAMPLED | gfx::COMPUTE_WRITE);
    sp.out_tex = gfx::texture2d(tw, th, gfx::RGBA16F, gfx::SAMPLED | gfx::COMPUTE_WRITE);
    if sp.tmp_tex.id == 0 || sp.out_tex.id == 0 {
        if sp.tmp_tex.id != 0 { gfx::release(sp.tmp_tex); sp.tmp_tex = gfx::Texture { 0 }; }
        if sp.out_tex.id != 0 { gfx::release(sp.out_tex); sp.out_tex = gfx::Texture { 0 }; }
        sp.w = 0; sp.h = 0;
        return;
    }
    sp.w = tw; sp.h = th;
}

fn ssss_apply(sp: SsssPipe&, hdr_in: gfx::Texture, depth_tex: gfx::Texture, w: i64, h: i64) -> gfx::Texture {
    ssss_ensure(sp, w, h);
    if !sp.ready || sp.tmp_tex.id == 0 || sp.out_tex.id == 0 { return hdr_in; }
    let no_bufs: gfx::Buffer[>..] = [];
    let gx = (sp.w + 7) / 8;
    let gy = (sp.h + 7) / 8;
    let o1: gfx::Texture[1] = [sp.tmp_tex];
    if gfx::begin_compute(no_bufs, o1) {
        gfx::bind(sp.blur_cp);
        gfx::bind_texture(gfx::COMPUTE, 0, hdr_in,    sp.lin_samp);
        gfx::bind_texture(gfx::COMPUTE, 1, depth_tex, sp.near_samp);
        gfx::uniforms(gfx::COMPUTE, 0, SsssUBO { cfg: float4 { sp.w, sp.h, 1.0, 0.0 } });
        gfx::dispatch(gx, gy, 1);
        gfx::end_compute();
    }
    let o2: gfx::Texture[1] = [sp.out_tex];
    if gfx::begin_compute(no_bufs, o2) {
        gfx::bind(sp.blur_cp);
        gfx::bind_texture(gfx::COMPUTE, 0, sp.tmp_tex, sp.lin_samp);
        gfx::bind_texture(gfx::COMPUTE, 1, depth_tex,  sp.near_samp);
        gfx::uniforms(gfx::COMPUTE, 0, SsssUBO { cfg: float4 { sp.w, sp.h, 0.0, 1.0 } });
        gfx::dispatch(gx, gy, 1);
        gfx::end_compute();
    }
    sp.passes += 1;
    return sp.out_tex;
}

fn ssss_live_handles(sp: const SsssPipe&) -> i64 {
    var n: i64 = 0;
    if sp.blur_cp.id != 0 { n += 1; }  if sp.tmp_tex.id != 0 { n += 1; }
    if sp.out_tex.id != 0 { n += 1; }  if sp.lin_samp.id != 0 { n += 1; }
    if sp.near_samp.id != 0 { n += 1; }
    return n;
}

fn ssss_shutdown(sp: SsssPipe&) {
    if sp.blur_cp.id != 0 { gfx::release(sp.blur_cp); sp.blur_cp = gfx::ComputePipeline { 0 }; }
    if sp.tmp_tex.id != 0 { gfx::release(sp.tmp_tex); sp.tmp_tex = gfx::Texture { 0 }; }
    if sp.out_tex.id != 0 { gfx::release(sp.out_tex); sp.out_tex = gfx::Texture { 0 }; }
    if sp.lin_samp.id != 0 { gfx::release(sp.lin_samp); sp.lin_samp = gfx::Sampler { 0 }; }
    if sp.near_samp.id != 0 { gfx::release(sp.near_samp); sp.near_samp = gfx::Sampler { 0 }; }
    sp.w = 0; sp.h = 0; sp.ready = false;
}

// --- 16. LandscapePipe: UE5 CDLOD Terrain + 4-Layer Height-Blended PBR Splatting (Q3) ---
struct LandscapeVertUBO {
    view_proj:   gfx::mat4 = gfx::mat4_identity,
    origin_span: float4    = float4 { 0.0, -0.5, 0.0, 48.0 },
    height_cfg:  float4    = float4 { 2.2, 0.08, 32.0, 0.0 },
}

struct LandscapeFragUBO {
    eye_pos: float4 = float4 { 0.0, 3.0, 8.0, 0.0 },
    sun_dir: float4 = float4 { 0.4, 0.8, 0.4, 1.0 },
}

struct LandscapePipe {
    pipe:        gfx::Pipeline = gfx::Pipeline { 0 },
    grass_pipe:  gfx::Pipeline = gfx::Pipeline { 0 },
    draws:       i64           = 0,
    grass_draws: i64           = 0,
    ready:       bool          = false,
}

fn landscape_pipe_init(lp: LandscapePipe&) -> bool {
    landscape_pipe_shutdown(lp);
    let pdesc = gfx::PipelineDesc {
        cull: gfx::CULL_NONE, depth_test: true, depth_write: true,
    };
    lp.pipe       = gfx::pipeline(embed_shader("vert", shaders_landscape::LANDSCAPE_CDLOD_VS),
                                  embed_shader("frag", shaders_landscape::LANDSCAPE_CDLOD_FS), pdesc);
    lp.grass_pipe = gfx::pipeline(embed_shader("vert", shaders_landscape::LANDSCAPE_GRASS_VS),
                                  embed_shader("frag", shaders_landscape::LANDSCAPE_GRASS_FS), pdesc);
    lp.draws       = 0;
    lp.grass_draws = 0;
    if landscape_pipe_live_handles(lp) < 2 {
        landscape_pipe_shutdown(lp);
        return false;
    }
    lp.ready       = true;
    return true;
}

fn landscape_pipe_draw_active(lp: LandscapePipe&, view_proj: gfx::mat4,
                              origin: float3, half_extent: f32, hill_amp: f32,
                              eye: float3, sun_dir: float3, time_sec: f32, draw_grass: bool = false) {
    if !lp.ready { return; }
    gfx::bind(lp.pipe);
    gfx::uniforms(gfx::VERTEX, 0, LandscapeVertUBO {
        view_proj:   view_proj,
        origin_span: float4 { origin.x, origin.y, origin.z, max(4.0, half_extent) },
        height_cfg:  float4 { hill_amp, 0.08, shaders_landscape::LANDSCAPE_GRID_N, 0.0 },
    });
    gfx::uniforms(gfx::FRAGMENT, 0, LandscapeFragUBO {
        eye_pos: float4 { eye.x, eye.y, eye.z, time_sec },
        sun_dir: float4 { sun_dir.x, sun_dir.y, sun_dir.z, 1.0 },
    });
    gfx::draw(shaders_landscape::LANDSCAPE_GRID_N * shaders_landscape::LANDSCAPE_GRID_N * 6);
    lp.draws += 1;
    if draw_grass && lp.grass_pipe.id != 0 {
        gfx::bind(lp.grass_pipe);
        gfx::uniforms(gfx::VERTEX, 0, LandscapeVertUBO {
            view_proj:   view_proj,
            origin_span: float4 { origin.x, origin.y, origin.z, max(4.0, half_extent) },
            height_cfg:  float4 { hill_amp, 0.08, time_sec, 0.42 },
        });
        gfx::uniforms(gfx::FRAGMENT, 0, LandscapeFragUBO {
            eye_pos: float4 { eye.x, eye.y, eye.z, time_sec },
            sun_dir: float4 { sun_dir.x, sun_dir.y, sun_dir.z, 1.0 },
        });
        gfx::draw(shaders_landscape::LANDSCAPE_GRASS_COUNT * 3);
        lp.grass_draws += 1;
    }
}

fn landscape_pipe_live_handles(lp: const LandscapePipe&) -> i64 {
    var n: i64 = 0;
    if lp.pipe.id != 0 { n += 1; }
    if lp.grass_pipe.id != 0 { n += 1; }
    return n;
}

fn landscape_pipe_shutdown(lp: LandscapePipe&) {
    if lp.pipe.id != 0 { gfx::release(lp.pipe); lp.pipe = gfx::Pipeline { 0 }; }
    if lp.grass_pipe.id != 0 { gfx::release(lp.grass_pipe); lp.grass_pipe = gfx::Pipeline { 0 }; }
    lp.ready = false;
}

// --- 17. DecalAreaPipe: Deferred Screen-Space Decal Boxes + Physical RectLight Area Lights (R1) ---
struct DecalAreaUBO {
    cam_fwd:    float4 = float4 { 0.0, 0.0, -1.0, 0.5 },
    cam_right:  float4 = float4 { 1.0, 0.0, 0.0, 1.77 },
    cam_up:     float4 = float4 { 0.0, 1.0, 0.0, 0.0 },
    eye_near:   float4 = float4 { 0.0, 2.0, 5.0, 0.1 },
    screen_cfg: float4 = float4 { 640.0, 360.0, 280.0, 0.0 },
}

struct DecalAreaPipe {
    cp:          gfx::ComputePipeline = gfx::ComputePipeline { 0 },
    decal_buf:   gfx::Buffer          = gfx::Buffer { 0 },
    rlight_buf:  gfx::Buffer          = gfx::Buffer { 0 },
    out_tex:     gfx::Texture         = gfx::Texture { 0 },
    lin_samp:    gfx::Sampler         = gfx::Sampler { 0 },
    near_samp:   gfx::Sampler         = gfx::Sampler { 0 },
    decal_count: i64                  = 0,
    light_count: i64                  = 0,
    w:           i64                  = 0,
    h:           i64                  = 0,
    passes:      i64                  = 0,
    ready:       bool                 = false,
}

fn decal_area_ensure(da: DecalAreaPipe&, w: i64, h: i64) {
    let tw = max(64, w);
    let th = max(64, h);
    if !da.ready {
        decal_area_shutdown(da);
        da.cp = gfx::compute_pipeline(embed_shader("comp", shaders_decal_area::DECAL_AREA_CS));
        var zd: float4[>..] = []; zd.resize(shaders_decal_area::MAX_DECAL_BOXES * 3, float4 { 0.0, 0.0, 0.0, 0.0 });
        var zl: float4[>..] = []; zl.resize(shaders_decal_area::MAX_RECT_LIGHTS * 4, float4 { 0.0, 0.0, 0.0, 0.0 });
        da.decal_buf  = gfx::buffer(gfx::BUFFER_COMPUTE_READ, bytes_of(zd));
        da.rlight_buf = gfx::buffer(gfx::BUFFER_COMPUTE_READ, bytes_of(zl));
        da.lin_samp   = gfx::sampler(gfx::LINEAR, gfx::CLAMP);
        da.near_samp  = gfx::sampler(gfx::NEAREST, gfx::CLAMP);
        if da.cp.id == 0 || da.decal_buf.id == 0 || da.rlight_buf.id == 0
            || da.lin_samp.id == 0 || da.near_samp.id == 0 {
            decal_area_shutdown(da);
            return;
        }
        da.ready = true;
    }
    if da.out_tex.id != 0 && da.w == tw && da.h == th { return; }
    if da.out_tex.id != 0 { gfx::release(da.out_tex); da.out_tex = gfx::Texture { 0 }; }
    da.out_tex = gfx::texture2d(tw, th, gfx::RGBA16F, gfx::SAMPLED | gfx::COMPUTE_WRITE);
    if da.out_tex.id == 0 {
        da.w = 0; da.h = 0;
        return;
    }
    da.w = tw; da.h = th;
}

fn decal_area_upload(da: DecalAreaPipe&, decals: const float4[:], rect_lights: const float4[:]) -> bool {
    decal_area_ensure(da, max(64, da.w), max(64, da.h));
    if !da.ready { return false; }
    let dc = min(decals.len / 3, shaders_decal_area::MAX_DECAL_BOXES);
    let lc = min(rect_lights.len / 4, shaders_decal_area::MAX_RECT_LIGHTS);
    if dc > 0 { let _ = gfx::update_buffer(da.decal_buf, 0, bytes_of(decals[..(dc * 3)])); }
    if lc > 0 { let _ = gfx::update_buffer(da.rlight_buf, 0, bytes_of(rect_lights[..(lc * 4)])); }
    da.decal_count = dc;
    da.light_count = lc;
    return true;
}

fn decal_area_apply(da: DecalAreaPipe&, hdr_in: gfx::Texture, depth_tex: gfx::Texture,
                    norm_rough: gfx::Texture, alb_metal: gfx::Texture, w: i64, h: i64,
                    eye: float3, fwd: float3, right: float3, up: float3,
                    tan_hf: f32, aspect: f32, near_z: f32, far_z: f32) -> gfx::Texture {
    decal_area_ensure(da, w, h);
    if !da.ready || da.out_tex.id == 0 || (da.decal_count <= 0 && da.light_count <= 0) { return hdr_in; }
    let no_bufs: gfx::Buffer[>..] = [];
    let out_t: gfx::Texture[1] = [da.out_tex];
    if gfx::begin_compute(no_bufs, out_t) {
        gfx::bind(da.cp);
        gfx::bind_texture(gfx::COMPUTE, 0, hdr_in,     da.lin_samp);
        gfx::bind_texture(gfx::COMPUTE, 1, depth_tex,  da.near_samp);
        gfx::bind_texture(gfx::COMPUTE, 2, norm_rough, da.near_samp);
        gfx::bind_texture(gfx::COMPUTE, 3, alb_metal,  da.near_samp);
        gfx::bind_storage_buffer(gfx::COMPUTE, 0, da.decal_buf);
        gfx::bind_storage_buffer(gfx::COMPUTE, 1, da.rlight_buf);
        gfx::uniforms(gfx::COMPUTE, 0, DecalAreaUBO {
            cam_fwd:    float4 { fwd.x, fwd.y, fwd.z, tan_hf },
            cam_right:  float4 { right.x, right.y, right.z, aspect },
            cam_up:     float4 { up.x, up.y, up.z, da.decal_count },
            eye_near:   float4 { eye.x, eye.y, eye.z, near_z },
            screen_cfg: float4 { da.w, da.h, far_z, da.light_count },
        });
        gfx::dispatch((da.w + 7) / 8, (da.h + 7) / 8, 1);
        gfx::end_compute();
    }
    da.passes += 1;
    return da.out_tex;
}

fn decal_area_live_handles(da: const DecalAreaPipe&) -> i64 {
    var n: i64 = 0;
    if da.cp.id != 0 { n += 1; }         if da.decal_buf.id != 0 { n += 1; }
    if da.rlight_buf.id != 0 { n += 1; } if da.out_tex.id != 0 { n += 1; }
    if da.lin_samp.id != 0 { n += 1; }   if da.near_samp.id != 0 { n += 1; }
    return n;
}

fn decal_area_shutdown(da: DecalAreaPipe&) {
    if da.cp.id != 0 { gfx::release(da.cp); da.cp = gfx::ComputePipeline { 0 }; }
    if da.decal_buf.id != 0 { gfx::release(da.decal_buf); da.decal_buf = gfx::Buffer { 0 }; }
    if da.rlight_buf.id != 0 { gfx::release(da.rlight_buf); da.rlight_buf = gfx::Buffer { 0 }; }
    if da.out_tex.id != 0 { gfx::release(da.out_tex); da.out_tex = gfx::Texture { 0 }; }
    if da.lin_samp.id != 0 { gfx::release(da.lin_samp); da.lin_samp = gfx::Sampler { 0 }; }
    if da.near_samp.id != 0 { gfx::release(da.near_samp); da.near_samp = gfx::Sampler { 0 }; }
    da.w = 0; da.h = 0; da.decal_count = 0; da.light_count = 0; da.ready = false;
}

// --- 18. OitPipe: Weighted Blended Order-Independent Transparency (McGuire-Bavoil, R2) ---
struct OitVertUBO {
    view_proj: gfx::mat4 = gfx::mat4_identity,
    cam_right: float4    = float4 { 1.0, 0.0, 0.0, 0.0 },
    cam_up:    float4    = float4 { 0.0, 1.0, 0.0, 0.0 },
}

struct OitResUBO {
    dims: float4 = float4 { 640.0, 360.0, 0.0, 0.0 },
}

struct OitPipe {
    accum_pipe: gfx::Pipeline        = gfx::Pipeline { 0 },
    resolve_cp: gfx::ComputePipeline = gfx::ComputePipeline { 0 },
    quad_buf:   gfx::Buffer          = gfx::Buffer { 0 },
    accum_tex:  gfx::Texture         = gfx::Texture { 0 },
    reveal_tex: gfx::Texture         = gfx::Texture { 0 },
    out_tex:    gfx::Texture         = gfx::Texture { 0 },
    lin_samp:   gfx::Sampler         = gfx::Sampler { 0 },
    quad_count: i64                  = 0,
    dw:         i64                  = 0,
    dh:         i64                  = 0,
    w:          i64                  = 0,
    h:          i64                  = 0,
    passes:     i64                  = 0,
    ready:      bool                 = false,
}

fn oit_ensure(op: OitPipe&, dw: i64, dh: i64, w: i64, h: i64) {
    let tdw = max(64, dw);
    let tdh = max(64, dh);
    let tw = max(64, w);
    let th = max(64, h);
    if !op.ready {
        oit_shutdown(op);
        let pdesc = gfx::PipelineDesc {
            cull: gfx::CULL_NONE, depth_test: true, depth_write: false, blend: gfx::BLEND_ADD,
        };
        op.accum_pipe = gfx::pipeline(embed_shader("vert", shaders_oit::OIT_ACCUM_VS),
                                      embed_shader("frag", shaders_oit::OIT_ACCUM_FS), pdesc);
        op.resolve_cp = gfx::compute_pipeline(embed_shader("comp", shaders_oit::OIT_RESOLVE_CS));
        var zq: float4[>..] = []; zq.resize(64 * 2, float4 { 0.0, 0.0, 0.0, 0.0 });
        op.quad_buf = gfx::buffer(gfx::BUFFER_STORAGE, bytes_of(zq));
        op.lin_samp = gfx::sampler(gfx::LINEAR, gfx::CLAMP);
        if op.accum_pipe.id == 0 || op.resolve_cp.id == 0 || op.quad_buf.id == 0 || op.lin_samp.id == 0 {
            oit_shutdown(op);
            return;
        }
        op.ready = true;
    }
    if op.accum_tex.id == 0 || op.reveal_tex.id == 0 || op.dw != tdw || op.dh != tdh {
        if op.accum_tex.id != 0  { gfx::release(op.accum_tex);  op.accum_tex  = gfx::Texture { 0 }; }
        if op.reveal_tex.id != 0 { gfx::release(op.reveal_tex); op.reveal_tex = gfx::Texture { 0 }; }
        op.accum_tex  = gfx::texture2d(tdw, tdh, gfx::RGBA16F, gfx::SAMPLED | gfx::COLOR_TARGET);
        op.reveal_tex = gfx::texture2d(tdw, tdh, gfx::RGBA16F, gfx::SAMPLED | gfx::COLOR_TARGET);
        if op.accum_tex.id == 0 || op.reveal_tex.id == 0 {
            if op.accum_tex.id != 0  { gfx::release(op.accum_tex);  op.accum_tex  = gfx::Texture { 0 }; }
            if op.reveal_tex.id != 0 { gfx::release(op.reveal_tex); op.reveal_tex = gfx::Texture { 0 }; }
            op.dw = 0; op.dh = 0;
            return;
        }
        op.dw = tdw; op.dh = tdh;
    }
    if op.out_tex.id == 0 || op.w != tw || op.h != th {
        if op.out_tex.id != 0 { gfx::release(op.out_tex); op.out_tex = gfx::Texture { 0 }; }
        op.out_tex = gfx::texture2d(tw, th, gfx::RGBA16F, gfx::SAMPLED | gfx::COMPUTE_WRITE);
        if op.out_tex.id == 0 {
            op.w = 0; op.h = 0;
            return;
        }
        op.w = tw; op.h = th;
    }
}

fn oit_upload_quads(op: OitPipe&, quads: const float4[:]) -> bool {
    oit_ensure(op, max(64, op.dw), max(64, op.dh), max(64, op.w), max(64, op.h));
    if !op.ready { return false; }
    let n = min(quads.len / 2, 64);
    if n > 0 { let _ = gfx::update_buffer(op.quad_buf, 0, bytes_of(quads[..(n * 2)])); }
    op.quad_count = n;
    return n > 0;
}

fn oit_render_and_resolve(op: OitPipe&, hdr_in: gfx::Texture, depth_tex: gfx::Texture,
                          view_proj: gfx::mat4, cam_r: float3, cam_u: float3,
                          dw: i64, dh: i64, w: i64, h: i64, time_sec: f32) -> gfx::Texture {
    oit_ensure(op, dw, dh, w, h);
    if !op.ready || op.quad_count <= 0 || op.accum_tex.id == 0 || op.reveal_tex.id == 0 || op.out_tex.id == 0 { return hdr_in; }
    var pd = gfx::PassDesc { clear_color: true, clear_depth: false };
    pd.color[0] = op.accum_tex;
    pd.color[1] = op.reveal_tex;
    pd.depth = depth_tex;
    if gfx::begin_pass(pd) {
        gfx::bind(op.accum_pipe);
        gfx::bind_storage_buffer(gfx::VERTEX, 0, op.quad_buf);
        gfx::uniforms(gfx::VERTEX, 0, OitVertUBO {
            view_proj: view_proj,
            cam_right: float4 { cam_r.x, cam_r.y, cam_r.z, op.quad_count },
            cam_up:    float4 { cam_u.x, cam_u.y, cam_u.z, time_sec },
        });
        gfx::draw(op.quad_count * 6);
        gfx::end_pass();
    }
    let no_bufs: gfx::Buffer[>..] = [];
    let out_t: gfx::Texture[1] = [op.out_tex];
    if gfx::begin_compute(no_bufs, out_t) {
        gfx::bind(op.resolve_cp);
        gfx::bind_texture(gfx::COMPUTE, 0, hdr_in,        op.lin_samp);
        gfx::bind_texture(gfx::COMPUTE, 1, op.accum_tex,  op.lin_samp);
        gfx::bind_texture(gfx::COMPUTE, 2, op.reveal_tex, op.lin_samp);
        gfx::uniforms(gfx::COMPUTE, 0, OitResUBO { dims: float4 { op.w, op.h, 0.0, 0.0 } });
        gfx::dispatch((op.w + 7) / 8, (op.h + 7) / 8, 1);
        gfx::end_compute();
    }
    op.passes += 1;
    return op.out_tex;
}

fn oit_live_handles(op: const OitPipe&) -> i64 {
    var n: i64 = 0;
    if op.accum_pipe.id != 0 { n += 1; } if op.resolve_cp.id != 0 { n += 1; }
    if op.quad_buf.id != 0 { n += 1; }   if op.accum_tex.id != 0 { n += 1; }
    if op.reveal_tex.id != 0 { n += 1; } if op.out_tex.id != 0 { n += 1; }
    if op.lin_samp.id != 0 { n += 1; }
    return n;
}

fn oit_shutdown(op: OitPipe&) {
    if op.accum_pipe.id != 0 { gfx::release(op.accum_pipe); op.accum_pipe = gfx::Pipeline { 0 }; }
    if op.resolve_cp.id != 0 { gfx::release(op.resolve_cp); op.resolve_cp = gfx::ComputePipeline { 0 }; }
    if op.quad_buf.id != 0 { gfx::release(op.quad_buf); op.quad_buf = gfx::Buffer { 0 }; }
    if op.accum_tex.id != 0 { gfx::release(op.accum_tex); op.accum_tex = gfx::Texture { 0 }; }
    if op.reveal_tex.id != 0 { gfx::release(op.reveal_tex); op.reveal_tex = gfx::Texture { 0 }; }
    if op.out_tex.id != 0 { gfx::release(op.out_tex); op.out_tex = gfx::Texture { 0 }; }
    if op.lin_samp.id != 0 { gfx::release(op.lin_samp); op.lin_samp = gfx::Sampler { 0 }; }
    op.dw = 0; op.dh = 0; op.w = 0; op.h = 0; op.quad_count = 0; op.ready = false;
}

// --- 19. PathTracerPipe: GPU Compute Two-Level TLAS/BLAS + 3-Bounce Monte Carlo Reference Path Tracer (S1 + T1) ---
struct PathTraceUBO {
    cam_fwd:     float4 = float4 { 0.0, 0.0, -1.0, 0.5 },
    cam_right:   float4 = float4 { 1.0, 0.0, 0.0, 1.77 },
    cam_up:      float4 = float4 { 0.0, 1.0, 0.0, 3.0 },
    eye_frame:   float4 = float4 { 0.0, 2.0, 6.0, 0.0 },
    screen_cfg:  float4 = float4 { 320.0, 180.0, 0.0, 0.0 },
    sun_dir_int: float4 = float4 { 0.4, 0.8, 0.4, 2.0 },
    tlas_cfg:    float4 = float4 { 0.0, 0.0, 0.0, 0.0 },
}

struct PathTracerPipe {
    pt_cp:      gfx::ComputePipeline = gfx::ComputePipeline { 0 },
    node_buf:   gfx::Buffer          = gfx::Buffer { 0 },
    tri_buf:    gfx::Buffer          = gfx::Buffer { 0 },
    tlas_buf:   gfx::Buffer          = gfx::Buffer { 0 },
    accum_a:    gfx::Texture         = gfx::Texture { 0 },
    accum_b:    gfx::Texture         = gfx::Texture { 0 },
    near_samp:  gfx::Sampler         = gfx::Sampler { 0 },
    node_count: i64                  = 0,
    tri_count:  i64                  = 0,
    tlas_count: i64                  = 0,
    w:          i64                  = 0,
    h:          i64                  = 0,
    frame_idx:  i64                  = 0,
    flip:       bool                 = false,
    passes:     i64                  = 0,
    ready:      bool                 = false,
}

fn path_tracer_ensure(pt: PathTracerPipe&, w: i64, h: i64) {
    let tw = max(64, w);
    let th = max(64, h);
    if !pt.ready {
        path_tracer_shutdown(pt);
        pt.pt_cp = gfx::compute_pipeline(embed_shader("comp", shaders_pathtrace::PATH_TRACE_CS));
        var zn: bvh_gpu::GpuBvhNode[>..]      = []; zn.resize(bvh_gpu::MAX_BVH_NODES,      bvh_gpu::GpuBvhNode { .. });
        var zt: bvh_gpu::GpuBvhTri[>..]       = []; zt.resize(bvh_gpu::MAX_BVH_TRIS,       bvh_gpu::GpuBvhTri { .. });
        var zi: bvh_gpu::GpuTlasInstance[>..] = []; zi.resize(bvh_gpu::MAX_TLAS_INSTANCES, bvh_gpu::GpuTlasInstance { .. });
        pt.node_buf  = gfx::buffer(gfx::BUFFER_COMPUTE_READ, bytes_of(zn));
        pt.tri_buf   = gfx::buffer(gfx::BUFFER_COMPUTE_READ, bytes_of(zt));
        pt.tlas_buf  = gfx::buffer(gfx::BUFFER_COMPUTE_READ, bytes_of(zi));
        pt.near_samp = gfx::sampler(gfx::NEAREST, gfx::CLAMP);
        if pt.pt_cp.id == 0 || pt.node_buf.id == 0 || pt.tri_buf.id == 0
            || pt.tlas_buf.id == 0 || pt.near_samp.id == 0 {
            path_tracer_shutdown(pt);
            return;
        }
        pt.ready = true;
    }
    if pt.accum_a.id == 0 || pt.accum_b.id == 0 || pt.w != tw || pt.h != th {
        if pt.accum_a.id != 0 { gfx::release(pt.accum_a); pt.accum_a = gfx::Texture { 0 }; }
        if pt.accum_b.id != 0 { gfx::release(pt.accum_b); pt.accum_b = gfx::Texture { 0 }; }
        pt.accum_a = gfx::texture2d(tw, th, gfx::RGBA16F, gfx::SAMPLED | gfx::COMPUTE_WRITE);
        pt.accum_b = gfx::texture2d(tw, th, gfx::RGBA16F, gfx::SAMPLED | gfx::COMPUTE_WRITE);
        if pt.accum_a.id == 0 || pt.accum_b.id == 0 {
            if pt.accum_a.id != 0 { gfx::release(pt.accum_a); pt.accum_a = gfx::Texture { 0 }; }
            if pt.accum_b.id != 0 { gfx::release(pt.accum_b); pt.accum_b = gfx::Texture { 0 }; }
            pt.w = 0; pt.h = 0;
            return;
        }
        pt.w = tw; pt.h = th;
        pt.frame_idx = 0;
    }
}

fn path_tracer_upload_scene(pt: PathTracerPipe&, sc: const bvh_gpu::BvhScene&) -> bool {
    path_tracer_ensure(pt, max(64, pt.w), max(64, pt.h));
    if !pt.ready || sc.nodes.len <= 0 || sc.tris.len <= 0 { return false; }
    let nc = min(sc.nodes.len, bvh_gpu::MAX_BVH_NODES);
    let tc = min(sc.tris.len,  bvh_gpu::MAX_BVH_TRIS);
    let ok_n = gfx::update_buffer(pt.node_buf, 0, bytes_of(sc.nodes[..nc]));
    let ok_t = gfx::update_buffer(pt.tri_buf,  0, bytes_of(sc.tris[..tc]));
    pt.node_count = nc;
    pt.tri_count  = tc;
    pt.tlas_count = 0;
    pt.frame_idx  = 0;
    return ok_n && ok_t;
}

fn path_tracer_upload_tlas(pt: PathTracerPipe&, ts: const bvh_gpu::TlasScene&) -> bool {
    path_tracer_ensure(pt, max(64, pt.w), max(64, pt.h));
    if !pt.ready || ts.nodes.len <= 0 || ts.tris.len <= 0 || ts.instances.len <= 0 { return false; }
    let nc = min(ts.nodes.len,     bvh_gpu::MAX_BVH_NODES);
    let tc = min(ts.tris.len,      bvh_gpu::MAX_BVH_TRIS);
    let ic = min(ts.instances.len, bvh_gpu::MAX_TLAS_INSTANCES);
    let ok_n = gfx::update_buffer(pt.node_buf, 0, bytes_of(ts.nodes[..nc]));
    let ok_t = gfx::update_buffer(pt.tri_buf,  0, bytes_of(ts.tris[..tc]));
    let ok_i = gfx::update_buffer(pt.tlas_buf, 0, bytes_of(ts.instances[..ic]));
    pt.node_count = nc;
    pt.tri_count  = tc;
    pt.tlas_count = ic;
    pt.frame_idx  = 0;
    return ok_n && ok_t && ok_i;
}

fn path_tracer_step(pt: PathTracerPipe&, w: i64, h: i64,
                    eye: float3, fwd: float3, right: float3, up: float3,
                    tan_hf: f32, aspect: f32, sun_dir: float3, sun_intensity: f32,
                    max_bounces: i64 = 3) -> gfx::Texture {
    path_tracer_ensure(pt, w, h);
    if !pt.ready || pt.accum_a.id == 0 || pt.accum_b.id == 0 || pt.node_count <= 0 || pt.tri_count <= 0 { return pt.accum_a; }
    let prev_tex = if pt.flip { pt.accum_b } else { pt.accum_a };
    let dst_tex  = if pt.flip { pt.accum_a } else { pt.accum_b };
    let bounces  = bvh_gpu::clamp_pt_bounces(max_bounces);
    let no_bufs: gfx::Buffer[>..] = [];
    let out_t: gfx::Texture[1] = [dst_tex];
    gfx::push_debug_group("UE5_GPU_PathTracer");
    if gfx::begin_compute(no_bufs, out_t) {
        gfx::bind(pt.pt_cp);
        gfx::bind_texture(gfx::COMPUTE, 0, prev_tex, pt.near_samp);
        gfx::bind_storage_buffer(gfx::COMPUTE, 0, pt.node_buf);
        gfx::bind_storage_buffer(gfx::COMPUTE, 1, pt.tri_buf);
        gfx::bind_storage_buffer(gfx::COMPUTE, 2, pt.tlas_buf);
        gfx::uniforms(gfx::COMPUTE, 0, PathTraceUBO {
            cam_fwd:     float4 { fwd.x, fwd.y, fwd.z, tan_hf },
            cam_right:   float4 { right.x, right.y, right.z, aspect },
            cam_up:      float4 { up.x, up.y, up.z, bounces },
            eye_frame:   float4 { eye.x, eye.y, eye.z, pt.frame_idx },
            screen_cfg:  float4 { pt.w, pt.h, pt.node_count, pt.tri_count },
            sun_dir_int: float4 { sun_dir.x, sun_dir.y, sun_dir.z, max(0.5, sun_intensity) },
            tlas_cfg:    float4 { pt.tlas_count, 0.0, 0.0, 0.0 },
        });
        gfx::dispatch((pt.w + 7) / 8, (pt.h + 7) / 8, 1);
        gfx::end_compute();
    }
    gfx::pop_debug_group();
    pt.flip = !pt.flip;
    pt.frame_idx += 1;
    pt.passes += 1;
    return dst_tex;
}

fn path_tracer_live_handles(pt: const PathTracerPipe&) -> i64 {
    var n: i64 = 0;
    if pt.pt_cp.id != 0 { n += 1; }     if pt.node_buf.id != 0 { n += 1; }
    if pt.tri_buf.id != 0 { n += 1; }   if pt.tlas_buf.id != 0 { n += 1; }
    if pt.accum_a.id != 0 { n += 1; }   if pt.accum_b.id != 0 { n += 1; }
    if pt.near_samp.id != 0 { n += 1; }
    return n;
}

fn path_tracer_shutdown(pt: PathTracerPipe&) {
    if pt.pt_cp.id != 0 { gfx::release(pt.pt_cp); pt.pt_cp = gfx::ComputePipeline { 0 }; }
    if pt.node_buf.id != 0 { gfx::release(pt.node_buf); pt.node_buf = gfx::Buffer { 0 }; }
    if pt.tri_buf.id != 0 { gfx::release(pt.tri_buf); pt.tri_buf = gfx::Buffer { 0 }; }
    if pt.tlas_buf.id != 0 { gfx::release(pt.tlas_buf); pt.tlas_buf = gfx::Buffer { 0 }; }
    if pt.accum_a.id != 0 { gfx::release(pt.accum_a); pt.accum_a = gfx::Texture { 0 }; }
    if pt.accum_b.id != 0 { gfx::release(pt.accum_b); pt.accum_b = gfx::Texture { 0 }; }
    if pt.near_samp.id != 0 { gfx::release(pt.near_samp); pt.near_samp = gfx::Sampler { 0 }; }
    pt.w = 0; pt.h = 0; pt.node_count = 0; pt.tri_count = 0; pt.tlas_count = 0; pt.frame_idx = 0; pt.ready = false;
}

// --- Wave H: Hillaire 4-LUT Physical Atmosphere + Volumetric Clouds GPU Pipe ---

struct SkyLutUBO {
    rayleigh_h: float4,
    mie_cfg:    float4,
    ozone_alt:  float4,
    sun_cov:    float4,
    cloud_time: float4,
}

struct SkyLutPipe {
    trans_cp:   gfx::ComputePipeline = gfx::ComputePipeline { 0 },
    ms_cp:      gfx::ComputePipeline = gfx::ComputePipeline { 0 },
    skyview_cp: gfx::ComputePipeline = gfx::ComputePipeline { 0 },
    trans_lut:  gfx::Texture         = gfx::Texture { 0 },
    ms_lut:     gfx::Texture         = gfx::Texture { 0 },
    skyview:    gfx::Texture         = gfx::Texture { 0 },
    lin_samp:   gfx::Sampler         = gfx::Sampler { 0 },
    updates:    i64                  = 0,
    ready:      bool                 = false,
}

fn sky_lut_live_handles(s: const SkyLutPipe&) -> i64 {
    var n: i64 = 0;
    if s.trans_cp.id != 0 { n += 1; }   if s.ms_cp.id != 0 { n += 1; }
    if s.skyview_cp.id != 0 { n += 1; } if s.trans_lut.id != 0 { n += 1; }
    if s.ms_lut.id != 0 { n += 1; }     if s.skyview.id != 0 { n += 1; }
    if s.lin_samp.id != 0 { n += 1; }
    return n;
}

fn sky_lut_shutdown(s: SkyLutPipe&) {
    if s.trans_cp.id != 0   { gfx::release(s.trans_cp);   s.trans_cp   = gfx::ComputePipeline { 0 }; }
    if s.ms_cp.id != 0      { gfx::release(s.ms_cp);      s.ms_cp      = gfx::ComputePipeline { 0 }; }
    if s.skyview_cp.id != 0 { gfx::release(s.skyview_cp); s.skyview_cp = gfx::ComputePipeline { 0 }; }
    if s.trans_lut.id != 0  { gfx::release(s.trans_lut);  s.trans_lut  = gfx::Texture { 0 }; }
    if s.ms_lut.id != 0     { gfx::release(s.ms_lut);     s.ms_lut     = gfx::Texture { 0 }; }
    if s.skyview.id != 0    { gfx::release(s.skyview);    s.skyview    = gfx::Texture { 0 }; }
    if s.lin_samp.id != 0   { gfx::release(s.lin_samp);   s.lin_samp   = gfx::Sampler { 0 }; }
    s.updates = 0;
    s.ready = false;
}

fn sky_lut_init(s: SkyLutPipe&) -> bool {
    sky_lut_shutdown(s);
    s.trans_cp   = gfx::compute_pipeline(embed_shader("comp", shaders_env::SKY_TRANSMITTANCE_CS));
    s.ms_cp      = gfx::compute_pipeline(embed_shader("comp", shaders_env::SKY_MULTISCATTER_CS));
    s.skyview_cp = gfx::compute_pipeline(embed_shader("comp", shaders_env::SKY_VIEW_CLOUD_CS));
    let u = gfx::SAMPLED | gfx::COMPUTE_WRITE;
    s.trans_lut = gfx::texture2d(sky_lut::TRANSMIT_W, sky_lut::TRANSMIT_H, gfx::RGBA16F, u);
    s.ms_lut    = gfx::texture2d(sky_lut::MULTISCAT_DIM, sky_lut::MULTISCAT_DIM, gfx::RGBA16F, u);
    s.skyview   = gfx::texture2d(sky_lut::SKYVIEW_W, sky_lut::SKYVIEW_H, gfx::RGBA16F, u);
    s.lin_samp  = gfx::sampler(gfx::LINEAR, gfx::CLAMP);
    if sky_lut_live_handles(s) < 7 {
        sky_lut_shutdown(s);
        return false;
    }
    s.ready = true;
    return true;
}

fn sky_lut_update(s: SkyLutPipe&, p: const sky_lut::AtmosphereParams&) -> bool {
    if !s.ready { return false; }
    let ubo = SkyLutUBO {
        rayleigh_h: float4 { p.rayleigh_scatter.x, p.rayleigh_scatter.y, p.rayleigh_scatter.z, p.rayleigh_scale_h },
        mie_cfg:    float4 { p.mie_scatter, p.mie_extinct, p.mie_scale_h, p.mie_g },
        ozone_alt:  float4 { p.ozone_absorb.x, p.ozone_absorb.y, p.ozone_absorb.z, p.cam_altitude_km },
        sun_cov:    float4 { p.sun_dir.x, p.sun_dir.y, p.sun_dir.z, p.cloud_coverage },
        cloud_time: float4 { p.cloud_base_km, p.cloud_top_km, p.sun_illuminance, p.time_sec },
    };
    let no_b: gfx::Buffer[>..] = [];
    if gfx::begin_compute(no_b, [s.trans_lut]) {
        gfx::bind(s.trans_cp);
        gfx::uniforms(gfx::COMPUTE, 0, ubo);
        gfx::dispatch((sky_lut::TRANSMIT_W + 7) / 8, (sky_lut::TRANSMIT_H + 7) / 8, 1);
        gfx::end_compute();
    }
    if gfx::begin_compute(no_b, [s.ms_lut]) {
        gfx::bind(s.ms_cp);
        gfx::bind_texture(gfx::COMPUTE, 0, s.trans_lut, s.lin_samp);
        gfx::uniforms(gfx::COMPUTE, 0, ubo);
        gfx::dispatch((sky_lut::MULTISCAT_DIM + 7) / 8, (sky_lut::MULTISCAT_DIM + 7) / 8, 1);
        gfx::end_compute();
    }
    if gfx::begin_compute(no_b, [s.skyview]) {
        gfx::bind(s.skyview_cp);
        gfx::bind_texture(gfx::COMPUTE, 0, s.trans_lut, s.lin_samp);
        gfx::bind_texture(gfx::COMPUTE, 1, s.ms_lut, s.lin_samp);
        gfx::uniforms(gfx::COMPUTE, 0, ubo);
        gfx::dispatch((sky_lut::SKYVIEW_W + 7) / 8, (sky_lut::SKYVIEW_H + 7) / 8, 1);
        gfx::end_compute();
    }
    s.updates += 1;
    return true;
}

// --- Wave H: Live GPU Streaming Nanite Page Pool + Page-Table SSBO ---

struct NaniteStreamGpuPipe {
    page_pool_buf:  gfx::Buffer = gfx::Buffer { 0 }, // fixed-capacity GPU cluster vertex page pool
    page_table_buf: gfx::Buffer = gfx::Buffer { 0 }, // logical page -> resident GPU slot (or pinned root!)
    slot_cap:       i64         = 0,
    page_stride_b:  i64         = 4096,
    uploads_total:  i64         = 0,
    ready:          bool        = false,
}

fn nanite_stream_gpu_live_handles(p: const NaniteStreamGpuPipe&) -> i64 {
    var n: i64 = 0;
    if p.page_pool_buf.id != 0 { n += 1; }
    if p.page_table_buf.id != 0 { n += 1; }
    return n;
}

fn nanite_stream_gpu_shutdown(p: NaniteStreamGpuPipe&) {
    if p.page_pool_buf.id != 0  { gfx::release(p.page_pool_buf);  p.page_pool_buf  = gfx::Buffer { 0 }; }
    if p.page_table_buf.id != 0 { gfx::release(p.page_table_buf); p.page_table_buf = gfx::Buffer { 0 }; }
    p.slot_cap = 0;
    p.uploads_total = 0;
    p.ready = false;
}

fn nanite_stream_gpu_init(p: NaniteStreamGpuPipe&, slot_cap: i64 = 16, page_stride_b: i64 = 4096) -> bool {
    nanite_stream_gpu_shutdown(p);
    let sc = clamp(slot_cap, 2, 128);
    let ps = clamp(page_stride_b, 256, 65536);
    var pool_z: u8[>..] = [];
    pool_z.resize(sc * ps, 0);
    var pt_z: i32[>..] = [];
    pt_z.resize(nanite_stream::MAX_PAGES, 0);
    p.page_pool_buf  = gfx::buffer(gfx::BUFFER_COMPUTE_READ | gfx::BUFFER_STORAGE, pool_z[..]);
    p.page_table_buf = gfx::buffer(gfx::BUFFER_COMPUTE_READ | gfx::BUFFER_STORAGE, bytes_of(pt_z));
    if nanite_stream_gpu_live_handles(p) < 2 {
        nanite_stream_gpu_shutdown(p);
        return false;
    }
    p.slot_cap = sc;
    p.page_stride_b = ps;
    p.ready = true;
    return true;
}

// Service Nanite page faults, upload resident quantized pages to their physical GPU pool slots,
// and push the updated logical->physical page table (unresident leaves safely point to pinned root!).
fn nanite_stream_gpu_sync(p: NaniteStreamGpuPipe&, nsp: nanite_stream::NaniteStreamPool&,
                          page_payload: const u8[:], max_uploads: i64 = 4) -> i64 {
    if !p.ready { return 0; }
    let loaded = nanite_stream::service_faults(nsp, max_uploads);
    var pt: i32[>..] = [];
    pt.resize(nanite_stream::MAX_PAGES, 0);
    for pid in nsp.pages.len {
        let drawable = nanite_stream::resolve_drawable_page(nsp, pid as i32, 1.0);
        var slot: i32 = 0;
        if drawable >= 0 && drawable < nsp.pages.len {
            slot = max(0, nsp.pages[drawable].resident_slot);
        }
        pt[pid] = slot;
        if nsp.pages[pid].resident_slot >= 0 && nsp.pages[pid].resident_slot < p.slot_cap as i32 && page_payload.len > 0 {
            let copy_n = min(page_payload.len, p.page_stride_b);
            let off = nsp.pages[pid].resident_slot * p.page_stride_b;
            let _ = gfx::update_buffer(p.page_pool_buf, off, page_payload[..copy_n]);
        }
    }
    let _ = gfx::update_buffer(p.page_table_buf, 0, bytes_of(pt));
    p.uploads_total += loaded;
    return loaded;
}

// --- Wave H: Live GPU 3D Mesh Distance Field (8x8x8 Brick Atlas) Evaluator Pipe ---

struct MdfEvalUBO {
    grid_origin_vs: float4,
    dims_cnt:       float4,
}

struct MdfAtlasGpuPipe {
    eval_cp:    gfx::ComputePipeline = gfx::ComputePipeline { 0 },
    brick_buf:  gfx::Buffer          = gfx::Buffer { 0 },
    inst_buf:   gfx::Buffer          = gfx::Buffer { 0 },
    out_tex:    gfx::Texture         = gfx::Texture { 0 },
    out_w:      i64                  = 0,
    out_h:      i64                  = 0,
    brick_cnt:  i64                  = 0,
    inst_cnt:   i64                  = 0,
    ready:      bool                 = false,
}

fn mdf_atlas_gpu_live_handles(m: const MdfAtlasGpuPipe&) -> i64 {
    var n: i64 = 0;
    if m.eval_cp.id != 0 { n += 1; }   if m.brick_buf.id != 0 { n += 1; }
    if m.inst_buf.id != 0 { n += 1; }  if m.out_tex.id != 0 { n += 1; }
    return n;
}

fn mdf_atlas_gpu_shutdown(m: MdfAtlasGpuPipe&) {
    if m.eval_cp.id != 0   { gfx::release(m.eval_cp);   m.eval_cp   = gfx::ComputePipeline { 0 }; }
    if m.brick_buf.id != 0 { gfx::release(m.brick_buf); m.brick_buf = gfx::Buffer { 0 }; }
    if m.inst_buf.id != 0  { gfx::release(m.inst_buf);  m.inst_buf  = gfx::Buffer { 0 }; }
    if m.out_tex.id != 0   { gfx::release(m.out_tex);   m.out_tex   = gfx::Texture { 0 }; }
    m.out_w = 0; m.out_h = 0; m.brick_cnt = 0; m.inst_cnt = 0; m.ready = false;
}

fn mdf_atlas_gpu_init(m: MdfAtlasGpuPipe&, atlas: const mesh_sdf_bake::MdfAtlas&,
                      out_w: i64 = 64, out_h: i64 = 64) -> bool {
    mdf_atlas_gpu_shutdown(m);
    if atlas.bricks.len == 0 { return false; }
    let w = clamp(out_w, 8, 256);
    let h = clamp(out_h, 8, 256);
    m.eval_cp = gfx::compute_pipeline(embed_shader("comp", shaders_lumen::LUMEN_MDF_EVAL_CS));
    var flat_sdf: f32[>..] = [];
    for bi in atlas.bricks.len {
        let br = atlas.bricks[bi];
        for vi in mesh_sdf_bake::BRICK_VOXELS {
            let q: f32 = br.voxels[vi];
            let dist_m = ((q - 128.0) / 127.0) * br.max_dist;
            flat_sdf.push(dist_m);
        }
    }
    m.brick_buf = gfx::buffer(gfx::BUFFER_COMPUTE_READ, bytes_of(flat_sdf));
    var inst_z: float4[>..] = [];
    inst_z.resize(64 * 4, float4 { 0.0, 0.0, 0.0, 0.0 });
    m.inst_buf = gfx::buffer(gfx::BUFFER_COMPUTE_READ, bytes_of(inst_z));
    m.out_tex  = gfx::texture2d(w, h, gfx::RGBA16F, gfx::SAMPLED | gfx::COMPUTE_WRITE);
    if mdf_atlas_gpu_live_handles(m) < 4 {
        mdf_atlas_gpu_shutdown(m);
        return false;
    }
    m.out_w = w;
    m.out_h = h;
    m.brick_cnt = atlas.bricks.len;
    m.ready = true;
    return true;
}

fn mdf_atlas_gpu_eval(m: MdfAtlasGpuPipe&, atlas: const mesh_sdf_bake::MdfAtlas&,
                      inst_pos: float3, inst_scale: f32, brick_idx: i64,
                      emissive: float3, grid_origin: float3, step_m: f32, slice_y: f32) -> bool {
    if !m.ready || brick_idx < 0 || brick_idx >= atlas.bricks.len { return false; }
    let br = atlas.bricks[brick_idx];
    let inv_s = 1.0 / max(0.01, inst_scale);
    let rec: float4[4] = [
        float4 { inst_pos.x, inst_pos.y, inst_pos.z, inv_s },
        float4 { br.aabb_min.x, br.aabb_min.y, br.aabb_min.z, brick_idx },
        float4 { br.aabb_max.x, br.aabb_max.y, br.aabb_max.z, 0.85 },
        float4 { emissive.x, emissive.y, emissive.z, 0.55 },
    ];
    let _ = gfx::update_buffer(m.inst_buf, 0, bytes_of(rec));
    m.inst_cnt = 1;
    let no_b: gfx::Buffer[>..] = [];
    if gfx::begin_compute(no_b, [m.out_tex]) {
        gfx::bind(m.eval_cp);
        gfx::bind_storage_buffer(gfx::COMPUTE, 0, m.brick_buf);
        gfx::bind_storage_buffer(gfx::COMPUTE, 1, m.inst_buf);
        gfx::uniforms(gfx::COMPUTE, 0, MdfEvalUBO {
            grid_origin_vs: float4 { grid_origin.x, grid_origin.y, grid_origin.z, max(0.05, step_m) },
            dims_cnt:       float4 { m.out_w, m.out_h, 1.0, slice_y },
        });
        gfx::dispatch((m.out_w + 7) / 8, (m.out_h + 7) / 8, 1);
        gfx::end_compute();
        return true;
    }
    return false;
}

// --- Wave H: Unified GPU Skin + Morph + Exact Per-Vertex Motion Vector Pipe ---

struct DeformMotionPipe {
    motion_cp: gfx::ComputePipeline = gfx::ComputePipeline { 0 },
    vel_buf:   gfx::Buffer          = gfx::Buffer { 0 }, // float4[vert_count]: (dx, dy, dz, speed)
    vert_cnt:  i64                  = 0,
    ready:     bool                 = false,
}

fn deform_motion_live_handles(dm: const DeformMotionPipe&) -> i64 {
    var n: i64 = 0;
    if dm.motion_cp.id != 0 { n += 1; }
    if dm.vel_buf.id != 0   { n += 1; }
    return n;
}

fn deform_motion_shutdown(dm: DeformMotionPipe&) {
    if dm.motion_cp.id != 0 { gfx::release(dm.motion_cp); dm.motion_cp = gfx::ComputePipeline { 0 }; }
    if dm.vel_buf.id != 0   { gfx::release(dm.vel_buf);   dm.vel_buf   = gfx::Buffer { 0 }; }
    dm.vert_cnt = 0;
    dm.ready = false;
}

fn deform_motion_init(dm: DeformMotionPipe&, dg: const DeformGpuPipe&) -> bool {
    deform_motion_shutdown(dm);
    if !dg.ready || dg.vert_count <= 0 { return false; }
    dm.motion_cp = gfx::compute_pipeline(embed_shader("comp", shaders_deform::GPU_DEFORM_MOTION_CS));
    var zv: float4[>..] = [];
    zv.resize(dg.vert_count, float4 { 0.0, 0.0, 0.0, 0.0 });
    dm.vel_buf = gfx::buffer(gfx::BUFFER_COMPUTE_WRITE | gfx::BUFFER_STORAGE, bytes_of(zv));
    if deform_motion_live_handles(dm) < 2 {
        deform_motion_shutdown(dm);
        return false;
    }
    dm.vert_cnt = dg.vert_count;
    dm.ready = true;
    return true;
}

fn deform_motion_dispatch(dm: const DeformMotionPipe&, dg: const DeformGpuPipe&,
                          bones: const skeleton::Mat4[:], morph_weights: const f32[:],
                          use_skin: bool = true) -> bool {
    if !dm.ready || !dg.ready { return false; }
    if bones.len > 0 {
        let nb = min(bones.len, 64);
        let _ = gfx::update_buffer(dg.bone_buf, 0, bytes_of(bones[..nb]));
    }
    var w4: float4[4] = [float4 { 0.0, 0.0, 0.0, 0.0 }; 4];
    let nw = min(morph_weights.len, 16);
    for i in nw {
        let g = i / 4; let l = i % 4;
        if l == 0 { w4[g].x = morph_weights[i]; }
        else if l == 1 { w4[g].y = morph_weights[i]; }
        else if l == 2 { w4[g].z = morph_weights[i]; }
        else { w4[g].w = morph_weights[i]; }
    }
    let rw: gfx::Buffer[2] = [dg.dst_vb, dm.vel_buf];
    if gfx::begin_compute(rw) {
        gfx::bind(dm.motion_cp);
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
        return true;
    }
    return false;
}
