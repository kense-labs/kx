namespace input;

// The host timestamps packets on arrival. An old packet can never replace a
// newer sample. Preserve taps shorter than a simulation tick.
struct Channel {
    seq:      i64 = -1,
    held:     i64 = 0,
    pressed:  i64 = 0,
    received: i64 = 0,
}

fn submit(c: Channel&, sequence: i64, mask: i64, now_ms: i64) -> bool {
    if sequence <= c.seq || mask < 0 || mask > 65535 || now_ms < c.received { return false; }
    c.pressed |= mask & ~c.held;
    c.held = mask;
    c.seq = sequence;
    c.received = now_ms;
    return true;
}

fn sample(c: Channel&, now_ms: i64, timeout_ms: i64) -> i64 {
    if now_ms - c.received >= timeout_ms {
        c.pressed = 0;
        c.held = 0;
    }
    let mask = c.held | c.pressed;
    c.pressed = 0;
    return mask;
}

struct Frame {
    tick:  i64,
    left:  i64,
    right: i64,
}

struct History {
    capacity: i64        = 1200,
    last:     i64        = 0,
    frames:   Frame[>..] = [],
}

fn record(h: History&, f: Frame) -> bool {
    if f.tick != h.last + 1 || h.capacity <= 0 { return false; }
    if h.frames.len < h.capacity { h.frames.push(f); }
    else { h.frames[h.last % h.capacity] = f; }
    h.last = f.tick;
    return true;
}

fn lookup(h: const History&, tick: i64) -> Frame, bool {
    if tick <= 0 || tick > h.last || tick <= h.last - h.frames.len {
        return Frame { tick: 0, left: 0, right: 0 }, false;
    }
    return h.frames[(tick - 1) % h.capacity], true;
}
