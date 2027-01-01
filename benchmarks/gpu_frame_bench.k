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
import engine.infrastructure.asset_io;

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

fn parse_i64_arg(s: const u8[:]) -> i64 {
    if s.len == 0 { return -1; }
    var value: i64 = 0;
    var sign: i64 = 1;
    var i: i64 = 0;
    if s[0] == '-' { sign = -1; i = 1; }
    if i == s.len { return -1; }
    while i < s.len {
        if s[i] < '0' || s[i] > '9' { return -1; }
        value = value * 10 + (s[i] - '0');
        i += 1;
    }
    return value * sign;
}

fn capture_args(report_path: u8[>..]&, backend: u8[>..]&, hardware_evidence: bool&,
                frame_count: i64&, reference: bool&, full_indices: bool&, order: i32&) -> bool {
    let argv = args();
    var i: i64 = 1;
    while i < argv.len {
        if argv[i] == "--report" && i + 1 < argv.len {
            report_path.clear(); report_path.append(argv[i + 1]); i += 2; continue;
        }
        if argv[i] == "--backend" && i + 1 < argv.len {
            backend.clear(); backend.append(argv[i + 1]); i += 2; continue;
        }
        if argv[i] == "--hardware-evidence" {
            hardware_evidence = true; i += 1; continue;
        }
        if argv[i] == "--frames" && i + 1 < argv.len {
            frame_count = parse_i64_arg(argv[i + 1]); i += 2; continue;
        }
        if argv[i] == "--full-shadow-indices" { full_indices = true; i += 1; continue; }
        if argv[i] == "--preserve-box-order" || argv[i] == "--front-box-order" {
            if order != render3d::BOX_ORDER_AUTO { return false; }
            order = if argv[i] == "--preserve-box-order" { render3d::BOX_ORDER_SOURCE } else { render3d::BOX_ORDER_FRONT };
            i += 1;
            continue;
        }
        if argv[i] == "--reference" { reference = true; i += 1; continue; }
        print("Invalid benchmark argument ", argv[i]);
        return false;
    }
    return true;
}

