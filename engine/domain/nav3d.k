// Pure-K Godot-faithful NavigationServer3D (KRun-safe):
// Multi-Layer 3D Walkable NavMap (ground + elevated decks/bridges), `NavLink3D` off-mesh
// links (stairs/ramps/portals), `NavObstacle3D` live dynamic obstacle carving without full
// rebake, 32-bit `nav_layers` bitmask filtering, deterministic binary-heap A* pathfinding,
// LOS Funnel string-pulling smoothing, and RVO2 reciprocal crowd collision avoidance!
namespace nav3d;

import std;
import vec;
import math;
import engine.domain.spatial_index;

let MAX_LAYERS:    i64 = 2;
let MAX_CELLS:     i64 = 32768; // up to 2 layers x 128 x 128
let MAX_AGENTS:    i64 = 1024;  // scaled for large crowds via SpatialHash3D RVO2
let MAX_WAYPOINTS: i64 = 64;
let MAX_LINKS:     i64 = 256;
let MAX_OBSTACLES: i64 = 512;

struct NavLink {
    active:        bool   = false,
    from_pos:      float3 = float3 { 0.0, 0.0, 0.0 },
    to_pos:        float3 = float3 { 0.0, 0.0, 0.0 },
    from_layer:    i32    = 0,
    to_layer:      i32    = 0,
    bidirectional: bool   = true,
    cost_mul:      f32    = 1.0,
    nav_mask:      u32    = 1,
}

struct NavObstacle {
    active: bool   = false,
    center: float3 = float3 { 0.0, 0.0, 0.0 },
    radius: f32    = 0.6,
    layer:  i32    = 0,
}

root struct NavMap {
    grid_w:       i32              = 0,
    grid_h:       i32              = 0,
    num_layers:   i32              = 1,
    cell_size:    f32              = 0.75,
    origin_x:     f32              = -24.0,
    origin_z:     f32              = -24.0,
    walkable:     u8[>..]          = [], // 1 = static walkable, 0 = blocked/void
    dyn_blocked:  u8[>..]          = [], // >0 = carved by live NavObstacle3D
    heights:      f32[>..]         = [],
    layer_masks:  u32[>..]         = [], // 32-bit nav_layers mask per cell
    links:        NavLink[>..]     = [],
    obstacles:    NavObstacle[>..] = [],
    baked:        bool             = false,
    walk_cnt:     i64              = 0,
}

struct Agent {
    active:        bool       = false,
    target_id:     u8[32]     = [0; 32],
    target_len:    i64        = 0,
    pos:           float3     = float3 { 0.0, 0.0, 0.0 },
    vel:           float3     = float3 { 0.0, 0.0, 0.0 },
    pref_vel:      float3     = float3 { 0.0, 0.0, 0.0 },
    goal:          float3     = float3 { 0.0, 0.0, 0.0 },
    radius:        f32        = 0.45,
    max_speed:     f32        = 3.5,
    neighbor_dist: f32        = 3.2,
    nav_mask:      u32        = 0xFFFFFFFF,
    waypoint_idx:  i64        = 0,
    path:          float3[64] = [float3 { 0.0, 0.0, 0.0 }; 64],
    path_len:      i64        = 0,
    reached:       bool       = false,
}

root struct AgentPool {
    items: Agent[>..] = [],
}

fn copy_id(src: const u8[:], dst: u8[32]&) -> i64 {
    let n = min(src.len, 32);
    for i in n { dst[i] = src[i]; }
    for i in n..32 { dst[i] = 0; }
    return n;
}

// Bounds- and overflow-checked 3D multi-layer grid cell index (CBMC Rule R10 target).
// Returns -1 if any coordinate/dimension is out of range; otherwise strict bijection in [0, num_layers * grid_w * grid_h).
fn layer_cell_index(layer: i64, cx: i64, cz: i64, grid_w: i64, grid_h: i64, num_layers: i64) -> i64 {
    if grid_w <= 0 || grid_w > 128 || grid_h <= 0 || grid_h > 128 { return -1; }
    if num_layers <= 0 || num_layers > MAX_LAYERS { return -1; }
    if layer < 0 || layer >= num_layers || cx < 0 || cx >= grid_w || cz < 0 || cz >= grid_h { return -1; }
    let stride = grid_w * grid_h;
    let idx = layer * stride + cz * grid_w + cx;
    if idx < 0 || idx >= MAX_CELLS { return -1; }
    return idx;
}

// 32-bit navigation layer bitmask match (CBMC Rule R13 target).
fn layer_mask_allows(cell_mask: u32, agent_mask: u32) -> bool {
    return (cell_mask & agent_mask) != 0;
}

fn init_map(m: NavMap&, min_x: f32, min_z: f32, max_x: f32, max_z: f32,
            cell_size: f32 = 0.75, num_layers: i32 = 1) {
    let cs = clamp(cell_size, 0.25, 4.0);
    let gw = clamp(ceil((max_x - min_x) / cs) as i64, 4, 128) as i32;
    let gh = clamp(ceil((max_z - min_z) / cs) as i64, 4, 128) as i32;
    let nl = clamp(num_layers as i64, 1, MAX_LAYERS) as i32;
    m.grid_w = gw;
    m.grid_h = gh;
    m.num_layers = nl;
    m.cell_size = cs;
    m.origin_x = min_x;
    m.origin_z = min_z;
    let layer_n: i64 = (gw as i64) * gh;
    let total_n: i64 = layer_n * nl;
    m.walkable.clear();
    m.walkable.resize(total_n, 0);
    for i in layer_n { m.walkable[i] = 1; } // Layer 0 (ground) starts walkable; Layer 1 carved by decks!
    m.dyn_blocked.clear();
    m.dyn_blocked.resize(total_n, 0);
    m.heights.clear();
    m.heights.resize(total_n, 0.0);
    m.layer_masks.clear();
    m.layer_masks.resize(total_n, 1);
    m.links.clear();
    m.obstacles.clear();
    m.walk_cnt = layer_n;
    m.baked = true;
}

fn ensure_layers(m: NavMap&, needed: i32) {
    let target = clamp(needed as i64, 1, MAX_LAYERS) as i32;
    if !m.baked || target <= m.num_layers { return; }
    let total_n: i64 = (m.grid_w as i64) * m.grid_h * target;
    m.num_layers = target;
    m.walkable.resize(total_n, 0);
    m.dyn_blocked.resize(total_n, 0);
    m.heights.resize(total_n, 0.0);
    m.layer_masks.resize(total_n, 1);
}

