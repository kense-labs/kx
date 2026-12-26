// Procedural PCM synthesizer + Frostbite-style HDR Audio spatial playback on `gfx.audio`.
namespace audio_mix;

import std;
import vec;
import math;
import gfx.audio;
import engine.domain.audio_hdr;
import engine.domain.audio_bus;
import engine.domain.audio_bank;
import engine.domain.audio_dsp;
import engine.domain.audio_metasound;
import engine.domain.audio_stream;

let RATE: i64 = 48000;

let SFX_EXPLOSION: i64 = 0;
let SFX_RIFLE:     i64 = 1;
let SFX_SNAP:      i64 = 2;
let SFX_RUBBLE:    i64 = 3;
let SFX_C4_PLANT:  i64 = 4;
let SFX_AMBIENCE:  i64 = 5;
let SFX_RPG_FIRE:  i64 = 6;
let SFX_DROP:      i64 = 7;
let SFX_WIPER:     i64 = 8;
let SFX_COUNT:     i64 = 9;
let MAX_SLOTS:     i64 = 128;

struct ActiveVoice {
    voice:    audio::Voice      = audio::Voice { 0 },
    source:   audio_hdr::Source = audio_hdr::Source { .. },
    bus_idx:  i64               = audio_bus::BUS_SFX,
    priority: f32               = 0.0,
    pitch:    f32               = 1.0,
}

struct Mixer {
    sounds:            audio::Sound[9]           = [audio::Sound { 0 }; 9],
    slots:             ActiveVoice[128]          = [ActiveVoice { .. }; 128],
    hdr:               audio_hdr::Engine         = audio_hdr::Engine { .. },
    bus_rack:          audio_bus::Rack           = audio_bus::Rack { .. },
    reverb_zones:      audio_bus::ReverbZone[8]  = [audio_bus::ReverbZone { .. }; 8],
    reverb_zone_count: i64                       = 0,
    active_reverb_wet: f32                       = 0.0,
    active_lp_hz:      f32                       = 18000.0,
    amb_slot:          i64                       = -1,
    stolen_voices:     i64                       = 0,
    opened:            bool                      = false,
    muted:             bool                      = false,
    rng_state:         u64                       = 987654321,
    drops_played:      i64                       = 0,
    wipes_played:      i64                       = 0,
}

fn add_reverb_zone(m: Mixer&, center: float3, radius: f32, reverb_wet: f32 = 0.45, lp_cutoff_hz: f32 = 4200.0) -> i64 {
    if m.reverb_zone_count >= 8 { return -1; }
    let idx = m.reverb_zone_count;
    m.reverb_zones[idx] = audio_bus::ReverbZone {
        active: true, center: center, radius: max(0.5, radius),
        reverb_wet: clamp(reverb_wet, 0.0, 1.0), lp_cutoff_hz: clamp(lp_cutoff_hz, 300.0, 18000.0),
    };
    m.reverb_zone_count += 1;
    return idx;
}

// Process an offline or procedural PCM clip through wall-occlusion RBJ Biquad LPF,
// Schroeder/Freeverb room preset, and brickwall bus compressor/limiter.
fn process_pcm_fx(pcm: f32[:], occlusion_db: f32, reverb_preset: i32) {
    if occlusion_db > 0.25 {
        var lp = audio_dsp::biquad_lowpass(audio_dsp::occlusion_to_cutoff_hz(occlusion_db), 0.707, RATE);
        audio_dsp::biquad_process_buffer(lp, pcm);
    }
    if audio_dsp::valid_reverb_preset(reverb_preset) && reverb_preset != audio_dsp::REVERB_OUTDOOR {
        var rv = audio_dsp::make_reverb_preset(reverb_preset);
        audio_dsp::reverb_process_buffer(rv, pcm);
    }
    var comp = audio_dsp::Compressor { .. };
    audio_dsp::compressor_process_buffer(comp, pcm);
}

fn white_noise(m: Mixer&) -> f32 {
    var x = m.rng_state;
    x ^= x >> 12;
    x ^= x << 25;
    x ^= x >> 27;
    m.rng_state = x;
    let u = ((x * 2685821657736338717) >> 40) as f32 / 16777215.0;
    return u * 2.0 - 1.0;
}

