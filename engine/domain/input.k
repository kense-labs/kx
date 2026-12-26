namespace input;

// The host timestamps packets on arrival. An old packet can never replace a
// newer sample. Preserve taps shorter than a simulation tick.
struct Channel {
    seq:      i64 = -1,
    held:     i64 = 0,
    pressed:  i64 = 0,
    received: i64 = 0,
}

// Formal input bitmask & ring-buffer index contracts (native K compiler + SMT verified).
fn checked_mask(mask: i64) -> i64
    ensures result == -1 || (result >= 0 && result <= 65535)
{
    if mask < 0 || mask > 65535 { return -1; }
    return mask;
}

fn ring_slot(tick: i64, capacity: i64) -> i64
    requires tick >= 1 && capacity >= 1 && capacity <= 100000
    ensures result >= 0 && result < capacity
{
    return (tick - 1) % capacity;
}

fn submit(c: Channel&, sequence: i64, mask: i64, now_ms: i64) -> bool {
    if sequence <= c.seq || checked_mask(mask) < 0 || now_ms < c.received { return false; }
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
    else {
        let slot = if f.tick >= 1 && h.capacity <= 100000 { ring_slot(f.tick, h.capacity) } else { h.last % h.capacity };
        h.frames[slot] = f;
    }
    h.last = f.tick;
    return true;
}

fn lookup(h: const History&, tick: i64) -> Frame, bool {
    if tick <= 0 || tick > h.last || tick <= h.last - h.frames.len || h.capacity <= 0 {
        return Frame { tick: 0, left: 0, right: 0 }, false;
    }
    let slot = if h.capacity <= 100000 { ring_slot(tick, h.capacity) } else { (tick - 1) % h.capacity };
    return h.frames[slot], true;
}
