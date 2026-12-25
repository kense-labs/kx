// Pure-K, KRun-safe Deterministic Task Partitioning & Priority Job Plan (TaskGraph domain core).
// Guarantees disjoint, exhaustive work-range splits so native multi-core execution and KRun
// single-core execution produce bit-identical results.
namespace task_plan;

import std;

let MAX_WORKERS: i64 = 16;
let MAX_JOBS:    i64 = 256;

// Bounds-checked 4-worker partition start (linear arithmetic native K formal verification target).
fn chunk_start_4(total: i64, idx: i64) -> i64
    requires total >= 0 && total <= 1000000
    requires idx >= 0 && idx <= 4
    ensures result >= 0 && result <= total
{
    if idx == 4 { return total; }
    let q = total / 4;
    let r = total % 4;
    let extra = if idx < r { idx } else { r };
    if idx == 0 { return 0; }
    if idx == 1 { return q + extra; }
    if idx == 2 { return q + q + extra; }
    return q + q + q + extra;
}

fn chunk_start(total: i64, workers: i64, idx: i64) -> i64 {
    if total <= 0 || workers <= 0 || idx <= 0 { return 0; }
    if idx >= workers { return total; }
    let base = total / workers;
    let rem = total % workers;
    let extra = if idx < rem { idx } else { rem };
    let s = idx * base + extra;
    return if s > total { total } else { s };
}

// Bounds-checked job slot validator (native K formal verification target).
fn valid_job_slot(idx: i64, count: i64) -> bool
    requires count >= 0 && count <= 256
    ensures result == (idx >= 0 && idx < count)
{
    return idx >= 0 && idx < count;
}

struct WorkRange {
    begin: i64 = 0,
    end:   i64 = 0,
}

fn split_work(total: i64, workers: i64, out_ranges: WorkRange[>..]&) -> i64 {
    out_ranges.clear();
    if total <= 0 { return 0; }
    let w = if workers < 1 { 1 } else if workers > MAX_WORKERS { MAX_WORKERS } else { workers };
    let eff = if w > total { total } else { w };
    for i in eff {
        let s = chunk_start(total, eff, i);
        let e = chunk_start(total, eff, i + 1);
        if e > s { out_ranges.push(WorkRange { begin: s, end: e }); }
    }
    return out_ranges.len;
}

struct JobDesc {
    job_id:   i64  = 0,
    wave:     i64  = 0,
    priority: i32  = 0,
    begin:    i64  = 0,
    end:      i64  = 0,
    done:     bool = false,
}

root struct Queue {
    jobs: JobDesc[>..] = [],
}

fn enqueue(q: Queue&, job_id: i64, wave: i64, priority: i32, begin: i64, end: i64) -> bool {
    if q.jobs.len >= MAX_JOBS || end < begin { return false; }
    q.jobs.push(JobDesc { job_id: job_id, wave: wave, priority: priority, begin: begin, end: end, done: false });
    return true;
}

// Deterministic priority order within each wave (higher priority first, tie-broken by job_id asc).
fn sort_by_wave_priority(q: Queue&) {
    for i in 1..q.jobs.len {
        let key = q.jobs[i];
        var j = i - 1;
        while j >= 0 && (q.jobs[j].wave > key.wave
                         || (q.jobs[j].wave == key.wave && q.jobs[j].priority < key.priority)
                         || (q.jobs[j].wave == key.wave && q.jobs[j].priority == key.priority && q.jobs[j].job_id > key.job_id)) {
            q.jobs[j + 1] = q.jobs[j];
            j -= 1;
        }
        q.jobs[j + 1] = key;
    }
}
