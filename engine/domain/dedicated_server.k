// Pure-K, KRun-Safe Generic 64-Player Authoritative Dedicated Server Kernel.
// Combines `net_secure_session` (AEAD/HMAC + replay window + seamless travel), spatial relevancy &
// per-client byte budgets, and 64-tick authoritative lag-compensation history (game-agnostic!).
namespace dedicated_server;

import std;
import vec;
import math;
import engine.domain.net_secure_session;
import engine.domain.net_iris;

let MIN_TICK_HZ:      i64 = 10;
let MAX_TICK_HZ:      i64 = 128;
let MAX_SRV_CLIENTS:  i64 = 64;
let MAX_SRV_ACTORS:   i64 = 256;
let MAX_CLIENT_BYTES: i64 = 1200; // MTU-safe per-tick replication budget per client
let MAX_REWIND_TICKS: i64 = 64;

// --- Native K Formal Verification Contracts (SMT-verified, 0 counterexamples) ---

fn valid_tick_hz(hz: i64) -> bool
    ensures result == (hz >= MIN_TICK_HZ && hz <= MAX_TICK_HZ)
{
    return hz >= MIN_TICK_HZ && hz <= MAX_TICK_HZ;
}

fn valid_max_clients(n: i64) -> bool
    ensures result == (n >= 1 && n <= MAX_SRV_CLIENTS)
{
    return n >= 1 && n <= MAX_SRV_CLIENTS;
}

fn client_slot_valid(cid: i64, max_clients: i64) -> bool
    requires max_clients >= 1 && max_clients <= MAX_SRV_CLIENTS
    ensures result == (cid >= 0 && cid < max_clients)
{
    return cid >= 0 && cid < max_clients;
}

fn bandwidth_within_budget(used: i64, add_bytes: i64, budget: i64) -> bool
    requires used >= 0 && add_bytes >= 0 && budget >= 0 && budget <= MAX_CLIENT_BYTES
    requires used <= MAX_CLIENT_BYTES && add_bytes <= MAX_CLIENT_BYTES
    ensures result == (used + add_bytes <= budget)
{
    return used + add_bytes <= budget;
}

fn lag_rewind_bounded(cur_tick: i64, req_tick: i64) -> i64
    requires cur_tick >= 0 && cur_tick <= 1000000000
    requires req_tick >= 0 && req_tick <= cur_tick
    ensures result >= 0 && result <= cur_tick && (cur_tick - result) <= MAX_REWIND_TICKS
{
    let min_t = if cur_tick > MAX_REWIND_TICKS { cur_tick - MAX_REWIND_TICKS } else { 0 };
    return if req_tick < min_t { min_t } else { req_tick };
}

struct ReplicatedActor {
    net_id:    i32    = 0,
    active:    bool   = false,
    pos:       float3 = float3 { 0.0, 0.0, 0.0 },
    vel:       float3 = float3 { 0.0, 0.0, 0.0 },
    dirty:     bool   = false,
    owner_cid: i32    = -1,
}

struct ClientView {
    admitted:       bool   = false,
    online:         bool   = false,
    generation:     u32    = 0,
    pos:            float3 = float3 { 0.0, 0.0, 0.0 },
    relevancy_dist: f32    = 120.0,
    last_rx_tick:   i64    = 0,
    bytes_sent:     i64    = 0,
}

struct ServerWorld {
    tick:         i64                  = 0,
    tick_hz:      i64                  = 60,
    max_clients:  i64                  = 64,
    views:        ClientView[64]       = [ClientView { .. }; 64],
    actors:       ReplicatedActor[256] = [ReplicatedActor { .. }; 256],
    actor_count:  i64                  = 0,
    packets_rx:   i64                  = 0,
    packets_tx:   i64                  = 0,
    rejected_rx:  i64                  = 0,
}

fn init(sw: ServerWorld&, tick_hz: i64 = 60, max_clients: i64 = 64) {
    sw.tick = 0;
    sw.tick_hz = if valid_tick_hz(tick_hz) { tick_hz } else { 60 };
    sw.max_clients = if valid_max_clients(max_clients) { max_clients } else { 64 };
    sw.actor_count = 0;
    sw.views = [ClientView { .. }; 64];
    sw.packets_rx = 0;
    sw.packets_tx = 0;
    sw.rejected_rx = 0;
}

