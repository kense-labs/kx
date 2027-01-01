// Pure-K UE5.5 SoundMix Sidechain Ducking & Concurrency Priority Voice Stealing Pool (KRun-safe).
// Enforces hard active voice limits with priority-based stealing and smooth attack/release
// sidechain bus ducking (e.g. dialogue ducking BGM/SFX automatically).
namespace audio_ducking;

import std;

let MAX_VOICES: i64 = 32;

// --- Formally Verified Contracts (Native K Built-In SMT Prover: 7 Obligations) ---

fn valid_voice_idx(idx: i64, cap: i64) -> bool
    requires cap >= 0 && cap <= MAX_VOICES
    ensures result == (idx >= 0 && idx < cap)
{
    return idx >= 0 && idx < cap;
}

fn voices_within_limit(active: i64, limit: i64) -> bool
    requires active >= 0 && limit >= 0 && limit <= MAX_VOICES
    ensures result == (active <= limit)
{
    return active <= limit;
}

fn clamp_priority(p: i64) -> i64
    ensures result >= 0 && result <= 100
{
    if p < 0 { return 0; }
    if p > 100 { return 100; }
    return p;
}

fn clamp_gain_milli(g: i64) -> i64
    ensures result >= 0 && result <= 1000
{
    if g < 0 { return 0; }
    if g > 1000 { return 1000; }
    return g;
}

fn can_steal_voice(new_prio: i64, old_prio: i64) -> bool
    requires new_prio >= 0 && new_prio <= 100 && old_prio >= 0 && old_prio <= 100
    ensures result == (new_prio > old_prio)
{
    return new_prio > old_prio;
}

fn duck_step_bounded(cur_g: i64, target_g: i64, step_g: i64) -> i64
    requires cur_g >= 0 && cur_g <= 1000 && target_g >= 0 && target_g <= 1000 && step_g >= 1 && step_g <= 1000
    ensures result >= 0 && result <= 1000
{
    if cur_g > target_g {
        let nxt = cur_g - step_g;
        return if nxt < target_g { target_g } else { nxt };
    }
    if cur_g < target_g {
        let nxt = cur_g + step_g;
        return if nxt > target_g { target_g } else { nxt };
    }
    return cur_g;
}

// Monotonic sidechain ducking attenuation floor in milli-gain [0..base_gain].
fn ducking_floor_milli(base_gain: i64, duck_milli: i64) -> i64
    requires base_gain >= 0 && base_gain <= 1000 && duck_milli >= 0 && duck_milli <= 1000
    ensures result >= 0 && result <= base_gain
{
    if duck_milli >= base_gain { return 0; }
    return base_gain - duck_milli;
}

// Scalar-only struct (ClassDB / MCP reflection-ready!).
struct VoiceSlot {
    sound_id:   i64  = 0,
    priority:   i64  = 50,
    dist_m:     f32  = 0.0,
    active:     bool = false,
    age_ticks:  i64  = 0,
    gain_milli: i64  = 1000,
}

struct DuckingMixer {
    voices:          VoiceSlot[32] = [VoiceSlot { .. }; 32],
    max_voices:      i64           = 8,
    active_voices:   i64           = 0,
    steals:          i64           = 0,
    rejected:        i64           = 0,
    bgm_gain_milli:  i64           = 1000,
    sfx_gain_milli:  i64           = 1000,
    duck_target_bgm: i64           = 350,
    duck_target_sfx: i64           = 650,
}

// Play a voice under hard concurrency budget; steals strictly lowest-priority voice only if new_prio > old_prio.
fn play_voice_with_steal(mx: DuckingMixer&, sound_id: i64, prio_in: i64, dist_m: f32) -> i64 {
    let lim = clamp(mx.max_voices, 1, MAX_VOICES);
    let prio = clamp_priority(prio_in);
    if mx.active_voices < lim {
        for i in lim {
            if !mx.voices[i].active {
                mx.voices[i] = VoiceSlot {
                    sound_id: sound_id, priority: prio, dist_m: max(0.0, dist_m),
                    active: true, age_ticks: 0, gain_milli: 1000,
                };
                mx.active_voices += 1;
                return i;
            }
        }
    }
    // Pool full: search for strictly lowest-priority active voice to steal
    var victim: i64 = -1;
    var low_p: i64 = 101;
    for i in lim {
        if mx.voices[i].active && mx.voices[i].priority < low_p {
            low_p = mx.voices[i].priority;
            victim = i;
        }
    }
    if victim >= 0 && can_steal_voice(prio, clamp_priority(low_p)) {
        mx.voices[victim] = VoiceSlot {
            sound_id: sound_id, priority: prio, dist_m: max(0.0, dist_m),
            active: true, age_ticks: 0, gain_milli: 1000,
        };
        mx.steals += 1;
        return victim;
    }
    mx.rejected += 1;
    return -1;
}

fn stop_voice(mx: DuckingMixer&, slot: i64) -> bool {
    let lim = clamp(mx.max_voices, 1, MAX_VOICES);
    if !valid_voice_idx(slot, lim) || !mx.voices[slot].active { return false; }
    mx.voices[slot].active = false;
    mx.active_voices = max(0, mx.active_voices - 1);
    return true;
}

// Step smooth Attack/Release sidechain ducking for BGM & SFX buses when dialogue is active!
fn step_sidechain_duck(mx: DuckingMixer&, dialogue_active: bool, attack_step: i64 = 150, release_step: i64 = 80) -> i64 {
    let atk = clamp(attack_step, 1, 1000);
    let rel = clamp(release_step, 1, 1000);
    let t_bgm = if dialogue_active { clamp_gain_milli(mx.duck_target_bgm) } else { 1000 };
    let t_sfx = if dialogue_active { clamp_gain_milli(mx.duck_target_sfx) } else { 1000 };
    let stp = if dialogue_active { atk } else { rel };
    mx.bgm_gain_milli = duck_step_bounded(clamp_gain_milli(mx.bgm_gain_milli), t_bgm, stp);
    mx.sfx_gain_milli = duck_step_bounded(clamp_gain_milli(mx.sfx_gain_milli), t_sfx, stp);
    let lim = clamp(mx.max_voices, 1, MAX_VOICES);
    for i in lim {
        if mx.voices[i].active { mx.voices[i].age_ticks += 1; }
    }
    return mx.bgm_gain_milli;
}
