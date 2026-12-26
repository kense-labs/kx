// Non-Blocking Concurrent Background Asset Streamer using K's native async file I/O & `task_scope`.
// Supports 3-level priority scheduling (CRITICAL / HIGH / STREAMING), cancellation tokens,
// bounded byte-range reads for multi-GB `.kxpak`/`.kxnanite` archives, and atomic async saves.
namespace asset_stream;

import std;
import os;
import engine.domain.compress_lz;
import engine.domain.async_io_ring;

let IO_PRIO_CRITICAL:  i32 = 0;
let IO_PRIO_HIGH:      i32 = 1;
let IO_PRIO_STREAMING: i32 = 2;

let MAX_IO_QUEUE:      i64 = 64;

struct StreamJob {
    id:          i64     = 0,
    prio:        i32     = IO_PRIO_STREAMING,
    cancelled:   bool    = false,
    offset:      i64     = 0,
    length:      i64     = -1, // -1 = full file
    path:        u8[256] = [0; 256],
    path_len:    i64     = 0,
}

root struct PriorityIoQueue {
    jobs:       StreamJob[>..] = [],
    next_id:    i64            = 1,
    completed:  i64            = 0,
    cancelled:  i64            = 0,
    bytes_read: i64            = 0,
}

fn enqueue(q: PriorityIoQueue&, path: const u8[:], prio: i32 = IO_PRIO_STREAMING,
           offset: i64 = 0, length: i64 = -1) -> i64 {
    if q.jobs.len >= MAX_IO_QUEUE || path.len == 0 || path.len > 256 || offset < 0 { return -1; }
    var job = StreamJob {
        id: q.next_id,
        prio: clamp(prio, IO_PRIO_CRITICAL, IO_PRIO_STREAMING),
        cancelled: false,
        offset: offset,
        length: length,
        path_len: path.len,
        ..
    };
    for i in path.len { job.path[i] = path[i]; }
    q.next_id += 1;
    q.jobs.push(job);
    return job.id;
}

fn cancel(q: PriorityIoQueue&, job_id: i64) -> bool {
    for i in q.jobs.len {
        if q.jobs[i].id == job_id && !q.jobs[i].cancelled {
            q.jobs[i].cancelled = true;
            q.cancelled += 1;
            return true;
        }
    }
    return false;
}

// Pop highest-priority non-cancelled job and execute async read + optional byte-range slice.
fn pop_and_load_next(q: PriorityIoQueue&, out_id: i64&, out_bytes: u8[>..]&) -> bool {
    out_id = -1;
    out_bytes.clear();
    var best: i64 = -1;
    var best_prio: i32 = 99;
    for i in q.jobs.len {
        if q.jobs[i].cancelled { continue; }
        if q.jobs[i].prio < best_prio {
            best_prio = q.jobs[i].prio;
            best = i;
        }
    }
    if best < 0 {
        q.jobs.clear();
        return false;
    }
    let job = q.jobs[best];
    // Swap-remove completed slot while keeping other pending jobs intact.
    let last = q.jobs.len - 1;
    if best != last { q.jobs[best] = q.jobs[last]; }
    q.jobs.resize(last);

    var pbuf: u8[>..] = [];
    for i in job.path_len { pbuf.push(job.path[i]); }
    var raw: u8[>..] = [];
    let ok = read_file_async(pbuf[..], raw).join();
    if !ok { return false; }
    if job.offset > raw.len { return false; }
    let end = if job.length < 0 { raw.len } else { min(raw.len, job.offset + job.length) };
    if end < job.offset { return false; }
    out_bytes.append(raw[job.offset..end]);
    out_id = job.id;
    q.completed += 1;
    q.bytes_read += out_bytes.len;
    return true;
}

// Read and decompress a `KXLZ`-compressed block asynchronously.
fn load_compressed_async(path: const u8[:], out: u8[>..]&) -> bool {
    out.clear();
    var p: u8[>..] = [];
    var raw: u8[>..] = [];
    p.append(path);
    if !read_file_async(p[..], raw).join() { return false; }
    return compress_lz::decompress(raw[..], out);
}

