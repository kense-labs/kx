// Integration test with a real native host and a real KRun battle guest.
import os;
import net;
import examples.arena.domain.duel;
import examples.arena.interfaces.desktop_link;

fn exchange(port: i32, packet: const u8[:], out: u8[>..]&) -> bool {
    let fd = net::connect_tcp("127.0.0.1", port, 300);
    if fd <= 0 { return false; }
    let _ = net::set_timeout(fd, 2000, 1000);
    var req: u8[>..] = [];
    format(req, "GET /sync/", packet, " HTTP/1.1\r\nHost: localhost\r\nConnection: close\r\n\r\n");
    if net::write(fd, req) != req.len { net::close(fd); return false; }
    var response: u8[>..] = [];
    while response.len < 8192 && net::read(fd, response, 4096) > 0 {}
    net::close(fd);
    if response.len < 15 || response[..12] != "HTTP/1.1 200" { return false; }
    for i in response.len - 3 {
        if response[i..i + 4] == "\r\n\r\n" {
            out.append(response[i + 4..]);
            return true;
        }
    }
    return false;
}

fn starts(s: const u8[:], prefix: const u8[:]) -> bool {
    return s.len >= prefix.len && s[..prefix.len] == prefix;
}

fn exercise(port: i32) -> bool {
    var a: u8[>..] = [];
    var b: u8[>..] = [];
    for i in 60 {
        if exchange(port, "11,1,1,3,2,1,0", a) { break; }
        sleep_ms(30);
    }
    if !starts(a, "[1,0,0,2,") { return false; }
    if !exchange(port, "22,1,1,14,0,1,0", b) || !starts(b, "[0,0,0,2,") { return false; }
    b.clear();
    if !exchange(port, "22,2,3,14,0,1,0", b) || !starts(b, "[2,0,0,2,") { return false; }
    a.clear();
    if !exchange(port, "11,2,0,3,2,1,0", a) || !starts(a, "[1,1,1,2,") { return false; }
    var spectator: u8[>..] = [];
    if !exchange(port, "33,1,1,20,1,1,255", spectator) || !starts(spectator, "[0,1,1,2,") { return false; }
    let start = clock_ns();
    var seq: i64 = 2;
    var played = false;
    while clock_ns() - start < 25000000000 {
        sleep_ms(60);
        seq += 1;
        var left: u8[>..] = [];
        var right: u8[>..] = [];
        format(left, "11,", seq, ",0,3,2,0,256");
        format(right, "22,", seq, ",0,14,0,0,0");
        a.clear();
        b.clear();
        if !exchange(port, left, a) || !exchange(port, right, b) { return false; }
        if starts(a, "[1,2,1,2,") { played = true; }
        if starts(a, "[1,3,1,2,") {
            if !played || !starts(b, "[2,3,1,2,") || a[2..] != b[2..] { return false; }
            a.clear();
            b.clear();
            if !exchange(port, "11,5000,0,1,3,1,0", a) { return false; }
            return exchange(port, "22,5000,0,2,0,1,0", b) && starts(b, "[2,1,2,3,");
        }
    }
    return false;
}

fn desktop_pair(port: i32) -> bool {
    var a = link::Client { port: port, id: 101, choice: 12, arena: 4, .. };
    var b = link::Client { port: port, id: 102, choice: 10, .. };
    a.address.append("127.0.0.1");
    b.address.append("127.0.0.1");
    for i in 60 {
        if link::request(a, 1, 0) { break; }
        sleep_ms(30);
    }
    if a.state.len != 12 || a.state[0] != 1 { return false; }
    if !link::request(b, 3, 0) || b.state[0] != 2 { return false; }
    a.ready = true;
    b.ready = true;
    if !link::request(b, 0, 0) || !link::request(a, 0, 0) { return false; }
    if !link::request(b, 0, 0) { return false; }
    // The countdown may have advanced between the two samples.
    if a.state[1] != 1 || b.state[1] != 1 || a.state[5..] != b.state[5..] { return false; }
    if a.state[21] != a.choice || b.state[39] != b.choice || b.state[3] != 4 { return false; }
    // Send movement as a held command and the attack as a tap. The other
    // seat must see both the dash and its contact in the guest simulation.
    let start = clock_ns();
    var tapped = false;
    var hit = false;
    while clock_ns() - start < 7000000000 {
        sleep_ms(25);
        if !link::request(a, 0, if tapped { 0 } else { duel::DASH | 2 }) { return false; }
        if !link::request(b, 0, 0) { return false; }
        if b.state[1] != 2 { continue; }
        if !tapped && b.state[19] == duel::RUN && b.state[31] - b.state[13] <= 180 {
            if !link::request(a, 5, duel::DASH | 18) { return false; }
            tapped = true;
        }
        if tapped && b.state[19] == duel::RUSH && b.state[33] < 100 { hit = true; break; }
    }
    if !hit { return false; }
    if !link::request(b, 2, 0) || !link::request(a, 0, 0) || a.state[8] != 0 { return false; }
    return link::request(a, 2, 0);
}

fn main() {
    let argv = args();
    assert(argv.len == 4);
    let probe = net::listen_tcp("127.0.0.1", 0);
    assert(probe > 0);
    let port = net::local_port(probe);
    net::close(probe);
    var cmd: u8[>..] = [];
    format(cmd, argv[1], "\0", argv[2], "\0", argv[3], "\0", "127.0.0.1\0", port, "\0localhost\0");
    let native = proc_spawn_ex(cmd, "", "", true, "", true, false);
    assert(native >= 0);
    let paired = desktop_pair(port);
    let _ = proc_kill(native, 15);
    let _ = proc_wait(native);
    proc_close(native);
    assert(paired);
    print("ok desktop clients, selection identity, fifth stage, dash hit and return to waiting");
    let pid = proc_spawn_ex(cmd, "", "", true, "", true, false);
    assert(pid >= 0);
    let passed = exercise(port);
    let _ = proc_kill(pid, 15);
    let _ = proc_wait(pid);
    proc_close(pid);
    assert(passed);
    print("ok LAN host, two clients, spectator, synchronized result and rematch");
}
