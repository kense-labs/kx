// Live LAN multiplayer sync client for KX Breach.
// Connects to `breach_server` (KRun-certified authoritative destruction log),
// submits local weapon/reset commands, and polls monotonic peer events.
namespace sync_client;

import std;
import os;
import net;
import engine.domain.net_sync;

root struct Client {
    connected:  bool    = false,
    host:       u8[>..] = [],
    port:       i32     = 18766,
    client_id:  i64     = 0,
    seat:       i64     = 0,
    epoch:      i64     = 0,
    last_seq:   i64     = 0,
    digest:     u64     = 0,
    poll_accum: f32     = 0.0,
}

fn valid_http_token(s: const u8[:]) -> bool {
    if s.len == 0 || s.len > 1024 { return false; }
    for c in s {
        if c <= 32 || c >= 127 { return false; }
    }
    return true;
}

fn http_get(host: const u8[:], port: i32, path: const u8[:], body: u8[>..]&) -> bool, bool {
    body.clear();
    if port <= 0 || port > 65535 || !valid_http_token(host) || !valid_http_token(path) {
        return false, false;
    }
    let fd = net::connect_tcp(host, port, 400);
    if fd < 0 { return false, false; }
    defer net::close(fd);
    let _ = net::set_timeout(fd, 800, 500);
    var req: u8[>..] = [];
    format(req, "GET ", path, " HTTP/1.1\r\nHost: ", host, "\r\nConnection: close\r\n\r\n");
    if net::write(fd, req) <= 0 { return false, false; }
    var raw: u8[>..] = [];
    while raw.len < 262144 && net::read(fd, raw, 4096) > 0 {}
    var split: i64 = -1;
    var i: i64 = 0;
    while i + 3 < raw.len {
        if raw[i] == '\r' && raw[i + 1] == '\n' && raw[i + 2] == '\r' && raw[i + 3] == '\n' {
            split = i + 4;
            break;
        }
        i += 1;
    }
    if split < 0 { return false, false; }
    let ok200 = raw.len >= 12 && raw[9..12] == "200";
    body.append(raw[split..]);
    return true, ok200;
}

fn parse_u64_part(s: const u8[:], pos: i64&) -> u64, bool {
    if pos >= s.len { return 0, false; }
    var val: u64 = 0;
    var digits: i64 = 0;
    while pos < s.len {
        let c = s[pos];
        if c == ',' || c == '\n' || c == '\r' { break; }
        if c < '0' || c > '9' { return 0, false; }
        let d = (c - '0') as u64;
        if val > (18446744073709551615 - d) / 10 { return 0, false; }
        val = val * 10 + d;
        digits += 1;
        pos += 1;
    }
    if digits == 0 { return 0, false; }
    if pos < s.len && s[pos] == ',' { pos += 1; }
    return val, true;
}

fn connect(c: Client&, host: const u8[:], port: i32, client_id: i64) -> bool {
    c.connected = false;
    c.host.clear();
    c.host.append(host);
    c.port = port;
    c.client_id = client_id;
    var path: u8[>..] = [];
    format(path, "/join/", client_id);
    var body: u8[>..] = [];
    let conn, ok200 = http_get(c.host, c.port, path, body);
    if !conn || !ok200 || body.len < 4 || body[..3] != "ok," { return false; }
    var pos: i64 = 3;
    let seat, ok0   = parse_u64_part(body, pos);
    let epoch, ok1  = parse_u64_part(body, pos);
    let _, ok2      = parse_u64_part(body, pos);
    let digest, ok3 = parse_u64_part(body, pos);
    if !(ok0 && ok1 && ok2 && ok3) { return false; }
    c.seat = seat as i64;
    c.epoch = epoch as i64;
    c.last_seq = 0;
    c.digest = digest;
    c.poll_accum = 0.0;
    c.connected = true;
    return true;
}

