// Multi-Core OS-Thread Vectorized Headless Simulation Runner (RL / MCTS / AI Tree Search).
// Steps N independent deterministic ECS + SpatialHash + Snapshot worlds concurrently across CPU cores
// using K's native `thread_spawn`/`thread_wait` + `channel` with bit-exact order-independent reduction.
namespace vec_env;

import std;
import vec;
import channel;
import engine.domain.ecs;
import engine.domain.snapshot;
import engine.domain.spatial_index;
import engine.domain.task_plan;

struct VecRolloutResult {
    envs_run:      i64 = 0,
    total_steps:   i64 = 0,
    combined_hash: u64 = 0,
}

fn run_single_env(seed: u64, ticks: i64) -> u64 {
    var w = ecs::World { .. };
    var sh = spatial_index::SpatialHash3D { .. };
    spatial_index::hash_init(sh, 4.0);
    var eids: i64[16] = [0; 16];
    for i in 16 {
        let id = ecs::spawn(w);
        eids[i] = id;
        let px = (((seed + (i as u64) * 7) % 31) as i64) - 15;
        let py = (((seed + (i as u64) * 13) % 31) as i64) - 15;
        ecs::put(w, id, 0, px, py);
        ecs::put(w, id, 1, if (i % 2) == 0 { 1 } else { -1 }, 1);
        spatial_index::hash_upsert(sh, id, float3 { px, 0.0, py }, float3 { 0.5, 0.5, 0.5 });
    }
    ecs::flush(w);
    var hits: i64[>..] = [];
    for t in ticks {
        for i in 16 {
            let id = eids[i];
            let p = ecs::get(w, id, 0);
            let v = ecs::get(w, id, 1);
            let nx = (p.x + v.x + 16) % 32 - 16;
            let ny = (p.y + v.y + 16) % 32 - 16;
            ecs::put(w, id, 0, nx, ny);
            spatial_index::hash_upsert(sh, id, float3 { nx, 0.0, ny }, float3 { 0.5, 0.5, 0.5 });
        }
        if (t % 4) == 0 {
            let _ = spatial_index::hash_query_sphere(sh, float3 { 0.0, 0.0, 0.0 }, 8.0, hits);
        }
        ecs::flush(w);
        w.tick += 1;
    }
    return snapshot::state_hash(w) ^ (hits.len as u64);
}

fn run_env_chunk(env_begin: i64, env_end: i64, ticks: i64, base_seed: u64) -> u64 {
    // XOR-combine per-env hashes indexed by env_id so reduction is bit-exact independent of worker count!
    var xor_acc: u64 = 0;
    var i = env_begin;
    while i < env_end {
        let seed = base_seed + (i as u64) * 1315423911 + 1;
        let h = run_single_env(seed, ticks);
        // Mix env index into hash before commutative XOR so order & chunking never change result!
        let mixed = (h ^ ((i as u64) * 1099511628211 + 14695981039346656037)) * 1099511628211;
        xor_acc ^= mixed;
        i += 1;
    }
    return xor_acc;
}

thread_fn vec_env_worker(ch_id: u64, env_begin: i64, env_end: i64, ticks: i64, base_seed: u64) {
    let xor_acc = run_env_chunk(env_begin, env_end, ticks, base_seed);
    let ch = channel::Channel<u64> { id: ch_id };
    let _ = channel::send_async(ch, xor_acc).join();
}

// Run `num_envs` independent simulation worlds for `ticks_per_env` ticks each across `workers` OS threads.
// Guaranteed bit-exact identical `combined_hash` for ANY `workers >= 1` (with sync fallback if thread_spawn fails)!
fn run_parallel_rollouts(num_envs: i64, ticks_per_env: i64, base_seed: u64, workers: i64) -> VecRolloutResult {
    if num_envs <= 0 || ticks_per_env <= 0 { return VecRolloutResult { .. }; }
    var ranges: task_plan::WorkRange[>..] = [];
    let n = task_plan::split_work(num_envs, workers, ranges);
    if n <= 0 { return VecRolloutResult { .. }; }
    var chs: u64[>..] = [];
    var tids: i64[>..] = [];
    var combined: u64 = 0;
    for i in n {
        let ch = channel::open<u64>(1);
        let tid = thread_spawn(vec_env_worker, ch.id, ranges[i].begin, ranges[i].end, ticks_per_env, base_seed);
        if tid < 0 {
            channel::close(ch);
            combined ^= run_env_chunk(ranges[i].begin, ranges[i].end, ticks_per_env, base_seed);
        } else {
            chs.push(ch.id);
            tids.push(tid);
        }
    }
    for i in tids.len {
        thread_wait(tids[i]);
        let ch = channel::Channel<u64> { id: chs[i] };
        let val, ok = channel::recv_async(ch).join();
        if ok { combined ^= val; }
        channel::close(ch);
    }
    return VecRolloutResult {
        envs_run: num_envs,
        total_steps: num_envs * ticks_per_env,
        combined_hash: combined,
    };
}
