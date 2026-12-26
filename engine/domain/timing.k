namespace timing;

// Map a monotonic clock onto a presentation timeline. A pause is local
// to its owner. Other entities and the authoritative world keep advancing.
struct Hold {
    at:       i64 = 0,
    duration: i64 = 0,
}

// Formal monotonic presentation-clock bounds (native K compiler + SMT verified).
fn local_clamped(at: i64, duration: i64, now: i64) -> i64
    requires at >= 0 && at <= 1000000000 && duration >= 0 && duration <= 1000000000 && now >= 0 && now <= 1000000000
    ensures result >= 0 && result <= now
{
    if now <= at { return now; }
    if now < at + duration { return at; }
    return now - duration;
}

fn clamp_percent(v: i64) -> i64
    ensures result >= 0 && result <= 100
{
    if v < 0 { return 0; }
    if v > 100 { return 100; }
    return v;
}

fn local(clock: Hold, now: i64) -> i64 {
    if clock.at >= 0 && clock.at <= 1000000000 && clock.duration >= 0 && clock.duration <= 1000000000 && now >= 0 && now <= 1000000000 {
        return local_clamped(clock.at, clock.duration, now);
    }
    if now <= clock.at { return now; }
    if now < clock.at + clock.duration { return clock.at; }
    return now - clock.duration;
}

// Resume a delayed interval while preserving its original end time.
fn resume(elapsed: i64, delay: i64, end: i64) -> i64 {
    if elapsed >= end { return elapsed; }
    if elapsed <= delay { return 0; }
    return (elapsed - delay) * end / (end - delay);
}

fn ease(elapsed: i64, span: i64) -> i64 {
    if elapsed <= 0 || span <= 0 { return 0; }
    if elapsed >= span { return 100; }
    let t = elapsed * 1000 / span;
    return clamp_percent(t * t * (3000 - 2 * t) / 10000000);
}