fn synth_explosion(m: Mixer&) -> audio::Sound {
    let n = RATE * 14 / 10; // 1.4s punchy sub-bass + crack + rolling rumble
    var buf: f32[>..] = [];
    buf.resize(n, 0.0);
    var lp: f32 = 0.0;
    var sub_phase: f32 = 0.0;
    for i in n {
        let t = i as f32 / RATE;
        let freq = 115.0 * exp(-t * 4.5) + 28.0;
        sub_phase += 6.2831853 * freq / RATE;
        let sub = sin(sub_phase) * exp(-t * 2.8) * 0.85;
        let crack = white_noise(m) * exp(-t * 24.0) * 0.9;
        let n_raw = white_noise(m);
        lp = lp + (n_raw - lp) * (0.04 + 0.14 * exp(-t * 3.5));
        let rumble = lp * exp(-t * 1.9) * 1.65;
        buf[i] = clamp((sub + crack + rumble) * 0.72, -1.0, 1.0);
    }
    // Early concrete/canyon reflections + damped low-pass valley echo tail for Frostbite punch
    let n_ref1 = RATE * 7 / 100;  // 70 ms early slapback
    let n_ref2 = RATE * 17 / 100; // 170 ms valley tail reflection
    var tail_lp: f32 = 0.0;
    for i in n {
        var s = buf[i];
        if i >= n_ref1 { s += buf[i - n_ref1] * 0.22; }
        if i >= n_ref2 {
            tail_lp = tail_lp + (buf[i - n_ref2] - tail_lp) * 0.14;
            s += tail_lp * 0.28;
        }
        buf[i] = clamp(s, -1.0, 1.0);
    }
    audio_bus::apply_reverb(buf[..], RATE, 0.58, 0.22);
    audio_bus::soft_limit(buf[..], 0.94);
    return audio::create_sound(buf, RATE, 1);
}

fn synth_rifle(m: Mixer&) -> audio::Sound {
    let n = RATE * 22 / 100; // 0.22s sharp supersonic crack + body thump
    var buf: f32[>..] = [];
    buf.resize(n, 0.0);
    var lp: f32 = 0.0;
    for i in n {
        let t = i as f32 / RATE;
        let snap = white_noise(m) * exp(-t * 58.0);
        let thump = sin(6.2831853 * (180.0 - 90.0 * t) * t) * exp(-t * 26.0) * 0.55;
        lp = lp + (white_noise(m) - lp) * 0.22;
        let tail = lp * exp(-t * 14.0) * 0.45;
        buf[i] = clamp((snap * 0.85 + thump + tail) * 0.85, -1.0, 1.0);
    }
    return audio::create_sound(buf, RATE, 1);
}

fn synth_snap(m: Mixer&) -> audio::Sound {
    let n = RATE * 26 / 100; // concrete / rebar fracture crack
    var buf: f32[>..] = [];
    buf.resize(n, 0.0);
    var lp: f32 = 0.0;
    for i in n {
        let t = i as f32 / RATE;
        let n0 = white_noise(m);
        lp = lp + (n0 - lp) * 0.35;
        let burst = (n0 - lp * 0.5) * exp(-t * 32.0);
        let ring = sin(6.2831853 * 420.0 * t) * exp(-t * 38.0) * 0.3;
        buf[i] = clamp((burst * 0.9 + ring) * 0.8, -1.0, 1.0);
    }
    return audio::create_sound(buf, RATE, 1);
}

fn synth_rubble(m: Mixer&) -> audio::Sound {
    let n = RATE * 18 / 100;
    var buf: f32[>..] = [];
    buf.resize(n, 0.0);
    var lp: f32 = 0.0;
    for i in n {
        let t = i as f32 / RATE;
        lp = lp + (white_noise(m) - lp) * 0.16;
        let thud = sin(6.2831853 * (135.0 * exp(-t * 9.0)) * t) * exp(-t * 22.0) * 0.55;
        buf[i] = clamp((lp * exp(-t * 18.0) * 1.4 + thud) * 0.75, -1.0, 1.0);
    }
    return audio::create_sound(buf, RATE, 1);
}

fn synth_c4_plant(m: Mixer&) -> audio::Sound {
    let n = RATE * 16 / 100;
    var buf: f32[>..] = [];
    buf.resize(n, 0.0);
    for i in n {
        let t = i as f32 / RATE;
        let beep = sin(6.2831853 * 1680.0 * t) * exp(-t * 18.0) * 0.45;
        let click = white_noise(m) * exp(-t * 90.0) * 0.5;
        buf[i] = clamp(beep + click, -1.0, 1.0);
    }
    return audio::create_sound(buf, RATE, 1);
}

