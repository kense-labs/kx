// Swept Continuous Collision Detection (CCD / Time-of-Impact Anti-Tunneling Solver — Wave 14 Z5).
namespace physics_ccd;

import std;
import math;
import vec;

const MAX_CCD_SUBSTEPS: i64 = 16;
const MAX_CCD_BODIES:   i64 = 64;

fn clamp_toi_milli(t_m: i64) -> i64
    ensures result >= 0 && result <= 1000
{
    if t_m < 0 { return 0; }
    if t_m > 1000 { return 1000; }
    return t_m;
}

fn ccd_never_tunnels_plane(pos_mm: i64, wall_mm: i64, radius_mm: i64) -> i64
    requires radius_mm >= 0 && radius_mm <= 100000
    requires wall_mm >= -1000000 && wall_mm <= 1000000
    ensures result >= wall_mm + radius_mm
{
    let min_ok = wall_mm + radius_mm;
    if pos_mm < min_ok { return min_ok; }
    return pos_mm;
}

fn clamp_ccd_substeps(s: i64) -> i64
    ensures result >= 1 && result <= MAX_CCD_SUBSTEPS
{
    if s < 1 { return 1; }
    if s > MAX_CCD_SUBSTEPS { return MAX_CCD_SUBSTEPS; }
    return s;
}

fn toi_advances_monotone(prev_t: i64, dt: i64, max_t: i64) -> i64
    requires prev_t >= 0 && dt >= 0 && dt <= 100000 && max_t >= prev_t && max_t <= 100000
    ensures result >= prev_t && result <= max_t
{
    let nxt = prev_t + dt;
    if nxt > max_t { return max_t; }
    return nxt;
}

fn valid_ccd_body(idx: i64, count: i64) -> bool
    requires count >= 0 && count <= MAX_CCD_BODIES
    ensures result == (idx >= 0 && idx < count)
{
    return idx >= 0 && idx < count;
}

fn swept_hit_within_step(hit: bool, toi_m: i64) -> bool
    requires toi_m >= 0 && toi_m <= 1000
    ensures result == (hit && toi_m >= 0 && toi_m <= 1000)
{
    return hit && toi_m >= 0 && toi_m <= 1000;
}

// Per-frame swept CCD body budget (prevents dense projectile/debris bursts from stalling physics).
fn ccd_sweep_budget(fast_bodies: i64, max_sweeps: i64) -> i64
    ensures result >= 0 && result <= MAX_CCD_BODIES
{
    if fast_bodies <= 0 || max_sweeps <= 0 { return 0; }
    let f = if fast_bodies > MAX_CCD_BODIES { MAX_CCD_BODIES } else { fast_bodies };
    let m = if max_sweeps > MAX_CCD_BODIES { MAX_CCD_BODIES } else { max_sweeps };
    if f <= m { return f; }
    return m;
}

struct SweepHit {
    hit:    bool   = false,
    toi:    f32    = 1.0,
    point:  float3 = float3 { 0.0, 0.0, 0.0 },
    normal: float3 = float3 { 0.0, 1.0, 0.0 },
}

struct CcdBody {
    pos:         float3 = float3 { 0.0, 1.0, 0.0 },
    vel:         float3 = float3 { 0.0, 0.0, 0.0 },
    radius:      f32    = 0.25,
    restitution: f32    = 0.5,
    hits:        i64    = 0,
}

// Exact analytical swept sphere-vs-plane TOI in [0..1].
fn sweep_sphere_plane(pos: float3, vel: float3, radius: f32,
                      plane_pt: float3, plane_n_in: float3, dt: f32) -> SweepHit {
    let n = normalize(plane_n_in);
    let disp = vel * float3 { dt, dt, dt };
    let d0 = dot(pos - plane_pt, n);
    let denom = dot(disp, n);
    if d0 <= radius {
        return SweepHit { hit: true, toi: 0.0, point: pos - n * float3 { radius, radius, radius }, normal: n };
    }
    if denom >= -1.0e-6 { return SweepHit { .. }; }
    let toi_raw = (radius - d0) / denom;
    if toi_raw < 0.0 || toi_raw > 1.0 { return SweepHit { .. }; }
    let tm = clamp_toi_milli(round(toi_raw * 1000.0) as i64);
    let tf: f32 = tm;
    let toi = tf * 0.001;
    let c_hit = pos + disp * float3 { toi, toi, toi };
    return SweepHit { hit: true, toi: toi, point: c_hit - n * float3 { radius, radius, radius }, normal: n };
}