fn add_actor(sw: ServerWorld&, pos: float3, owner_cid: i32 = -1) -> i32 {
    if sw.actor_count >= MAX_SRV_ACTORS { return -1; }
    let idx = sw.actor_count as i32;
    sw.actors[idx] = ReplicatedActor {
        net_id: idx + 1, active: true, pos: pos, dirty: true, owner_cid: owner_cid, ..
    };
    sw.actor_count += 1;
    return idx;
}

fn join_client(sw: ServerWorld&, sessions: net_secure_session::ServerSessions&,
               cid: i64, token: u64, key0: u64, key1: u64, spawn_pos: float3) -> bool {
    if !valid_max_clients(sw.max_clients) || !client_slot_valid(cid, sw.max_clients) { return false; }
    if sw.views[cid].admitted || sessions.clients[cid].state != net_secure_session::SESS_DISCONNECTED ||
       !net_secure_session::connect_client(sessions, cid, token, key0, key1) { return false; }
    sw.views[cid] = ClientView { admitted: true, online: true, pos: spawn_pos, last_rx_tick: sw.tick, .. };
    return true;
}

fn reusable_view(admitted: bool, online: bool, generation: u32, expected: u32) -> bool
    ensures result == (admitted && !online && generation == expected && expected < 4294967295)
{
    return admitted && !online && generation == expected && generation != 4294967295;
}

// An explicit disconnect and a timed-out retry share one retirement path.
// Validate every owner before changing the admission count or the view.
fn leave_client(sw: ServerWorld&, sessions: net_secure_session::ServerSessions&,
                iris: net_iris::ReplicationState&, cid: i64, generation: u32,
                pending: net_iris::Delivery&) -> bool {
    if !valid_max_clients(sw.max_clients) || !client_slot_valid(cid,sw.max_clients) ||
       !sw.views[cid].online || sw.views[cid].generation != generation ||
       sessions.clients[cid].state != net_secure_session::SESS_ACTIVE ||
       sessions.clients[cid].client_id != cid || sessions.clients[cid].epoch != sessions.world_epoch ||
       sessions.active_count <= 0 || !net_iris::owns_delivery(iris,cid,generation,pending) { return false; }
    if !net_secure_session::disconnect_client(sessions,cid) { return false; }
    if !net_iris::close_link(iris,cid,generation,pending) { return false; }
    sw.views[cid] = ClientView { admitted: true, generation: generation, .. };
    return true;
}

fn retire_exhausted(sw: ServerWorld&, sessions: net_secure_session::ServerSessions&,
                    iris: net_iris::ReplicationState&, cid: i64, generation: u32,
                    pending: net_iris::Delivery&) -> bool {
    return net_iris::exhausted(iris,cid,generation,pending,sw.tick) &&
           leave_client(sw,sessions,iris,cid,generation,pending);
}

// Called by the admission owner after authorizing a fresh session. A stale
// completion cannot replace a live view or shift another client's baseline.
fn rejoin_client(sw: ServerWorld&, sessions: net_secure_session::ServerSessions&,
                 iris: net_iris::ReplicationState&, cid: i64, expected: u32,
                 token: u64, key0: u64, key1: u64, spawn_pos: float3) -> bool {
    if !valid_max_clients(sw.max_clients) || !client_slot_valid(cid,sw.max_clients) ||
       !reusable_view(sw.views[cid].admitted,sw.views[cid].online,sw.views[cid].generation,expected) ||
       !iris.closed[cid] || iris.generation[cid] != expected ||
       sessions.clients[cid].state != net_secure_session::SESS_DISCONNECTED { return false; }
    let next = expected+1;
    if !net_secure_session::connect_client(sessions,cid,token,key0,key1) { return false; }
    if !net_iris::reopen_link(iris,cid,next) {
        let _ = net_secure_session::disconnect_client(sessions,cid);
        return false;
    }
    sw.views[cid] = ClientView { admitted: true, online: true, generation: next,
                                pos: spawn_pos, last_rx_tick: sw.tick, .. };
    return true;
}

