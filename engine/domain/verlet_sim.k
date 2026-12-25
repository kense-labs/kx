// Pure-K, KRun-safe Deterministic Verlet Particle-Constraint Solver.
// Simulates ropes, cables, flags, banners, capes, and antennas with distance constraints,
// wind turbulence, ground-plane & sphere collision push-out, and zero per-step allocations.
namespace verlet_sim;

import std;
import vec;
import math;

let MAX_PARTICLES:   i64 = 512;
let MAX_CONSTRAINTS: i64 = 1024;
let MAX_COLLIDERS:   i64 = 32;

// Formal particle index bounds guard (native K verification target).
fn valid_particle_idx(idx: i64, count: i64) -> bool
    requires count >= 0 && count <= 512
    ensures result == (idx >= 0 && idx < count)
{
    return idx >= 0 && idx < count;
}

// Formal substep iteration clamp (native K verification target).
fn clamp_substeps(n: i64) -> i64
    ensures result >= 1 && result <= 16
{
    if n < 1 { return 1; }
    if n > 16 { return 16; }
    return n;
}

// Formal cloth grid 2D->1D index guard for grids up to 16x16 (native K verification target).
fn cloth_grid_index(r: i64, c: i64, rows: i64, cols: i64) -> i64
    requires rows >= 1 && rows <= 16 && cols >= 1 && cols <= 16
    ensures result == -1 || (result >= 0 && result < 256)
{
    if r < 0 || r >= rows || c < 0 || c >= cols { return -1; }
    return r * 16 + c;
}

struct Particle {
    pos:      float3 = float3 { 0.0, 0.0, 0.0 },
    prev_pos: float3 = float3 { 0.0, 0.0, 0.0 },
    inv_mass: f32    = 1.0, // 0.0 = pinned anchor
}

struct DistanceConstraint {
    a:         i32 = 0,
    b:         i32 = 0,
    rest_len:  f32 = 1.0,
    stiffness: f32 = 1.0,
}

struct SphereCollider {
    center: float3 = float3 { 0.0, 0.0, 0.0 },
    radius: f32    = 0.5,
}

root struct Solver {
    particles:   Particle[>..]           = [],
    constraints: DistanceConstraint[>..] = [],
    spheres:     SphereCollider[32]      = [SphereCollider { .. }; 32],
    sphere_cnt:  i64                     = 0,
    gravity:     float3                  = float3 { 0.0, -9.81, 0.0 },
    wind:        float3                  = float3 { 0.0, 0.0, 0.0 },
    damping:     f32                     = 0.992,
    ground_y:    f32                     = 0.0,
    use_ground:  bool                    = true,
}

fn clear(s: Solver&) {
    s.particles.clear();
    s.constraints.clear();
    s.sphere_cnt = 0;
}

fn add_particle(s: Solver&, pos: float3, pinned: bool = false) -> i32 {
    if s.particles.len >= MAX_PARTICLES { return -1; }
    let idx = s.particles.len as i32;
    s.particles.push(Particle {
        pos: pos, prev_pos: pos, inv_mass: if pinned { 0.0 } else { 1.0 },
    });
    return idx;
}

fn add_constraint(s: Solver&, a: i32, b: i32, stiffness: f32 = 1.0) -> bool {
    if s.constraints.len >= MAX_CONSTRAINTS { return false; }
    if !valid_particle_idx(a, s.particles.len) || !valid_particle_idx(b, s.particles.len) || a == b {
        return false;
    }
    let rl = max(0.001, length(s.particles[b].pos - s.particles[a].pos));
    s.constraints.push(DistanceConstraint {
        a: a, b: b, rest_len: rl, stiffness: clamp(stiffness, 0.05, 1.0),
    });
    return true;
}

fn add_sphere_collider(s: Solver&, center: float3, radius: f32) -> bool {
    if s.sphere_cnt >= MAX_COLLIDERS { return false; }
    s.spheres[s.sphere_cnt] = SphereCollider { center: center, radius: max(0.01, radius) };
    s.sphere_cnt += 1;
    return true;
}