fn synth_ambience(m: Mixer&) -> audio::Sound {
    let n = RATE * 2; // 2.0s soft wind loop to make HDR ducking audible
    var buf: f32[>..] = [];
    buf.resize(n, 0.0);
    var lp: f32 = 0.0;
    for i in n {
        let t = i as f32 / RATE;
        lp = lp + (white_noise(m) - lp) * 0.018;
        let swell = 0.7 + 0.3 * sin(6.2831853 * 0.5 * t);
        buf[i] = clamp(lp * swell * 1.8, -0.45, 0.45);
    }
    return audio::create_sound(buf, RATE, 1);
}

fn synth_rpg_fire(m: Mixer&) -> audio::Sound {
    let n = RATE * 52 / 100; // 0.52s RPG tube ignition thump + supersonic rocket motor whoosh
    var buf: f32[>..] = [];
    buf.resize(n, 0.0);
    var lp: f32 = 0.0;
    var bp: f32 = 0.0;
    for i in n {
        let t = i as f32 / RATE;
        let pop = sin(6.2831853 * (140.0 * exp(-t * 14.0) + 42.0) * t) * exp(-t * 16.0) * 0.85;
        let n_raw = white_noise(m);
        lp = lp + (n_raw - lp) * (0.28 * exp(-t * 3.0) + 0.06);
        bp = bp + (lp - bp) * 0.14;
        let whoosh = (lp - bp * 0.5) * smoothstep_env(t, 0.015, 0.08) * exp(-t * 4.2) * 1.35;
        buf[i] = clamp((pop + whoosh) * 0.82, -1.0, 1.0);
    }
    return audio::create_sound(buf, RATE, 1);
}

fn smoothstep_env(t: f32, e0: f32, e1: f32) -> f32 {
    let x = clamp((t - e0) / max(0.001, e1 - e0), 0.0, 1.0);
    return x * x * (3.0 - 2.0 * x);
}

fn synth_glass(m: Mixer&, wiper: bool) -> audio::Sound {
    let n = if wiper { RATE / 7 } else { RATE / 20 };
    var buf: f32[>..] = [];
    buf.resize(n, 0.0);
    var lp: f32 = 0.0;
    for i in n {
        let t = i as f32 / RATE;
        let noise = white_noise(m);
        lp += (noise - lp) * 0.13;
        if wiper {
            let rubber = sin(6.2831853 * t * (320.0 - 570.0 * t));
            buf[i] = (lp * 0.28 + rubber * 0.045) * sin(3.14159265 * t * RATE / n);
        } else {
            // Initial impact followed by a short, higher-frequency glass ring.
            let ring = sin(6.2831853 * 1950.0 * t) + 0.45 * sin(6.2831853 * 3170.0 * t);
            buf[i] = (noise - lp) * 0.22 * exp(-t * 430.0) + ring * 0.07 * exp(-t * 125.0);
        }
    }
    return audio::create_sound(buf, RATE, 1);
}

fn init(m: Mixer&, offline: bool = false) -> bool {
    if m.opened { return true; }
    let ok = if offline { audio::open_offline(RATE) } else { audio::open(RATE) };
    if !ok { return false; }
    m.opened = true;
    m.rng_state = 987654321;
    m.drops_played = 0;
    m.wipes_played = 0;
    audio_hdr::reset(m.hdr);
    audio_bus::init_defaults(m.bus_rack);
    m.sounds[SFX_EXPLOSION] = synth_explosion(m);
    m.sounds[SFX_RIFLE]     = synth_rifle(m);
    m.sounds[SFX_SNAP]      = synth_snap(m);
    m.sounds[SFX_RUBBLE]    = synth_rubble(m);
    m.sounds[SFX_C4_PLANT]  = synth_c4_plant(m);
    m.sounds[SFX_AMBIENCE]  = synth_ambience(m);
    m.sounds[SFX_RPG_FIRE]  = synth_rpg_fire(m);
    m.sounds[SFX_DROP]      = synth_glass(m, false);
    m.sounds[SFX_WIPER]     = synth_glass(m, true);

    for sound in m.sounds {
        if sound.id == 0 { close(m); return false; }
    }

    // Start low-level battlefield wind bed (56 dB) routed to Ambience bus to demonstrate HDR ducking & bus routing.
    let v = audio::play(m.sounds[SFX_AMBIENCE], if m.muted { 0.0 } else { 0.15 }, 0.0, 1.0, true);
    if v.id == 0 { close(m); return false; }
    m.slots[0] = ActiveVoice {
        voice: v,
        source: audio_hdr::Source { loudness_db: 56.0, ref_dist: 1.0, spatial: false, active: true, .. },
        bus_idx: audio_bus::BUS_AMB,
        ..
    };
    m.amb_slot = 0;
    return true;
}

