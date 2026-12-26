// Pure-K UE5.5 Chaos Destruction Debris Sleep & Recycling Budget Pool (KRun-safe).
// Prevents post-destruction frame collapse via velocity-hysteresis sleeping, blast-radius waking,
// and strict active-awake budget enforcement with smooth fade-out recycling.
namespace debris_sleep;

import std;
import vec;

let MAX_DEBRIS: i64 = 256;

let DEBRIS_FREE:     i64 = 0;
let DEBRIS_AWAKE:    i64 = 1;
let DEBRIS_SLEEPING: i64 = 2;
let DEBRIS_FADING:   i64 = 3;

// --- Formally Verified Contracts (Native K Built-In SMT Prover: 6 Obligations) ---

fn valid_debris_idx(idx: i64, cap: i64) -> bool
    requires cap >= 0 && cap <= MAX_DEBRIS
    ensures result == (idx >= 0 && idx < cap)
{
    return idx >= 0 && idx < cap;
}

fn valid_debris_state(st: i64) -> bool
    ensures result == (st >= DEBRIS_FREE && st <= DEBRIS_FADING)
{
    return st >= DEBRIS_FREE && st <= DEBRIS_FADING;
}

fn awake_within_budget(awake: i64, budget: i64) -> bool
    requires awake >= 0 && budget >= 0 && budget <= MAX_DEBRIS
    ensures result == (awake <= budget)
{
    return awake <= budget;
}

fn sleep_counter_advances(cur: i64, thresh: i64) -> i64
    requires cur >= 0 && thresh >= 1 && thresh <= 120 && cur <= thresh
    ensures result >= cur && result <= thresh
{
    if cur < thresh { return cur + 1; }
    return thresh;
}

fn can_enter_sleep(ticks: i64, thresh: i64) -> bool
    requires ticks >= 0 && thresh >= 1
    ensures result == (ticks >= thresh)
{
    return ticks >= thresh;
}

fn fade_step_nonneg(alpha_milli: i64, delta_milli: i64) -> i64
    requires alpha_milli >= 0 && alpha_milli <= 1000 && delta_milli >= 0 && delta_milli <= 1000
    ensures result >= 0 && result <= alpha_milli
{
    if delta_milli >= alpha_milli { return 0; }
    return alpha_milli - delta_milli;
}

// Scalar/vec-only struct (ClassDB / MCP reflection-ready!).
struct DebrisBody {
    pos:         float3 = float3 { 0.0, 0.0, 0.0 },
    vel:         float3 = float3 { 0.0, 0.0, 0.0 },
    state:       i64    = DEBRIS_FREE,
    sleep_ticks: i64    = 0,
    age_ticks:   i64    = 0,
    fade_milli:  i64    = 1000,
}

struct DebrisPool {
    bodies:           DebrisBody[256] = [DebrisBody { .. }; 256],
    capacity:         i64             = 64,
    max_awake_budget: i64             = 16,
    awake_count:      i64             = 0,
    sleep_count:      i64             = 0,
    sleep_thresh:     i64             = 4,
    recycled_total:   i64             = 0,
    woken_total:      i64             = 0,
}

fn evict_oldest_awake(pool: DebrisPool&) -> bool {
    let cap = clamp(pool.capacity, 1, MAX_DEBRIS);
    var oldest: i64 = -1;
    var best_age: i64 = -1;
    for i in cap {
        if pool.bodies[i].state == DEBRIS_AWAKE && pool.bodies[i].age_ticks > best_age {
            best_age = pool.bodies[i].age_ticks;
            oldest = i;
        }
    }
    if oldest < 0 { return false; }
    pool.bodies[oldest].state = DEBRIS_FADING;
    pool.bodies[oldest].vel = float3 { 0.0, 0.0, 0.0 };
    pool.awake_count = max(0, pool.awake_count - 1);
    return true;
}

