// Ballistics Flight, Grazing-Angle Ricochet & Material Penetration Solver (Wave 13 Y3).
namespace ballistics;

import std;
import math;
import vec;

const IMPACT_STOP:      i64 = 0;
const IMPACT_RICOCHET:  i64 = 1;
const IMPACT_PENETRATE: i64 = 2;
const MAX_BOUNCES:      i64 = 8;
const MAX_MAT_KINDS:    i64 = 16;

fn valid_mat_ballistic(mat_id: i64) -> bool
    ensures result == (mat_id >= 0 && mat_id < MAX_MAT_KINDS)
{
    return mat_id >= 0 && mat_id < MAX_MAT_KINDS;
}

fn clamp_bounce_limit(b: i64) -> i64
    ensures result >= 0 && result <= MAX_BOUNCES
{
    if b < 0 { return 0; }
    if b > MAX_BOUNCES { return MAX_BOUNCES; }
    return b;
}

fn clamp_grazing_deg(deg: i64) -> i64
    ensures result >= 0 && result <= 90
{
    if deg < 0 { return 0; }
    if deg > 90 { return 90; }
    return deg;
}

fn should_ricochet(grazing_deg: i64, crit_deg: i64, bounces: i64, max_bounces: i64) -> bool
    requires grazing_deg >= 0 && grazing_deg <= 90
    requires crit_deg >= 0 && crit_deg <= 90
    requires bounces >= 0 && max_bounces >= 0 && max_bounces <= MAX_BOUNCES
    ensures result == (grazing_deg <= crit_deg && bounces < max_bounces)
{
    return grazing_deg <= crit_deg && bounces < max_bounces;
}

fn post_hit_speed_monotone(speed_mm: i64, loss_mm: i64) -> i64
    requires speed_mm >= 0 && speed_mm <= 2000000
    requires loss_mm >= 0 && loss_mm <= 2000000
    ensures result >= 0 && result <= speed_mm
{
    if loss_mm >= speed_mm { return 0; }
    return speed_mm - loss_mm;
}

fn can_penetrate_slab(pen_power: i64, slab_resist: i64) -> bool
    requires pen_power >= 0 && slab_resist >= 0
    ensures result == (pen_power > slab_resist)
{
    return pen_power > slab_resist;
}

// Per-frame ballistic projectile integration step budget [0..512].
fn ballistic_step_budget(active_proj: i64, max_steps: i64) -> i64
    ensures result >= 0 && result <= 512
{
    if active_proj <= 0 || max_steps <= 0 { return 0; }
    let a = if active_proj > 512 { 512 } else { active_proj };
    let m = if max_steps > 512 { 512 } else { max_steps };
    if a <= m { return a; }
    return m;
}

struct BallisticEnv {
    gravity:    float3 = float3 { 0.0, -9.81, 0.0 },
    wind:       float3 = float3 { 0.0, 0.0, 0.0 },
    air_drag_k: f32    = 0.00025,
}

struct BallisticMaterial {
    mat_id:            i64 = 0,
    ricochet_crit_deg: i64 = 24,   // impacts shallower than this grazing angle ricochet
    ricochet_restit:   f32 = 0.72, // velocity retention factor on ricochet (<= 1.0)
    armor_resist_m:    f32 = 1200.0, // penetration cost per meter of thickness
}

struct Projectile {
    pos:          float3 = float3 { 0.0, 1.5, 0.0 },
    vel:          float3 = float3 { 0.0, 0.0, -600.0 },
    mass_kg:      f32    = 0.01,
    spin_axis:    float3 = float3 { 0.0, 1.0, 0.0 },
    magnus_k:     f32    = 0.0,
    bounces:      i64    = 0,
    max_bounces:  i64    = 3,
    penetrations: i64    = 0,
    alive:        bool   = true,
}

fn accel_at(vel: float3, spin_axis: float3, magnus_k: f32, env: BallisticEnv) -> float3 {
    let v_rel = vel - env.wind;
    let spd = length(v_rel);
    let drag = v_rel * float3 { -env.air_drag_k * spd, -env.air_drag_k * spd, -env.air_drag_k * spd };
    let magnus = cross(spin_axis, v_rel) * float3 { magnus_k, magnus_k, magnus_k };
    return env.gravity + drag + magnus;
}