fn close(m: Mixer&) {
    if !m.opened { return; }
    audio::stop_all();
    for i in SFX_COUNT {
        if m.sounds[i].id != 0 {
            let _ = audio::release_sound(m.sounds[i]);
            m.sounds[i] = audio::Sound { 0 };
        }
    }
    audio::close();
    m.opened = false;
    m.amb_slot = -1;
    // Zones belong to a scene. A reopened device must not inherit the
    // previous room or run out of zone slots after repeated scene loads.
    m.reverb_zone_count = 0;
    m.active_reverb_wet = 0.0;
    m.active_lp_hz = 18000.0;
    for i in MAX_SLOTS { m.slots[i] = ActiveVoice { .. }; }
}

fn live_handles(m: const Mixer&) -> i64 {
    var n: i64 = if m.opened { 1 } else { 0 };
    for i in SFX_COUNT {
        if m.sounds[i].id != 0 { n += 1; }
    }
    return n;
}

fn trigger(m: Mixer&, kind: i64, pos: float3, loudness_db: f32, ref_dist: f32,
           pitch: f32 = 1.0, spatial: bool = true, occlusion_db: f32 = 0.0) {
    if !m.opened || kind < 0 || kind >= SFX_COUNT { return; }
    let prio = loudness_db - occlusion_db;
    var free_idx: i64 = -1;
    for i in 1..MAX_SLOTS {
        if !m.slots[i].source.active || !audio::playing(m.slots[i].voice) {
            free_idx = i;
            break;
        }
    }
    // Priority voice stealing when all 128 voice slots are saturated
    if free_idx < 0 {
        var lowest_p: f32 = prio;
        for i in 1..MAX_SLOTS {
            if m.slots[i].priority < lowest_p {
                lowest_p = m.slots[i].priority;
                free_idx = i;
            }
        }
        if free_idx < 0 { return; }
        audio::stop(m.slots[free_idx].voice);
        m.stolen_voices += 1;
    }
    let bus_id: i64 = if kind == SFX_AMBIENCE { audio_bus::BUS_AMB }
                      else if kind == SFX_C4_PLANT { audio_bus::BUS_UI }
                      else { audio_bus::BUS_SFX };
    let bg = audio_bus::effective_gain(m.bus_rack, bus_id);
    let v = audio::play(m.sounds[kind], if m.muted { 0.0 } else { clamp(0.6 * bg, 0.0, 1.0) }, 0.0, clamp(pitch, 0.4, 2.2), false);
    if v.id == 0 { return; }
    if occlusion_db > 0.25 {
        let _ = audio::set_voice_filter(v, audio_dsp::occlusion_to_cutoff_hz(occlusion_db));
    }
    if kind == SFX_DROP { m.drops_played += 1; }
    if kind == SFX_WIPER { m.wipes_played += 1; }
    m.slots[free_idx] = ActiveVoice {
        voice: v,
        source: audio_hdr::Source {
            pos: pos, loudness_db: loudness_db, ref_dist: ref_dist,
            occlusion_db: occlusion_db, spatial: spatial, active: true,
        },
        bus_idx: bus_id,
        priority: prio,
        pitch: clamp(pitch, 0.4, 2.2),
    };
}

fn set_source_occlusion(m: Mixer&, slot: i64, occlusion_db: f32) {
    if !m.opened || slot < 0 || slot >= MAX_SLOTS || !m.slots[slot].source.active { return; }
    let occ = clamp(occlusion_db, 0.0, 36.0);
    m.slots[slot].source.occlusion_db = occ;
    let hz: f32 = if occ > 0.25 { audio_dsp::occlusion_to_cutoff_hz(occ) } else { 0.0 };
    let _ = audio::set_voice_filter(m.slots[slot].voice, hz);
}

