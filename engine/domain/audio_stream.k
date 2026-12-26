// Pure-K IMA-ADPCM 4:1 Streaming Audio Codec & Double-Buffered Ring Streamer (Wave 16 AB4).
namespace audio_stream;

import std;
import math;

const STREAM_RING_CAP: i64 = 512;

fn clamp_adpcm_step_idx(idx: i64) -> i64
    ensures result >= 0 && result <= 88
{
    if idx < 0 { return 0; }
    if idx > 88 { return 88; }
    return idx;
}

fn clamp_pcm16(v: i64) -> i64
    ensures result >= -32768 && result <= 32767
{
    if v < -32768 { return -32768; }
    if v > 32767 { return 32767; }
    return v;
}

fn valid_ring_idx(idx: i64) -> bool
    ensures result == (idx >= 0 && idx < STREAM_RING_CAP)
{
    return idx >= 0 && idx < STREAM_RING_CAP;
}

fn ring_count_bounded(cnt: i64) -> bool
    ensures result == (cnt >= 0 && cnt <= STREAM_RING_CAP)
{
    return cnt >= 0 && cnt <= STREAM_RING_CAP;
}

fn adpcm_nibble_bounded(nib: i64) -> i64
    ensures result >= 0 && result <= 15
{
    return nib & 15;
}

fn stream_read_never_overreads(avail: i64, want: i64) -> i64
    requires avail >= 0 && avail <= STREAM_RING_CAP && want >= 0
    ensures result >= 0 && result <= avail && result <= want
{
    if want > avail { return avail; }
    return want;
}

fn ima_step_table(idx: i64) -> i64 {
    let tbl: i64[89] = [
        7, 8, 9, 10, 11, 12, 13, 14, 16, 17, 19, 21, 23, 25, 28, 31,
        34, 37, 41, 45, 50, 55, 60, 66, 73, 80, 88, 97, 107, 118, 130, 143,
        157, 173, 190, 209, 230, 253, 279, 307, 337, 371, 408, 449, 494, 544, 598, 658,
        724, 796, 876, 963, 1060, 1166, 1282, 1411, 1552, 1707, 1878, 2066, 2272, 2499, 2749, 3024,
        3327, 3660, 4026, 4428, 4871, 5358, 5894, 6484, 7132, 7845, 8630, 9493, 10442, 11487, 12635, 13899,
        15289, 16818, 18500, 20350, 22385, 24623, 27086, 29794, 32767
    ];
    return tbl[clamp_adpcm_step_idx(idx)];
}

fn ima_idx_delta(nib: i64) -> i64 {
    let idx_t: i64[8] = [-1, -1, -1, -1, 2, 4, 6, 8];
    return idx_t[nib & 7];
}

struct AdpcmCodecState {
    predictor: i64 = 0,
    step_idx:  i64 = 0,
}

fn encode_sample(st: AdpcmCodecState&, pcm_s: i64) -> i64 {
    let step = ima_step_table(st.step_idx);
    var diff = pcm_s - st.predictor;
    var nib: i64 = 0;
    if diff < 0 { nib = 8; diff = -diff; }
    var vpdiff = step >> 3;
    if diff >= step { nib = nib | 4; diff -= step; vpdiff += step; }
    let s2 = step >> 1;
    if diff >= s2 { nib = nib | 2; diff -= s2; vpdiff += s2; }
    let s4 = step >> 2;
    if diff >= s4 { nib = nib | 1; vpdiff += s4; }
    if (nib & 8) != 0 { st.predictor = clamp_pcm16(st.predictor - vpdiff); }
    else { st.predictor = clamp_pcm16(st.predictor + vpdiff); }
    st.step_idx = clamp_adpcm_step_idx(st.step_idx + ima_idx_delta(nib));
    return adpcm_nibble_bounded(nib);
}

fn decode_sample(st: AdpcmCodecState&, nib_in: i64) -> i64 {
    let nib = adpcm_nibble_bounded(nib_in);
    let step = ima_step_table(st.step_idx);
    var vpdiff = step >> 3;
    if (nib & 4) != 0 { vpdiff += step; }
    if (nib & 2) != 0 { vpdiff += step >> 1; }
    if (nib & 1) != 0 { vpdiff += step >> 2; }
    if (nib & 8) != 0 { st.predictor = clamp_pcm16(st.predictor - vpdiff); }
    else { st.predictor = clamp_pcm16(st.predictor + vpdiff); }
    st.step_idx = clamp_adpcm_step_idx(st.step_idx + ima_idx_delta(nib));
    return st.predictor;
}

// 4:1 IMA-ADPCM block encoder: 2 f32 samples per byte!
fn adpcm_encode_block(st: AdpcmCodecState&, pcm_in: const f32[:], out_bytes: u8[>..]&) -> i64 {
    out_bytes.clear();
    var i: i64 = 0;
    while i < pcm_in.len {
        let s0 = clamp_pcm16(round(clamp(pcm_in[i], -1.0, 1.0) * 32767.0) as i64);
        let n0 = encode_sample(st, s0);
        var n1: i64 = 0;
        if i + 1 < pcm_in.len {
            let s1 = clamp_pcm16(round(clamp(pcm_in[i + 1], -1.0, 1.0) * 32767.0) as i64);
            n1 = encode_sample(st, s1);
        }
        out_bytes.push((n0 | (n1 << 4)) as u8);
        i += 2;
    }
    return out_bytes.len;
}

fn adpcm_decode_block(st: AdpcmCodecState&, enc: const u8[:], out_pcm: f32[:]) -> i64 {
    var written: i64 = 0;
    for bi in enc.len {
        let b: i64 = enc[bi];
        if written < out_pcm.len {
            let v0: f32 = decode_sample(st, b & 15);
            out_pcm[written] = v0 / 32768.0;
            written += 1;
        }
        if written < out_pcm.len {
            let v1: f32 = decode_sample(st, (b >> 4) & 15);
            out_pcm[written] = v1 / 32768.0;
            written += 1;
        }
    }
    return written;
}

struct AudioStreamRing {
    buf:       f32[512] = [0.0; 512],
    read_pos:  i64      = 0,
    write_pos: i64      = 0,
    count:     i64      = 0,
    underruns: i64      = 0,
}

fn ring_push_pcm(ring: AudioStreamRing&, src: const f32[:]) -> i64 {
    var pushed: i64 = 0;
    for i in src.len {
        if ring.count >= STREAM_RING_CAP { break; }
        if !valid_ring_idx(ring.write_pos) { break; }
        ring.buf[ring.write_pos] = src[i];
        ring.write_pos = (ring.write_pos + 1) % STREAM_RING_CAP;
        ring.count += 1;
        pushed += 1;
    }
    return pushed;
}

// Pull `out.len` samples from ring buffer; zero-fills gracefully on underrun with zero underflow!
fn ring_pull_pcm(ring: AudioStreamRing&, out: f32[:]) -> i64 {
    if !ring_count_bounded(ring.count) { return 0; }
    let take = stream_read_never_overreads(ring.count, out.len);
    for i in take {
        if !valid_ring_idx(ring.read_pos) { break; }
        out[i] = ring.buf[ring.read_pos];
        ring.read_pos = (ring.read_pos + 1) % STREAM_RING_CAP;
        ring.count -= 1;
    }
    if take < out.len {
        ring.underruns += 1;
        for i in take..out.len { out[i] = 0.0; }
    }
    return take;
}
