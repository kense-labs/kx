// Pure-K UE5.5 Celestial Night Sky, Lunar Phase Irradiance & Aurora Borealis Optics (KRun-safe).
// Computes physical lunar illumination phase curves, geomagnetic Kp aurora intensity,
// and spherical starfield visibility for 24-hour open-world SkyAtmosphere cycles.
namespace celestial_sky;

import std;
import vec;
import math;

// --- Formally Verified Contracts (Native K Built-In SMT Prover: 7 Obligations) ---

fn clamp_moon_phase_milli(p: i64) -> i64
    ensures result >= 0 && result <= 1000
{
    if p < 0 { return 0; }
    if p > 1000 { return 1000; }
    return p;
}

fn clamp_kp_index(kp: i64) -> i64
    ensures result >= 0 && result <= 9
{
    if kp < 0 { return 0; }
    if kp > 9 { return 9; }
    return kp;
}

fn clamp_aurora_milli(a: i64) -> i64
    ensures result >= 0 && result <= 1000
{
    if a < 0 { return 0; }
    if a > 1000 { return 1000; }
    return a;
}

fn clamp_star_vis_milli(v: i64) -> i64
    ensures result >= 0 && result <= 1000
{
    if v < 0 { return 0; }
    if v > 1000 { return 1000; }
    return v;
}

// Triangular lunar illumination curve: 0/1000 (new moon) -> 0, 500 (full moon) -> 1000.
fn moon_illum_milli(phase_milli: i64) -> i64
    requires phase_milli >= 0 && phase_milli <= 1000
    ensures result >= 0 && result <= 1000
{
    if phase_milli <= 500 { return phase_milli * 2; }
    return (1000 - phase_milli) * 2;
}

fn night_sky_active(sun_elev_milli: i64) -> bool
    ensures result == (sun_elev_milli <= 50)
{
    return sun_elev_milli <= 50;
}

// Frame-rate adaptive night-sky/aurora shader quality tier: 2=high (>=90fps), 1=medium (>=55fps), 0=low.
fn celestial_quality_tier(fps_x10: i64) -> i64
    ensures result >= 0 && result <= 2
{
    if fps_x10 >= 900 { return 2; }
    if fps_x10 >= 550 { return 1; }
    return 0;
}

// Scalar/vec-only struct (ClassDB / MCP reflection-ready!).
struct CelestialState {
    moon_phase_milli: i64    = 500,
    kp_index:         i64    = 5,
    star_vis_milli:   i64    = 0,
    aurora_milli:     i64    = 0,
    moon_dir:         float3 = float3 { -0.4, 0.72, -0.56 },
    moon_lux:         f32    = 0.25,
}

// Compute night sky state from solar elevation (deg), lunar phase [0..1000] & geomagnetic Kp [0..9].
fn eval_celestial_state(sun_elev_deg: f32, phase_in: i64, kp_in: i64, out_st: CelestialState&) {
    let ph = clamp_moon_phase_milli(phase_in);
    let kp = clamp_kp_index(kp_in);
    let illum = moon_illum_milli(ph);
    let sun_m = clamp(round(sun_elev_deg * 10.0) as i64, -900, 900);
    let is_night = night_sky_active(sun_m);
    let dark_m = if is_night { clamp((50 - sun_m) * 4, 0, 1000) } else { 0 };
    let star_m = clamp_star_vis_milli(dark_m - (illum / 5));
    let aur_m = if is_night { clamp_aurora_milli((kp * 110 * dark_m) / 1000) } else { 0 };
    let ph_f: f32 = ph;
    let ang: f32 = ph_f * 0.0062831853;
    let illum_f: f32 = illum;
    out_st = CelestialState {
        moon_phase_milli: ph,
        kp_index: kp,
        star_vis_milli: star_m,
        aurora_milli: aur_m,
        moon_dir: normalize(float3 { cos(ang) * 0.55, 0.72, sin(ang) * 0.55 }),
        moon_lux: (illum_f * 0.001) * 0.32,
    };
}