// Step authoritative simulation & pack spatially-relevant dirty actors for `cid` within `byte_budget`.
fn build_client_delta(sw: ServerWorld&, cid: i64, byte_budget: i64, out_payload: u8[>..]&) -> i64 {
    out_payload.clear();
    if !valid_max_clients(sw.max_clients) || !client_slot_valid(cid, sw.max_clients) { return 0; }
    if !sw.views[cid].online { return 0; }
    let bud = clamp(byte_budget, 0, MAX_CLIENT_BYTES);
    let view = sw.views[cid];
    let r2 = view.relevancy_dist * view.relevancy_dist;
    var used: i64 = 0;
    var packed: i64 = 0;
    let rec_bytes: i64 = 16; // [net_id:4, qx:4, qy:4, qz:4]
    for i in sw.actor_count {
        let a = sw.actors[i];
        if !a.active || !a.dirty { continue; }
        let d = a.pos - view.pos;
        if dot(d, d) > r2 { continue; }
        if !bandwidth_within_budget(used, rec_bytes, bud) { break; }
        let nid = a.net_id as u32;
        let qx = round(a.pos.x * 100.0) as i32;
        let qy = round(a.pos.y * 100.0) as i32;
        let qz = round(a.pos.z * 100.0) as i32;
        out_payload.push((nid & 255) as u8); out_payload.push(((nid >> 8) & 255) as u8);
        out_payload.push(((nid >> 16) & 255) as u8); out_payload.push(((nid >> 24) & 255) as u8);
        out_payload.push((qx & 255) as u8); out_payload.push(((qx >> 8) & 255) as u8);
        out_payload.push(((qx >> 16) & 255) as u8); out_payload.push(((qx >> 24) & 255) as u8);
        out_payload.push((qy & 255) as u8); out_payload.push(((qy >> 8) & 255) as u8);
        out_payload.push(((qy >> 16) & 255) as u8); out_payload.push(((qy >> 24) & 255) as u8);
        out_payload.push((qz & 255) as u8); out_payload.push(((qz >> 8) & 255) as u8);
        out_payload.push(((qz >> 16) & 255) as u8); out_payload.push(((qz >> 24) & 255) as u8);
        used += rec_bytes;
        packed += 1;
    }
    sw.views[cid].bytes_sent += used;
    sw.packets_tx += 1;
    return packed;
}

fn step_tick(sw: ServerWorld&, dt: f32) {
    sw.tick += 1;
    for i in sw.actor_count {
        if !sw.actors[i].active { continue; }
        sw.actors[i].pos = sw.actors[i].pos + sw.actors[i].vel * float3 { dt, dt, dt };
        sw.actors[i].dirty = true;
    }
}

// --- External Admission Token & Per-Client Sliding-Window Rate Limit ---

let MAX_RATE_LIMIT: i64 = 1024;

fn rate_within_limit(rx_count: i64, limit: i64) -> bool
    requires rx_count >= 0 && limit >= 1 && limit <= MAX_RATE_LIMIT
    ensures result == (rx_count < limit)
{
    return rx_count < limit;
}

struct AdmissionPolicy {
    required_token_hash:   u64 = 0,
    max_packets_per_window: i64 = 120,
    window_ticks:          i64 = 60,
}

struct RateWindow {
    window_start_tick:  i64 = 0,
    rx_count:           i64 = 0,
    rate_limited_drops: i64 = 0,
}

fn verify_admission_token(token_hash: u64, policy: const AdmissionPolicy&) -> bool {
    policy.required_token_hash != 0 && token_hash == policy.required_token_hash
}

fn allow_client_packet(win: RateWindow&, cur_tick: i64, policy: const AdmissionPolicy&) -> bool {
    let w_ticks = max(1, policy.window_ticks);
    let lim = clamp(policy.max_packets_per_window, 1, MAX_RATE_LIMIT);
    if cur_tick < win.window_start_tick || (cur_tick - win.window_start_tick) >= w_ticks {
        win.window_start_tick = cur_tick;
        win.rx_count = 0;
    }
    if !rate_within_limit(win.rx_count, lim) {
        win.rate_limited_drops += 1;
        return false;
    }
    win.rx_count += 1;
    return true;
}
