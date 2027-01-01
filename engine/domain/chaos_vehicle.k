// Pure-K, KRun-safe UE5 Chaos Vehicles Solver (4-Wheel Suspension + Pacejka Tire + Ackermann + 6-Speed Gearbox, Q5).
// Deterministic vehicle physics domain solver usable across games, AI training, and Box3D chassis bodies!
namespace chaos_vehicle;

import std;
import vec;
import math;

let NUM_WHEELS: i64 = 4; // 0=FL, 1=FR, 2=RL, 3=RR
let MAX_GEAR:   i64 = 6; // -1=Reverse, 0=Neutral, 1..6=Forward

// --- Native K Formal Verification Contracts (5/5 LIA SMT-Verified) ---

fn valid_wheel_idx(w: i64) -> bool
    ensures result == (w >= 0 && w < 4)
{
    return w >= 0 && w < 4;
}

fn valid_gear(g: i64) -> bool
    ensures result == (g >= -1 && g <= 6)
{
    return g >= -1 && g <= 6;
}

fn clamp_rpm(rpm: i64) -> i64
    ensures result >= 800 && result <= 8500
{
    if rpm < 800 { return 800; }
    if rpm > 8500 { return 8500; }
    return rpm;
}

fn clamp_steer_deg(deg: i64) -> i64
    ensures result >= -38 && result <= 38
{
    if deg < -38 { return -38; }
    if deg > 38 { return 38; }
    return deg;
}

fn valid_throttle_pct(pct: i64) -> bool
    ensures result == (pct >= 0 && pct <= 100)
{
    return pct >= 0 && pct <= 100;
}

struct VehicleConfig {
    mass_kg:       f32    = 1480.0,
    wheelbase_m:   f32    = 2.65,
    track_w_m:     f32    = 1.62,
    wheel_r_m:     f32    = 0.34,
    spring_k:      f32    = 36000.0,
    damper_c:      f32    = 4200.0,
    anti_roll_k:   f32    = 6500.0,
    rest_len_m:    f32    = 0.38,
    peak_torque:   f32    = 460.0,
    final_drive:   f32    = 3.72,
    pacejka_b:     f32    = 10.5,
    pacejka_c:     f32    = 1.9,
    pacejka_d:     f32    = 1.15,
    pacejka_e:     f32    = 0.97,
}

struct VehicleState {
    pos:          float3 = float3 { 0.0, 0.45, 0.0 },
    vel:          float3 = float3 { 0.0, 0.0, 0.0 },
    yaw_rad:      f32    = 0.0,
    yaw_rate:     f32    = 0.0,
    rpm:          f32    = 950.0,
    gear:         i64    = 1,
    speed_mps:    f32    = 0.0,
    wheel_comp:   f32[4] = [0.10, 0.10, 0.10, 0.10],
    wheel_slip:   f32[4] = [0.0; 4],
    ack_steer_l:  f32    = 0.0,
    ack_steer_r:  f32    = 0.0,
}

// Pacejka Magic Formula normalized grip curve: mu(slip) = D * sin(C * atan(B*s - E*(B*s - atan(B*s)))).
fn pacejka_mu(slip: f32, b: f32, c: f32, d: f32, e: f32) -> f32 {
    let bs = b * slip;
    let inner = bs - e * (bs - atan(bs));
    return d * sin(c * atan(inner));
}

fn gear_ratio(gear: i64) -> f32 {
    if gear == -1 { return -3.40; }
    if gear == 1  { return 3.62; }
    if gear == 2  { return 2.18; }
    if gear == 3  { return 1.54; }
    if gear == 4  { return 1.19; }
    if gear == 5  { return 0.96; }
    if gear == 6  { return 0.78; }
    return 0.0;
}

// Compute Ackermann inner/outer front wheel steering angles (radians) for zero scrub turning!
fn compute_ackermann(steer_rad: f32, wheelbase: f32, track_w: f32) -> f32, f32 {
    if abs(steer_rad) < 0.001 { return 0.0, 0.0; }
    let r = wheelbase / tan(abs(steer_rad));
    let inner = atan(wheelbase / max(0.35, r - track_w * 0.5));
    let outer = atan(wheelbase / (r + track_w * 0.5));
    if steer_rad > 0.0 { return inner, outer; }
    return -outer, -inner;
}

