// Native K room host. The KRun guest owns every fixed simulation step.
import os;
import net;
import src.infrastructure.transport;
import src.domain.session;
import src.domain.ecs;
import src.domain.input;
import examples.arena.domain.duel;

import examples.arena.application.competition;
import examples.arena.interfaces.wire;

fn sync(m: competition::Match&, packet: const u8[:], now: i64, out: u8[>..]&) -> bool {
    var v: i64[>..] = [];
    if !wire::numbers(packet, v) || v.len != 7 { return false; }
    if v[5] > 1 { return false; }
    let slot = competition::submit(m, v[0], v[1], v[2], v[3], v[4], v[5] == 1, v[6], now);
    if slot < 0 { return false; }
    let a = m.room.left;
    let b = m.room.right;
    let remaining = if m.room.phase == session::COUNTDOWN { duel::clamp(m.room.deadline - now, 0, 2000) } else { 0 };
    format(out, "[", slot, ",", m.room.phase, ",", m.room.epoch, ",", m.room.arena, ",", remaining,
        ",", a.client != 0, ",", a.choice, ",", a.ready, ",", b.client != 0, ",", b.choice, ",", b.ready);
    if m.room.phase != session::LOBBY { for n in m.state { format(out, ",", n); } }
    format(out, ",", b.client == competition::BOT, "]");
    return true;
}

fn file(fd: i64, path: const u8[:], mime: const u8[:], cache: bool) {
    var body: u8[>..] = [];
    if read_file(path, body) { transport::reply(fd, mime, body, cache); }
    else { transport::reply(fd, "text/plain", "missing asset", false, false); }
}

fn serve(m: competition::Match&, fd: i64, address: const u8[:]) {
    var path: u8[>..] = [];
    if !transport::request(fd, path) { return; }
    if path == "/room" { transport::reply(fd, "text/plain", address); return; }
    if path == "/" { file(fd, "web/index.html", "text/html; charset=utf-8", false); return; }
    if path == "/sound.js" { file(fd, "web/sound.js", "text/javascript", false); return; }
    if path == "/client.js" { file(fd, "web/client.js", "text/javascript", false); return; }
    if path == "/style.css" { file(fd, "web/style.css", "text/css", false); return; }
    if path == "/pixel-guard.webp" || path == "/pixel-rider.webp" || path == "/pixel-titan.webp" ||
       path == "/pixel-sage.webp" || path == "/pixel-veteran.webp" || path == "/officers.webp" ||
       path == "/faces-a.webp" || path == "/faces-b.webp" || path == "/fields.webp" {
        var asset: u8[>..] = [];
        format(asset, "web", path);
        file(fd, asset, "image/webp", true);
        return;
    }
    var body: u8[>..] = [];
    if path == "/skills" {
        body.push('[');
        for i in 40 {
            if i != 0 { body.push(','); }
            wire::describe(i, body);
        }
        body.push(']');
        transport::reply(fd, "application/json", body);
        return;
    }
    if path.len > 6 && path[..6] == "/sync/" && sync(m, path[6..], clock_ns() / 1000000, body) {
        transport::reply(fd, "application/json", body);
        return;
    }
    transport::reply(fd, "text/plain", "not found", false, false);
}

fn main() {
    let argv = args();
    assert(argv.len == 6);
    var port: i64[>..] = [];
    assert(wire::numbers(argv[4], port) && port.len == 1 && port[0] > 0 && port[0] < 65536);
    let listener = net::listen_tcp(argv[3], port[0] as i32);
    assert(listener > 0);
    var m = competition::Match { .. };
    var kernel: u8[>..] = [];
    format(kernel, argv[1], "\0run\0--\0", argv[2], "\0");
    var ip: u8[>..] = [];
    if argv[3] == "0.0.0.0" {
        if argv[5].len > 0 { ip.append(argv[5]); }
        else { let _ = net::outbound_ip(ip); }
        print("Local    http://127.0.0.1:", port[0], "/");
    }
    else { ip.append(argv[3]); }
    print("KX  |  三国 · 风云再起    http://", ip, ":", port[0], "/");
    var address: u8[>..] = [];
    format(address, "http://", ip, ":", port[0], "/");
    flush_stdout();
    while true {
        let ok = competition::advance(m, clock_ns() / 1000000) { state, frame, result =>
            var payload: u8[>..] = [];
            for n in state { format(payload, n, ","); }
            format(payload, frame.left, ",", frame.right);
            var response: u8[>..] = [];
            transport::kernel(kernel, payload, response) && wire::numbers(response, result)
        };
        if !ok {
            print("KRun failed to return a valid battle frame");
            break;
        }
        let fd = net::accept(listener, 4);
        if fd > 0 {
            serve(m, fd, address);
            net::close(fd);
        }
    }
    net::close(listener);
}
