namespace timing;

// Map a monotonic clock onto a presentation timeline. A pause is local
// to its owner. Other entities and the authoritative world keep advancing.
struct Hold {
    at:       i64 = 0,
    duration: i64 = 0,
}

fn local(clock: Hold, now: i64) -> i64 {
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
    if elapsed <= 0 { return 0; }
    if elapsed >= span { return 100; }
    let t = elapsed * 1000 / span;
    return t * t * (3000 - 2 * t) / 10000000;
}