// Build a deterministic rope/cable chain between `start` and `end`. Returns first particle index.
fn build_rope(s: Solver&, start: float3, end_pt: float3, segments: i64,
              pin_start: bool = true, pin_end: bool = false) -> i32 {
    let segs = clamp(segments, 1, 64);
    let first = s.particles.len as i32;
    if s.particles.len + segs + 1 > MAX_PARTICLES { return -1; }
    for i in 0..(segs + 1) {
        let t = (i as f32) / segs;
        let p = start + (end_pt - start) * float3 { t, t, t };
        let pin = (i == 0 && pin_start) || (i == segs && pin_end);
        let id = add_particle(s, p, pin);
        if i > 0 { let _ = add_constraint(s, id - 1, id, 1.0); }
        if i > 1 { let _ = add_constraint(s, id - 2, id, 0.35); } // bending stiffness
    }
    return first;
}

// Build a deterministic rectangular cloth/flag mesh (cols x rows). Returns first particle index.
fn build_cloth(s: Solver&, origin: float3, cols: i64, rows: i64, spacing: f32,
               pin_top: bool = true) -> i32 {
    let c = clamp(cols, 2, 16);
    let r = clamp(rows, 2, 16);
    if s.particles.len + c * r > MAX_PARTICLES { return -1; }
    let base = s.particles.len as i32;
    let sp = max(0.02, spacing);
    for y in r {
        for x in c {
            let p = float3 { origin.x + x * sp, origin.y - y * sp, origin.z };
            let _ = add_particle(s, p, pin_top && y == 0);
        }
    }
    for y in r {
        for x in c {
            let id = base + (y * c + x) as i32;
            if x + 1 < c { let _ = add_constraint(s, id, id + 1, 1.0); }
            if y + 1 < r { let _ = add_constraint(s, id, id + (c as i32), 1.0); }
            if x + 1 < c && y + 1 < r {
                // Shear diagonal stabilization
                let _ = add_constraint(s, id, id + (c as i32) + 1, 0.6);
            }
        }
    }
    return base;
}

fn step(s: Solver&, dt: f32, substeps: i64 = 6, time_sec: f32 = 0.0) {
    let h = clamp(dt, 0.0005, 0.05);
    let h2 = h * h;
    let damp = clamp(s.damping, 0.8, 1.0);

    // 1. Verlet Integration with deterministic spatial wind gust modulation
    for i in s.particles.len {
        if s.particles[i].inv_mass <= 0.0 { continue; }
        let p = s.particles[i].pos;
        let vel = (p - s.particles[i].prev_pos) * float3 { damp, damp, damp };
        let gust = 0.75 + 0.25 * sin(time_sec * 3.1 + p.x * 1.7 + p.y * 1.3);
        let acc = s.gravity + s.wind * float3 { gust, gust, gust };
        s.particles[i].prev_pos = p;
        s.particles[i].pos = p + vel + acc * float3 { h2, h2, h2 };
    }

    // 2. Iterative PBD Distance Constraint & Collision Projection
    let iters = clamp_substeps(substeps);
    for _it in iters {
        for ci in s.constraints.len {
            let c = s.constraints[ci];
            let pa = s.particles[c.a];
            let pb = s.particles[c.b];
            let wsum = pa.inv_mass + pb.inv_mass;
            if wsum <= 0.0 { continue; }
            let delta = pb.pos - pa.pos;
            let dist = length(delta);
            if dist < 0.00001 { continue; }
            let diff = (dist - c.rest_len) / dist * c.stiffness;
            let corr = delta * float3 { diff / wsum, diff / wsum, diff / wsum };
            if pa.inv_mass > 0.0 {
                s.particles[c.a].pos = pa.pos + corr * float3 { pa.inv_mass, pa.inv_mass, pa.inv_mass };
            }
            if pb.inv_mass > 0.0 {
                s.particles[c.b].pos = pb.pos - corr * float3 { pb.inv_mass, pb.inv_mass, pb.inv_mass };
            }
        }
        // Push particles out of ground plane & sphere colliders
        for i in s.particles.len {
            if s.particles[i].inv_mass <= 0.0 { continue; }
            if s.use_ground && s.particles[i].pos.y < s.ground_y {
                s.particles[i].pos.y = s.ground_y;
            }
            for si in s.sphere_cnt {
                let sc = s.spheres[si];
                let d = s.particles[i].pos - sc.center;
                let dist = length(d);
                if dist < sc.radius && dist > 0.00001 {
                    let push = (sc.radius - dist) / dist;
                    s.particles[i].pos = s.particles[i].pos + d * float3 { push, push, push };
                }
            }
        }
    }
}