fn cell_idx(m: const NavMap&, cx: i32, cz: i32) -> i64 {
    return (cz as i64) * m.grid_w + cx;
}

fn cell_idx_3d(m: const NavMap&, layer: i32, cx: i32, cz: i32) -> i64 {
    return layer_cell_index(layer, cx, cz, m.grid_w, m.grid_h, m.num_layers);
}

fn world_to_cell(m: const NavMap&, p: float3) -> i32, i32 {
    let cx = clamp(floor((p.x - m.origin_x) / m.cell_size) as i64, 0, (m.grid_w as i64) - 1) as i32;
    let cz = clamp(floor((p.z - m.origin_z) / m.cell_size) as i64, 0, (m.grid_h as i64) - 1) as i32;
    return cx, cz;
}

fn cell_to_world_layer(m: const NavMap&, layer: i32, cx: i32, cz: i32) -> float3 {
    let idx = cell_idx_3d(m, layer, cx, cz);
    let y = if idx >= 0 && idx < m.heights.len { m.heights[idx] } else { 0.0 };
    return float3 {
        m.origin_x + (cx + 0.5) * m.cell_size,
        y,
        m.origin_z + (cz + 0.5) * m.cell_size,
    };
}

fn cell_to_world(m: const NavMap&, cx: i32, cz: i32) -> float3 {
    return cell_to_world_layer(m, 0, cx, cz);
}

fn is_walkable_3d(m: const NavMap&, layer: i32, cx: i32, cz: i32, agent_mask: u32 = 0xFFFFFFFF) -> bool {
    let idx = cell_idx_3d(m, layer, cx, cz);
    if idx < 0 || idx >= m.walkable.len { return false; }
    if m.walkable[idx] == 0 { return false; }
    if idx < m.dyn_blocked.len && m.dyn_blocked[idx] != 0 { return false; }
    let cm = if idx < m.layer_masks.len { m.layer_masks[idx] } else { 1 };
    return layer_mask_allows(cm, agent_mask);
}

fn is_walkable(m: const NavMap&, cx: i32, cz: i32) -> bool {
    return is_walkable_3d(m, 0, cx, cz, 0xFFFFFFFF);
}

// Pick the best walkable layer at world position `p` by vertical proximity to cell elevation.
fn world_to_layer(m: const NavMap&, p: float3, agent_mask: u32 = 0xFFFFFFFF) -> i32 {
    if m.num_layers <= 1 { return 0; }
    let cx, cz = world_to_cell(m, p);
    var best_l: i32 = 0;
    var best_dy: f32 = 1e18;
    var any_walk = false;
    for l in m.num_layers {
        if !is_walkable_3d(m, l, cx, cz, agent_mask) { continue; }
        let idx = cell_idx_3d(m, l, cx, cz);
        let dy = abs(m.heights[idx] - p.y);
        if !any_walk || dy < best_dy {
            best_dy = dy;
            best_l = l;
            any_walk = true;
        }
    }
    if any_walk { return best_l; }
    // Fallback: pick highest layer whose height is closer to p.y (e.g. start slightly inside obstacle padding on upper deck)
    for l in m.num_layers {
        let idx = cell_idx_3d(m, l, cx, cz);
        if idx >= 0 && idx < m.heights.len {
            let dy = abs(m.heights[idx] - p.y);
            if dy < best_dy { best_dy = dy; best_l = l; }
        }
    }
    return best_l;
}

// Carve an elevated walkable deck / bridge / balcony into Layer 1 (`y = deck_y`).
fn bake_walkable_deck(m: NavMap&, deck_min: float3, deck_max: float3, deck_y: f32, nav_mask: u32 = 1) -> i64 {
    if !m.baked { return 0; }
    ensure_layers(m, 2);
    let x0 = clamp(floor((deck_min.x - m.origin_x) / m.cell_size) as i64, 0, (m.grid_w as i64) - 1) as i32;
    let x1 = clamp(floor((deck_max.x - m.origin_x) / m.cell_size) as i64, 0, (m.grid_w as i64) - 1) as i32;
    let z0 = clamp(floor((deck_min.z - m.origin_z) / m.cell_size) as i64, 0, (m.grid_h as i64) - 1) as i32;
    let z1 = clamp(floor((deck_max.z - m.origin_z) / m.cell_size) as i64, 0, (m.grid_h as i64) - 1) as i32;
    var added: i64 = 0;
    var cz = z0;
    while cz <= z1 {
        var cx = x0;
        while cx <= x1 {
            let wp = cell_to_world_layer(m, 1, cx, cz);
            if wp.x >= deck_min.x && wp.x <= deck_max.x && wp.z >= deck_min.z && wp.z <= deck_max.z {
                let id = cell_idx_3d(m, 1, cx, cz);
                if id >= 0 && id < m.walkable.len {
                    if m.walkable[id] == 0 {
                        m.walkable[id] = 1;
                        m.walk_cnt += 1;
                        added += 1;
                    }
                    m.heights[id] = deck_y;
                    m.layer_masks[id] = nav_mask;
                }
            }
            cx += 1;
        }
        cz += 1;
    }
    return added;
}

// Set 32-bit nav_layers mask on a rectangular zone (e.g. pedestrian-only sidewalk vs road).
fn set_zone_mask(m: NavMap&, layer: i32, bmin: float3, bmax: float3, nav_mask: u32) {
    if !m.baked || layer < 0 || layer >= m.num_layers { return; }
    let x0 = clamp(floor((bmin.x - m.origin_x) / m.cell_size) as i64, 0, (m.grid_w as i64) - 1) as i32;
    let x1 = clamp(floor((bmax.x - m.origin_x) / m.cell_size) as i64, 0, (m.grid_w as i64) - 1) as i32;
    let z0 = clamp(floor((bmin.z - m.origin_z) / m.cell_size) as i64, 0, (m.grid_h as i64) - 1) as i32;
    let z1 = clamp(floor((bmax.z - m.origin_z) / m.cell_size) as i64, 0, (m.grid_h as i64) - 1) as i32;
    var cz = z0;
    while cz <= z1 {
        var cx = x0;
        while cx <= x1 {
            let id = cell_idx_3d(m, layer, cx, cz);
            if id >= 0 && id < m.layer_masks.len { m.layer_masks[id] = nav_mask; }
            cx += 1;
        }
        cz += 1;
    }
}

