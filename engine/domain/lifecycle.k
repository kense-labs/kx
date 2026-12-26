// Pure-K deterministic resource lifecycle ledger (KRun-compatible).
// Tracks live, peak, and double-free invariants across GPU, physics, audio,
// UI, socket, and subprocess handles so KX games fail closed on any leak.
namespace lifecycle;

let KIND_GPU:     i64 = 0;
let KIND_PHYSICS: i64 = 1;
let KIND_AUDIO:   i64 = 2;
let KIND_UI:      i64 = 3;
let KIND_SOCKET:  i64 = 4;
let KIND_PROCESS: i64 = 5;
let KIND_COUNT:   i64 = 6;

struct Ledger {
    live:       i64[6] = [0; 6],
    peak:       i64[6] = [0; 6],
    acquired:   i64[6] = [0; 6],
    released:   i64[6] = [0; 6],
    underflows: i64    = 0,
}

fn reset(l: Ledger&) {
    for i in KIND_COUNT {
        l.live[i] = 0;
        l.peak[i] = 0;
        l.acquired[i] = 0;
        l.released[i] = 0;
    }
    l.underflows = 0;
}

// Formal resource kind & release-balance contracts (native K compiler + SMT verified).
fn checked_kind(kind: i64) -> i64
    ensures result == -1 || (result >= 0 && result < KIND_COUNT)
{
    if kind < 0 || kind >= KIND_COUNT { return -1; }
    return kind;
}

fn release_remaining(live: i64, count: i64) -> i64
    requires live >= 0 && count >= 1 && count <= live
    ensures result >= 0 && result == live - count
{
    return live - count;
}

fn acquire(l: Ledger&, kind: i64, count: i64 = 1) {
    let k = checked_kind(kind);
    if k < 0 || count <= 0 { return; }
    l.live[k] += count;
    l.acquired[k] += count;
    if l.live[k] > l.peak[k] { l.peak[k] = l.live[k]; }
}

fn release(l: Ledger&, kind: i64, count: i64 = 1) -> bool {
    let k = checked_kind(kind);
    if k < 0 || count <= 0 { return false; }
    if l.live[k] < count {
        l.underflows += 1;
        l.live[k] = 0;
        return false;
    }
    l.live[k] = release_remaining(l.live[k], count);
    l.released[k] += count;
    return true;
}

fn total_live(l: const Ledger&) -> i64 {
    var total: i64 = 0;
    for i in KIND_COUNT { total += l.live[i]; }
    return total;
}

fn is_clean(l: const Ledger&) -> bool {
    return total_live(l) == 0 && l.underflows == 0;
}
