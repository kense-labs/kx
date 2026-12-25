// Pure-K, KRun-safe Audio Asset Parser (RIFF/WAV PCM16) & Voice-Stealing / Cooldown Scheduler.
namespace audio_bank;

import std;
import math;

let MAX_VOICES:   i64 = 128;
let MAX_WAV_SIZE: i64 = 16777216; // 16 MiB safety cap

// Bounds-checked voice slot selector with priority stealing (native K prover target).
fn valid_voice_slot(slot: i64, cap: i64) -> bool
    requires cap > 0 && cap <= 128
    ensures result == (slot >= 0 && slot < cap)
{
    return slot >= 0 && slot < cap;
}

// Overflow-safe bounds-checked WAV data chunk slice validator (native K prover target).
fn valid_wav_slice(data_off: i64, data_len: i64, file_len: i64) -> bool
    requires file_len >= 0 && file_len <= 16777216
    ensures result == (data_off >= 44 && data_off <= file_len && data_len >= 0 && data_len <= file_len - data_off)
{
    return data_off >= 44 && data_off <= file_len && data_len >= 0 && data_len <= file_len - data_off;
}

struct WavInfo {
    channels:     i32  = 1,
    sample_rate:  i32  = 48000,
    bits:         i32  = 16,
    data_offset:  i64  = 0,
    data_bytes:   i64  = 0,
    sample_count: i64  = 0,
    valid:        bool = false,
}

fn rd_u16_le(buf: const u8[:], off: i64) -> i32 {
    return buf[off] | ((buf[off + 1] as i32) << 8);
}

fn rd_u32_le(buf: const u8[:], off: i64) -> i64 {
    let b0 = buf[off] as i64;
    let b1 = (buf[off + 1] as i64) << 8;
    let b2 = (buf[off + 2] as i64) << 16;
    let b3 = (buf[off + 3] as i64) << 24;
    return b0 | b1 | b2 | b3;
}

// Parse standard uncompressed RIFF/WAVE PCM16 header safely with strict bounds checks.
fn parse_wav_header(buf: const u8[:]) -> WavInfo {
    var info = WavInfo { .. };
    if buf.len < 44 || buf.len > MAX_WAV_SIZE { return info; }
    if buf[0] != 'R' || buf[1] != 'I' || buf[2] != 'F' || buf[3] != 'F' { return info; }
    if buf[8] != 'W' || buf[9] != 'A' || buf[10] != 'V' || buf[11] != 'E' { return info; }
    var pos: i64 = 12;
    var has_fmt = false;
    var has_data = false;
    while pos + 8 <= buf.len {
        let c0 = buf[pos]; let c1 = buf[pos + 1]; let c2 = buf[pos + 2]; let c3 = buf[pos + 3];
        let csize = rd_u32_le(buf, pos + 4);
        let body = pos + 8;
        if csize < 0 || body + csize > buf.len { break; }
        if c0 == 'f' && c1 == 'm' && c2 == 't' && c3 == ' ' && csize >= 16 {
            let fmt_tag = rd_u16_le(buf, body);
            if fmt_tag != 1 { return info; } // PCM only
            info.channels = rd_u16_le(buf, body + 2);
            info.sample_rate = rd_u32_le(buf, body + 4) as i32;
            info.bits = rd_u16_le(buf, body + 14);
            has_fmt = info.channels >= 1 && info.channels <= 2 && info.bits == 16 && info.sample_rate >= 8000;
        } else if c0 == 'd' && c1 == 'a' && c2 == 't' && c3 == 'a' {
            if valid_wav_slice(body, csize, buf.len) {
                info.data_offset = body;
                info.data_bytes = csize;
                has_data = true;
            }
        }
        pos = body + csize + (csize & 1);
    }
    if has_fmt && has_data && info.channels > 0 {
        info.sample_count = info.data_bytes / (2 * (info.channels as i64));
        info.valid = info.sample_count > 0;
    }
    return info;
}

// Decode PCM16 mono/stereo WAV samples into normalized f32 mono buffer for spatial playback.
fn decode_wav_mono_f32(buf: const u8[:], info: const WavInfo&, out: f32[>..]&) -> bool {
    out.clear();
    if !info.valid || !valid_wav_slice(info.data_offset, info.data_bytes, buf.len) { return false; }
    let frame_bytes = 2 * (info.channels as i64);
    for i in info.sample_count {
        let off = info.data_offset + i * frame_bytes;
        var s0 = rd_u16_le(buf, off);
        if s0 >= 32768 { s0 -= 65536; }
        var v = (s0 as f32) / 32768.0;
        if info.channels == 2 {
            var s1 = rd_u16_le(buf, off + 2);
            if s1 >= 32768 { s1 -= 65536; }
            v = 0.5 * (v + s1 / 32768.0);
        }
        out.push(clamp(v, -1.0, 1.0));
    }
    return true;
}

// Priority voice-stealing + event-group cooldown gate for battlefield/crowd-scale soundscapes.
struct VoiceMeta {
    active:   bool = false,
    priority: f32  = 0.0, // loudness/distance-weighted importance
    age_sec:  f32  = 0.0,
    group_id: i32  = 0,
}

root struct VoiceScheduler {
    voices:       VoiceMeta[128] = [VoiceMeta { .. }; 128],
    group_last_t: f32[32]        = [-999.0; 32],
    sim_time:     f32            = 0.0,
    stolen_count: i64            = 0,
}

fn check_group_cooldown(vs: VoiceScheduler&, group_id: i32, min_interval_sec: f32) -> bool {
    if group_id < 0 || group_id >= 32 { return true; }
    if (vs.sim_time - vs.group_last_t[group_id]) < max(0.0, min_interval_sec) {
        return false;
    }
    vs.group_last_t[group_id] = vs.sim_time;
    return true;
}

// Pick a free voice slot, or steal the lowest-priority active voice if incoming priority beats it.
fn acquire_voice_slot(vs: VoiceScheduler&, priority: f32, group_id: i32, cap: i64 = MAX_VOICES) -> i64 {
    let lim = clamp(cap, 1, MAX_VOICES);
    for i in lim {
        if !vs.voices[i].active {
            vs.voices[i] = VoiceMeta { active: true, priority: priority, age_sec: 0.0, group_id: group_id };
            return i;
        }
    }
    var victim: i64 = -1;
    var lowest_p: f32 = priority;
    for i in lim {
        if vs.voices[i].priority < lowest_p {
            lowest_p = vs.voices[i].priority;
            victim = i;
        }
    }
    if valid_voice_slot(victim, lim) {
        vs.voices[victim] = VoiceMeta { active: true, priority: priority, age_sec: 0.0, group_id: group_id };
        vs.stolen_count += 1;
        return victim;
    }
    return -1;
}