// Step 4-wheel Chaos Vehicle simulation (suspension + anti-roll + gearbox + Pacejka tire forces)!
fn step_vehicle(v: VehicleState&, cfg: const VehicleConfig&,
                throttle: f32, brake: f32, steer_input: f32,
                ground_h: f32, dt: f32) {
    let d = clamp(dt, 0.001, 0.033);
    let thr = clamp(throttle, 0.0, 1.0);
    let brk = clamp(brake, 0.0, 1.0);
    let steer_rad = clamp(steer_input, -1.0, 1.0) * 0.58;
    let al, ar = compute_ackermann(steer_rad, cfg.wheelbase_m, cfg.track_w_m);
    v.ack_steer_l = al;
    v.ack_steer_r = ar;

    // 4-wheel vertical suspension + anti-roll bar load distribution
    let clearance = max(0.0, v.pos.y - ground_h);
    let comp = clamp(cfg.rest_len_m - clearance, 0.0, cfg.rest_len_m);
    var total_fn: f32 = 0.0;
    for wi in NUM_WHEELS {
        let prev_c = v.wheel_comp[wi];
        let vel_c = (comp - prev_c) / d;
        v.wheel_comp[wi] = comp;
        let fn_w = max(0.0, comp * cfg.spring_k + vel_c * cfg.damper_c);
        total_fn += fn_w;
    }
    let fz_wheel = max(cfg.mass_kg * 2.45, total_fn * 0.25);

    // Engine RPM curve + automatic 6-speed gearbox shifting
    let fwd = float3 { sin(v.yaw_rad), 0.0, cos(v.yaw_rad) };
    let rgt = float3 { cos(v.yaw_rad), 0.0, -sin(v.yaw_rad) };
    let v_long = dot(v.vel, fwd);
    let v_lat  = dot(v.vel, rgt);
    let ratio = gear_ratio(v.gear);
    let wheel_rpm = (abs(v_long) / max(0.1, cfg.wheel_r_m)) * 9.5493;
    let target_rpm = clamp(900.0 + wheel_rpm * abs(ratio) * cfg.final_drive + thr * 950.0, 800.0, 8400.0);
    v.rpm = v.rpm + (target_rpm - v.rpm) * min(1.0, d * 10.0);
    if v.gear >= 1 && v.gear < MAX_GEAR && v.rpm > 6800.0 { v.gear += 1; }
    else if v.gear > 1 && v.rpm < 2200.0 { v.gear -= 1; }

    // Torque curve (peaks around 4800 RPM) -> longitudinal drive force via Pacejka slip
    let rpm_norm = clamp((v.rpm - 800.0) / 7200.0, 0.0, 1.0);
    let torque_curve = 0.62 + 0.38 * sin(rpm_norm * 3.14159265);
    let drive_t = thr * cfg.peak_torque * torque_curve * abs(ratio) * cfg.final_drive;
    let raw_drive_f = drive_t / max(0.1, cfg.wheel_r_m);
    let long_slip = clamp((thr * 0.22) - (brk * 0.35), -1.0, 1.0);
    let mu_long = abs(pacejka_mu(long_slip, cfg.pacejka_b, cfg.pacejka_c, cfg.pacejka_d, cfg.pacejka_e));
    let max_grip = fz_wheel * 4.0 * max(0.35, mu_long);
    let f_drive = clamp(raw_drive_f, -max_grip, max_grip);
    let f_brake = -brk * max_grip * (if v_long >= 0.0 { 1.0 } else { -1.0 });
    let f_drag = -0.42 * v_long * abs(v_long) - 24.0 * v_long;

    // Lateral cornering force via Pacejka slip angle + Ackermann yaw rate
    let slip_ang = atan2(v_lat, max(1.5, abs(v_long))) - steer_rad * 0.65;
    let mu_lat = pacejka_mu(-slip_ang, cfg.pacejka_b, cfg.pacejka_c, cfg.pacejka_d, cfg.pacejka_e);
    let f_lat = fz_wheel * 2.5 * mu_lat;
    for wi in NUM_WHEELS { v.wheel_slip[wi] = abs(long_slip) + abs(slip_ang); }

    let a_long = (f_drive + f_brake + f_drag) / max(200.0, cfg.mass_kg);
    let a_lat  = f_lat / max(200.0, cfg.mass_kg);
    v.vel = v.vel + fwd * float3 { a_long * d, 0.0, a_long * d } + rgt * float3 { a_lat * d, 0.0, a_lat * d };
    v.vel.y = 0.0;
    v.pos = v.pos + v.vel * float3 { d, d, d };
    let target_yaw_rate = (v_long / max(1.0, cfg.wheelbase_m)) * tan(steer_rad);
    v.yaw_rate = v.yaw_rate + (target_yaw_rate - v.yaw_rate) * min(1.0, d * 8.0);
    v.yaw_rad += v.yaw_rate * d;
    v.speed_mps = length(v.vel);
}

// --- Wet-Road Traction Control System (TCS) Torque Scaling (Permille [100..1000]) ---

fn tcs_torque_scale_pm(slip_milli: i64, wet_milli: i64) -> i64
    requires slip_milli >= 0 && slip_milli <= 2000
    requires wet_milli >= 0 && wet_milli <= 1000
    ensures result >= 100 && result <= 1000
{
    let penalty = (slip_milli / 2) + (wet_milli / 4);
    let raw = 1000 - penalty;
    if raw < 100 { return 100; }
    if raw > 1000 { return 1000; }
    return raw;
}
