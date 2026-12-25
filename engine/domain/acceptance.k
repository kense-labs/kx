namespace acceptance;

// The confirming sample emits an edge and starts the next tick at zero.
nowrap fn debounce(pending: i64, n: i64, hit: bool, down: bool) -> i64, bool
    requires bounds: n >= 1 && n <= 24 && pending >= 0 && pending < n
    ensures range: result_0 >= 0 && result_0 < n
    ensures edge: result_1 == (hit != down && pending == n - 1)
    ensures clears: (result_0 == 0) == (pending == n - 1 || hit == down)
    ensures counts: result_0 == 0 || result_0 == pending + 1
{
    let next = if hit == down { 0 } else { pending + 1 };
    return if next == n { 0 } else { next }, next == n;
}

// Both edges must fit the tolerance. The absolute deadline still wins.
nowrap fn on_time(pressed: i64, released: i64, start: i64, stop: i64, slack: i64, deadline: i64) -> bool
    requires played: pressed >= 1 && released > pressed
    requires expected: start >= 1 && start < stop && stop <= deadline && deadline <= 1000000
    requires tolerance: slack >= 0 && slack <= deadline
    ensures valid: result == (released <= deadline &&
        pressed - start <= slack && start - pressed <= slack &&
        released - stop <= slack && stop - released <= slack)
{
    return released <= deadline && pressed >= start - slack && pressed <= start + slack &&
        released >= stop - slack && released <= stop + slack;
}

// Recompute after every tick. An extra press revokes a prior success.
nowrap fn complete(tick: i64, deadline: i64, matched: i64, total: i64, extra: i64, down: i64) -> bool
    requires score: tick >= 1 && deadline >= 1 && deadline <= 1000000 && total >= 1 && total <= 256
    requires counters: matched >= 0 && matched <= total && extra >= 0 && down >= 0 && down <= 32
    ensures invalid: !result == (tick < deadline || matched < total || extra > 0 || down > 0)
{
    return tick >= deadline && matched == total && extra == 0 && down == 0;
}

// Only the current checkpoint accrues time. Passing consumes it immediately.
nowrap fn dwell(held: i64, n: i64, hit: bool) -> i64
    requires bounds: n >= 1 && n <= 100000 && held >= 0 && held < n
    ensures range: result >= 0 && result <= n
    ensures pass: (result == n) == (hit && held == n - 1)
    ensures progress: hit && result == held + 1 || !hit && result == 0
{
    return if hit { held + 1 } else { 0 };
}

// A valid score exposes the current pose hold and latches its first success.
// A failed score clears both, even if the pose alone still qualifies.
nowrap fn completion(timed: bool, held: i64, needed: i64, previous: i64, tick: i64) -> i64, i64
    requires frame: tick >= 1 && (previous == -1 || (previous >= 1 && previous < tick))
    requires amount: held >= 0 && needed >= 1 && needed <= 100000
    ensures gate: (timed && result_0 == held) || (!timed && result_0 == 0)
    ensures cleared: (result_1 == -1) == (!timed || (previous < 0 && held < needed))
    ensures history: !timed || previous < 0 || result_1 == previous
    ensures first: (result_1 == tick) == (timed && previous < 0 && held >= needed)
{
    if !timed { return 0, -1; }
    if held >= needed && previous < 0 { return held, tick; }
    return held, previous;
}