// Rasterize static 3D obstacle AABBs (exact cell-center test, expanded by agent_radius) onto `layer`.
fn bake_obstacles_layer(m: NavMap&, layer: i32, obs_mins: const float3[:], obs_maxs: const float3[:],
                        agent_radius: f32 = 0.45, min_clear_y: f32 = 0.12, max_walk_y: f32 = 2.4) {
    if !m.baked || layer < 0 || layer >= m.num_layers { return; }
    let margin = max(0.05, agent_radius);
    let cnt = min(obs_mins.len, obs_maxs.len);
    for i in cnt {
        let mn = obs_mins[i];
        let mx = obs_maxs[i];
        if mn.y > max_walk_y || mx.y < min_clear_y { continue; }
        let bx0 = mn.x - margin;
        let bx1 = mx.x + margin;
        let bz0 = mn.z - margin;
        let bz1 = mx.z + margin;
        let x0 = clamp(floor((bx0 - m.origin_x) / m.cell_size) as i64, 0, (m.grid_w as i64) - 1) as i32;
        let x1 = clamp(floor((bx1 - m.origin_x) / m.cell_size) as i64, 0, (m.grid_w as i64) - 1) as i32;
        let z0 = clamp(floor((bz0 - m.origin_z) / m.cell_size) as i64, 0, (m.grid_h as i64) - 1) as i32;
        let z1 = clamp(floor((bz1 - m.origin_z) / m.cell_size) as i64, 0, (m.grid_h as i64) - 1) as i32;
        var cz = z0;
        while cz <= z1 {
            var cx = x0;
            while cx <= x1 {
                let wp = cell_to_world_layer(m, layer, cx, cz);
                if wp.x >= bx0 && wp.x <= bx1 && wp.z >= bz0 && wp.z <= bz1 {
                    let id = cell_idx_3d(m, layer, cx, cz);
                    if id >= 0 && m.walkable[id] != 0 {
                        m.walkable[id] = 0;
                        m.walk_cnt -= 1;
                    }
                }
                cx += 1;
            }
            cz += 1;
        }
    }
}

fn bake_obstacles(m: NavMap&, obs_mins: const float3[:], obs_maxs: const float3[:],
                  agent_radius: f32 = 0.45, max_walk_y: f32 = 2.4) {
    bake_obstacles_layer(m, 0, obs_mins, obs_maxs, agent_radius, 0.12, max_walk_y);
}

// Rasterize cylindrical/circular obstacles accurately as circles instead of 1.414x-inflated square AABBs!
fn bake_circles(m: NavMap&, centers: const float3[:], radii: const f32[:],
                agent_radius: f32 = 0.45, layer: i32 = 0) {
    if !m.baked || layer < 0 || layer >= m.num_layers { return; }
    let margin = max(0.05, agent_radius);
    let cnt = min(centers.len, radii.len);
    for i in cnt {
        let c = centers[i];
        let r = radii[i] + margin;
        let r2 = r * r;
        let x0 = clamp(floor((c.x - r - m.origin_x) / m.cell_size) as i64, 0, (m.grid_w as i64) - 1) as i32;
        let x1 = clamp(floor((c.x + r - m.origin_x) / m.cell_size) as i64, 0, (m.grid_w as i64) - 1) as i32;
        let z0 = clamp(floor((c.z - r - m.origin_z) / m.cell_size) as i64, 0, (m.grid_h as i64) - 1) as i32;
        let z1 = clamp(floor((c.z + r - m.origin_z) / m.cell_size) as i64, 0, (m.grid_h as i64) - 1) as i32;
        var cz = z0;
        while cz <= z1 {
            var cx = x0;
            while cx <= x1 {
                let wp = cell_to_world_layer(m, layer, cx, cz);
                let dx = wp.x - c.x;
                let dz = wp.z - c.z;
                if dx * dx + dz * dz <= r2 {
                    let id = cell_idx_3d(m, layer, cx, cz);
                    if id >= 0 && m.walkable[id] != 0 {
                        m.walkable[id] = 0;
                        m.walk_cnt -= 1;
                    }
                }
                cx += 1;
            }
            cz += 1;
        }
    }
}

// --- Godot NavigationLink3D Off-Mesh Transitions (Stairs, Ramps, Bridges, Portals) ---

fn add_nav_link(m: NavMap&, from_pos: float3, to_pos: float3, from_layer: i32 = -1, to_layer: i32 = -1,
                bidirectional: bool = true, cost_mul: f32 = 1.0, nav_mask: u32 = 1) -> i64 {
    if !m.baked || m.links.len >= MAX_LINKS { return -1; }
    let fl = if from_layer >= 0 { clamp(from_layer as i64, 0, (m.num_layers as i64) - 1) as i32 } else { world_to_layer(m, from_pos) };
    let tl = if to_layer >= 0 { clamp(to_layer as i64, 0, (m.num_layers as i64) - 1) as i32 } else { world_to_layer(m, to_pos) };
    let idx = m.links.len;
    m.links.push(NavLink {
        active: true,
        from_pos: from_pos,
        to_pos: to_pos,
        from_layer: fl,
        to_layer: tl,
        bidirectional: bidirectional,
        cost_mul: clamp(cost_mul, 0.1, 20.0),
        nav_mask: nav_mask,
    });
    return idx;
}

// --- Godot NavigationObstacle3D Dynamic Carving (No Full Rebake Needed!) ---