// Play a parameterized MetaSound patch directly onto k-gfx v1.0's real-time 8-bus HRTF/Biquad/Freeverb mixer!
fn play_metasound(m: Mixer&, bank: audio_metasound::Bank&, patch_id: i64,
                  src_pos: float3, listener_pos: float3,
                  listener_fwd: float3, listener_right: float3, listener_up: float3,
                  mod_val: f32 = 0.0, occlusion_db: f32 = 0.0) -> audio::Voice {
    if !m.opened { return audio::Voice { 0 }; }
    let cmd = audio_metasound::eval_patch(bank, patch_id, src_pos, listener_pos,
                                          listener_fwd, listener_right, listener_up, mod_val, occlusion_db);
    if !cmd.valid || cmd.sfx_kind < 0 || cmd.sfx_kind >= SFX_COUNT { return audio::Voice { 0 }; }
    let v = audio::play(m.sounds[cmd.sfx_kind], if m.muted { 0.0 } else { cmd.gain }, 0.0, cmd.pitch, false);
    if v.id == 0 { return v; }
    let _ = audio::set_voice_bus(v, cmd.bus_id, cmd.reverb_send);
    if cmd.cutoff_hz > 0.0 {
        let _ = audio::set_voice_filter(v, cmd.cutoff_hz);
    }
    if cmd.hrtf_enabled {
        let _ = audio::set_voice_hrtf(v, cmd.azimuth_rad, cmd.elevation_rad, cmd.distance_m);
    }
    return v;
}

// Continuous per-frame MetaSound modulation: dynamically updates live voice pitch, gain, wall-occlusion LPF,
// 8-bus reverb send, and real-time binaural ITD/ILD HRTF azimuth/elevation/distance!
fn modulate_metasound_voice(m: const Mixer&, bank: audio_metasound::Bank&, v: audio::Voice, patch_id: i64,
                            src_pos: float3, listener_pos: float3,
                            listener_fwd: float3, listener_right: float3, listener_up: float3,
                            mod_val: f32, occlusion_db: f32) -> bool {
    if !m.opened || v.id == 0 || !audio::playing(v) { return false; }
    let cmd = audio_metasound::eval_patch(bank, patch_id, src_pos, listener_pos,
                                          listener_fwd, listener_right, listener_up, mod_val, occlusion_db);
    if !cmd.valid { return false; }
    let _ = audio::set_voice(v, if m.muted { 0.0 } else { cmd.gain }, 0.0, cmd.pitch);
    let _ = audio::set_voice_bus(v, cmd.bus_id, cmd.reverb_send);
    let _ = audio::set_voice_filter(v, cmd.cutoff_hz);
    if cmd.hrtf_enabled {
        let _ = audio::set_voice_hrtf(v, cmd.azimuth_rad, cmd.elevation_rad, cmd.distance_m);
    }
    return true;
}

fn update(m: Mixer&, dt: f32, listener_pos: float3, listener_right: float3) {
    if !m.opened { return; }
    var srcs: audio_hdr::Source[128] = [audio_hdr::Source { .. }; 128];
    var res:  audio_hdr::MixResult[128] = [audio_hdr::MixResult { .. }; 128];
    for i in MAX_SLOTS {
        if m.slots[i].source.active && !audio::playing(m.slots[i].voice) {
            m.slots[i].source.active = false;
        }
        srcs[i] = m.slots[i].source;
    }
    audio_hdr::mix(m.hdr, dt, listener_pos, listener_right, srcs[..], res[..]);
    let zwet, zlp = audio_bus::eval_reverb_zone(m.reverb_zones[..], m.reverb_zone_count, listener_pos);
    m.active_reverb_wet = zwet;
    m.active_lp_hz = zlp;
    audio_bus::set_bus_dsp(m.bus_rack, audio_bus::BUS_SFX, zwet, zlp, 0.95);
    var bus_pk: f32[16] = [0.0; 16];
    for i in MAX_SLOTS {
        if !m.slots[i].source.active { continue; }
        let bidx = m.slots[i].bus_idx;
        let bg = audio_bus::effective_gain(m.bus_rack, bidx);
        let zone_atten = 1.0 - zwet * 0.12;
        let vol = if m.muted { 0.0 } else { clamp(res[i].gain * 0.85 * bg * zone_atten, 0.0, 1.0) };
        let _ = audio::set_voice(m.slots[i].voice, vol, res[i].pan, m.slots[i].pitch);
        // Real-time per-voice stereo LPF in k-gfx audio callback (wall occlusion + indoor zone damping)
        var eff_lp: f32 = if m.slots[i].source.occlusion_db > 0.25 {
            audio_dsp::occlusion_to_cutoff_hz(m.slots[i].source.occlusion_db)
        } else { 0.0 };
        if zlp < 17500.0 && (eff_lp == 0.0 || zlp < eff_lp) {
            eff_lp = zlp;
        }
        let _ = audio::set_voice_filter(m.slots[i].voice, eff_lp);
        if bidx >= 0 && bidx < 16 && vol > bus_pk[bidx] { bus_pk[bidx] = vol; }
        if vol > bus_pk[audio_bus::BUS_MASTER] { bus_pk[audio_bus::BUS_MASTER] = vol; }
    }
    for b in m.bus_rack.count {
        let pk_db = audio_bus::linear_to_db(bus_pk[b]);
        m.bus_rack.buses[b].peak_db = m.bus_rack.buses[b].peak_db * 0.82 + pk_db * 0.18;
        m.bus_rack.buses[b].rms_db  = m.bus_rack.buses[b].rms_db * 0.88 + (pk_db - 3.0) * 0.12;
    }
}

