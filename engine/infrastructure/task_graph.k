// Native Multi-Core OS-Thread TaskGraph Runner (structured spawn + deterministic join).
// Uses K's native `thread_fn` / `thread_spawn` / `thread_wait` + `channel` with strict reclamation.
namespace task_graph;

import std;
import channel;
import engine.domain.task_plan;

// Deterministic hash workload worker proving lock-free multi-core parallel chunk reduction.
thread_fn hash_chunk_worker(ch_id: u64, chunk_idx: i64, begin: i64, end: i64) {
    var acc: u64 = 14695981039346656037;
    var i = begin;
    while i < end {
        acc = (acc ^ (i as u64)) * 1099511628211;
        i += 1;
    }
    let ch = channel::Channel<u64> { id: ch_id };
    let _ = channel::send_async(ch, acc ^ (chunk_idx as u64)).join();
}

// Execute a deterministic multi-core chunked reduction across `workers` OS threads with strict barrier join.
fn parallel_hash_range(total: i64, workers: i64) -> u64 {
    var ranges: task_plan::WorkRange[>..] = [];
    let n = task_plan::split_work(total, workers, ranges);
    if n <= 0 { return 0; }
    var chs: u64[>..] = [];
    var tids: i64[>..] = [];
    for i in n {
        let ch = channel::open<u64>(1);
        chs.push(ch.id);
        tids.push(thread_spawn(hash_chunk_worker, ch.id, i, ranges[i].begin, ranges[i].end));
    }
    // Deterministic ordered barrier join (zero leaked threads, order-independent reduction).
    var combined: u64 = 14695981039346656037;
    for i in n {
        thread_wait(tids[i]);
        let ch = channel::Channel<u64> { id: chs[i] };
        let val, ok = channel::recv_async(ch).join();
        if ok { combined = (combined ^ val) * 1099511628211; }
        channel::close(ch);
    }
    return combined;
}
