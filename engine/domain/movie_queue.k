// Pure-K UE5.5 Movie Render Queue (MRQ) Deterministic Multi-AOV Offline Capture Scheduler (KRun-safe).
// Orchestrates fixed-shutter temporal sub-frame accumulation, mandatory warm-up gating,
// multi-AOV channel masks (Beauty/Depth/Normal/Semantic/Motion), and synthetic dataset manifest export.
namespace movie_queue;

import std;

let MAX_MRQ_JOBS: i64 = 16;

let AOV_BEAUTY:   i64 = 1;
let AOV_DEPTH:    i64 = 2;
let AOV_NORMAL:   i64 = 4;
let AOV_SEMANTIC: i64 = 8;
let AOV_MOTION:   i64 = 16;

let JOB_QUEUED:    i64 = 0;
let JOB_WARMUP:    i64 = 1;
let JOB_RENDERING: i64 = 2;
let JOB_DONE:      i64 = 3;
let JOB_CANCELLED: i64 = 4;

// --- Formally Verified Contracts (Native K Built-In SMT Prover: 7 Obligations) ---

fn valid_job_state(st: i64) -> bool
    ensures result == (st >= JOB_QUEUED && st <= JOB_CANCELLED)
{
    return st >= JOB_QUEUED && st <= JOB_CANCELLED;
}

fn valid_job_idx(idx: i64, cnt: i64) -> bool
    requires cnt >= 0 && cnt <= MAX_MRQ_JOBS
    ensures result == (idx >= 0 && idx < cnt)
{
    return idx >= 0 && idx < cnt;
}

fn clamp_temporal_samples(s: i64) -> i64
    ensures result >= 1 && result <= 16
{
    if s < 1 { return 1; }
    if s > 16 { return 16; }
    return s;
}

fn clamp_warmup_frames(w: i64) -> i64
    ensures result >= 0 && result <= 32
{
    if w < 0 { return 0; }
    if w > 32 { return 32; }
    return w;
}

fn valid_aov_mask(mask: i64) -> bool
    ensures result == (mask >= 1 && mask <= 31)
{
    return mask >= 1 && mask <= 31;
}

fn can_emit_output_frame(warmup_done: i64, warmup_req: i64) -> bool
    requires warmup_done >= 0 && warmup_req >= 0
    ensures result == (warmup_done >= warmup_req)
{
    return warmup_done >= warmup_req;
}

// Bounded Movie Render Queue per-output-frame subframe * AOV render pass cost (pure LIA).
fn mrq_subframe_budget(temporal_samples: i64, aov_count: i64) -> i64
    requires temporal_samples >= 1 && temporal_samples <= 16
    requires aov_count >= 1 && aov_count <= 5
    ensures result >= 1 && result <= 80
{
    if aov_count == 1 { return temporal_samples; }
    if aov_count == 2 { return temporal_samples * 2; }
    if aov_count == 3 { return temporal_samples * 3; }
    if aov_count == 4 { return temporal_samples * 4; }
    return temporal_samples * 5;
}

// Scalar-only struct (ClassDB / MCP reflection-ready!).
struct RenderJob {
    job_id:           i64 = 0,
    state:            i64 = JOB_QUEUED,
    fps:              i64 = 24,
    total_frames:     i64 = 24,
    emitted_frames:   i64 = 0,
    warmup_req:       i64 = 2,
    warmup_done:      i64 = 0,
    temporal_samples: i64 = 4,
    subframe_idx:     i64 = 0,
    aov_mask:         i64 = 15,
    sim_time_ms:      i64 = 0,
}

struct MovieQueue {
    jobs:       RenderJob[16] = [RenderJob { .. }; 16],
    job_count:  i64           = 0,
    active_job: i64           = -1,
    total_out:  i64           = 0,
}