fn rebuild_dyn_obstacles(m: NavMap&) {
    if !m.baked { return; }
    for i in m.dyn_blocked.len { m.dyn_blocked[i] = 0; }
    for obs in m.obstacles {
        if !obs.active || obs.layer < 0 || obs.layer >= m.num_layers { continue; }
        let r = max(0.1, obs.radius);
        let r2 = r * r;
        let x0 = clamp(floor((obs.center.x - r - m.origin_x) / m.cell_size) as i64, 0, (m.grid_w as i64) - 1) as i32;
        let x1 = clamp(floor((obs.center.x + r - m.origin_x) / m.cell_size) as i64, 0, (m.grid_w as i64) - 1) as i32;
        let z0 = clamp(floor((obs.center.z - r - m.origin_z) / m.cell_size) as i64, 0, (m.grid_h as i64) - 1) as i32;
        let z1 = clamp(floor((obs.center.z + r - m.origin_z) / m.cell_size) as i64, 0, (m.grid_h as i64) - 1) as i32;
        var cz = z0;
        while cz <= z1 {
            var cx = x0;
            while cx <= x1 {
                let wp = cell_to_world_layer(m, obs.layer, cx, cz);
                let dx = wp.x - obs.center.x;
                let dz = wp.z - obs.center.z;
                if dx * dx + dz * dz <= r2 {
                    let id = cell_idx_3d(m, obs.layer, cx, cz);
                    if id >= 0 && id < m.dyn_blocked.len { m.dyn_blocked[id] = 1; }
                }
                cx += 1;
            }
            cz += 1;
        }
    }
}

fn add_obstacle(m: NavMap&, center: float3, radius: f32, layer: i32 = 0) -> i64 {
    if !m.baked || m.obstacles.len >= MAX_OBSTACLES { return -1; }
    let li = clamp(layer as i64, 0, (m.num_layers as i64) - 1) as i32;
    let idx = m.obstacles.len;
    m.obstacles.push(NavObstacle { active: true, center: center, radius: max(0.1, radius), layer: li });
    rebuild_dyn_obstacles(m);
    return idx;
}

fn remove_obstacle(m: NavMap&, idx: i64) -> bool {
    if idx < 0 || idx >= m.obstacles.len || !m.obstacles[idx].active { return false; }
    m.obstacles[idx].active = false;
    rebuild_dyn_obstacles(m);
    return true;
}

fn update_obstacle(m: NavMap&, idx: i64, center: float3, radius: f32) -> bool {
    if idx < 0 || idx >= m.obstacles.len || !m.obstacles[idx].active { return false; }
    m.obstacles[idx].center = center;
    m.obstacles[idx].radius = max(0.1, radius);
    rebuild_dyn_obstacles(m);
    return true;
}

// Find nearest walkable cell on `layer` within a small ring (handles start/goal slightly inside obstacle padding).
fn nearest_walkable_3d(m: const NavMap&, layer: i32, cx: i32, cz: i32, agent_mask: u32 = 0xFFFFFFFF) -> i32, i32, bool {
    if is_walkable_3d(m, layer, cx, cz, agent_mask) { return cx, cz, true; }
    for rad in 1..9 {
        let r = rad as i32;
        var dz = -r;
        while dz <= r {
            var dx = -r;
            while dx <= r {
                if abs(dx) == r || abs(dz) == r {
                    if is_walkable_3d(m, layer, cx + dx, cz + dz, agent_mask) { return cx + dx, cz + dz, true; }
                }
                dx += 1;
            }
            dz += 1;
        }
    }
    return cx, cz, false;
}

fn nearest_walkable(m: const NavMap&, cx: i32, cz: i32) -> i32, i32, bool {
    return nearest_walkable_3d(m, 0, cx, cz, 0xFFFFFFFF);
}

// Supercover grid line-of-sight check within a single layer (funnel/string-pulling smoother).
fn line_of_sight_3d(m: const NavMap&, layer: i32, x0: i32, z0: i32, x1: i32, z1: i32, agent_mask: u32 = 0xFFFFFFFF) -> bool {
    let dx = (x1 - x0) as f32;
    let dz = (z1 - z0) as f32;
    let steps = max(1, ceil(max(abs(dx), abs(dz)) * 2.0) as i64);
    for s in steps + 1 {
        let t = s as f32 / steps;
        let cx = round(x0 + dx * t) as i32;
        let cz = round(z0 + dz * t) as i32;
        if !is_walkable_3d(m, layer, cx, cz, agent_mask) { return false; }
    }
    return true;
}

fn line_of_sight(m: const NavMap&, x0: i32, z0: i32, x1: i32, z1: i32) -> bool {
    return line_of_sight_3d(m, 0, x0, z0, x1, z1, 0xFFFFFFFF);
}

