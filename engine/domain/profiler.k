// Pure-K Rolling Frame & Per-Pass Performance Profiler (KRun-safe).
// Tracks 60-frame rolling window of frame/physics/render/GI/audio/net timings + GPU budgets.
namespace profiler;

import std;
import math;

let WINDOW: i64 = 60;

struct FrameSample {
    total_ms:   f32 = 0.0,
    phys_ms:    f32 = 0.0,
    render_ms:  f32 = 0.0,
    audio_ms:   f32 = 0.0,
    net_ms:     f32 = 0.0,
    draw_calls: i64 = 0,
    lights:     i64 = 0,
    decals:     i64 = 0,
}

struct Summary {
    avg_ms:    f32 = 16.6,
    max_ms:    f32 = 16.6,
    p95_ms:    f32 = 16.6,
    phys_ms:   f32 = 0.0,
    render_ms: f32 = 0.0,
    draw_calls: i64 = 0,
    lights:    i64 = 0,
    decals:    i64 = 0,
}

root struct Tracker {
    ring:   FrameSample[60] = [FrameSample { .. }; 60],
    cursor: i64             = 0,
    count:  i64             = 0,
}

fn record(t: Tracker&, s: FrameSample) {
    t.ring[t.cursor] = s;
    t.cursor = (t.cursor + 1) % WINDOW;
    if t.count < WINDOW { t.count += 1; }
}

fn summarize(t: const Tracker&) -> Summary {
    if t.count == 0 { return Summary { .. }; }
    var sum_tot: f32 = 0.0;
    var max_tot: f32 = 0.0;
    var sum_phys: f32 = 0.0;
    var sum_ren: f32 = 0.0;
    var times: f32[60] = [0.0; 60];
    for i in t.count {
        let s = t.ring[i];
        times[i] = s.total_ms;
        sum_tot += s.total_ms;
        if s.total_ms > max_tot { max_tot = s.total_ms; }
        sum_phys += s.phys_ms;
        sum_ren += s.render_ms;
    }
    let last_idx = (t.cursor + WINDOW - 1) % WINDOW;
    let last = t.ring[last_idx];
    let inv = 1.0 / (t.count as f32);
    // Nearest rank over populated slots only. Keep the ring in arrival order.
    sort(times[..t.count]);
    let p95_index = (95 * t.count - 1) / 100;
    return Summary {
        avg_ms: sum_tot * inv,
        max_ms: max_tot,
        p95_ms: times[p95_index],
        phys_ms: sum_phys * inv,
        render_ms: sum_ren * inv,
        draw_calls: last.draw_calls,
        lights: last.lights,
        decals: last.decals,
    };
}
