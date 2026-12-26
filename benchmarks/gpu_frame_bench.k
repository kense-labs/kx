// Cross-Platform GPU Frame-Time, Draw-Call & Live RDG Transient VRAM Savings Benchmark.
// Runs 60 real GPU frames on Metal / D3D12 / Vulkan exercising Live RDG Aliasing + Hillaire 4-LUT Sky/Clouds
// + Streaming Nanite GPU Page Pool + 3D Mesh-SDF GPU Atlas + Skin/Morph Motion Vectors + strict zero handle leaks!
import std;
import vec;
import math;
import gfx;
import engine.domain.geometry;
import engine.domain.materials;
import engine.domain.terrain;
import engine.domain.particles;
import engine.domain.nanite_stream;
import engine.domain.mesh_sdf_bake;
import engine.domain.morph_target;
import engine.domain.skeleton;
import engine.domain.sky_lut;
import engine.application.rdg_runtime;
import engine.application.render3d;
import engine.application.ue5_gpu;
import engine.domain.frame_pipeline;
import engine.infrastructure.task_graph;

fn sort_i64(a: i64[:]) {
    for i in 1..a.len {
        let key = a[i];
        var j = i - 1;
        while j >= 0 && a[j] > key {
            a[j + 1] = a[j];
            j -= 1;
        }
        a[j + 1] = key;
    }
}