// Deterministic Multi-Layer Binary-Heap 8-Neighbor + NavLink3D A* + Per-Layer Funnel String-Pulling!
fn find_path(m: const NavMap&, start: float3, goal: float3, out_pts: float3[>..]&,
             agent_mask: u32 = 0xFFFFFFFF) -> bool {
    out_pts.clear();
    if !m.baked || m.grid_w <= 0 || m.grid_h <= 0 || m.num_layers <= 0 { return false; }
    let sl = world_to_layer(m, start, agent_mask);
    let gl = world_to_layer(m, goal, agent_mask);
    let scx0, scz0 = world_to_cell(m, start);
    let gcx0, gcz0 = world_to_cell(m, goal);
    let sx, sz, sok = nearest_walkable_3d(m, sl, scx0, scz0, agent_mask);
    let gx, gz, gok = nearest_walkable_3d(m, gl, gcx0, gcz0, agent_mask);
    if !sok || !gok { return false; }
    if sl == gl && sx == gx && sz == gz {
        out_pts.push(cell_to_world_layer(m, sl, sx, sz));
        return true;
    }

    let stride: i64 = (m.grid_w as i64) * m.grid_h;
    let n: i64 = stride * m.num_layers;
    let s_id = cell_idx_3d(m, sl, sx, sz);
    let g_id = cell_idx_3d(m, gl, gx, gz);
    if s_id < 0 || g_id < 0 { return false; }

    // Pre-resolve active NavLink3D endpoints to walkable grid cells once per search
    var lk_a_id: i32[>..] = [];
    var lk_b_id: i32[>..] = [];
    var lk_cost: f32[>..] = [];
    for lk in m.links {
        if !lk.active || !layer_mask_allows(lk.nav_mask, agent_mask) { continue; }
        let ax0, az0 = world_to_cell(m, lk.from_pos);
        let bx0, bz0 = world_to_cell(m, lk.to_pos);
        let ax, az, aok = nearest_walkable_3d(m, lk.from_layer, ax0, az0, agent_mask);
        let bx, bz, bok = nearest_walkable_3d(m, lk.to_layer, bx0, bz0, agent_mask);
        if !aok || !bok { continue; }
        let aid = cell_idx_3d(m, lk.from_layer, ax, az);
        let bid = cell_idx_3d(m, lk.to_layer, bx, bz);
        if aid < 0 || bid < 0 || aid == bid { continue; }
        let dist_cells = max(1.0, length(lk.to_pos - lk.from_pos) / max(0.25, m.cell_size)) * lk.cost_mul;
        lk_a_id.push(aid as i32);
        lk_b_id.push(bid as i32);
        lk_cost.push(dist_cells);
        if lk.bidirectional {
            lk_a_id.push(bid as i32);
            lk_b_id.push(aid as i32);
            lk_cost.push(dist_cells);
        }
    }

    var g_score: f32[>..] = [];
    g_score.resize(n, 1e18);
    var came_from: i32[>..] = [];
    came_from.resize(n, -1);
    var closed: u8[>..] = [];
    closed.resize(n, 0);

    var heap_id: i32[>..] = [];
    var heap_f:  f32[>..] = [];
    g_score[s_id] = 0.0;
    let h0 = sqrt(((gx - sx) * (gx - sx) + (gz - sz) * (gz - sz)) as f32);
    heap_id.push(s_id as i32);
    heap_f.push(h0);

    let dxs: i32[8] = [1, -1, 0,  0, 1,  1, -1, -1];
    let dzs: i32[8] = [0,  0, 1, -1, 1, -1,  1, -1];
    let cst: f32[8] = [1.0, 1.0, 1.0, 1.0, 1.4142135, 1.4142135, 1.4142135, 1.4142135];

    var found = false;
    while heap_id.len > 0 {
        let cur = heap_id[0];
        let last = heap_id.len - 1;
        heap_id[0] = heap_id[last];
        heap_f[0]  = heap_f[last];
        heap_id.pop();
        heap_f.pop();
        var pi: i64 = 0;
        while true {
            let l = pi * 2 + 1;
            let r = l + 1;
            var sm = pi;
            if l < heap_f.len && heap_f[l] < heap_f[sm] { sm = l; }
            if r < heap_f.len && heap_f[r] < heap_f[sm] { sm = r; }
            if sm == pi { break; }
            let ti = heap_id[pi]; heap_id[pi] = heap_id[sm]; heap_id[sm] = ti;
            let tf = heap_f[pi];  heap_f[pi]  = heap_f[sm];  heap_f[sm]  = tf;
            pi = sm;
        }

        if closed[cur] != 0 { continue; }
        closed[cur] = 1;
        if cur == g_id { found = true; break; }

        let cl = (cur / stride) as i32;
        let rem = cur % stride;
        let cx = (rem % m.grid_w) as i32;
        let cz = (rem / m.grid_w) as i32;
        let cur_g = g_score[cur];

        // 1. Expand 8-connected same-layer neighbors
        for d in 8 {
            let nx = cx + dxs[d];
            let nz = cz + dzs[d];
            if !is_walkable_3d(m, cl, nx, nz, agent_mask) { continue; }
            if d >= 4 && (!is_walkable_3d(m, cl, cx + dxs[d], cz, agent_mask) ||
                          !is_walkable_3d(m, cl, cx, cz + dzs[d], agent_mask)) { continue; }
            let nid = cell_idx_3d(m, cl, nx, nz);
            if nid < 0 || closed[nid] != 0 { continue; }
            let tent_g = cur_g + cst[d];
            if tent_g < g_score[nid] {
                came_from[nid] = cur;
                g_score[nid] = tent_g;
                let h = sqrt(((gx - nx) * (gx - nx) + (gz - nz) * (gz - nz)) as f32);
                var ci = heap_id.len;
                heap_id.push(nid as i32);
                heap_f.push(tent_g + h);
                while ci > 0 {
                    let par = (ci - 1) / 2;
                    if heap_f[ci] >= heap_f[par] { break; }
                    let ti = heap_id[ci]; heap_id[ci] = heap_id[par]; heap_id[par] = ti;
                    let tf = heap_f[ci];  heap_f[ci]  = heap_f[par];  heap_f[par]  = tf;
                    ci = par;
                }
            }
        }

        // 2. Expand active NavLink3D off-mesh transitions originating at `cur`
        for li in lk_a_id.len {
            if lk_a_id[li] != cur { continue; }
            let nid = lk_b_id[li] as i64;
            if closed[nid] != 0 { continue; }
            let tent_g = cur_g + lk_cost[li];
            if tent_g < g_score[nid] {
                came_from[nid] = cur;
                g_score[nid] = tent_g;
                let nrem = nid % stride;
                let nx = (nrem % m.grid_w) as i32;
                let nz = (nrem / m.grid_w) as i32;
                let h = sqrt(((gx - nx) * (gx - nx) + (gz - nz) * (gz - nz)) as f32);
                var ci = heap_id.len;
                heap_id.push(nid as i32);
                heap_f.push(tent_g + h);
                while ci > 0 {
                    let par = (ci - 1) / 2;
                    if heap_f[ci] >= heap_f[par] { break; }
                    let ti = heap_id[ci]; heap_id[ci] = heap_id[par]; heap_id[par] = ti;
                    let tf = heap_f[ci];  heap_f[ci]  = heap_f[par];  heap_f[par]  = tf;
                    ci = par;
                }
            }
        }
    }
    if !found { return false; }

    // Reconstruct raw cell path (goal -> start, then reverse)
    var rev_l: i32[>..] = [];
    var rev_x: i32[>..] = [];
    var rev_z: i32[>..] = [];
    var walk: i32 = g_id as i32;
    while walk >= 0 {
        let wl = (walk / stride) as i32;
        let wrem = walk % stride;
        rev_l.push(wl);
        rev_x.push((wrem % m.grid_w) as i32);
        rev_z.push((wrem / m.grid_w) as i32);
        if walk == s_id { break; }
        walk = came_from[walk];
    }
    var raw_l: i32[>..] = [];
    var raw_x: i32[>..] = [];
    var raw_z: i32[>..] = [];
    for i in rev_x.len {
        let ri = rev_x.len - 1 - i;
        raw_l.push(rev_l[ri]);
        raw_x.push(rev_x[ri]);
        raw_z.push(rev_z[ri]);
    }

    // Per-layer string-pulling / Funnel path optimization (preserves exact NavLink3D transitions!)
    var anchor: i64 = 0;
    out_pts.push(cell_to_world_layer(m, raw_l[0], raw_x[0], raw_z[0]));
    while anchor < raw_x.len - 1 {
        let al = raw_l[anchor];
        // If the next step is a NavLink jump (different layer or non-adjacent jump > 1 cell), emit it directly!
        let jdx = abs(raw_x[anchor + 1] - raw_x[anchor]);
        let jdz = abs(raw_z[anchor + 1] - raw_z[anchor]);
        if raw_l[anchor + 1] != al || jdx > 1 || jdz > 1 {
            anchor += 1;
            out_pts.push(cell_to_world_layer(m, raw_l[anchor], raw_x[anchor], raw_z[anchor]));
            continue;
        }
        // Find end of contiguous same-layer walking run
        var run_end = anchor + 1;
        while run_end + 1 < raw_x.len && raw_l[run_end + 1] == al &&
              abs(raw_x[run_end + 1] - raw_x[run_end]) <= 1 &&
              abs(raw_z[run_end + 1] - raw_z[run_end]) <= 1 {
            run_end += 1;
        }
        var furthest = anchor + 1;
        var probe = run_end;
        while probe > anchor + 1 {
            if line_of_sight_3d(m, al, raw_x[anchor], raw_z[anchor], raw_x[probe], raw_z[probe], agent_mask) {
                furthest = probe;
                break;
            }
            probe -= 1;
        }
        out_pts.push(cell_to_world_layer(m, raw_l[furthest], raw_x[furthest], raw_z[furthest]));
        anchor = furthest;
    }
    return true;
}

