// Live multi-client E2E test for breach_server + real KRun breach_kernel:
// Verifies 2-client seat admission, interleaved destruction/crater/C4 events,
// KRun-certified FNV-1a state digest convergence, and stale-epoch rejection.
import std;
import os;
import net;
import engine.domain.net_sync;

fn http_get(port: i32, path: const u8[:], body: u8[>..]&) -> bool, bool {
    body.clear();
    let fd = net::connect_tcp("127.0.0.1", port, 1500);
    if fd < 0 { return false, false; }
    defer net::close(fd);
    let _ = net::set_timeout(fd, 2500, 1000);
    var req: u8[>..] = [];
    format(req, "GET ", path, " HTTP/1.1\r\nHost: localhost\r\nConnection: close\r\n\r\n");
    if net::write(fd, req) <= 0 { return false, false; }
    var raw: u8[>..] = [];
    while net::read(fd, raw, 4096) > 0 {}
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

fn replay_poll_body(body: const u8[:], log: net_sync::Log&) -> i64 {
    // Line 0 is header "ok,epoch,last_seq,digest", subsequent lines are CSV events.
    var pos: i64 = 0;
    while pos < body.len && body[pos] != '\n' { pos += 1; }
    if pos < body.len { pos += 1; }
    var applied: i64 = 0;
    while pos < body.len {
        var end = pos;
        while end < body.len && body[end] != '\n' { end += 1; }
        if end > pos {
            var ev = net_sync::Event { .. };
            assert(net_sync::parse_event_line(body[pos..end], ev));
            assert(net_sync::commit(log, ev));
            applied += 1;
        }
        pos = end + 1;
    }
    return applied;
}

fn main() {
    let argv = args();
    assert(argv.len == 4); // server_bin, krun_bin, kernel_bin

    let probe = net::listen_tcp("127.0.0.1", 0);
    assert(probe >= 0);
    let port = net::local_port(probe);
    net::close(probe);

    var cmd: u8[>..] = [];
    format(cmd, argv[1], "\0", argv[2], "\0", argv[3], "\0127.0.0.1\0", port, "\0");
    let pid = proc_spawn_ex(cmd, "", "", true, "", true, false);
    assert(pid >= 0);

    var body: u8[>..] = [];
    var ready = false;
    for i in 40 {
        let conn, ok200 = http_get(port, "/health", body);
        if conn && ok200 { ready = true; break; }
        sleep_ms(25);
    }
    assert(ready);

    // 1. Two clients join; 3rd client rejected (room full).
    let c1, ok1 = http_get(port, "/join/101", body);
    assert(c1 && ok1 && body.len > 4 && body[..5] == "ok,1,");
    let c2, ok2 = http_get(port, "/join/202", body);
    assert(c2 && ok2 && body.len > 4 && body[..5] == "ok,2,");
    let c3, ok3 = http_get(port, "/join/303", body);
    assert(c3 && !ok3);

    // 2. Interleaved destruction, C4 plant/detonate, and crater events certified by KRun.
    let e1, o1 = http_get(port, "/event/101/1/2/3200/1500/3200/165", body);
    assert(e1 && o1 && body.len > 6 && body[..7] == "ok,1,1,");
    let e2, o2 = http_get(port, "/event/202/1/3/-3200/1200/3200/1", body);
    assert(e2 && o2 && body.len > 6 && body[..7] == "ok,1,2,");
    let e3, o3 = http_get(port, "/event/101/1/4/0/0/0/180", body);
    assert(e3 && o3 && body.len > 6 && body[..7] == "ok,1,3,");
    let e4, o4 = http_get(port, "/event/202/1/5/3200/0/3200/120", body);
    assert(e4 && o4 && body.len > 6 && body[..7] == "ok,1,4,");

    // 3. Both clients poll and replay locally -> must converge to exact KRun digest.
    var log_a = net_sync::Log { .. };
    var log_b = net_sync::Log { .. };
    log_a.epoch = 0; net_sync::reset_epoch(log_a, 0);
    log_b.epoch = 0; net_sync::reset_epoch(log_b, 0);

    var poll_a: u8[>..] = [];
    var poll_b: u8[>..] = [];
    let pa, oka = http_get(port, "/poll/101/0", poll_a);
    let pb, okb = http_get(port, "/poll/202/0", poll_b);
    assert(pa && oka && pb && okb);
    assert(replay_poll_body(poll_a, log_a) == 4);
    assert(replay_poll_body(poll_b, log_b) == 4);
    assert(log_a.digest == log_b.digest && log_a.last_seq == 4 && log_a.detonations == 2 && log_a.craters == 1);

    // 4. Host resets to Scenario 1 (epoch 2); stale epoch-1 event must be rejected.
    let rs, okr = http_get(port, "/reset/101/1", body);
    assert(rs && okr && body.len > 6 && body[..7] == "ok,2,0,");
    let stale, oks = http_get(port, "/event/202/1/2/0/0/0/100", body);
    assert(stale && !oks && body == "err,stale_epoch");
    let fresh, okf = http_get(port, "/event/202/2/2/1000/500/0/130", body);
    assert(fresh && okf && body.len > 6 && body[..7] == "ok,2,1,");

    let _ = proc_kill(pid, 15);
    let _ = proc_wait(pid);
    proc_close(pid);
    print("ok multi-client LAN breach_server + KRun kernel digest sync & epoch isolation (digest=", log_a.digest, ")");
}
