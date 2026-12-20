// Live multi-client E2E test for breach_server + real KRun breach_kernel:
// Verifies 2-client seat admission, interleaved destruction/crater/C4 events,
// KRun-certified FNV-1a state digest convergence, and stale-epoch rejection.
import std;
import os;
import net;
import engine.domain.net_sync;
import games.breach.interfaces.sync_client;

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
    defer {
        let _ = proc_kill(pid, 15);
        let _ = proc_wait(pid);
        proc_close(pid);
    }

    var body: u8[>..] = [];
    var ready = false;
    for i in 40 {
        let conn, ok200 = http_get(port, "/health", body);
        if conn && ok200 { ready = true; break; }
        sleep_ms(25);
    }
    assert(ready);

    // 1. Two clients join via sync_client; 3rd client rejected (room full).
    var cli_a = sync_client::Client { .. };
    var cli_b = sync_client::Client { .. };
    var cli_c = sync_client::Client { .. };
    assert(sync_client::connect(cli_a, "127.0.0.1", port, 101) && cli_a.seat == 1 && cli_a.epoch == 1);
    assert(sync_client::connect(cli_b, "127.0.0.1", port, 202) && cli_b.seat == 2 && cli_b.epoch == 1);
    assert(!sync_client::connect(cli_c, "127.0.0.1", port, 303));

    // 2. Interleaved destruction, C4 plant/detonate, and crater events certified by KRun.
    assert(sync_client::submit_event(cli_a, net_sync::EVT_DETONATE, 3200, 1500, 3200, 165));
    assert(sync_client::submit_event(cli_b, net_sync::EVT_C4_PLANT, -3200, 1200, 3200, 1));
    assert(sync_client::submit_event(cli_a, net_sync::EVT_C4_DETONATE, 0, 0, 0, 180));
    assert(sync_client::submit_event(cli_b, net_sync::EVT_CRATER, 3200, 0, 3200, 120));

    // 3. Both clients poll via sync_client and replay locally -> must converge to exact KRun digest.
    var log_a = net_sync::Log { .. };
    var log_b = net_sync::Log { .. };
    log_a.epoch = 0; net_sync::reset_epoch(log_a, 0);
    log_b.epoch = 0; net_sync::reset_epoch(log_b, 0);

    var evs_a: net_sync::Event[>..] = [];
    var evs_b: net_sync::Event[>..] = [];
    var ep_a = false;
    var ep_b = false;
    assert(sync_client::poll(cli_a, evs_a, ep_a) && !ep_a && evs_a.len == 4);
    assert(sync_client::poll(cli_b, evs_b, ep_b) && !ep_b && evs_b.len == 4);
    for ev in evs_a { assert(net_sync::commit(log_a, ev)); }
    for ev in evs_b { assert(net_sync::commit(log_b, ev)); }
    assert(log_a.digest == log_b.digest && log_a.digest == cli_a.digest && log_b.digest == cli_b.digest);
    assert(log_a.last_seq == 4 && log_a.detonations == 2 && log_a.craters == 1);

    // 4. Host resets to Scenario 1 (epoch 2); stale epoch-1 event must be rejected; peer discovers epoch 2 on poll.
    assert(sync_client::request_reset(cli_a, 1) && cli_a.epoch == 2);
    let stale, oks = http_get(port, "/event/202/1/2/0/0/0/100", body);
    assert(stale && !oks && body == "err,stale_epoch");
    assert(sync_client::submit_event(cli_a, net_sync::EVT_DETONATE, 1000, 500, 0, 130));
    assert(sync_client::poll(cli_b, evs_b, ep_b) && ep_b && cli_b.epoch == 2 && evs_b.len == 1);
    assert(cli_b.digest == cli_a.digest);
    print("ok multi-client LAN breach_server + KRun kernel digest sync & epoch isolation (digest=", log_a.digest, ")");
}