// --- Godot NavigationAgent3D + Reciprocal Velocity Obstacle (RVO) Crowd Avoidance ---

fn spawn_agent(pool: AgentPool&, map: const NavMap&, target: const u8[:],
               start: float3, goal: float3, speed: f32 = 3.2, radius: f32 = 0.45,
               nav_mask: u32 = 0xFFFFFFFF) -> i64 {
    if pool.items.len >= MAX_AGENTS { return -1; }
    var ag = Agent {
        active: true,
        pos: start,
        goal: goal,
        radius: clamp(radius, 0.15, 2.5),
        max_speed: clamp(speed, 0.2, 20.0),
        neighbor_dist: max(2.2, radius * 6.0),
        nav_mask: nav_mask,
        waypoint_idx: 0,
        reached: false,
        ..
    };
    ag.target_len = copy_id(target, ag.target_id);
    if map.baked {
        var tmp_p: float3[>..] = [];
        if find_path(map, start, goal, tmp_p, nav_mask) {
            let n = min(tmp_p.len, MAX_WAYPOINTS);
            for k in n { ag.path[k] = tmp_p[k]; }
            ag.path_len = n;
            if n > 1 { ag.waypoint_idx = 1; }
        }
    }
    let idx = pool.items.len;
    pool.items.push(ag);
    return idx;
}

// Compute RVO2-inspired safe avoidance velocity for agent `ai` against all active neighbors!
fn compute_rvo_velocity(pool: const AgentPool&, ai: i64, pref: float3) -> float3 {
    let a = pool.items[ai];
    let pref_spd = length(float3 { pref.x, 0.0, pref.z });
    if pref_spd < 0.01 { return float3 { 0.0, 0.0, 0.0 }; }
    var best_v = pref;
    var best_pen: f32 = 1e18;

    let angs: f32[17] = [0.0, 0.22, -0.22, 0.48, -0.48, 0.80, -0.80, 1.18, -1.18, 1.57, -1.57, 2.1, -2.1, 0.35, -0.35, 0.0, 3.14];
    let spds: f32[17] = [1.0, 1.0,   1.0,  0.95,  0.95, 0.90,  0.90, 0.82,  0.82, 0.72,  0.72, 0.6,  0.6, 0.55,  0.55, 0.35, 0.35];
    let base_dir = float3 { pref.x / pref_spd, 0.0, pref.z / pref_spd };

    for ci in 17 {
        let ang = angs[ci];
        let ca = cos(ang);
        let sa = sin(ang);
        let spd = min(a.max_speed, pref_spd * spds[ci]);
        let cand = float3 {
            (base_dir.x * ca - base_dir.z * sa) * spd,
            0.0,
            (base_dir.x * sa + base_dir.z * ca) * spd,
        };
        var pen = length(cand - pref) * 1.15;
        if ang > 0.05 && ang < 1.2 { pen -= 0.08; }

        for bi in pool.items.len {
            if bi == ai || !pool.items[bi].active { continue; }
            let b = pool.items[bi];
            if abs(b.pos.y - a.pos.y) > 1.8 { continue; } // Agents on different floors don't collide!
            let rel_p = float3 { b.pos.x - a.pos.x, 0.0, b.pos.z - a.pos.z };
            let dist = length(rel_p);
            if dist > a.neighbor_dist { continue; }
            let comb_r = a.radius + b.radius + 0.14;
            let rel_v = float3 {
                2.0 * cand.x - a.vel.x - b.vel.x,
                0.0,
                2.0 * cand.z - a.vel.z - b.vel.z,
            };
            let rv2 = dot(rel_v, rel_v);
            var t_cpa: f32 = 0.0;
            if rv2 > 0.0001 { t_cpa = clamp(dot(rel_p, rel_v) / rv2, 0.0, 2.2); }
            let cpa_d = length(rel_p - rel_v * float3 { t_cpa, t_cpa, t_cpa });
            if cpa_d < comb_r {
                let pen_depth = comb_r - cpa_d;
                pen += (18.0 + pen_depth * 32.0) / max(0.15, t_cpa + 0.15);
            }
            if dist < comb_r {
                let away = if dist > 0.001 { -dot(cand, rel_p) / dist } else { 0.0 };
                pen += (comb_r - dist) * 45.0 - away * 6.0;
            }
        }
        if pen < best_pen {
            best_pen = pen;
            best_v = cand;
        }
    }
    return best_v;
}