fn spawn_debris(pool: DebrisPool&, pos: float3, vel: float3) -> i64 {
    let cap = clamp(pool.capacity, 1, MAX_DEBRIS);
    let bud = clamp(pool.max_awake_budget, 1, cap);
    while !awake_within_budget(pool.awake_count + 1, bud) {
        if !evict_oldest_awake(pool) { return -1; }
    }
    var slot: i64 = -1;
    for i in cap {
        if pool.bodies[i].state == DEBRIS_FREE { slot = i; break; }
    }
    if slot < 0 {
        for i in cap {
            if pool.bodies[i].state == DEBRIS_FADING { slot = i; break; }
        }
    }
    if slot < 0 { return -1; }
    pool.bodies[slot] = DebrisBody {
        pos: pos, vel: vel, state: DEBRIS_AWAKE, sleep_ticks: 0, age_ticks: 0, fade_milli: 1000,
    };
    pool.awake_count += 1;
    return slot;
}

// Step all debris: integrate awake bodies, put low-velocity bodies to sleep, fade & recycle expired ones.
fn step_debris_pool(pool: DebrisPool&, dt: f32, sleep_vel_thresh: f32 = 0.25) -> i64 {
    let cap = clamp(pool.capacity, 1, MAX_DEBRIS);
    let st_req = clamp(pool.sleep_thresh, 1, 120);
    var stepped: i64 = 0;
    for i in cap {
        if !valid_debris_idx(i, cap) { break; }
        let st = pool.bodies[i].state;
        if !valid_debris_state(st) || st == DEBRIS_FREE { continue; }
        pool.bodies[i].age_ticks += 1;
        if st == DEBRIS_AWAKE {
            stepped += 1;
            pool.bodies[i].vel = pool.bodies[i].vel * 0.85;
            pool.bodies[i].pos = pool.bodies[i].pos + pool.bodies[i].vel * dt;
            if pool.bodies[i].pos.y < 0.0 {
                pool.bodies[i].pos.y = 0.0;
                pool.bodies[i].vel.y = 0.0;
            }
            if length(pool.bodies[i].vel) < sleep_vel_thresh {
                let nt = sleep_counter_advances(min(pool.bodies[i].sleep_ticks, st_req), st_req);
                pool.bodies[i].sleep_ticks = nt;
                if can_enter_sleep(nt, st_req) {
                    pool.bodies[i].state = DEBRIS_SLEEPING;
                    pool.bodies[i].vel = float3 { 0.0, 0.0, 0.0 };
                    pool.awake_count = max(0, pool.awake_count - 1);
                    pool.sleep_count += 1;
                }
            } else {
                pool.bodies[i].sleep_ticks = 0;
            }
        } else if st == DEBRIS_FADING {
            let nf = fade_step_nonneg(clamp(pool.bodies[i].fade_milli, 0, 1000), 250);
            pool.bodies[i].fade_milli = nf;
            if nf == 0 {
                pool.bodies[i].state = DEBRIS_FREE;
                pool.recycled_total += 1;
            }
        }
    }
    return stepped;
}

// Wake sleeping debris within blast radius while strictly preserving max_awake_budget!
fn wake_in_blast_radius(pool: DebrisPool&, center: float3, radius: f32, impulse: f32) -> i64 {
    let cap = clamp(pool.capacity, 1, MAX_DEBRIS);
    let bud = clamp(pool.max_awake_budget, 1, cap);
    var woken: i64 = 0;
    for i in cap {
        if pool.bodies[i].state != DEBRIS_SLEEPING { continue; }
        let d = pool.bodies[i].pos - center;
        let dl = length(d);
        if dl <= radius {
            if !awake_within_budget(pool.awake_count + 1, bud) {
                if !evict_oldest_awake(pool) { break; }
            }
            let dir = if dl > 1.0e-5 { d / dl } else { float3 { 0.0, 1.0, 0.0 } };
            pool.bodies[i].state = DEBRIS_AWAKE;
            pool.bodies[i].sleep_ticks = 0;
            pool.bodies[i].vel = dir * impulse + float3 { 0.0, impulse * 0.35, 0.0 };
            pool.sleep_count = max(0, pool.sleep_count - 1);
            pool.awake_count += 1;
            pool.woken_total += 1;
            woken += 1;
        }
    }
    return woken;
}
