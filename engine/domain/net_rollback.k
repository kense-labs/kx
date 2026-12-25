// Pure-K, KRun-safe GGPO-Style Deterministic Rollback Netcode Engine.
// Supports speculative input prediction, misprediction detection, bounded rollback windows,
// RTT/Jitter EMA estimation, and frame-advantage pacing.
namespace net_rollback;

import std;
import math;

let MAX_ROLLBACK_FRAMES: i64 = 16;
let RING_SIZE:           i64 = 32;

// Formal power-of-two ring slot mapper (native K formal verification target).
fn ring_slot(frame: i64) -> i64
    requires frame >= 0
    ensures result >= 0 && result < 32
{
    return frame % 32;
}

// Formal rollback window bounds guard (native K formal verification target).
fn within_rollback_window(target_frame: i64, current_frame: i64) -> bool
    requires current_frame >= 0 && current_frame <= 1000000000
    ensures result == (target_frame >= 0 && target_frame <= current_frame && current_frame - target_frame <= 16)
{
    return target_frame >= 0 && target_frame <= current_frame && current_frame - target_frame <= 16;
}

struct FrameSlot {
    frame:            i64  = -1,
    local_input:      u64  = 0,
    remote_predicted: u64  = 0,
    remote_actual:    u64  = 0,
    remote_confirmed: bool = false,
    state_hash:       u64  = 0,
}

struct Session {
    ring:               FrameSlot[32] = [FrameSlot { .. }; 32],
    current_frame:      i64           = 0,
    confirmed_frame:    i64           = -1,
    last_remote_input:  u64           = 0,
    rollback_count:     i64           = 0,
    resim_frames_total: i64           = 0,
    max_rollback_depth: i64           = 0,
    rtt_ms_ema:         f32           = 40.0,
    jitter_ms_ema:      f32           = 4.0,
    last_rtt_ms:        f32           = 40.0,
    local_advantage:    f32           = 0.0,
}

fn reset(s: Session&) {
    for i in RING_SIZE { s.ring[i] = FrameSlot { .. }; }
    s.current_frame = 0;
    s.confirmed_frame = -1;
    s.last_remote_input = 0;
    s.rollback_count = 0;
    s.resim_frames_total = 0;
    s.max_rollback_depth = 0;
}

// Record local input & speculative prediction for `current_frame`, returning predicted remote input.
fn begin_frame(s: Session&, local_input: u64) -> u64 {
    let f = s.current_frame;
    let slot = ring_slot(f);
    var pred = s.last_remote_input;
    var already_conf = false;
    var actual: u64 = 0;
    if s.ring[slot].frame == f && s.ring[slot].remote_confirmed {
        pred = s.ring[slot].remote_actual;
        actual = s.ring[slot].remote_actual;
        already_conf = true;
    }
    s.ring[slot] = FrameSlot {
        frame: f,
        local_input: local_input,
        remote_predicted: pred,
        remote_actual: actual,
        remote_confirmed: already_conf,
        state_hash: 0,
    };
    return pred;
}

fn commit_frame_hash(s: Session&, frame: i64, state_hash: u64) {
    if frame < 0 { return; }
    let slot = ring_slot(frame);
    if s.ring[slot].frame == frame {
        s.ring[slot].state_hash = state_hash;
    }
    if frame >= s.current_frame {
        s.current_frame = frame + 1;
    }
    // Advance confirmed_frame monotonically through all contiguous confirmed frames
    while s.confirmed_frame + 1 < s.current_frame {
        let nf = s.confirmed_frame + 1;
        let ns = ring_slot(nf);
        if s.ring[ns].frame == nf && s.ring[ns].remote_confirmed {
            s.confirmed_frame = nf;
        } else {
            break;
        }
    }
}

// Deliver an authoritative remote input packet; returns (needs_rollback, rollback_from_frame).
fn receive_remote_input(s: Session&, frame: i64, actual_input: u64) -> bool, i64 {
    if frame < 0 { return false, -1; }
    s.last_remote_input = actual_input;

    // Future input arrived early: pre-populate ring slot
    if frame >= s.current_frame {
        if frame - s.current_frame < RING_SIZE {
            let slot = ring_slot(frame);
            s.ring[slot].frame = frame;
            s.ring[slot].remote_actual = actual_input;
            s.ring[slot].remote_predicted = actual_input;
            s.ring[slot].remote_confirmed = true;
        }
        return false, -1;
    }

    if !within_rollback_window(frame, s.current_frame) { return false, -1; }
    let slot = ring_slot(frame);
    if s.ring[slot].frame != frame { return false, -1; }
    let mispredicted = !s.ring[slot].remote_confirmed && (s.ring[slot].remote_predicted != actual_input);
    s.ring[slot].remote_actual = actual_input;
    s.ring[slot].remote_confirmed = true;

    if mispredicted {
        let depth = s.current_frame - frame;
        s.rollback_count += 1;
        s.resim_frames_total += depth;
        if depth > s.max_rollback_depth { s.max_rollback_depth = depth; }
        // Update predictions for subsequent unconfirmed frames with the newly arrived input
        for f in (frame + 1)..s.current_frame {
            let fs = ring_slot(f);
            if s.ring[fs].frame == f && !s.ring[fs].remote_confirmed {
                s.ring[fs].remote_predicted = actual_input;
            }
        }
        return true, frame;
    }

    // No misprediction: advance confirmed_frame monotonically
    while s.confirmed_frame + 1 < s.current_frame {
        let nf = s.confirmed_frame + 1;
        let ns = ring_slot(nf);
        if s.ring[ns].frame == nf && s.ring[ns].remote_confirmed {
            s.confirmed_frame = nf;
        } else {
            break;
        }
    }
    return false, -1;
}

// Update EWMA RTT & jitter metrics (RFC 3550-style) and compute frame-advantage pacing stall.
fn update_network_metrics(s: Session&, sample_rtt_ms: f32, remote_frame: i64) -> i64 {
    let rtt = clamp(sample_rtt_ms, 0.0, 2000.0);
    let diff = abs(rtt - s.last_rtt_ms);
    s.rtt_ms_ema = s.rtt_ms_ema * 0.875 + rtt * 0.125;
    s.jitter_ms_ema = s.jitter_ms_ema * 0.9375 + diff * 0.0625;
    s.last_rtt_ms = rtt;
    let adv = (s.current_frame - remote_frame) as f32;
    s.local_advantage = s.local_advantage * 0.8 + adv * 0.2;
    if s.local_advantage > 2.5 { return 1; }
    return 0;
}