// Spatial-hash-accelerated RVO2 velocity computation: O(k) nearby neighbors instead of O(N) full scan!
fn compute_rvo_velocity_neighbors(pool: const AgentPool&, ai: i64, pref: float3,
                                  neighbors: const i64[:]) -> float3 {
    let a = pool.items[ai];
    let pref_spd = length(float3 { pref.x, 0.0, pref.z });
    if pref_spd < 0.01 { return float3 { 0.0, 0.0, 0.0 }; }
    var best_v = pref;
    var best_pen: f32 = 1e18;

    let angs: f32[17] = [0.0, 0.22, -0.22, 0.48, -0.48, 0.80, -0.80, 1.18, -1.18, 1.57, -1.57, 2.1, -2.1, 0.35, -0.35, 0.0, 3.14];
    let spds: f32[17] = [1.0, 1.0,   1.0,  0.95,  0.95, 0.90,  0.90, 0.82,  0.82, 0.72,  0.72, 0.6,  0.6, 0.55,  0.55, 0.35, 0.35];
    let base_dir = float3 { pref.x / pref_spd, 0.0, pref.z / pref_spd };

    for ci in 17 {
        let ang = angs[ci];
        let ca = cos(ang);
        let sa = sin(ang);
        let spd = min(a.max_speed, pref_spd * spds[ci]);
        let cand = float3 {
            (base_dir.x * ca - base_dir.z * sa) * spd,
            0.0,
            (base_dir.x * sa + base_dir.z * ca) * spd,
        };
        var pen = length(cand - pref) * 1.15;
        if ang > 0.05 && ang < 1.2 { pen -= 0.08; }

        for ni in neighbors.len {
            let bi = neighbors[ni];
            if bi == ai || bi < 0 || bi >= pool.items.len || !pool.items[bi].active { continue; }
            let b = pool.items[bi];
            if abs(b.pos.y - a.pos.y) > 1.8 { continue; }
            let rel_p = float3 { b.pos.x - a.pos.x, 0.0, b.pos.z - a.pos.z };
            let dist = length(rel_p);
            if dist > a.neighbor_dist { continue; }
            let comb_r = a.radius + b.radius + 0.14;
            let rel_v = float3 {
                2.0 * cand.x - a.vel.x - b.vel.x,
                0.0,
                2.0 * cand.z - a.vel.z - b.vel.z,
            };
            let rv2 = dot(rel_v, rel_v);
            var t_cpa: f32 = 0.0;
            if rv2 > 0.0001 { t_cpa = clamp(dot(rel_p, rel_v) / rv2, 0.0, 2.2); }
            let cpa_d = length(rel_p - rel_v * float3 { t_cpa, t_cpa, t_cpa });
            if cpa_d < comb_r {
                let pen_depth = comb_r - cpa_d;
                pen += (18.0 + pen_depth * 32.0) / max(0.15, t_cpa + 0.15);
            }
            if dist < comb_r {
                let away = if dist > 0.001 { -dot(cand, rel_p) / dist } else { 0.0 };
                pen += (comb_r - dist) * 45.0 - away * 6.0;
            }
        }
        if pen < best_pen {
            best_pen = pen;
            best_v = cand;
        }
    }
    return best_v;
}

fn step_agents(pool: AgentPool&, map: const NavMap&, dt: f32) -> i64 {
    if dt <= 0.0 || pool.items.len == 0 { return 0; }
    for i in pool.items.len {
        if !pool.items[i].active || pool.items[i].reached { continue; }
        var tgt = pool.items[i].goal;
        if pool.items[i].path_len > 0 && pool.items[i].waypoint_idx < pool.items[i].path_len {
            tgt = pool.items[i].path[pool.items[i].waypoint_idx];
        }
        let d = float3 { tgt.x - pool.items[i].pos.x, 0.0, tgt.z - pool.items[i].pos.z };
        let dist = length(d);
        let tol = max(0.28, pool.items[i].radius * 0.75);
        if dist <= tol {
            if pool.items[i].path_len > 0 && pool.items[i].waypoint_idx + 1 < pool.items[i].path_len {
                pool.items[i].waypoint_idx += 1;
                tgt = pool.items[i].path[pool.items[i].waypoint_idx];
                let d2 = float3 { tgt.x - pool.items[i].pos.x, 0.0, tgt.z - pool.items[i].pos.z };
                let l2 = length(d2);
                let spd = min(pool.items[i].max_speed, l2 / max(dt, 0.05));
                pool.items[i].pref_vel = if l2 > 0.001 { d2 * float3 { spd / l2, 0.0, spd / l2 } } else { float3 { 0.0, 0.0, 0.0 } };
            } else {
                pool.items[i].reached = true;
                pool.items[i].pref_vel = float3 { 0.0, 0.0, 0.0 };
                pool.items[i].vel = float3 { 0.0, 0.0, 0.0 };
            }
        } else {
            let spd = min(pool.items[i].max_speed, dist / max(dt, 0.05));
            pool.items[i].pref_vel = d * float3 { spd / dist, 0.0, spd / dist };
        }
    }
    var safe_vels: float3[>..] = [];
    safe_vels.resize(pool.items.len, float3 { 0.0, 0.0, 0.0 });
    if pool.items.len > 24 {
        // Spatial-hash broadphase reduces RVO2 crowd avoidance from O(N^2) to O(N*k)!
        var sh = spatial_index::SpatialHash3D { .. };
        spatial_index::hash_init(sh, 4.0);
        for i in pool.items.len {
            if pool.items[i].active {
                let r = max(0.25, pool.items[i].radius);
                spatial_index::hash_upsert(sh, i, pool.items[i].pos, float3 { r, 1.0, r });
            }
        }
        var nb: i64[>..] = [];
        for i in pool.items.len {
            if !pool.items[i].active || pool.items[i].reached { continue; }
            let nr = max(1.0, pool.items[i].neighbor_dist);
            let _ = spatial_index::hash_query_aabb(sh, pool.items[i].pos, float3 { nr, 2.0, nr }, nb, 1.0);
            safe_vels[i] = compute_rvo_velocity_neighbors(pool, i, pool.items[i].pref_vel, nb);
        }
    } else {
        for i in pool.items.len {
            if !pool.items[i].active || pool.items[i].reached { continue; }
            safe_vels[i] = compute_rvo_velocity(pool, i, pool.items[i].pref_vel);
        }
    }
    var moved: i64 = 0;
    for i in pool.items.len {
        if !pool.items[i].active || pool.items[i].reached { continue; }
        pool.items[i].vel = safe_vels[i];
        var tgt_y = pool.items[i].pos.y;
        if pool.items[i].path_len > 0 && pool.items[i].waypoint_idx < pool.items[i].path_len {
            let wy = pool.items[i].path[pool.items[i].waypoint_idx].y;
            tgt_y = pool.items[i].pos.y + (wy - pool.items[i].pos.y) * clamp(dt * 4.5, 0.0, 1.0);
        }
        let next_p = float3 {
            pool.items[i].pos.x + safe_vels[i].x * dt,
            tgt_y,
            pool.items[i].pos.z + safe_vels[i].z * dt,
        };
        if map.baked {
            let li = world_to_layer(map, next_p, pool.items[i].nav_mask);
            let cx, cz = world_to_cell(map, next_p);
            if is_walkable_3d(map, li, cx, cz, pool.items[i].nav_mask) {
                let id = cell_idx_3d(map, li, cx, cz);
                pool.items[i].pos = float3 { next_p.x, map.heights[id], next_p.z };
                moved += 1;
            } else {
                // Allow smooth transit along an active off-mesh NavLink ramp/bridge
                pool.items[i].pos = next_p;
                moved += 1;
            }
        } else {
            pool.items[i].pos = next_p;
            moved += 1;
        }
    }
    return moved;
}