fn enqueue_job(q: MovieQueue&, job_id: i64, total_frames: i64, warmup_req: i64,
               temporal_samples: i64, aov_mask: i64, fps: i64 = 24) -> i64 {
    if q.job_count >= MAX_MRQ_JOBS || total_frames <= 0 || !valid_aov_mask(aov_mask) { return -1; }
    let idx = q.job_count;
    q.jobs[idx] = RenderJob {
        job_id: job_id, state: JOB_QUEUED, fps: clamp(fps, 1, 240),
        total_frames: clamp(total_frames, 1, 100000),
        warmup_req: clamp_warmup_frames(warmup_req),
        temporal_samples: clamp_temporal_samples(temporal_samples),
        aov_mask: aov_mask, ..
    };
    q.job_count += 1;
    return idx;
}

fn cancel_job(q: MovieQueue&, idx: i64) -> bool {
    let n = min(q.job_count, MAX_MRQ_JOBS);
    if !valid_job_idx(idx, n) { return false; }
    if q.jobs[idx].state == JOB_DONE { return false; }
    q.jobs[idx].state = JOB_CANCELLED;
    if q.active_job == idx { q.active_job = -1; }
    return true;
}

// Advance active MRQ job by 1 deterministic sub-frame; returns true strictly when a full accumulated output frame completes!
fn step_queue_subframe(q: MovieQueue&) -> bool {
    let n = min(q.job_count, MAX_MRQ_JOBS);
    if q.active_job < 0 || !valid_job_idx(q.active_job, n) {
        q.active_job = -1;
        for i in n {
            if q.jobs[i].state == JOB_QUEUED || q.jobs[i].state == JOB_WARMUP || q.jobs[i].state == JOB_RENDERING {
                q.active_job = i;
                break;
            }
        }
    }
    if q.active_job < 0 { return false; }
    let idx = q.active_job;
    if !valid_job_state(q.jobs[idx].state) { return false; }

    if q.jobs[idx].state == JOB_QUEUED {
        q.jobs[idx].state = if q.jobs[idx].warmup_req > 0 { JOB_WARMUP } else { JOB_RENDERING };
    }

    if q.jobs[idx].state == JOB_WARMUP {
        q.jobs[idx].warmup_done += 1;
        if can_emit_output_frame(q.jobs[idx].warmup_done, q.jobs[idx].warmup_req) {
            q.jobs[idx].state = JOB_RENDERING;
        }
        return false;
    }

    if q.jobs[idx].state == JOB_RENDERING {
        if !can_emit_output_frame(q.jobs[idx].warmup_done, q.jobs[idx].warmup_req) { return false; }
        let ts = clamp_temporal_samples(q.jobs[idx].temporal_samples);
        let frame_ms = max(1, 1000 / max(1, q.jobs[idx].fps));
        q.jobs[idx].sim_time_ms = q.jobs[idx].emitted_frames * frame_ms + (q.jobs[idx].subframe_idx * frame_ms) / ts;
        q.jobs[idx].subframe_idx += 1;
        if q.jobs[idx].subframe_idx >= ts {
            q.jobs[idx].subframe_idx = 0;
            q.jobs[idx].emitted_frames += 1;
            q.total_out += 1;
            if q.jobs[idx].emitted_frames >= q.jobs[idx].total_frames {
                q.jobs[idx].state = JOB_DONE;
                q.active_job = -1;
            }
            return true;
        }
    }
    return false;
}

fn export_manifest_json(q: const MovieQueue&, out: u8[>..]&) {
    let n = min(q.job_count, MAX_MRQ_JOBS);
    format(out, "{\"jobs\":", n, ",\"total_emitted\":", q.total_out, ",\"items\":[");
    for i in n {
        if i > 0 { out.push(','); }
        let j = q.jobs[i];
        format(out, "{\"id\":", j.job_id, ",\"state\":", j.state, ",\"emitted\":", j.emitted_frames,
               ",\"total\":", j.total_frames, ",\"aov_mask\":", j.aov_mask, "}");
    }
    out.append("]}");
}
