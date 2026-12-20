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

fn acquire(l: Ledger&, kind: i64, count: i64 = 1) {
    if kind < 0 || kind >= KIND_COUNT || count <= 0 { return; }
    l.live[kind] += count;
    l.acquired[kind] += count;
    if l.live[kind] > l.peak[kind] { l.peak[kind] = l.live[kind]; }
}

fn release(l: Ledger&, kind: i64, count: i64 = 1) -> bool {
    if kind < 0 || kind >= KIND_COUNT || count <= 0 { return false; }
    if l.live[kind] < count {
        l.underflows += 1;
        l.live[kind] = 0;
        return false;
    }
    l.live[kind] -= count;
    l.released[kind] += count;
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
