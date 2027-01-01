// Pure-K Rolling Frame & Per-Pass Performance Profiler (KRun-safe).
// Tracks 60-frame rolling window of frame/physics/render/GI/audio/net timings + GPU budgets.
namespace profiler;

import std;
import math;

let WINDOW: i64 = 60;

struct FrameSample {
    total_ms:     f32 = 0.0,
    phys_ms:      f32 = 0.0,
    render_ms:    f32 = 0.0,
    audio_ms:     f32 = 0.0,
    net_ms:       f32 = 0.0,
    shadow_ms:    f32 = 0.0,
    gbuf_ms:      f32 = 0.0,
    post_ms:      f32 = 0.0,
    nav_ms:       f32 = 0.0,
    ai_ms:        f32 = 0.0,
    draw_calls:   i64 = 0,
    lights:       i64 = 0,
    decals:       i64 = 0,
    upload_count: i64 = 0,
    culled:       i64 = 0,
    drawn:        i64 = 0,
}

struct Summary {
    avg_ms:       f32 = 16.6,
    p95_ms:       f32 = 16.6,
    p99_ms:       f32 = 16.6,
    max_ms:       f32 = 16.6,
    phys_ms:      f32 = 0.0,
    render_ms:    f32 = 0.0,
    nav_ms:       f32 = 0.0,
    ai_ms:        f32 = 0.0,
    draw_calls:   i64 = 0,
    lights:       i64 = 0,
    decals:       i64 = 0,
    upload_count: i64 = 0,
}

fn next_ring_cursor(cursor: i64, window: i64) -> i64
    requires window > 0 && cursor >= 0 && cursor < window
    ensures result >= 0 && result < window
{
    let n = cursor + 1;
    return if n >= window { 0 } else { n };
}

fn p95_index(count: i64) -> i64
    requires count > 0 && count <= 1024
    ensures result >= 0 && result < count
{
    return ((count - 1) * 95) / 100;
}

fn p99_index(count: i64) -> i64
    requires count > 0 && count <= 1024
    ensures result >= 0 && result < count
{
    return ((count - 1) * 99) / 100;
}

root struct Tracker {
    ring:   FrameSample[60] = [FrameSample { .. }; 60],
    cursor: i64             = 0,
    count:  i64             = 0,
}

fn record(t: Tracker&, s: FrameSample) {
    t.ring[t.cursor] = s;
    t.cursor = next_ring_cursor(t.cursor, WINDOW);
    if t.count < WINDOW { t.count += 1; }
}

fn summarize(t: const Tracker&) -> Summary {
    if t.count == 0 { return Summary { .. }; }
    var sum_tot: f32 = 0.0;
    var max_tot: f32 = 0.0;
    var sum_phys: f32 = 0.0;
    var sum_ren: f32 = 0.0;
    var sum_nav: f32 = 0.0;
    var sum_ai: f32 = 0.0;
    var sorted: f32[>..] = [];
    for i in t.count {
        let s = t.ring[i];
        sum_tot += s.total_ms;
        if s.total_ms > max_tot { max_tot = s.total_ms; }
        sum_phys += s.phys_ms;
        sum_ren += s.render_ms;
        sum_nav += s.nav_ms;
        sum_ai += s.ai_ms;
        sorted.push(s.total_ms);
    }
    for i in 1..sorted.len {
        let key = sorted[i];
        var j = i - 1;
        while j >= 0 && sorted[j] > key {
            sorted[j + 1] = sorted[j];
            j -= 1;
        }
        sorted[j + 1] = key;
    }
    let p95 = sorted[p95_index(sorted.len)];
    let p99 = sorted[p99_index(sorted.len)];
    let last_idx = (t.cursor + WINDOW - 1) % WINDOW;
    let last = t.ring[last_idx];
    let inv = 1.0 / (t.count as f32);
    return Summary {
        avg_ms: sum_tot * inv,
        p95_ms: p95,
        p99_ms: p99,
        max_ms: max_tot,
        phys_ms: sum_phys * inv,
        render_ms: sum_ren * inv,
        nav_ms: sum_nav * inv,
        ai_ms: sum_ai * inv,
        draw_calls: last.draw_calls,
        lights: last.lights,
        decals: last.decals,
        upload_count: last.upload_count,
    };
}

fn append_fixed2(out: u8[>..]&, v: f32) {
    let sc = round(v * 100.0) as i64;
    if sc < 0 { out.push('-'); }
    let mag = if sc < 0 { -sc } else { sc };
    format(out, mag / 100, ".");
    let frac = mag % 100;
    if frac < 10 { out.push('0'); }
    format(out, frac);
}

// Machine-readable JSON telemetry export for AI performance agents & CI benchmarks.
fn to_json(t: const Tracker&, out: u8[>..]&) {
    let s = summarize(t);
    out.clear();
    out.append("{\"samples\":");
    format(out, t.count);
    out.append(",\"avg_ms\":"); append_fixed2(out, s.avg_ms);
    out.append(",\"p95_ms\":"); append_fixed2(out, s.p95_ms);
    out.append(",\"p99_ms\":"); append_fixed2(out, s.p99_ms);
    out.append(",\"max_ms\":"); append_fixed2(out, s.max_ms);
    out.append(",\"phys_ms\":"); append_fixed2(out, s.phys_ms);
    out.append(",\"render_ms\":"); append_fixed2(out, s.render_ms);
    out.append(",\"nav_ms\":"); append_fixed2(out, s.nav_ms);
    out.append(",\"ai_ms\":"); append_fixed2(out, s.ai_ms);
    out.append(",\"draw_calls\":"); format(out, s.draw_calls);
    out.append(",\"lights\":"); format(out, s.lights);
    out.append(",\"decals\":"); format(out, s.decals);
    out.append(",\"upload_count\":"); format(out, s.upload_count);
    out.push('}');
}

