// Pure-K authoritative multiplayer destruction event-log, wire codec, and FNV-1a
// deterministic state digest (KRun-compatible & CBMC-verified).
namespace net_sync;

import std;

let EVT_RIFLE:       i64 = 1;
let EVT_DETONATE:    i64 = 2;
let EVT_C4_PLANT:    i64 = 3;
let EVT_C4_DETONATE: i64 = 4;
let EVT_CRATER:      i64 = 5;
let EVT_RESET:       i64 = 6;

let MAX_COORD_MM: i64 = 1000000; // +-1000m in millimeters
let MAX_EVENTS:   i64 = 512;

struct Event {
    seq:    i64 = 0,
    epoch:  i64 = 0,
    client: i64 = 0,
    kind:   i64 = 0,
    x_mm:   i64 = 0,
    y_mm:   i64 = 0,
    z_mm:   i64 = 0,
    param:  i64 = 0,
}

root struct Log {
    epoch:        i64        = 1,
    scenario:     i64        = 0,
    last_seq:     i64        = 0,
    digest:       u64        = 14695981039346656037,
    events:       Event[>..] = [],
    craters:      i64        = 0,
    detonations:  i64        = 0,
    c4_pending:   i64        = 0,
}

fn fnv_mix(h: u64, v: i64) -> u64 {
    let x = v as! u64;
    var out = h;
    for b in 8 {
        let byte = (x >> (b * 8)) & 255;
        out = (out ^ byte) * 1099511628211;
    }
    return out;
}

fn reset_epoch(log: Log&, scenario_id: i64) {
    log.epoch += 1;
    log.scenario = scenario_id;
    log.last_seq = 0;
    log.events.clear();
    log.craters = 0;
    log.detonations = 0;
    log.c4_pending = 0;
    log.digest = fnv_mix(fnv_mix(14695981039346656037, log.epoch), scenario_id);
}

// Formal event field bounds & monotonic commit contracts (native K compiler + SMT verified).
fn checked_event_kind(kind: i64) -> i64
    ensures result == -1 || (result >= EVT_RIFLE && result <= EVT_RESET)
{
    if kind < EVT_RIFLE || kind > EVT_RESET { return -1; }
    return kind;
}

fn checked_coord_mm(v: i64) -> i64
    ensures result == -1000001 || (result >= -MAX_COORD_MM && result <= MAX_COORD_MM)
{
    if v < -MAX_COORD_MM || v > MAX_COORD_MM { return -1000001; }
    return v;
}

fn next_commit_seq(last_seq: i64) -> i64
    requires last_seq >= 0 && last_seq <= MAX_EVENTS
    ensures result == last_seq + 1 && result >= 1 && result <= MAX_EVENTS + 1
{
    return last_seq + 1;
}

fn checked_event_slot(log_len: i64) -> i64
    requires log_len >= 0 && log_len <= MAX_EVENTS
    ensures result == -1 || (result >= 0 && result < MAX_EVENTS)
{
    if log_len >= MAX_EVENTS { return -1; }
    return log_len;
}

fn valid_event(ev: Event) -> bool {
    if ev.seq <= 0 || ev.epoch <= 0 || ev.client <= 0 { return false; }
    if checked_event_kind(ev.kind) < 0 { return false; }
    if checked_coord_mm(ev.x_mm) < -MAX_COORD_MM { return false; }
    if checked_coord_mm(ev.y_mm) < -MAX_COORD_MM { return false; }
    if checked_coord_mm(ev.z_mm) < -MAX_COORD_MM { return false; }
    if ev.param < 0 || ev.param > 100000 { return false; }
    return true;
}

// Authoritative monotonic commit: rejects stale epochs, out-of-order or duplicate
// sequences, and invalid payloads. Updates deterministic FNV-1a state digest.
fn commit(log: Log&, ev: Event) -> bool {
    if !valid_event(ev) { return false; }
    if ev.epoch != log.epoch { return false; }
    if log.last_seq < 0 || log.last_seq > MAX_EVENTS || log.events.len > MAX_EVENTS { return false; }
    if ev.seq != next_commit_seq(log.last_seq) || checked_event_slot(log.events.len) < 0 { return false; }

    log.last_seq = ev.seq;
    log.events.push(ev);
    if ev.kind == EVT_DETONATE { log.detonations += 1; }
    else if ev.kind == EVT_C4_PLANT { log.c4_pending += 1; }
    else if ev.kind == EVT_C4_DETONATE {
        log.detonations += log.c4_pending;
        log.c4_pending = 0;
    } else if ev.kind == EVT_CRATER { log.craters += 1; }

    var d = log.digest;
    d = fnv_mix(d, ev.seq);
    d = fnv_mix(d, ev.client);
    d = fnv_mix(d, ev.kind);
    d = fnv_mix(d, ev.x_mm);
    d = fnv_mix(d, ev.y_mm);
    d = fnv_mix(d, ev.z_mm);
    d = fnv_mix(d, ev.param);
    log.digest = d;
    return true;
}

fn parse_i64_field(s: const u8[:], pos: i64&, sep: u8, last: bool) -> i64, bool {
    if pos >= s.len { return 0, false; }
    var neg = false;
    if s[pos] == '-' {
        neg = true;
        pos += 1;
    }
    var digits: i64 = 0;
    var val: i64 = 0;
    while pos < s.len {
        let c = s[pos];
        if c == sep || c == '\n' || c == '\r' { break; }
        if c < '0' || c > '9' { return 0, false; }
        if val > 100000000 { return 0, false; }
        val = val * 10 + (c - '0');
        digits += 1;
        pos += 1;
    }
    if digits == 0 { return 0, false; }
    if !last {
        if pos >= s.len || s[pos] != sep { return 0, false; }
        pos += 1;
    } else {
        if pos < s.len && s[pos] != '\n' && s[pos] != '\r' { return 0, false; }
    }
    return if neg { -val } else { val }, true;
}

// Parse compact CSV wire line: "seq,epoch,client,kind,x_mm,y_mm,z_mm,param"
// Bounds- and overflow-checked on arbitrary untrusted network input (CBMC target).
fn parse_event_line(line: const u8[:], out: Event&) -> bool {
    if line.len == 0 || line.len > 128 { return false; }
    var pos: i64 = 0;
    let seq, ok0 = parse_i64_field(line, pos, ',', false);
    if !ok0 { return false; }
    let epoch, ok1 = parse_i64_field(line, pos, ',', false);
    if !ok1 { return false; }
    let client, ok2 = parse_i64_field(line, pos, ',', false);
    if !ok2 { return false; }
    let kind, ok3 = parse_i64_field(line, pos, ',', false);
    if !ok3 { return false; }
    let x_mm, ok4 = parse_i64_field(line, pos, ',', false);
    if !ok4 { return false; }
    let y_mm, ok5 = parse_i64_field(line, pos, ',', false);
    if !ok5 { return false; }
    let z_mm, ok6 = parse_i64_field(line, pos, ',', false);
    if !ok6 { return false; }
    let param, ok7 = parse_i64_field(line, pos, ',', true);
    if !ok7 { return false; }
    let ev = Event {
        seq: seq, epoch: epoch, client: client, kind: kind,
        x_mm: x_mm, y_mm: y_mm, z_mm: z_mm, param: param,
    };
    if !valid_event(ev) { return false; }
    out = ev;
    return true;
}

fn encode_event_line(ev: Event, out: u8[>..]&) {
    format(out, ev.seq, ",", ev.epoch, ",", ev.client, ",", ev.kind, ",",
           ev.x_mm, ",", ev.y_mm, ",", ev.z_mm, ",", ev.param);
}
