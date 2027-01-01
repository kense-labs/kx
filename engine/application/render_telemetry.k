// Unified frame pass timing and live renderer telemetry types.
// Extracted from render3d.k as the first step of Phase 1 modularization.
// Kept free of graphics backend imports so architecture boundaries stay strict.
namespace render_telemetry;

// Live UE5 Insights GPU/CPU Pass Timing & Frame Telemetry (`gfx::ticks_us()` + `gfx::frame_stats()`)
struct PassTimings {
    nanite_us:    i64 = 0,
    vsm_us:       i64 = 0,
    svt_us:       i64 = 0,
    lumen_us:     i64 = 0,
    deferred_us:  i64 = 0,
    niagara_us:   i64 = 0,
    tsr_us:       i64 = 0,
    total_us:     i64 = 0,
    gpu_draws:    i64 = 0,
    gpu_computes: i64 = 0,
}

// Unified live-path snapshot for Studio, CLI diagnostics, and GA evidence gates.
struct FrameTelemetrySnapshot {
    backend_kind:          i32 = 0,
    native_frame_path:     bool = false,
    fallback_active:       bool = true,
    pso_warm_ok:           bool = false,
    pso_warm_count:        i64 = 0,
    pso_warm_us:           i64 = 0,
    pso_manifest_loaded:   bool = false,
    pso_manifest_rejected: bool = false,
    pso_manifest_hits:     i64 = 0,
    pso_manifest_misses:   i64 = 0,
    frame_cpu_us:          i64 = 0,
    gpu_finish_us:         i64 = 0,
    vram_bytes:            i64 = 0,
    live_handles:          i64 = 0,
    svt_cache_evictions:   i64 = 0,
    pass_timings:          PassTimings = PassTimings { .. },
}

fn make_pass_timings(nanite_us: i64, vsm_us: i64, svt_us: i64, lumen_us: i64,
                     deferred_us: i64, niagara_us: i64, tsr_us: i64, total_us: i64,
                     gpu_draws: i64, gpu_computes: i64) -> PassTimings {
    PassTimings {
        nanite_us:    nanite_us,
        vsm_us:       vsm_us,
        svt_us:       svt_us,
        lumen_us:     lumen_us,
        deferred_us:  deferred_us,
        niagara_us:   niagara_us,
        tsr_us:       tsr_us,
        total_us:     total_us,
        gpu_draws:    gpu_draws,
        gpu_computes: gpu_computes,
    }
}

fn within_frame_budget(t: PassTimings, budget_us: i64) -> bool {
    budget_us > 0 && t.total_us >= 0 && t.total_us <= budget_us
}