fn submit_event(c: Client&, kind: i64, x_mm: i64, y_mm: i64, z_mm: i64, param: i64) -> bool {
    if !c.connected { return false; }
    let cx = clamp(x_mm, -net_sync::MAX_COORD_MM, net_sync::MAX_COORD_MM);
    let cy = clamp(y_mm, -net_sync::MAX_COORD_MM, net_sync::MAX_COORD_MM);
    let cz = clamp(z_mm, -net_sync::MAX_COORD_MM, net_sync::MAX_COORD_MM);
    let cp = clamp(param, 0, 100000);
    var path: u8[>..] = [];
    format(path, "/event/", c.client_id, "/", c.epoch, "/", kind, "/", cx, "/", cy, "/", cz, "/", cp);
    var body: u8[>..] = [];
    let conn, ok200 = http_get(c.host, c.port, path, body);
    if !conn || !ok200 || body.len < 4 || body[..3] != "ok," { return false; }
    // Kernel reply: ok,epoch,last_seq,detonations,craters,digest
    var pos: i64 = 3;
    let ep, ok0     = parse_u64_part(body, pos);
    let _, ok1      = parse_u64_part(body, pos);
    let _, ok2      = parse_u64_part(body, pos);
    let _, ok3      = parse_u64_part(body, pos);
    let digest, ok4 = parse_u64_part(body, pos);
    if !(ok0 && ok1 && ok2 && ok3 && ok4) { return false; }
    c.epoch = ep as i64;
    c.digest = digest;
    return true;
}

fn request_reset(c: Client&, scenario: i64) -> bool {
    if !c.connected { return false; }
    var path: u8[>..] = [];
    format(path, "/reset/", c.client_id, "/", scenario);
    var body: u8[>..] = [];
    let conn, ok200 = http_get(c.host, c.port, path, body);
    if !conn || !ok200 || body.len < 4 || body[..3] != "ok," { return false; }
    var pos: i64 = 3;
    let ep, ok0     = parse_u64_part(body, pos);
    let _, ok1      = parse_u64_part(body, pos);
    let _, ok2      = parse_u64_part(body, pos);
    let _, ok3      = parse_u64_part(body, pos);
    let digest, ok4 = parse_u64_part(body, pos);
    if !(ok0 && ok1 && ok2 && ok3 && ok4) { return false; }
    c.epoch = ep as i64;
    c.last_seq = 0;
    c.digest = digest;
    return true;
}

fn poll(c: Client&, out_events: net_sync::Event[>..]&, epoch_changed: bool&) -> bool {
    out_events.clear();
    epoch_changed = false;
    if !c.connected { return false; }
    var path: u8[>..] = [];
    format(path, "/poll/", c.client_id, "/", c.last_seq);
    var body: u8[>..] = [];
    let conn, ok200 = http_get(c.host, c.port, path, body);
    if !conn || !ok200 || body.len < 4 || body[..3] != "ok," { return false; }
    var pos: i64 = 3;
    let ep, ok0     = parse_u64_part(body, pos);
    let _, ok1      = parse_u64_part(body, pos);
    let digest, ok2 = parse_u64_part(body, pos);
    if !(ok0 && ok1 && ok2) { return false; }

    if ep as i64 != c.epoch {
        // Fetch all events from seq 0 in the newly discovered epoch before advancing cursor.
        path.clear();
        format(path, "/poll/", c.client_id, "/0");
        let c2, o2 = http_get(c.host, c.port, path, body);
        if !c2 || !o2 || body.len < 4 || body[..3] != "ok," { return false; }
        pos = 3;
        let ep2, q0  = parse_u64_part(body, pos);
        let _, q1    = parse_u64_part(body, pos);
        let dig2, q2 = parse_u64_part(body, pos);
        if !(q0 && q1 && q2) { return false; }
        epoch_changed = true;
        c.epoch = ep2 as i64;
        c.last_seq = 0;
        c.digest = dig2;
    } else {
        c.digest = digest;
    }

    while pos < body.len && body[pos] != '\n' { pos += 1; }
    if pos < body.len { pos += 1; }
    while pos < body.len {
        var end = pos;
        while end < body.len && body[end] != '\n' { end += 1; }
        if end > pos {
            var ev = net_sync::Event { .. };
            if net_sync::parse_event_line(body[pos..end], ev) {
                if ev.epoch == c.epoch && ev.seq > c.last_seq {
                    c.last_seq = ev.seq;
                    out_events.push(ev);
                }
            }
        }
        pos = end + 1;
    }
    return true;
}