// RK2 midpoint ballistic flight step (quadratic drag + gravity + crosswind + Magnus drift).
fn step_flight(p: Projectile&, env: BallisticEnv, dt_in: f32) {
    if !p.alive { return; }
    let dt = clamp(dt_in, 0.0005, 0.05);
    let a0 = accel_at(p.vel, p.spin_axis, p.magnus_k, env);
    let v_mid = p.vel + a0 * float3 { 0.5 * dt, 0.5 * dt, 0.5 * dt };
    let a_mid = accel_at(v_mid, p.spin_axis, p.magnus_k, env);
    p.pos = p.pos + v_mid * float3 { dt, dt, dt };
    p.vel = p.vel + a_mid * float3 { dt, dt, dt };
    if length(p.vel) < 1.0 { p.alive = false; }
}

// Resolve projectile impact against a surface slab: Ricochet, Penetrate, or Stop with strict monotone energy loss!
fn resolve_surface_impact(p: Projectile&, hit_pos: float3, hit_normal_in: float3,
                          mat: BallisticMaterial, thickness_m: f32) -> i64 {
    if !p.alive { return IMPACT_STOP; }
    let spd = length(p.vel);
    if spd < 1.0 { p.alive = false; return IMPACT_STOP; }
    let dir = p.vel / float3 { spd, spd, spd };
    let n = normalize(hit_normal_in);

    // Angle between incoming trajectory and surface tangent plane (0 deg = pure grazing, 90 deg = perpendicular)
    let sin_g = clamp(abs(dot(dir, n)), 0.0, 1.0);
    let grazing_i = clamp_grazing_deg(round(asin(sin_g) * 57.2957795) as i64);
    let crit_i = clamp_grazing_deg(mat.ricochet_crit_deg);
    let max_b = clamp_bounce_limit(p.max_bounces);

    if valid_mat_ballistic(mat.mat_id) && should_ricochet(grazing_i, crit_i, p.bounces, max_b) {
        let restit = clamp(mat.ricochet_restit, 0.1, 0.95);
        let spd_mm = min(2000000, round(spd * 1000.0) as i64);
        let loss_mm = min(spd_mm, round((1.0 - restit) * spd * 1000.0) as i64);
        let new_spd_mm = post_hit_speed_monotone(spd_mm, loss_mm);
        let new_spd_f: f32 = new_spd_mm;
        let new_spd = new_spd_f * 0.001;
        let dn = dot(dir, n);
        let refl = normalize(dir - n * float3 { 2.0 * dn, 2.0 * dn, 2.0 * dn });
        p.pos = hit_pos + n * float3 { 0.01, 0.01, 0.01 };
        p.vel = refl * float3 { new_spd, new_spd, new_spd };
        p.bounces += 1;
        if new_spd < 5.0 { p.alive = false; }
        return IMPACT_RICOCHET;
    }

    // Penetration evaluation: momentum/energy proxy vs material armor_resist_m * thickness_m
    let thick = max(0.01, thickness_m);
    let pen_power = round(spd * max(0.5, p.mass_kg * 100.0)) as i64;
    let slab_res  = round(max(1.0, mat.armor_resist_m) * thick) as i64;
    if can_penetrate_slab(max(0, pen_power), max(0, slab_res)) {
        let ratio = clamp(1.0 - (max(1.0, mat.armor_resist_m) * thick) / max(1.0, spd * max(0.5, p.mass_kg * 100.0)), 0.05, 0.95);
        let spd_mm = min(2000000, round(spd * 1000.0) as i64);
        let loss_mm = min(spd_mm, round((1.0 - ratio) * spd * 1000.0) as i64);
        let new_spd_mm = post_hit_speed_monotone(spd_mm, loss_mm);
        let new_spd_f: f32 = new_spd_mm;
        let new_spd = new_spd_f * 0.001;
        p.pos = hit_pos + dir * float3 { thick + 0.01, thick + 0.01, thick + 0.01 };
        p.vel = dir * float3 { new_spd, new_spd, new_spd };
        p.penetrations += 1;
        if new_spd < 5.0 { p.alive = false; }
        return IMPACT_PENETRATE;
    }

    p.pos = hit_pos;
    p.vel = float3 { 0.0, 0.0, 0.0 };
    p.alive = false;
    return IMPACT_STOP;
}
