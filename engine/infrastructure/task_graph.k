// Native Multi-Core OS-Thread TaskGraph Runner (structured spawn + deterministic join).
// Uses K's native `thread_fn` / `thread_spawn` / `thread_wait` + `channel` with strict reclamation.
namespace task_graph;

import std;
import channel;
import engine.domain.task_plan;

// Deterministic hash workload chunk (index-mixed commutative XOR -> bit-exact across ANY worker count!).
fn hash_chunk_range(begin: i64, end: i64) -> u64 {
    var xor_acc: u64 = 0;
    var i = begin;
    while i < end {
        let mixed = (((i as u64) ^ 14695981039346656037) * 1099511628211) ^ ((i as u64) * 0x9e3779b97f4a7c15);
        xor_acc ^= mixed;
        i += 1;
    }
    return xor_acc;
}

thread_fn hash_chunk_worker(ch_id: u64, begin: i64, end: i64) {
    let acc = hash_chunk_range(begin, end);
    let ch = channel::Channel<u64> { id: ch_id };
    let _ = channel::send_async(ch, acc).join();
}

// Execute a deterministic multi-core chunked reduction across `workers` OS threads with strict barrier join.
// Guaranteed bit-exact identical output for ANY `workers >= 1`, with synchronous fallback if `thread_spawn` fails.
fn parallel_hash_range(total: i64, workers: i64) -> u64 {
    var ranges: task_plan::WorkRange[>..] = [];
    let n = task_plan::split_work(total, workers, ranges);
    if n <= 0 { return 0; }
    var chs:          u64[>..] = [];
    var tids:         i64[>..] = [];
    var fallback_acc: u64      = 0;
    for i in n {
        let ch = channel::open<u64>(1);
        let tid = thread_spawn(hash_chunk_worker, ch.id, ranges[i].begin, ranges[i].end);
        if tid < 0 {
            channel::close(ch);
            fallback_acc ^= hash_chunk_range(ranges[i].begin, ranges[i].end);
        } else {
            chs.push(ch.id);
            tids.push(tid);
        }
    }
    // Deterministic ordered barrier join (zero leaked threads, order- & worker-count-independent reduction).
    var combined: u64 = fallback_acc;
    for i in tids.len {
        thread_wait(tids[i]);
        let ch = channel::Channel<u64> { id: chs[i] };
        let val, ok = channel::recv_async(ch).join();
        if ok { combined ^= val; }
        channel::close(ch);
    }
    return combined;
}

// Deterministic chunked work summary for parallel culling, bucketing, and
// shadow/indirect encoding. Avoids spawning OS threads for tiny workloads
// (< MIN_PARALLEL_ITEMS) while guaranteeing bit-exact reduction across workers.
let MIN_PARALLEL_ITEMS: i64 = 2048;

struct WorkBatchSummary {
    total_items:  i64 = 0,
    chunk_count:  i64 = 0,
    used_threads: bool = false,
    checksum:     u64 = 0,
}

fn run_chunked_work(total: i64, workers: i64) -> WorkBatchSummary {
    if total <= 0 {
        return WorkBatchSummary { .. };
    }
    if workers <= 1 || total < MIN_PARALLEL_ITEMS {
        return WorkBatchSummary {
            total_items:  total,
            chunk_count:  1,
            used_threads: false,
            checksum:     hash_chunk_range(0, total),
        };
    }
    var ranges: task_plan::WorkRange[>..] = [];
    let n = task_plan::split_work(total, workers, ranges);
    let acc = parallel_hash_range(total, workers);
    WorkBatchSummary {
        total_items:  total,
        chunk_count:  n,
        used_threads: n > 1,
        checksum:     acc,
    }
}