// --- O(1)-Query Crowd Flow Field Solver (single Dijkstra integration pass for 1000+ agents!) ---

fn flow_cell_index(cx: i64, cz: i64, grid_w: i64, grid_h: i64) -> i64
    requires grid_w > 0 && grid_w <= 128 && grid_h > 0 && grid_h <= 128
    ensures result == -1 || (result >= 0 && result < 16384)
{
    if cx < 0 || cx >= grid_w || cz < 0 || cz >= grid_h { return -1; }
    return cz * grid_w + cx;
}

root struct FlowField {
    layer:      i32         = 0,
    grid_w:     i32         = 0,
    grid_h:     i32         = 0,
    goal_cx:    i32         = 0,
    goal_cz:    i32         = 0,
    agent_mask: u32         = 0xFFFFFFFF,
    dist:       i32[>..]    = [], // Dijkstra integration distance (1e9 = unreachable)
    dir:        float2[>..] = [], // unit flow vector per cell
    valid:      bool        = false,
}

fn bake_flow_field(map: const NavMap&, goal_world: float3, layer: i32,
                   agent_mask: u32, out_ff: FlowField&) -> bool {
    out_ff.valid = false;
    if !map.baked || map.grid_w <= 0 || map.grid_h <= 0 || layer < 0 || layer >= map.num_layers {
        return false;
    }
    let gw = map.grid_w as i64;
    let gh = map.grid_h as i64;
    if gw > 128 || gh > 128 { return false; }
    let gcx0, gcz0 = world_to_cell(map, goal_world);
    let gcx, gcz, ok = nearest_walkable_3d(map, layer, gcx0, gcz0, agent_mask);
    if !ok { return false; }

    let total = gw * gh;
    out_ff.layer = layer;
    out_ff.grid_w = map.grid_w;
    out_ff.grid_h = map.grid_h;
    out_ff.goal_cx = gcx;
    out_ff.goal_cz = gcz;
    out_ff.agent_mask = agent_mask;
    out_ff.dist.clear();
    out_ff.dir.clear();
    out_ff.dist.resize(total, 1000000000);
    out_ff.dir.resize(total, float2 { 0.0, 0.0 });

    let g_idx = flow_cell_index(gcx, gcz, gw, gh);
    if g_idx < 0 { return false; }
    out_ff.dist[g_idx] = 0;

    var qx: i32[>..] = [];
    var qz: i32[>..] = [];
    qx.push(gcx);
    qz.push(gcz);
    var head: i64 = 0;
    let dx4: i32[4] = [1, -1, 0, 0];
    let dz4: i32[4] = [0, 0, 1, -1];
    while head < qx.len {
        let cx = qx[head];
        let cz = qz[head];
        head += 1;
        let cur_idx = flow_cell_index(cx, cz, gw, gh);
        let nd = out_ff.dist[cur_idx] + 1;
        for k in 4 {
            let nx = cx + dx4[k];
            let nz = cz + dz4[k];
            if !is_walkable_3d(map, layer, nx, nz, agent_mask) { continue; }
            let nidx = flow_cell_index(nx, nz, gw, gh);
            if nidx >= 0 && nd < out_ff.dist[nidx] {
                out_ff.dist[nidx] = nd;
                qx.push(nx);
                qz.push(nz);
            }
        }
    }

    // Build smooth 8-neighbor steepest-descent flow vectors
    let dx8: i32[8] = [1, -1, 0, 0, 1, -1, 1, -1];
    let dz8: i32[8] = [0, 0, 1, -1, 1, 1, -1, -1];
    for cz in gh {
        for cx in gw {
            let idx = flow_cell_index(cx, cz, gw, gh);
            if idx < 0 || out_ff.dist[idx] >= 1000000000 || out_ff.dist[idx] == 0 { continue; }
            var best_d = out_ff.dist[idx];
            var bx: f32 = 0.0;
            var bz: f32 = 0.0;
            for k in 8 {
                let nx = cx + dx8[k];
                let nz = cz + dz8[k];
                let nidx = flow_cell_index(nx, nz, gw, gh);
                if nidx >= 0 && out_ff.dist[nidx] < best_d {
                    best_d = out_ff.dist[nidx];
                    bx = dx8[k];
                    bz = dz8[k];
                }
            }
            let ln = sqrt(bx * bx + bz * bz);
            if ln > 0.001 {
                out_ff.dir[idx] = float2 { bx / ln, bz / ln };
            }
        }
    }
    out_ff.valid = true;
    return true;
}

fn sample_flow_dir(map: const NavMap&, ff: const FlowField&, world_pos: float3) -> float3 {
    if !ff.valid || ff.grid_w <= 0 || ff.grid_h <= 0 { return float3 { 0.0, 0.0, 0.0 }; }
    let cx, cz = world_to_cell(map, world_pos);
    let idx = flow_cell_index(cx, cz, ff.grid_w, ff.grid_h);
    if idx < 0 || idx >= ff.dir.len { return float3 { 0.0, 0.0, 0.0 }; }
    let d = ff.dir[idx];
    return float3 { d.x, 0.0, d.y };
}
