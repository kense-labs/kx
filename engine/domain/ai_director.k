// AI-Native Pacing Director & Autonomous Multi-Step Exposure/LOD Auto-Tuner (Wave 16 AB5).
namespace ai_director;

import std;
import math;

const PHASE_BUILD_UP: i64 = 0;
const PHASE_PEAK:     i64 = 1;
const PHASE_RELAX:    i64 = 2;
const MAX_SPAWN_CAP:  i64 = 32;
const MAX_TUNE_ITERS: i64 = 32;

fn valid_pacing_phase(ph: i64) -> bool
    ensures result == (ph >= PHASE_BUILD_UP && ph <= PHASE_RELAX)
{
    return ph >= PHASE_BUILD_UP && ph <= PHASE_RELAX;
}

fn clamp_intensity_pct(v: i64) -> i64
    ensures result >= 0 && result <= 100
{
    if v < 0 { return 0; }
    if v > 100 { return 100; }
    return v;
}

fn clamp_spawn_budget(n: i64) -> i64
    ensures result >= 0 && result <= MAX_SPAWN_CAP
{
    if n < 0 { return 0; }
    if n > MAX_SPAWN_CAP { return MAX_SPAWN_CAP; }
    return n;
}

fn tuner_iter_bounded(iters: i64) -> i64
    ensures result >= 1 && result <= MAX_TUNE_ITERS
{
    if iters < 1 { return 1; }
    if iters > MAX_TUNE_ITERS { return MAX_TUNE_ITERS; }
    return iters;
}

fn loss_accept_monotone(cand_loss: i64, best_loss: i64) -> bool
    requires cand_loss >= 0 && best_loss >= 0
    ensures result == (cand_loss < best_loss)
{
    return cand_loss < best_loss;
}

fn clamp_ev_milli(ev_m: i64) -> i64
    ensures result >= -4000 && result <= 4000
{
    if ev_m < -4000 { return -4000; }
    if ev_m > 4000 { return 4000; }
    return ev_m;
}

// Smooth bounded AI Director pacing intensity transition in [0..100].
fn step_intensity_bounded(cur_pct: i64, target_pct: i64, max_delta: i64) -> i64
    requires cur_pct >= 0 && cur_pct <= 100 && target_pct >= 0 && target_pct <= 100 && max_delta >= 0 && max_delta <= 100
    ensures result >= 0 && result <= 100
{
    if target_pct > cur_pct {
        let nxt = cur_pct + max_delta;
        return if nxt > target_pct { target_pct } else { nxt };
    }
    let nxt = cur_pct - max_delta;
    return if nxt < target_pct { target_pct } else { nxt };
}

struct DirectorState {
    phase:          i64 = PHASE_BUILD_UP,
    intensity_pct:  i64 = 20,
    phase_ticks:    i64 = 0,
    spawn_budget:   i64 = 4,
    music_tension:  f32 = 0.2,
}

// L4D-style dynamic pacing director: cycles BUILD_UP -> PEAK -> RELAX based on player health & stress!
fn step_pacing_director(st: DirectorState&, player_hp_pct: i64, recent_dmg_pct: i64) -> i64 {
    if !valid_pacing_phase(st.phase) { st.phase = PHASE_BUILD_UP; }
    st.phase_ticks += 1;
    let stress_delta = (recent_dmg_pct / 2) + (if player_hp_pct < 35 { 18 } else { 8 });

    if st.phase == PHASE_BUILD_UP {
        st.intensity_pct = clamp_intensity_pct(st.intensity_pct + stress_delta);
        st.spawn_budget = clamp_spawn_budget(4 + st.intensity_pct / 12);
        if st.intensity_pct >= 80 || player_hp_pct < 25 {
            st.phase = PHASE_PEAK;
            st.phase_ticks = 0;
        }
    } else if st.phase == PHASE_PEAK {
        st.intensity_pct = clamp_intensity_pct(st.intensity_pct + 4);
        st.spawn_budget = clamp_spawn_budget(12);
        if st.phase_ticks >= 3 || player_hp_pct < 20 {
            st.phase = PHASE_RELAX;
            st.phase_ticks = 0;
        }
    } else {
        st.intensity_pct = clamp_intensity_pct(st.intensity_pct - 22);
        st.spawn_budget = clamp_spawn_budget(0);
        if st.intensity_pct <= 25 && st.phase_ticks >= 2 {
            st.phase = PHASE_BUILD_UP;
            st.phase_ticks = 0;
        }
    }
    let ipf: f32 = st.intensity_pct;
    st.music_tension = ipf * 0.01;
    return st.spawn_budget;
}

struct TuneResult {
    ev_delta:       f32 = 0.0,
    lod_error_px:   f32 = 1.5,
    initial_loss:   i64 = 0,
    final_loss:     i64 = 0,
    iters_run:      i64 = 0,
}

// Autonomous multi-step coordinate search optimizing exposure EV & Nanite LOD error to hit visual + frame budgets!
fn auto_tune_exposure_and_lod(cur_luma_pct: i64, target_luma_pct: i64,
                              cur_frame_us: i64, budget_us: i64,
                              max_iters_in: i64, out_r: TuneResult&) -> bool {
    let iters = tuner_iter_bounded(max_iters_in);
    var ev_m: i64 = 0;      // milli-EV [-4000..4000]
    var lod_m: i64 = 1500;  // milli-px [500..4000]
    var step_ev: i64 = 800;
    var step_lod: i64 = 500;

    let l_init = abs(cur_luma_pct - target_luma_pct) * 20 + max(0, (cur_frame_us - budget_us) / 50);
    var best_loss = max(0, l_init);
    out_r.initial_loss = best_loss;

    for it in iters {
        var improved = false;
        // Probe exposure +/- step_ev
        for dir in 2 {
            let sgn = if dir == 0 { 1 } else { -1 };
            let cand_ev = clamp_ev_milli(ev_m + sgn * step_ev);
            let pred_luma = clamp(cur_luma_pct + (cand_ev / 50), 0, 100);
            let pred_us = max(1000, cur_frame_us - ((lod_m - 1500) * 3));
            let c_loss = max(0, abs(pred_luma - target_luma_pct) * 20 + max(0, (pred_us - budget_us) / 50));
            if loss_accept_monotone(c_loss, best_loss) {
                best_loss = c_loss;
                ev_m = cand_ev;
                improved = true;
            }
        }
        // Probe LOD error +/- step_lod
        for dir in 2 {
            let sgn = if dir == 0 { 1 } else { -1 };
            let cand_lod = clamp(lod_m + sgn * step_lod, 500, 4000);
            let pred_luma = clamp(cur_luma_pct + (ev_m / 50), 0, 100);
            let pred_us = max(1000, cur_frame_us - ((cand_lod - 1500) * 3));
            let c_loss = max(0, abs(pred_luma - target_luma_pct) * 20 + max(0, (pred_us - budget_us) / 50));
            if loss_accept_monotone(c_loss, best_loss) {
                best_loss = c_loss;
                lod_m = cand_lod;
                improved = true;
            }
        }
        out_r.iters_run = it + 1;
        if !improved {
            step_ev = max(25, step_ev / 2);
            step_lod = max(25, step_lod / 2);
            if step_ev <= 25 && step_lod <= 25 { break; }
        }
    }
    let evf: f32 = ev_m;
    let ldf: f32 = lod_m;
    out_r.ev_delta = evf * 0.001;
    out_r.lod_error_px = ldf * 0.001;
    out_r.final_loss = best_loss;
    return out_r.final_loss <= out_r.initial_loss;
}