// Streaming IMA-ADPCM 4:1 audio chunk feeder backed by `audio_stream::AudioStreamRing`.
// Decodes bounded compressed chunks on demand per frame without decoding multi-minute tracks into RAM.
root struct AdpcmStreamChannel {
    codec:       audio_stream::AdpcmCodecState = audio_stream::AdpcmCodecState { .. },
    ring:        audio_stream::AudioStreamRing = audio_stream::AudioStreamRing { .. },
    adpcm_data:  u8[>..]                       = [],
    byte_cursor: i64                           = 0,
    looping:     bool                          = true,
    active:      bool                          = false,
    gain:        f32                           = 1.0,
    chunks_fed:  i64                           = 0,
}

fn stream_load_adpcm(ch: AdpcmStreamChannel&, enc: const u8[:], looping: bool = true, gain: f32 = 1.0) -> bool {
    ch.codec = audio_stream::AdpcmCodecState { .. };
    ch.ring = audio_stream::AudioStreamRing { .. };
    ch.adpcm_data.clear();
    if enc.len <= 0 { ch.active = false; return false; }
    ch.adpcm_data.append(enc);
    ch.byte_cursor = 0;
    ch.looping = looping;
    ch.gain = clamp(gain, 0.0, 2.0);
    ch.chunks_fed = 0;
    ch.active = true;
    return true;
}

// Pump up to `max_bytes` of IMA-ADPCM into the streaming ring buffer (2 PCM samples per byte) and pull `out_pcm`.
fn stream_pump_and_pull(ch: AdpcmStreamChannel&, out_pcm: f32[:], max_bytes: i64 = 128) -> i64 {
    if !ch.active || ch.adpcm_data.len <= 0 {
        for i in out_pcm.len { out_pcm[i] = 0.0; }
        return 0;
    }
    let free_slots = audio_stream::STREAM_RING_CAP - ch.ring.count;
    let feed_bytes = min(max_bytes, free_slots / 2);
    if feed_bytes > 0 {
        var tmp: f32[256] = [0.0; 256];
        var rem = feed_bytes;
        while rem > 0 && ch.active {
            if ch.byte_cursor >= ch.adpcm_data.len {
                if ch.looping {
                    ch.byte_cursor = 0;
                    ch.codec = audio_stream::AdpcmCodecState { .. };
                } else {
                    ch.active = false;
                    break;
                }
            }
            let take_b = min(rem, min(128, ch.adpcm_data.len - ch.byte_cursor));
            let dec_n = audio_stream::adpcm_decode_block(
                ch.codec, ch.adpcm_data[ch.byte_cursor..(ch.byte_cursor + take_b)], tmp[..(take_b * 2)]);
            for i in dec_n { tmp[i] *= ch.gain; }
            let _ = audio_stream::ring_push_pcm(ch.ring, tmp[..dec_n]);
            ch.byte_cursor += take_b;
            ch.chunks_fed += 1;
            rem -= take_b;
        }
    }
    return audio_stream::ring_pull_pcm(ch.ring, out_pcm);
}