// --- R5: Perfetto / Chrome-Tracing (`chrome://tracing`) Scoped Pass Timeline Exporter ---

let MAX_TRACE_SPANS: i64 = 256;

fn valid_trace_span_idx(idx: i64, count: i64) -> bool
    requires count >= 0 && count <= 256
    ensures result == (idx >= 0 && idx < count)
{
    return idx >= 0 && idx < count;
}

fn valid_trace_dur_us(dur_us: i64) -> bool
    ensures result == (dur_us >= 0 && dur_us <= 10000000)
{
    return dur_us >= 0 && dur_us <= 10000000;
}

struct TraceSpan {
    name:     u8[32] = [0; 32],
    name_len: i64    = 0,
    ts_us:    i64    = 0,
    dur_us:   i64    = 0,
    tid:      i64    = 1,
}

struct TraceLog {
    spans: TraceSpan[256] = [TraceSpan { .. }; 256],
    count: i64            = 0,
}

fn trace_clear(tl: TraceLog&) { tl.count = 0; }

fn record_span(tl: TraceLog&, name: const u8[:], ts_us: i64, dur_us: i64, tid: i64 = 1) -> bool {
    if tl.count >= MAX_TRACE_SPANS || name.len <= 0 { return false; }
    let dur = clamp(dur_us, 0, 10000000);
    if !valid_trace_dur_us(dur) { return false; }
    var sp = TraceSpan { ts_us: max(0, ts_us), dur_us: dur, tid: max(1, tid), .. };
    let n = min(name.len, 32);
    for i in n { sp.name[i] = name[i]; }
    sp.name_len = n;
    tl.spans[tl.count] = sp;
    tl.count += 1;
    return true;
}

// Export Chrome Trace Event Format (`chrome://tracing` & Perfetto UI compatible JSON!)
fn export_chrome_trace_json(tl: const TraceLog&, out: u8[>..]&) -> i64 {
    out.clear();
    out.append("{\"traceEvents\":[");
    let n = min(tl.count, MAX_TRACE_SPANS);
    for i in n {
        if i > 0 { out.push(','); }
        let sp = tl.spans[i];
        out.append("{\"name\":\"");
        out.append(sp.name[..sp.name_len]);
        format(out, "\",\"cat\":\"gpu\",\"ph\":\"X\",\"ts\":", sp.ts_us,
               ",\"dur\":", sp.dur_us, ",\"pid\":1,\"tid\":", sp.tid, "}");
    }
    out.append("]}");
    return n;
}

// --- Frame Budget Overrun Attribution & Direct Rolling Tracker Perfetto Export ---

let BLAME_NONE:   i32 = 0;
let BLAME_PHYS:   i32 = 1;
let BLAME_SHADOW: i32 = 2;
let BLAME_GBUF:   i32 = 3;
let BLAME_POST:   i32 = 4;
let BLAME_AUDIO:  i32 = 5;
let BLAME_NET:    i32 = 6;

fn valid_pass_blame(id: i32) -> bool
    ensures result == (id >= BLAME_NONE && id <= BLAME_NET)
{
    return id >= BLAME_NONE && id <= BLAME_NET;
}

fn dominant_overrun_pass(s: const FrameSample&, budget_ms: f32) -> i32 {
    if budget_ms <= 0.0 || s.total_ms <= budget_ms { return BLAME_NONE; }
    var best_id: i32 = BLAME_PHYS;
    var best_ms: f32 = s.phys_ms;
    if s.shadow_ms > best_ms { best_ms = s.shadow_ms; best_id = BLAME_SHADOW; }
    if s.gbuf_ms > best_ms   { best_ms = s.gbuf_ms;   best_id = BLAME_GBUF; }
    if s.post_ms > best_ms   { best_ms = s.post_ms;   best_id = BLAME_POST; }
    if s.audio_ms > best_ms  { best_ms = s.audio_ms;  best_id = BLAME_AUDIO; }
    if s.net_ms > best_ms    { best_ms = s.net_ms;    best_id = BLAME_NET; }
    return best_id;
}

// Export rolling frame tracker pass timings directly to Perfetto-compatible Trace JSON.
fn export_perfetto_json(t: const Tracker&, out: u8[>..]&) -> i64 {
    var tl = TraceLog { .. };
    var ts: i64 = 0;
    let frames = min(t.count, 16);
    for i in frames {
        let s = t.ring[i];
        let p_us = max(0, round(s.phys_ms * 1000.0) as i64);
        let sh_us = max(0, round(s.shadow_ms * 1000.0) as i64);
        let gb_us = max(0, round(s.gbuf_ms * 1000.0) as i64);
        let po_us = max(0, round(s.post_ms * 1000.0) as i64);
        let _ = record_span(tl, "physics", ts, p_us, 1);
        let _ = record_span(tl, "shadow", ts + p_us, sh_us, 2);
        let _ = record_span(tl, "gbuffer", ts + p_us + sh_us, gb_us, 2);
        let _ = record_span(tl, "post", ts + p_us + sh_us + gb_us, po_us, 2);
        ts += max(1000, round(s.total_ms * 1000.0) as i64);
    }
    return export_chrome_trace_json(tl, out);
}