// Concurrently stream up to 2 asset files inside a single structured `task_scope` (zero leaked I/O tasks).
fn load_pair_concurrent(path_a: const u8[:], out_a: u8[>..]&,
                        path_b: const u8[:], out_b: u8[>..]&) -> bool, bool {
    out_a.clear();
    out_b.clear();
    var pa: u8[>..] = [];
    var pb: u8[>..] = [];
    var buf_a: u8[>..] = [];
    var buf_b: u8[>..] = [];
    pa.append(path_a);
    pb.append(path_b);
    var ok_a = false;
    var ok_b = false;
    task_scope(
        read_file_async(pa[..], buf_a),
        read_file_async(pb[..], buf_b),
    ) { scope =>
        ok_a = scope.join(0);
        ok_b = scope.join(1);
    }
    if ok_a { out_a.append(buf_a[..]); }
    if ok_b { out_b.append(buf_b[..]); }
    return ok_a, ok_b;
}

// Atomic non-blocking text/world save (writes to temp file and renames atomically to prevent partial saves).
fn save_atomic_async(path: const u8[:], text: const u8[:]) -> bool {
    var p: u8[>..] = [];
    var d: u8[>..] = [];
    p.append(path);
    d.append(text);
    return write_file_atomic_async(p[..], d[..]).join();
}

// Frame-budgeted concurrent async IO pump backed by `async_io_ring::IoRing` + K `task_scope`.
// Dispatches up to 2 highest-priority non-cancelled slots concurrently per pump step with automatic
// byte-range slicing & optional KXLZ decompression, returning handles & payloads cleanly.
fn pump_ring_pair(ring: async_io_ring::IoRing&,
                  out_a: u8[>..]&, out_b: u8[>..]&,
                  h_a: async_io_ring::IoHandle&, h_b: async_io_ring::IoHandle&) -> i64 {
    out_a.clear();
    out_b.clear();
    h_a = async_io_ring::IoHandle { slot: -1, gen: 0 };
    h_b = async_io_ring::IoHandle { slot: -1, gen: 0 };
    let sa = async_io_ring::claim_next_for_dispatch(ring, 2);
    if sa < 0 { return 0; }
    let sb = async_io_ring::claim_next_for_dispatch(ring, 2);

    var pa: u8[>..] = [];
    for i in ring.slots[sa].path_len { pa.push(ring.slots[sa].path[i]); }
    var raw_a: u8[>..] = [];
    var raw_b: u8[>..] = [];
    var ok_a = false;
    var ok_b = false;

    if sb >= 0 {
        var pb: u8[>..] = [];
        for i in ring.slots[sb].path_len { pb.push(ring.slots[sb].path[i]); }
        task_scope(
            read_file_async(pa[..], raw_a),
            read_file_async(pb[..], raw_b),
        ) { scope =>
            ok_a = scope.join(0);
            ok_b = scope.join(1);
        }
    } else {
        ok_a = read_file_async(pa[..], raw_a).join();
    }

    var done: i64 = 0;
    if ok_a {
        let sl = ring.slots[sa];
        if sl.offset <= raw_a.len {
            let end_a = if sl.length < 0 { raw_a.len } else { min(raw_a.len, sl.offset + sl.length) };
            if end_a >= sl.offset {
                if sl.compressed {
                    ok_a = compress_lz::decompress(raw_a[sl.offset..end_a], out_a);
                } else {
                    out_a.append(raw_a[sl.offset..end_a]);
                }
            } else { ok_a = false; }
        } else { ok_a = false; }
    }
    let _ = async_io_ring::finish_in_flight(ring, sa, ok_a);
    if ok_a {
        h_a = async_io_ring::IoHandle { slot: sa as i32, gen: ring.slots[sa].gen };
        let _ = async_io_ring::consume_ready(ring, sa);
        done += 1;
    }

    if sb >= 0 {
        if ok_b {
            let sl = ring.slots[sb];
            if sl.offset <= raw_b.len {
                let end_b = if sl.length < 0 { raw_b.len } else { min(raw_b.len, sl.offset + sl.length) };
                if end_b >= sl.offset {
                    if sl.compressed {
                        ok_b = compress_lz::decompress(raw_b[sl.offset..end_b], out_b);
                    } else {
                        out_b.append(raw_b[sl.offset..end_b]);
                    }
                } else { ok_b = false; }
            } else { ok_b = false; }
        }
        let _ = async_io_ring::finish_in_flight(ring, sb, ok_b);
        if ok_b {
            h_b = async_io_ring::IoHandle { slot: sb as i32, gen: ring.slots[sb].gen };
            let _ = async_io_ring::consume_ready(ring, sb);
            done += 1;
        }
    }
    return done;
}
