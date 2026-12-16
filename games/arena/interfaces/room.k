namespace room;
import os;
import engine.domain.session;
import engine.infrastructure.transport;
import games.arena.domain.duel;
import games.arena.application.competition;
import games.arena.interfaces.wire;

// Both clients submit the same seat commands. Native clients receive
// numeric flags, while the JSON endpoint retains its boolean fields.
fn sync(m: competition::Match&, packet: const u8[:], now: i64, out: u8[>..]&, native: bool = false) -> bool {
    var v: i64[>..] = [];
    if !wire::numbers(packet, v) || v.len != 7 { return false; }
    if v[5] > 1 { return false; }
    let slot = competition::submit(m, v[0], v[1], v[2], v[3], v[4], v[5] == 1, v[6], now);
    if slot < 0 { return false; }
    let a = m.room.left;
    let b = m.room.right;
    let remaining = if m.room.phase == session::COUNTDOWN { duel::clamp(m.room.deadline - now, 0, 2000) } else { 0 };
    if native {
        format(out, slot, ",", m.room.phase, ",", m.room.epoch, ",", m.room.arena, ",", remaining,
            ",", if a.client != 0 { 1 } else { 0 }, ",", a.choice, ",", if a.ready { 1 } else { 0 },
            ",", if b.client != 0 { 1 } else { 0 }, ",", b.choice, ",", if b.ready { 1 } else { 0 });
    } else {
        format(out, "[", slot, ",", m.room.phase, ",", m.room.epoch, ",", m.room.arena, ",", remaining,
            ",", a.client != 0, ",", a.choice, ",", a.ready, ",", b.client != 0, ",", b.choice, ",", b.ready);
    }
    if m.room.phase != session::LOBBY { for n in m.state { format(out, ",", n); } }
    if native { format(out, ",", if b.client == competition::BOT { if m.dummy { 2 } else { 1 } } else { 0 }); }
    else { format(out, ",", b.client == competition::BOT, "]"); }
    return true;
}

fn serve(m: competition::Match&, fd: i64, address: const u8[:]) {
    var path: u8[>..] = [];
    if !transport::request(fd, path) { return; }
    if path == "/room" { transport::reply(fd, "text/plain", address); return; }
    var body: u8[>..] = [];
    if path.len > 6 && path[..6] == "/play/" && sync(m, path[6..], clock_ns() / 1000000, body, true) {
        transport::reply(fd, "text/plain", body);
        return;
    }
    if path.len > 6 && path[..6] == "/sync/" && sync(m, path[6..], clock_ns() / 1000000, body) {
        transport::reply(fd, "application/json", body);
        return;
    }
    transport::reply(fd, "text/plain", "not found", false, false);
}
