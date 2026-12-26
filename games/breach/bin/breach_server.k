// Authoritative LAN multiplayer destruction room server for KX Breach.
// Validates client seats (engine/domain/session.k), sequences destruction events
// (engine/domain/net_sync.k), and certifies state digests inside KRun sandbox
// (games/breach/bin/breach_kernel.k via engine/infrastructure/transport.k).
import std;
import os;
import net;
import engine.domain.session;
import engine.domain.net_sync;
import engine.infrastructure.transport;

fn next_part(path: const u8[:], pos: i64&) -> i64, i64 {
    while pos < path.len && path[pos] == '/' { pos += 1; }
    let start = pos;
    while pos < path.len && path[pos] != '/' { pos += 1; }
    return start, pos;
}

fn parse_i64_part(s: const u8[:]) -> i64, bool {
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

fn verify_with_krun(krun_cmd: const u8[:], log: const net_sync::Log&, out: u8[>..]&) -> bool {
    var payload: u8[>..] = [];
    format(payload, log.epoch, ";", log.scenario, ";");
    for i in log.events.len {
        if i > 0 { payload.push('|'); }
        net_sync::encode_event_line(log.events[i], payload);
    }
    out.clear();
    if !transport::kernel(krun_cmd, payload, out) { return false; }
    // Strip trailing newline
    while out.len > 0 && (out[out.len - 1] == '\n' || out[out.len - 1] == '\r') {
        out.resize(out.len - 1, 0);
    }
    return out.len >= 3 && out[..3] == "ok,";
}

fn main() {
    let argv = args();
    if argv.len < 5 {
        write_stderr("usage: breach_server <krun> <kernel_bin> <host> <port>\n");
        return;
    }
    let port_i64, ok_p = parse_i64_part(argv[4]);
    if !ok_p || port_i64 <= 0 || port_i64 > 65535 {
        write_stderr("invalid port\n");
        return;
    }
    var krun_cmd: u8[>..] = [];
    format(krun_cmd, argv[1], "\0run\0--\0", argv[2], "\0");

    let listener = net::listen_tcp(argv[3], port_i64 as i32);
    if listener < 0 {
        write_stderr("listen_tcp failed\n");
        return;
    }
    defer net::close(listener);

    var room = session::Room { .. };
    var log = net_sync::Log { .. };
    log.epoch = 0;
    net_sync::reset_epoch(log, 0);

    var path: u8[>..] = [];
    var body: u8[>..] = [];
    var kout: u8[>..] = [];

    while true {
        let fd = net::accept(listener, 100);
        if fd < 0 { continue; }
        path.clear();
        body.clear();
        if !transport::request(fd, path) {
            net::close(fd);
            continue;
        }
        let now_ms = clock_ns() / 1000000;
        var pos: i64 = 0;
        let op0, op1 = next_part(path, pos);
        let op = path[op0..op1];

        if op == "health" {
            format(body, "ok,", log.epoch, ",", log.last_seq, ",", log.digest);
            transport::reply(fd, "text/plain", body);
        } else if op == "join" {
            let c0, c1 = next_part(path, pos);
            let cid, ok_c = parse_i64_part(path[c0..c1]);
            if !ok_c || cid <= 0 {
                transport::reply(fd, "text/plain", "err,bad_client", false, false);
            } else {
                var seat = session::seat(room, cid);
                if seat == 0 {
                    seat = if room.left.client == 0 { session::create(room, cid, now_ms) }
                           else { session::join(room, cid, now_ms) };
                }
                if seat == 0 {
                    transport::reply(fd, "text/plain", "err,room_full", false, false);
                } else {
                    format(body, "ok,", seat, ",", log.epoch, ",", log.last_seq, ",", log.digest);
                    transport::reply(fd, "text/plain", body);
                }
            }
        } else if op == "event" {
            // /event/<client>/<epoch>/<kind>/<x_mm>/<y_mm>/<z_mm>/<param>
            let p0a, p0b = next_part(path, pos);
            let p1a, p1b = next_part(path, pos);
            let p2a, p2b = next_part(path, pos);
            let p3a, p3b = next_part(path, pos);
            let p4a, p4b = next_part(path, pos);
            let p5a, p5b = next_part(path, pos);
            let p6a, p6b = next_part(path, pos);
            let cid, ok0   = parse_i64_part(path[p0a..p0b]);
            let ep, ok1    = parse_i64_part(path[p1a..p1b]);
            let kind, ok2  = parse_i64_part(path[p2a..p2b]);
            let x_mm, ok3  = parse_i64_part(path[p3a..p3b]);
            let y_mm, ok4  = parse_i64_part(path[p4a..p4b]);
            let z_mm, ok5  = parse_i64_part(path[p5a..p5b]);
            let param, ok6 = parse_i64_part(path[p6a..p6b]);
            if !(ok0 && ok1 && ok2 && ok3 && ok4 && ok5 && ok6) || session::seat(room, cid) == 0 {
                transport::reply(fd, "text/plain", "err,unauthorized_or_malformed", false, false);
            } else if ep != log.epoch {
                transport::reply(fd, "text/plain", "err,stale_epoch", false, false);
            } else {
                let ev = net_sync::Event {
                    seq: log.last_seq + 1, epoch: ep, client: cid, kind: kind,
                    x_mm: x_mm, y_mm: y_mm, z_mm: z_mm, param: param,
                };
                let prev_seq     = log.last_seq;
                let prev_digest  = log.digest;
                let prev_craters = log.craters;
                let prev_det     = log.detonations;
                let prev_c4      = log.c4_pending;
                let prev_len     = log.events.len;
                if !net_sync::commit(log, ev) {
                    transport::reply(fd, "text/plain", "err,commit_failed", false, false);
                } else if !verify_with_krun(krun_cmd, log, kout) {
                    // Roll back uncertified event so authoritative room log stays atomic.
                    log.last_seq    = prev_seq;
                    log.digest      = prev_digest;
                    log.craters     = prev_craters;
                    log.detonations = prev_det;
                    log.c4_pending  = prev_c4;
                    log.events.resize(prev_len, net_sync::Event { .. });
                    transport::reply(fd, "text/plain", "err,kernel_failed", false, false);
                } else {
                    transport::reply(fd, "text/plain", kout);
                }
            }
        } else if op == "poll" {
            // /poll/<client>/<since_seq>
            let c0, c1 = next_part(path, pos);
            let s0, s1 = next_part(path, pos);
            let cid, ok0 = parse_i64_part(path[c0..c1]);
            let since, ok1 = parse_i64_part(path[s0..s1]);
            if !ok0 || !ok1 || session::seat(room, cid) == 0 {
                transport::reply(fd, "text/plain", "err,unauthorized", false, false);
            } else {
                format(body, "ok,", log.epoch, ",", log.last_seq, ",", log.digest, "\n");
                for i in log.events.len {
                    if log.events[i].seq > since {
                        net_sync::encode_event_line(log.events[i], body);
                        body.push('\n');
                    }
                }
                transport::reply(fd, "text/plain", body);
            }
        } else if op == "reset" {
            // /reset/<client>/<scenario>
            let c0, c1 = next_part(path, pos);
            let s0, s1 = next_part(path, pos);
            let cid, ok0 = parse_i64_part(path[c0..c1]);
            let scen, ok1 = parse_i64_part(path[s0..s1]);
            if !ok0 || !ok1 || session::seat(room, cid) != 1 || scen < 0 {
                transport::reply(fd, "text/plain", "err,host_only", false, false);
            } else {
                var staged = net_sync::Log { epoch: log.epoch, .. };
                net_sync::reset_epoch(staged, scen);
                if !verify_with_krun(krun_cmd, staged, kout) {
                    transport::reply(fd, "text/plain", "err,kernel_failed", false, false);
                } else {
                    net_sync::reset_epoch(log, scen);
                    transport::reply(fd, "text/plain", kout);
                }
            }
        } else {
            transport::reply(fd, "text/plain", "err,not_found", false, false);
        }
        net::close(fd);
    }
}