// Minkowski-expanded Slab raycast for fast swept sphere-vs-AABB TOI (prevents high-speed thin-wall tunneling!).
fn sweep_sphere_aabb(pos: float3, vel: float3, radius: f32,
                     box_min: float3, box_max: float3, dt: f32) -> SweepHit {
    let disp = vel * float3 { dt, dt, dt };
    let r = max(0.01, radius);
    let bmin = box_min - float3 { r, r, r };
    let bmax = box_max + float3 { r, r, r };

    var tmin: f32 = 0.0;
    var tmax: f32 = 1.0;
    var hit_n = float3 { 0.0, 1.0, 0.0 };

    // X slab
    if abs(disp.x) < 1.0e-7 {
        if pos.x < bmin.x || pos.x > bmax.x { return SweepHit { .. }; }
    } else {
        let inv = 1.0 / disp.x;
        var t1 = (bmin.x - pos.x) * inv;
        var t2 = (bmax.x - pos.x) * inv;
        var nx: f32 = -1.0;
        if t1 > t2 { let tmp = t1; t1 = t2; t2 = tmp; nx = 1.0; }
        if t1 > tmin { tmin = t1; hit_n = float3 { nx, 0.0, 0.0 }; }
        if t2 < tmax { tmax = t2; }
        if tmin > tmax { return SweepHit { .. }; }
    }
    // Y slab
    if abs(disp.y) < 1.0e-7 {
        if pos.y < bmin.y || pos.y > bmax.y { return SweepHit { .. }; }
    } else {
        let inv = 1.0 / disp.y;
        var t1 = (bmin.y - pos.y) * inv;
        var t2 = (bmax.y - pos.y) * inv;
        var ny: f32 = -1.0;
        if t1 > t2 { let tmp = t1; t1 = t2; t2 = tmp; ny = 1.0; }
        if t1 > tmin { tmin = t1; hit_n = float3 { 0.0, ny, 0.0 }; }
        if t2 < tmax { tmax = t2; }
        if tmin > tmax { return SweepHit { .. }; }
    }
    // Z slab
    if abs(disp.z) < 1.0e-7 {
        if pos.z < bmin.z || pos.z > bmax.z { return SweepHit { .. }; }
    } else {
        let inv = 1.0 / disp.z;
        var t1 = (bmin.z - pos.z) * inv;
        var t2 = (bmax.z - pos.z) * inv;
        var nz: f32 = -1.0;
        if t1 > t2 { let tmp = t1; t1 = t2; t2 = tmp; nz = 1.0; }
        if t1 > tmin { tmin = t1; hit_n = float3 { 0.0, 0.0, nz }; }
        if t2 < tmax { tmax = t2; }
        if tmin > tmax { return SweepHit { .. }; }
    }

    let tm = clamp_toi_milli(round(tmin * 1000.0) as i64);
    if !swept_hit_within_step(true, tm) { return SweepHit { .. }; }
    let tf: f32 = tm;
    let toi = tf * 0.001;
    let c_hit = pos + disp * float3 { toi, toi, toi };
    return SweepHit { hit: true, toi: toi, point: c_hit - hit_n * float3 { r, r, r }, normal: hit_n };
}

// Advance a fast CCD body against a thin AABB wall; halts strictly at TOI and reflects velocity with zero tunneling!
fn advance_ccd_body(b: CcdBody&, wall_min: float3, wall_max: float3, dt_in: f32) -> bool {
    let dt = clamp(dt_in, 0.0005, 0.05);
    let h = sweep_sphere_aabb(b.pos, b.vel, b.radius, wall_min, wall_max, dt);
    if !h.hit {
        b.pos = b.pos + b.vel * float3 { dt, dt, dt };
        return false;
    }
    let safe_t = max(0.0, h.toi - 0.002);
    b.pos = b.pos + b.vel * float3 { dt * safe_t, dt * safe_t, dt * safe_t } + h.normal * float3 { 0.002, 0.002, 0.002 };
    let vn = dot(b.vel, h.normal);
    if vn < 0.0 {
        let rest = clamp(b.restitution, 0.0, 0.98);
        let imp = -(1.0 + rest) * vn;
        b.vel = b.vel + h.normal * float3 { imp, imp, imp };
    }
    b.hits += 1;
    return true;
}