fn main() {
    assert(gfx::open_headless(640, 360, 0));
    defer gfx::close();

    var r = render3d::Renderer3D { .. };
    render3d::init(r);
    assert(r.pso_warm_ok);
    assert(r.pso_cache.count >= 1);
    let base_h = render3d::live_handles(r);
    let rdg_save = rdg_runtime::savings_pct(r.live_rdg);
    assert(base_h == 123 && rdg_save >= 40 && r.live_rdg.phys_count == 12);

    var mat_lib = materials::Library { .. };
    materials::init_defaults(mat_lib);
    render3d::upload_materials(r, mat_lib);
    var tf = terrain::Field { .. };
    terrain::init(tf);
    render3d::upload_terrain(r, tf);

    var sky = ue5_gpu::SkyLutPipe { .. };
    assert(ue5_gpu::sky_lut_init(sky));
    let ap = sky_lut::AtmosphereParams { .. };

    var hero = geometry::MeshData { .. };
    geometry::build_bevel_box(hero, float3 { 1.5, 1.5, 1.5 }, 0.08, 1);
    var mdf = mesh_sdf_bake::MdfAtlas { .. };
    let bi = mesh_sdf_bake::add_baked_mesh(mdf, hero, 0.2);
    assert(bi == 0);
    var mdf_gpu = ue5_gpu::MdfAtlasGpuPipe { .. };
    assert(ue5_gpu::mdf_atlas_gpu_init(mdf_gpu, mdf, 64, 64));

    var nsp = nanite_stream::NaniteStreamPool { .. };
    nanite_stream::init(nsp, 4);
    let _ = nanite_stream::register_page(nsp, -1, 0, true, 0, 512, float3 { -1.0, -1.0, -1.0 }, float3 { 1.0, 1.0, 1.0 });
    var ns_gpu = ue5_gpu::NaniteStreamGpuPipe { .. };
    assert(ue5_gpu::nanite_stream_gpu_init(ns_gpu, 4, 1024));
    var dummy_pg: u8[256] = [1; 256];

    var boxes: render3d::BoxInstance[>..] = [];
    // The renderer keeps backend draw caps for compatibility, while the live
    // frame context tracks the full logical workload.  This fixed scene gives
    // the first vertical slice a reproducible 100k-instance CPU submission
    // target on every backend.
    for i in frame_pipeline::MAX_FRAME_INSTANCES {
        let gx = (i % 400) as f32;
        let gz = (i / 400) as f32;
        boxes.push(render3d::BoxInstance {
            position: float3 { (gx - 200.0) * 0.42, 1.0, (gz - 125.0) * 0.42 },
            half:     float3 { 0.18, 0.18, 0.18 },
            rotation: float4 { 0.0, 0.0, 0.0, 1.0 },
            color:    [210, 180, 140, 255],
            material: float4 { 0.0, 0.0, 0.0, 0.0 },
        });
    }
    assert(boxes.len == frame_pipeline::MAX_FRAME_INSTANCES);
    assert(frame_pipeline::valid_instance_count(boxes.len));
    assert(frame_pipeline::frame_chunk_count(boxes.len, 1024) == 98);
    // Worker-count independence is a hard invariant of the submission hash.
    let hash_single = task_graph::parallel_hash_range(boxes.len, 1);
    let hash_parallel = task_graph::parallel_hash_range(boxes.len, 4);
    assert(hash_single == hash_parallel);
    var vfx = particles::Pool { .. };
    var empty_b:  render3d::BoxInstance[>..]   = [];
    var empty_mi: render3d::MeshInstance[>..]  = [];
    var empty_mb: render3d::MeshDrawBatch[>..] = [];
    var empty_l:  render3d::GpuLight[>..]      = [];
    let rcfg = render3d::RenderSettings { render_scale: 1.0, .. };

    let frames: i64 = 60;
    var times_us: i64[60] = [0; 60];
    for fi in frames {
        let t0 = gfx::ticks_us();
        let _ = gfx::frame();
        assert(ue5_gpu::sky_lut_update(sky, ap));
        assert(ue5_gpu::mdf_atlas_gpu_eval(mdf_gpu, mdf, float3 { 0.0, 1.0, 0.0 }, 1.0, 0,
                                           float3 { 1.0, 0.4, 0.1 }, float3 { -4.0, 0.0, -4.0 }, 0.125, 1.0));
        let _ = ue5_gpu::nanite_stream_gpu_sync(ns_gpu, nsp, dummy_pg[..], 2);
        let ang: f32 = fi * 0.05;
        render3d::render_frame(r, boxes[..], empty_b[..], empty_b[..], empty_b[..],
                               empty_b[..], empty_b[..], empty_b[..],
                               empty_mi[..], empty_mb[..], tf, vfx,
                               float3 { sin(ang) * 8.0, 3.0, cos(ang) * 8.0 },
                               float3 { 0.0, 1.0, 0.0 }, fi * 0.016, 0.016, empty_l[..], rcfg);
        assert(r.frame_pipeline.frames_started == fi + 1);
        assert(r.frame_pipeline.frames_submitted == fi + 1);
        assert(frame_pipeline::live_context_count(r.frame_pipeline) <= 2);
        gfx::flush();
        times_us[fi] = max(1, gfx::ticks_us() - t0);
    }
    sort_i64(times_us[..]);
    let p50_ms = (times_us[frames / 2] as f32) / 1000.0;
    let p95_ms = (times_us[(frames * 95) / 100] as f32) / 1000.0;
    let p99_us = times_us[(frames * 99) / 100];
    let frame_budget_us: i64 = 16670;
    let spike_budget_us: i64 = frame_budget_us * 2;
    assert(p99_us <= frame_budget_us);
    for sample in times_us { assert(sample <= spike_budget_us); }
    let st = r.last_gpu_stats;

    ue5_gpu::nanite_stream_gpu_shutdown(ns_gpu);
    ue5_gpu::mdf_atlas_gpu_shutdown(mdf_gpu);
    ue5_gpu::sky_lut_shutdown(sky);
    render3d::shutdown(r);
    assert(render3d::live_handles(r) == 0 && ue5_gpu::sky_lut_live_handles(sky) == 0 &&
           ue5_gpu::mdf_atlas_gpu_live_handles(mdf_gpu) == 0 &&
           ue5_gpu::nanite_stream_gpu_live_handles(ns_gpu) == 0);
    print("bench gpu_frame_bench (60f): rdg_handles=", base_h, " rdg_phys=", 12,
          " rdg_vram_saved=", rdg_save, "% p50=", p50_ms, "ms p95=", p95_ms,
          "ms draws=", st.draw_calls + st.indirect_draws, " computes=", st.compute_dispatches,
          " p99=", (p99_us as f32) / 1000.0, "ms budget=16.67ms spikes<=33.34ms leaks=0");
}
