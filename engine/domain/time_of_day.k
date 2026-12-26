// Pure-K 24-Hour Physical Time-of-Day Solar Ephemeris & Sky/Cloud Schedule (Wave 11 V1).
// Computes continuous solar elevation/azimuth, color temperature, fog density, and drifting
// cloud shadow offsets across Dawn, Day, Golden Hour, Dusk, and Starlit Night!
namespace time_of_day;

import std;
import vec;
import math;

let DAY_SECONDS: i64   = 86400;
let PHASE_NIGHT: i64   = 0;
let PHASE_DAWN: i64    = 1;
let PHASE_DAY: i64     = 2;
let PHASE_GOLDEN: i64  = 3;
let PHASE_DUSK: i64    = 4;
let PHASE_MAX: i64     = 4;

// --- Native K Formal Verification Contracts (5 LIA SMT obligations) ---

fn valid_tod_sec(sec: i64) -> bool
    ensures result == (sec >= 0 && sec < DAY_SECONDS)
{
    return sec >= 0 && sec < DAY_SECONDS;
}

fn wrap_tod_sec(sec: i64) -> i64
    requires sec >= -DAY_SECONDS && sec <= DAY_SECONDS * 2
    ensures result >= 0 && result < DAY_SECONDS
{
    var s = sec;
    if s < 0 { s = s + DAY_SECONDS; }
    if s >= DAY_SECONDS { s = s - DAY_SECONDS; }
    if s >= DAY_SECONDS { s = s - DAY_SECONDS; }
    return s;
}

fn valid_tod_phase(phase: i64) -> bool
    ensures result == (phase >= PHASE_NIGHT && phase <= PHASE_MAX)
{
    return phase >= PHASE_NIGHT && phase <= PHASE_MAX;
}

fn clamp_cloud_shadow_pct(pct: i64) -> i64
    ensures result >= 0 && result <= 100
{
    if pct < 0 { return 0; }
    if pct > 100 { return 100; }
    return pct;
}

fn clamp_latitude_deg(deg: i64) -> i64
    ensures result >= -75 && result <= 75
{
    if deg < -75 { return -75; }
    if deg > 75 { return 75; }
    return deg;
}

struct Clock {
    time_sec:      i64    = 36000, // 10:00 AM default
    latitude_deg:  i64    = 38,
    time_scale:    f32    = 60.0,  // game seconds per real second
    wind_vel:      float2 = float2 { 1.8, 0.7 },
    cloud_cover:   f32    = 0.52,
    cloud_shadow:  f32    = 0.65,
}

struct SkyState {
    hour:          f32    = 10.0,
    phase:         i64    = PHASE_DAY,
    sun_elevation: f32    = 0.55, // radians
    sun_azimuth:   f32    = -1.5, // radians
    sun_dir:       float3 = float3 { 0.0, 0.8, -0.6 },
    sun_intensity: f32    = 1.0,
    ambient_tint:  float3 = float3 { 1.0, 1.0, 1.0 },
    fog_density:   f32    = 0.0018,
    cloud_offset:  float2 = float2 { 0.0, 0.0 },
}

fn advance_clock(clk: Clock&, dt_real_sec: f32) -> i64 {
    let dt_game = clamp(round(dt_real_sec * clk.time_scale) as i64, -DAY_SECONDS, DAY_SECONDS);
    let cur = if valid_tod_sec(clk.time_sec) { clk.time_sec } else { 0 };
    clk.time_sec = wrap_tod_sec(cur + dt_game);
    return clk.time_sec;
}

fn eval_ephemeris(clk: const Clock&) -> SkyState {
    let sec = if valid_tod_sec(clk.time_sec) { clk.time_sec } else { 0 };
    let sec_f: f32 = sec;
    let hr = sec_f / 3600.0;
    let lat_i = clamp_latitude_deg(clk.latitude_deg);
    let lat_f: f32 = lat_i;
    let lat_rad = lat_f * 0.0174532925;

    // Solar hour angle: 0 at 12:00 noon, -pi/2 at 06:00 sunrise, +pi/2 at 18:00 sunset
    let ha = (hr - 12.0) * 0.26179939;
    let decl: f32 = 0.22; // gentle spring/summer solar declination
    let sin_el = clamp(sin(lat_rad) * sin(decl) + cos(lat_rad) * cos(decl) * cos(ha), -1.0, 1.0);
    let elev = asin(sin_el);
    let azim = -1.5707963 + ha * 0.92;
    let sdir = normalize(float3 { cos(elev) * cos(azim), sin_el, cos(elev) * sin(azim) });

    var phase = PHASE_NIGHT;
    if elev < -0.05 { phase = PHASE_NIGHT; }
    else if hr < 8.0 && elev < 0.28 { phase = PHASE_DAWN; }
    else if hr > 16.0 && elev < 0.28 { phase = PHASE_GOLDEN; }
    else if elev < 0.08 { phase = PHASE_DUSK; }
    else { phase = PHASE_DAY; }

    let day_t = clamp((sin_el + 0.05) / 0.65, 0.0, 1.0);
    let sun_i = 0.12 + day_t * 1.15;
    let warm = if phase == PHASE_DAWN || phase == PHASE_GOLDEN || phase == PHASE_DUSK { 1.0 } else { 0.0 };
    let amb = if phase == PHASE_NIGHT {
        float3 { 0.28, 0.36, 0.58 }
    } else if warm > 0.5 {
        float3 { 1.12, 0.88, 0.68 }
    } else {
        float3 { 0.98, 1.00, 1.04 }
    };
    let fog_d = if phase == PHASE_DAWN || phase == PHASE_DUSK { 0.0032 }
                else if phase == PHASE_NIGHT { 0.0024 }
                else { 0.0015 };

    return SkyState {
        hour: hr,
        phase: phase,
        sun_elevation: max(0.05, elev),
        sun_azimuth: azim,
        sun_dir: sdir,
        sun_intensity: sun_i,
        ambient_tint: amb,
        fog_density: fog_d,
        cloud_offset: float2 { clk.wind_vel.x * sec_f * 0.02, clk.wind_vel.y * sec_f * 0.02 },
    };
}
