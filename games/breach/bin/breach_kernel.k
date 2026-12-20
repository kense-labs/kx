// Deterministic KRun adjudication kernel for KX Breach multiplayer sync.
// Runs inside KRun (aarch64-linux-musl) with zero native graphics/OS network I/O.
// Input argv[1]: "epoch;scenario;ev1|ev2|..." where each ev is net_sync CSV.
// Output stdout: "ok,epoch,last_seq,detonations,craters,digest"
import std;
import os;
import engine.domain.net_sync;
import engine.domain.terrain;

fn parse_i64_slice(s: const u8[:]) -> i64, bool {
    if s.len == 0 { return 0, false; }
    var i: i64 = 0;
    var neg = false;
    if s[0] == '-' { neg = true; i = 1; }
    var val: i64 = 0;
    var digits: i64 = 0;
    while i < s.len {
        let c = s[i];
        if c < '0' || c > '9' { return 0, false; }
        if val > 100000000 { return 0, false; }
        val = val * 10 + (c - '0');
        digits += 1;
        i += 1;
    }
    if digits == 0 { return 0, false; }
    return if neg { -val } else { val }, true;
}

fn main() {
    let argv = args();
    if argv.len < 2 { print("err,missing_payload"); return; }
    let payload = argv[1];

    // Parse "epoch;scenario;ev1|ev2|..."
    var s0: i64 = -1;
    var s1: i64 = -1;
    for i in payload.len {
        if payload[i] == ';' {
            if s0 < 0 { s0 = i; }
            else if s1 < 0 { s1 = i; break; }
        }
    }
    if s0 <= 0 || s1 <= s0 + 1 { print("err,bad_header"); return; }
    let epoch, ok_e = parse_i64_slice(payload[..s0]);
    let scen, ok_s  = parse_i64_slice(payload[s0 + 1..s1]);
    if !ok_e || !ok_s || epoch <= 0 || scen < 0 { print("err,bad_header_vals"); return; }

    var log = net_sync::Log { .. };
    log.epoch = epoch - 1;
    net_sync::reset_epoch(log, scen);
    var tf = terrain::Field { .. };
    terrain::init(tf);

    var pos = s1 + 1;
    while pos < payload.len {
        var end = pos;
        while end < payload.len && payload[end] != '|' { end += 1; }
        if end > pos {
            var ev = net_sync::Event { .. };
            if !net_sync::parse_event_line(payload[pos..end], ev) {
                print("err,parse_event");
                return;
            }
            if !net_sync::commit(log, ev) {
                print("err,commit_rejected");
                return;
            }
            if ev.kind == net_sync::EVT_DETONATE || ev.kind == net_sync::EVT_CRATER {
                let wx = ev.x_mm / 1000.0;
                let wz = ev.z_mm / 1000.0;
                let _ = terrain::deform_crater(tf, wx, wz, 4.0, 0.9);
            }
        }
        pos = end + 1;
    }

    print("ok,", log.epoch, ",", log.last_seq, ",", log.detonations, ",", tf.crater_count, ",", log.digest);
}
