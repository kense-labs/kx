// Pure-K UE5 Network Prediction + Server 64-Tick Hitbox Rewind (Lag Compensation, KRun-safe).
// Enables instant zero-latency client movement with authoritative rollback reconciliation, AND
// fair RTT-compensated hitscan/projectile checks on the server by rewinding target bounding spheres!
namespace net_prediction;

import std;
import vec;
import math;

let HISTORY_TICKS: i64 = 64; // ~1.06s @ 60 Hz
let MAX_TARGETS:   i64 = 32;

// Formal history ring slot mapping (native K SMT target).
fn ring_slot(tick: i64) -> i64
    requires tick >= 0 && tick <= 1000000000
    ensures result >= 0 && result < 64
{
    return tick - (tick / 64) * 64;
}

// Formal rewind tick clamper (native K SMT target): never rewinds past the 63-tick window or future!
fn clamp_rewind_tick(server_tick: i64, requested_tick: i64) -> i64
    requires server_tick >= 0 && server_tick <= 1000000000
    ensures result >= 0 && result <= server_tick && (server_tick - result) <= 63
{
    let min_t = if server_tick > 63 { server_tick - 63 } else { 0 };
    if requested_tick < min_t { return min_t; }
    if requested_tick > server_tick { return server_tick; }
    return requested_tick;
}

struct MoveInput {
    tick: i64    = 0,
    dir:  float3 = float3 { 0.0, 0.0, 0.0 },
    speed: f32   = 6.0,
    dt:    f32   = 0.0166667,
}

struct ClientPredictor {
    pos:            float3        = float3 { 0.0, 0.0, 0.0 },
    visual_err:     float3        = float3 { 0.0, 0.0, 0.0 },
    pending:        MoveInput[64] = [MoveInput { .. }; 64],
    head_tick:      i64           = 0,
    acked_tick:     i64           = 0,
    reconciles:     i64           = 0,
}

fn integrate_move(pos: float3, inp: MoveInput) -> float3 {
    let dl = length(inp.dir);
    let dn = if dl > 0.001 { inp.dir * float3 { 1.0 / dl, 1.0 / dl, 1.0 / dl } } else { float3 { 0.0, 0.0, 0.0 } };
    let step = clamp(inp.speed, 0.0, 40.0) * clamp(inp.dt, 0.001, 0.05);
    return pos + dn * float3 { step, step, step };
}

fn predict_local(cp: ClientPredictor&, inp: MoveInput) {
    if inp.tick < 0 { return; }
    let slot = ring_slot(inp.tick);
    cp.pending[slot] = inp;
    cp.pos = integrate_move(cp.pos, inp);
    if inp.tick > cp.head_tick { cp.head_tick = inp.tick; }
    // Smoothly decay visual reconciliation error
    cp.visual_err = cp.visual_err * float3 { 0.82, 0.82, 0.82 };
}

// Reconcile local predicted state against authoritative server position at `auth_tick`.
// Replays only unacked ticks `(auth_tick + 1 .. head_tick]` and absorbs error into smooth `visual_err`!
fn reconcile(cp: ClientPredictor&, auth_tick: i64, auth_pos: float3) -> f32 {
    if auth_tick < cp.acked_tick || auth_tick > cp.head_tick { return 0.0; }
    let old_pos = cp.pos;
    var sim_pos = auth_pos;
    let replay_start = max(auth_tick + 1, cp.head_tick - 62);
    for t in replay_start..(cp.head_tick + 1) {
        if t < 0 { continue; }
        let inp = cp.pending[ring_slot(t)];
        if inp.tick == t {
            sim_pos = integrate_move(sim_pos, inp);
        }
    }
    cp.acked_tick = auth_tick;
    let err = length(sim_pos - old_pos);
    if err > 0.005 {
        cp.visual_err = cp.visual_err + (old_pos - sim_pos);
        cp.pos = sim_pos;
        cp.reconciles += 1;
    }
    return err;
}

// --- Server 64-Tick Historical Hitbox Ring for Lag-Compensated Raycasts ---

struct HitboxSnap {
    tick:   i64        = -1,
    active: u8[32]     = [0; 32],
    pos:    float3[32] = [float3 { 0.0, 0.0, 0.0 }; 32],
    radius: f32[32]    = [0.5; 32],
}

root struct LagCompServer {
    snaps:       HitboxSnap[64] = [HitboxSnap { .. }; 64],
    server_tick: i64            = 0,
    rewinds:     i64            = 0,
}

fn record_server_tick(ls: LagCompServer&, tick: i64, count: i64, pos: const float3[:], rad: const f32[:]) {
    if tick < 0 { return; }
    let slot = ring_slot(tick);
    var sn = HitboxSnap { tick: tick, .. };
    let n = min(count, min(MAX_TARGETS, min(pos.len, rad.len)));
    for i in n {
        sn.active[i] = 1;
        sn.pos[i] = pos[i];
        sn.radius[i] = max(0.05, rad[i]);
    }
    ls.snaps[slot] = sn;
    if tick > ls.server_tick { ls.server_tick = tick; }
}

// Rewind server hitboxes to the shooter's view tick (`server_tick - rtt_ticks`) and test ray-sphere hit!
// Returns (hit_target_idx or -1, hit_dist).
fn raycast_rewound(ls: LagCompServer&, shooter_tick: i64, origin: float3, dir_in: float3, max_dist: f32) -> i64, f32 {
    let rt = clamp_rewind_tick(ls.server_tick, shooter_tick);
    let sn = ls.snaps[ring_slot(rt)];
    if sn.tick != rt { return -1, max_dist; }
    ls.rewinds += 1;
    let dir = normalize(dir_in);
    var best_id: i64 = -1;
    var best_t: f32 = max_dist;
    for i in MAX_TARGETS {
        if sn.active[i] == 0 { continue; }
        let oc = origin - sn.pos[i];
        let b = dot(oc, dir);
        let c = dot(oc, oc) - sn.radius[i] * sn.radius[i];
        let disc = b * b - c;
        if disc < 0.0 { continue; }
        let t = -b - sqrt(disc);
        if t >= 0.0 && t < best_t {
            best_t = t;
            best_id = i;
        }
    }
    return best_id, best_t;
}
