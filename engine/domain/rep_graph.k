// Pure-K UE5.5 Replication Graph (UReplicationGraph) Spatial Grid & Dormancy Scheduler (KRun-safe).
// Routes networked actors into AlwaysRelevant, 8x8 SpatialGrid2D, and Dormant (zero-bandwidth)
// routing nodes while enforcing strict per-connection per-tick actor replication budgets.
namespace rep_graph;

import std;
import vec;

let MAX_REP_ACTORS: i64 = 128;
let REP_GRID_N:     i64 = 8;

let REP_ALWAYS:  i64 = 0;
let REP_SPATIAL: i64 = 1;
let REP_DORMANT: i64 = 2;

// --- Formally Verified Contracts (Native K Built-In SMT Prover: 7 Obligations) ---

fn valid_rep_actor(idx: i64, cnt: i64) -> bool
    requires cnt >= 0 && cnt <= MAX_REP_ACTORS
    ensures result == (idx >= 0 && idx < cnt)
{
    return idx >= 0 && idx < cnt;
}

fn valid_rep_node_kind(k: i64) -> bool
    ensures result == (k >= REP_ALWAYS && k <= REP_DORMANT)
{
    return k >= REP_ALWAYS && k <= REP_DORMANT;
}

fn clamp_grid_cell(c: i64) -> i64
    ensures result >= 0 && result < REP_GRID_N
{
    if c < 0 { return 0; }
    if c >= REP_GRID_N { return REP_GRID_N - 1; }
    return c;
}

fn rep_sent_within_budget(sent: i64, budget: i64) -> bool
    requires sent >= 0 && budget >= 0 && budget <= MAX_REP_ACTORS
    ensures result == (sent < budget)
{
    return sent < budget;
}

fn dormant_never_sends(kind: i64) -> bool
    requires kind >= REP_ALWAYS && kind <= REP_DORMANT
    ensures result == (kind != REP_DORMANT)
{
    return kind != REP_DORMANT;
}

fn grid_neighbor_within_radius(dx: i64, dz: i64, rad: i64) -> bool
    requires dx >= 0 && dz >= 0 && rad >= 0 && rad <= REP_GRID_N
    ensures result == (dx <= rad && dz <= rad)
{
    return dx <= rad && dz <= rad;
}

// Per-connection actor replication budget with congestion throttling (preserves >= 1 high-priority slot).
fn connection_rep_budget(base_budget: i64, congested: bool) -> i64
    requires base_budget >= 1 && base_budget <= MAX_REP_ACTORS
    ensures result >= 1 && result <= base_budget
{
    if !congested { return base_budget; }
    let half = base_budget / 2;
    if half < 1 { return 1; }
    return half;
}

struct RepActor {
    net_id:   i64    = 0,
    pos:      float3 = float3 { 0.0, 0.0, 0.0 },
    cell_x:   i64    = 0,
    cell_z:   i64    = 0,
    kind:     i64    = REP_SPATIAL,
    priority: i64    = 10,
}

struct RepGraph {
    actors:       RepActor[128] = [RepActor { .. }; 128],
    actor_count:  i64           = 0,
    cell_size:    f32           = 25.0,
    world_origin: float2        = float2 { -100.0, -100.0 },
}

fn pos_to_cell(rg: const RepGraph&, p: float3) -> i64, i64 {
    let cs = max(1.0, rg.cell_size);
    let gx = clamp_grid_cell(floor((p.x - rg.world_origin.x) / cs) as i64);
    let gz = clamp_grid_cell(floor((p.z - rg.world_origin.y) / cs) as i64);
    return gx, gz;
}

fn register_actor(rg: RepGraph&, net_id: i64, pos: float3, kind: i64, priority: i64 = 10) -> i64 {
    if rg.actor_count >= MAX_REP_ACTORS || !valid_rep_node_kind(kind) { return -1; }
    let idx = rg.actor_count;
    let gx, gz = pos_to_cell(rg, pos);
    rg.actors[idx] = RepActor {
        net_id: net_id, pos: pos, cell_x: gx, cell_z: gz, kind: kind, priority: priority,
    };
    rg.actor_count += 1;
    return idx;
}

fn set_actor_kind(rg: RepGraph&, idx: i64, kind: i64) -> bool {
    let ac = min(rg.actor_count, MAX_REP_ACTORS);
    if !valid_rep_actor(idx, ac) || !valid_rep_node_kind(kind) { return false; }
    rg.actors[idx].kind = kind;
    return true;
}

// Gather prioritized actors for a single client connection: AlwaysRelevant first, then SpatialGrid2D neighbors, zero Dormant!
fn gather_for_connection(rg: const RepGraph&, viewer_pos: float3, cell_radius: i64,
                         max_budget_in: i64, out_net_ids: i64[:]) -> i64 {
    let ac = min(rg.actor_count, MAX_REP_ACTORS);
    let bud = clamp(min(max_budget_in, out_net_ids.len), 0, MAX_REP_ACTORS);
    let rad = clamp(cell_radius, 0, REP_GRID_N);
    let vx, vz = pos_to_cell(rg, viewer_pos);
    var sent: i64 = 0;

    // Pass 1: AlwaysRelevant actors
    for i in ac {
        if !rep_sent_within_budget(sent, bud) { break; }
        let a = rg.actors[i];
        if a.kind == REP_ALWAYS && dormant_never_sends(a.kind) {
            out_net_ids[sent] = a.net_id;
            sent += 1;
        }
    }
    // Pass 2: SpatialGrid2D neighbors within cell_radius
    for i in ac {
        if !rep_sent_within_budget(sent, bud) { break; }
        let a = rg.actors[i];
        if a.kind == REP_SPATIAL && dormant_never_sends(a.kind) {
            let dx = abs(a.cell_x - vx);
            let dz = abs(a.cell_z - vz);
            if grid_neighbor_within_radius(dx, dz, rad) {
                out_net_ids[sent] = a.net_id;
                sent += 1;
            }
        }
    }
    return sent;
}
