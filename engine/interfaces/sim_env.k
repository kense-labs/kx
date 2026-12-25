// Pure-K, KRun-safe Vectorized Headless Simulation & AI Rollout Interface (Gym/PettingZoo-aligned).
// Enables deterministic 100x-1000x real-time RL training, counterfactual MCTS branching,
// automated playtesting, and regression fuzzing for any game built on KX.
namespace sim_env;

import std;
import engine.domain.ecs;
import engine.domain.snapshot;
import engine.domain.agent_protocol;

struct RolloutConfig {
    seed:          u64 = 1,
    max_ticks:     i64 = 600,
    hash_interval: i64 = 60,
}

struct StepOutcome {
    tick:       i64  = 0,
    reward:     f32  = 0.0,
    terminated: bool = false,
    truncated:  bool = false,
    state_hash: u64  = 0,
}

struct RolloutSummary {
    seed:          u64 = 0,
    ticks_run:     i64 = 0,
    total_reward:  f32 = 0.0,
    terminated:    bool = false,
    final_hash:    u64 = 0,
}

// Run a deterministic headless rollout with caller-supplied reset, policy, and step callbacks.
fn run_rollout<
    Reset: fn(u64, ecs::World&),
    Policy: fn(i64, const ecs::World&) -> i64,
    Step: fn(i64, ecs::World&) -> f32,
    Done: fn(const ecs::World&) -> bool
>(cfg: RolloutConfig, w: ecs::World&) -> RolloutSummary {
    ecs::reset(w);
    Reset(cfg.seed, w);
    ecs::flush(w);
    var total_r: f32 = 0.0;
    var ticks: i64 = 0;
    var term = false;
    let limit = if cfg.max_ticks > 0 { cfg.max_ticks } else { 1 };
    while ticks < limit {
        let act = Policy(ticks, w);
        let r = Step(act, w);
        ecs::flush(w);
        w.tick += 1;
        ticks += 1;
        total_r += r;
        if Done(w) {
            term = true;
            break;
        }
    }
    return RolloutSummary {
        seed: cfg.seed,
        ticks_run: ticks,
        total_reward: total_r,
        terminated: term,
        final_hash: snapshot::state_hash(w),
    };
}

// Counterfactual branch evaluator: forks state, simulates `horizon` ticks under a candidate action,
// measures reward, and restores exact pre-branch state!
fn evaluate_counterfactual<
    Step: fn(i64, ecs::World&) -> f32
>(bp: snapshot::BranchPool&, w: ecs::World&, candidate_action: i64, horizon: i64) -> f32, u64, bool {
    let bid = snapshot::pool_fork(bp, w);
    if bid < 0 { return 0.0, 0, false; }
    var score: f32 = 0.0;
    let steps = if horizon > 0 { horizon } else { 1 };
    for _i in steps {
        score += Step(candidate_action, w);
        ecs::flush(w);
        w.tick += 1;
    }
    let end_h = snapshot::state_hash(w);
    let restored = snapshot::pool_restore(bp, bid, w);
    return score, end_h, restored;
}

// Format a structured semantic observation JSON packet for LLM/MCP/RL agents.
fn observe_world_json(w: const ecs::World&, reg: const agent_protocol::ToolRegistry&, out: u8[>..]&) {
    out.clear();
    var live_cnt: i64 = 0;
    for id in 1..w.entities.len {
        if w.entities[id].alive { live_cnt += 1; }
    }
    out.append("{\"tick\":"); format(out, w.tick);
    out.append(",\"revision\":"); format(out, w.revision);
    out.append(",\"live_entities\":"); format(out, live_cnt);
    out.append(",\"state_hash\":"); format(out, snapshot::state_hash(w));
    out.append(",\"tx_state\":"); format(out, reg.tx_state);
    out.push('}');
}