fn main() {
    var report_path: u8[>..] = [];
    var backend: u8[>..] = [];
    backend.append("SDL_GPU");
    var hardware_evidence = false;
    var frames: i64 = 60;
    var reference = false;
    var full_indices = false;
    var order = render3d::BOX_ORDER_AUTO;
    let valid_args = capture_args(report_path, backend, hardware_evidence, frames, reference, full_indices, order);
    assert(!(reference && full_indices));
    assert(!(reference && order == render3d::BOX_ORDER_FRONT));
    assert(valid_args);
    if backend != "SDL_GPU" || hardware_evidence {
        print("Only managed SDL_GPU is measured here. Native hardware evidence requires a native capture.");
        assert(backend == "SDL_GPU" && !hardware_evidence);
    }
    assert(frames >= 60 && frames <= 900);
    assert(gfx::open_headless(640, 360, 0));
    defer gfx::close();

    var r = render3d::Renderer3D { .. };
    let init_start = gfx::ticks_us();
    render3d::init(r);
    let init_us = gfx::ticks_us() - init_start;
    let warm_us = r.pso_warm_us;
    let warm_count = r.pso_warm_count;
    assert(r.ready && r.pso_warm_ok && warm_count == render3d::MANAGED_WARM_COUNT);
    assert(init_us >= warm_us && warm_us >= 0);
    print("managed init_us=", init_us, " pso_warm_us=", warm_us, " pso_layouts=", warm_count);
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
    let rcfg = render3d::RenderSettings { disable_box_groups: reference, full_shadow_indices: full_indices,
                                         box_order: if reference { render3d::BOX_ORDER_SOURCE } else { order }, render_scale: 1.0, .. };

    var times_us: i64[900] = [0; 900];
    var cpu_submit_us: i64[900] = [0; 900];
    let driver = gfx::driver();
    let source_order = !render3d::box_front_enabled(rcfg.box_order, driver);
    assert(driver == "metal" || driver == "direct3d12" || driver == "vulkan");
    assert(!r.rhi_native_frame_path && boxes.len <= render3d::MAX_INSTANCES);
    var finish_us: i64[900] = [0; 900];
    var peak_bytes: i64 = 0;
    var samples: u8[>..] = [];
    var waits: i64 = 0;
    var startup_us: i64 = 0;
    for fi in frames {
        let t0 = gfx::ticks_us();
        assert(gfx::frame());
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
        assert(r.last_work_ranges == 1 && r.last_work_reused == (fi > 0));
        assert(r.frame_pipeline.frames_started == fi + 1);
        assert(r.frame_pipeline.frames_submitted == fi + 1);
        assert(frame_pipeline::live_context_count(r.frame_pipeline) <= frame_pipeline::FRAME_CONTEXT_COUNT);
        let before_flush = gfx::ticks_us();
        gfx::flush();
        let end = gfx::ticks_us();
        if fi == 0 { startup_us = end - init_start; }
        times_us[fi] = end - t0;
        finish_us[fi] = end - before_flush + r.last_gpu_finish_us;
        // Elapsed CPU-side frame work outside the two explicit finish sites.
        cpu_submit_us[fi] = times_us[fi] - finish_us[fi];
        assert(cpu_submit_us[fi] >= 0);
        waits += if gfx::shader_format_active() == gfx::SHADER_FMT_MSL && fi == 0 { 1 } else { 2 };
        peak_bytes = max(peak_bytes, r.last_vram_bytes);
        assert(r.last_drawn + r.last_culled == boxes.len);
        assert(r.last_box_front_count >= 0 && r.last_box_front_count <= r.last_drawn);
        if source_order { assert(r.last_box_front_count == 0); }
        else if fi == 0 { assert(r.last_box_front_count > 0); }
        assert(r.last_gpu_stats.bytes_uploaded >= bytes_of(boxes).len);
        assert(r.frame_pipeline.context0_instances + r.frame_pipeline.context1_instances == boxes.len);
        if fi == 0 && !reference {
            assert(r.last_box_multi_calls > 0 && r.last_box_multi_calls <= 9);
            assert(r.last_box_multi_draws > r.last_box_multi_calls);
        }
        assert(r.last_gpu_stats.indirect_draws == r.last_box_multi_draws);
        let shadow_boxes = (if r.last_far_reused { 2 } else { 3 }) * boxes.len - r.last_shadow_box_culled;
        let shadow_indices = shadow_boxes * r.cube_indices - r.last_shadow_indices_saved;
        assert(r.last_shadow_reduced <= shadow_boxes && r.last_shadow_extra_draws <= 3);
        assert(shadow_indices >= shadow_boxes * r.cube_indices / 2);
        if reference || full_indices || fi == 0 || driver == "vulkan" {
            assert(r.last_shadow_indices_saved == 0 && r.last_shadow_extra_draws == 0);
        } else {
            assert(r.last_shadow_indices_saved > 0 && r.last_shadow_reduced > 0);
        }
        if report_path.len > 0 {
            if fi != 0 { samples.push(','); }
            format(samples, "{\"frame\":", fi, ",\"frame_us\":", times_us[fi],
                   ",\"cpu_submit_us\":", cpu_submit_us[fi], ",\"finish_cpu_us\":", finish_us[fi],
                   ",\"visible\":", r.last_drawn, ",\"culled\":", r.last_culled,
                   ",\"front_boxes\":", r.last_box_front_count,
                   ",\"uploaded_bytes\":", r.last_gpu_stats.bytes_uploaded,
                   ",\"shadow_culled\":", r.last_shadow_box_culled,
                   ",\"shadow_boxes\":", shadow_boxes, ",\"shadow_indices\":", shadow_indices,
                   ",\"shadow_reduced_boxes\":", r.last_shadow_reduced,
                   ",\"shadow_indices_saved\":", r.last_shadow_indices_saved,
                   ",\"shadow_extra_draws\":", r.last_shadow_extra_draws,
                   ",\"probe_culled\":", r.last_probe_box_culled, ",\"far_reused\":", if r.last_far_reused { "true" } else { "false" },
                   ",\"box_plan_us\":", r.last_box_plan_us, ",\"work_plan_us\":", r.last_work_plan_us,
                   ",\"probe_encode_us\":", r.last_probe_encode_us, ",\"shadow_encode_us\":", r.last_shadow_encode_us,
                   ",\"work_ranges\":", r.last_work_ranges, ",\"work_reused\":", if r.last_work_reused { "true" } else { "false" },
                   ",\"shadow_packed\":", if r.last_shadow_packed { "true" } else { "false" },
                   ",\"box_multi_calls\":", r.last_box_multi_calls, ",\"box_multi_draws\":", r.last_box_multi_draws,
                   ",\"draws\":", r.last_gpu_stats.draw_calls + r.last_gpu_stats.indirect_draws,
                   ",\"tracked_bytes\":", r.last_vram_bytes, "}");
        }
    }
    sort_i64(times_us[..frames]);
    sort_i64(cpu_submit_us[..frames]);
    sort_i64(finish_us[..frames]);
    let p50_ms = (times_us[frames / 2] as f32) / 1000.0;
    let p95_ms = (times_us[(frames * 95) / 100] as f32) / 1000.0;
    let p99_us = times_us[(frames * 99) / 100];
    let frame_budget_us: i64 = 16670;
    let spike_budget_us: i64 = frame_budget_us * 2;
    let indices_per_box = r.cube_indices;
    let st = r.last_gpu_stats;
    let caps = gfx::caps();
    let last_cpu_us = r.last_frame_cpu_us;
    let last_vram_bytes = r.last_vram_bytes;
    let finish_p99_us = finish_us[(frames * 99) / 100];
    let last_live_handles = render3d::live_handles(r);
    let pso_manifest_hits = r.pso_manifest_hits;

    ue5_gpu::nanite_stream_gpu_shutdown(ns_gpu);
    ue5_gpu::mdf_atlas_gpu_shutdown(mdf_gpu);
    ue5_gpu::sky_lut_shutdown(sky);
    render3d::shutdown(r);
    let handles_end = render3d::live_handles(r);
    assert(handles_end == 0 && ue5_gpu::sky_lut_live_handles(sky) == 0 &&
           ue5_gpu::mdf_atlas_gpu_live_handles(mdf_gpu) == 0 &&
           ue5_gpu::nanite_stream_gpu_live_handles(ns_gpu) == 0);
    print("bench gpu_frame_bench (frames=", frames, "): rdg_handles=", base_h, " rdg_phys=", 12,
          " rdg_vram_saved=", rdg_save, "% p50=", p50_ms, "ms p95=", p95_ms,
          "ms draws=", st.draw_calls + st.indirect_draws, " computes=", st.compute_dispatches,
          " cpu_p99_us=", cpu_submit_us[(frames * 99) / 100], " finish_p99_us=", finish_p99_us, " max_us=", times_us[frames - 1], " p99=", (p99_us as f32) / 1000.0, "ms renderer_cpu_last=", last_cpu_us,
          "us tracked_bytes=", last_vram_bytes, " handles_before_shutdown=", last_live_handles,
          " pso_manifest_hits=", pso_manifest_hits, " budget=16.67ms spikes<=33.34ms leaks=0");

    if report_path.len > 0 {
        var report: u8[>..] = [];
        format(report, "{\"schema\":\"kx.v4.performance.v1\",\"status\":\"measured\",",
               "\"backend\":\"SDL_GPU\",\"driver\":\"", driver, "\",\"hardware_evidence\":false,",
               "\"grouped_boxes\":", if reference { "false" } else { "true" }, ",",
               "\"full_shadow_indices\":", if reference || full_indices || driver == "vulkan" { "true" } else { "false" }, ",",
               "\"preserve_box_order\":", if source_order { "true" } else { "false" }, ",",
               "\"box_order_mode\":", rcfg.box_order, ",",
               "\"instances\":", boxes.len, ",\"indices_per_box\":", indices_per_box,
               ",\"capability_bits\":{\"has_async_compute\":", if caps.has_async_compute { "true" } else { "false" },
               ",\"has_heap_aliasing\":", if caps.has_heap_aliasing { "true" } else { "false" },
               ",\"has_bindless\":", if caps.has_bindless { "true" } else { "false" },
               ",\"has_mesh_shader\":", if caps.has_mesh_shader { "true" } else { "false" },
               ",\"has_ray_query\":", if caps.has_ray_query { "true" } else { "false" }, "},\"measurements\":{",
               "\"frame_count\":", frames, ",\"cpu_submit_p50_us\":", cpu_submit_us[frames / 2],
               ",\"cpu_submit_p95_us\":", cpu_submit_us[(frames * 95) / 100],
               ",\"frame_time_p99_us\":", p99_us, ",\"max_frame_time_us\":", times_us[frames - 1],
               ",\"cpu_submit_p99_us\":", cpu_submit_us[(frames * 99) / 100],
               ",\"startup_through_frame0_us\":", startup_us,
               ",\"renderer_init_us\":", init_us, ",\"pso_warm_us\":", warm_us, ",\"pso_layouts\":", warm_count,
               ",\"finish_cpu_p99_us\":", finish_p99_us,
               ",\"gpu_time_p99_us\":null,\"peak_vram_bytes\":null,\"peak_tracked_bytes\":", peak_bytes,
               ",\"queue_wait_count\":null,\"explicit_finish_count\":", waits, ",\"pso_warm_hit_rate_pct\":null",
               ",\"shader_compile_count_after_warmup\":null,\"handles_end\":", handles_end, "},\"samples\":[");
        report.append(samples);
        report.append("]}");
        assert(asset_io::save_text(report_path[..], report[..]));
    }
    // Never discard the raw capture or skip cleanup on a budget failure.
    assert(p99_us <= frame_budget_us);
    assert(cpu_submit_us[(frames * 99) / 100] <= 8000);
    for sample in times_us[..frames] { assert(sample <= spike_budget_us); }
}
