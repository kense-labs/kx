// Integration test with a real native host and a real KRun battle guest.
import games.arena.application.snapshot;
import os;
import net;
import engine.domain.ecs;
import games.arena.domain.duel;
import games.arena.domain.projectile;
import games.arena.domain.technique;
import games.arena.interfaces.desktop_link;
import games.arena.interfaces.wire;

fn invalid_field(s: i64[:], index: i64, value: i64) {
    let old = s[index];
    s[index] = value;
    assert(!link::valid_state(s));
    s[index] = old;
}

// Restore mid-flight, advance both worlds by the same tick and verify
// that clearing one projectile leaves the other seat and supply untouched.
fn projectile_roundtrip() {
    var w = ecs::World { .. };
    duel::init(w, 12, 10);
    ecs::put(w, 0, duel::SUPPLY, 3, 1);
    projectile::start(w, 1, ecs::Value { x: 240, y: 408 }, 1);
    projectile::start(w, 2, ecs::Value { x: 710, y: 452 }, 2);
    let target = ecs::Value { x: 480, y: 420 };
    for tick in 4 {
        assert(projectile::step(w, 1, 12, target, false) == 0);
        if tick >= 2 { assert(projectile::step(w, 2, 10, target, false) == 0); }
    }
    var before: i64[>..] = [];
    match_state::capture(w, before);
    assert(before[match_state::missile(0)..match_state::SUPPLY] == [240, 408, 1, 4, 710, 452, 2, 2]);
    var restored = ecs::World { .. };
    match_state::restore(restored, before);
    for side in 2 {
        let hero = if side == 0 { 12 } else { 10 };
        assert(projectile::step(w, side + 1, hero, target, false) == 0);
        assert(projectile::step(restored, side + 1, hero, target, false) == 0);
    }
    projectile::clear(w, 1);
    projectile::clear(restored, 1);
    var after: i64[>..] = [];
    match_state::capture(w, before);
    match_state::capture(restored, after);
    assert(before == after);
    assert(after[match_state::missile(0)..match_state::SUPPLY] == [0, 0, 0, 0, 710, 452, 2, 3]);
    assert(after[match_state::SUPPLY] == 3);
    print("ok two projectile snapshots, restored flight and independent clearing");
}

fn protocol() {
    // Lock down the public packet offsets independently of capture/restore.
    assert(match_state::STATE_SIZE == 58 && match_state::PACKET == 70);
    assert(match_state::actor(0) == 13 && match_state::actor(1) == 31);
    assert(match_state::status(0) == 49 && match_state::status(1) == 53);
    assert(match_state::missile(0) == 46 && match_state::missile(1) == 50);
    assert(match_state::shot(0) == 57 && match_state::shot(1) == 61);
    assert(match_state::SUPPLY == 54 && match_state::ITEMS == 65 && match_state::CONTROLLER == 69);
    var w = ecs::World { .. };
    duel::init(w, 12, 10);
    ecs::put(w, 1, duel::STANCE, 2, 100);
    ecs::put(w, 1, duel::RECOVERY, 8, 0);
    ecs::put(w, 2, duel::STANCE, 1, 43);
    ecs::put(w, 2, duel::RECOVERY, 0, 7);
    ecs::put(w, 1, projectile::ORIGIN, 235, 401);
    ecs::put(w, 1, projectile::FLIGHT, 1, 3);
    ecs::put(w, 2, projectile::ORIGIN, 702, 480);
    ecs::put(w, 2, projectile::FLIGHT, 2, 7);
    ecs::put(w, 0, duel::SUPPLY, 3, 1);
    ecs::put(w, 0, duel::DROP_POS, 310, 385);
    var encoded: u8[>..] = [];
    wire::encode(w, encoded);
    var values: i64[>..] = [];
    assert(wire::numbers(encoded, values) && values.len == match_state::STATE_SIZE);
    assert(values[match_state::EXTRA..] == [2, 100, 8, 0, 1, 43, 0, 7, 235, 401, 1, 3, 702, 480, 2, 7, 3, 1, 310, 385]);
    var restored = ecs::World { .. };
    match_state::restore(restored, values);
    var roundtrip: u8[>..] = [];
    wire::encode(restored, roundtrip);
    assert(encoded == roundtrip);

    var c = link::Client { .. };
    format(c.response, "HTTP/1.1 200 OK\r\n\r\n1,2,1,4,0,1,12,1,1,10,1,", encoded, ",1");
    assert(link::receive_state(c) && c.state.len == match_state::PACKET);
    assert(c.state[match_state::HEADER..match_state::CONTROLLER] == values);
    for side in 2 {
        let actor = match_state::actor(side);
        assert(c.state[actor + 2] == duel::MAX_HP);
        let shot = match_state::shot(side);
        invalid_field(c.state, shot, 961);
        invalid_field(c.state, shot + 1, 493);
        invalid_field(c.state, shot + 2, 0);
        invalid_field(c.state, shot + 2, 3);
        invalid_field(c.state, shot + 3, projectile::lifetime(c.state[actor + 8]));
    }
    assert(!link::valid_state(c.state[..match_state::PACKET - 8]));
    for index in [5, 8, 49, 53] { invalid_field(c.state, index, 0); }
    for index in [50, 51, 52, 54, 55, 56, 65, 66, 69] { invalid_field(c.state, index, 101); }
    print("ok fighter facing, burst and recovery snapshot round-trip and validation");
}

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
    for i in 180 {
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
    while clock_ns() - start < 45000000000 {
        sleep_ms(60);
        seq += 1;
        var left:  u8[>..] = [];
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

fn join_pair(a: link::Client&, b: link::Client&) -> bool {
    a.address.append("127.0.0.1");
    b.address.append("127.0.0.1");
    for i in 180 {
        if link::request(a, 1, 0) { break; }
        sleep_ms(30);
    }
    if a.state.len != match_state::LOBBY || a.state[0] != 1 { return false; }
    if !link::request(b, 3, 0) || b.state[0] != 2 { return false; }
    a.ready = true;
    b.ready = true;
    if !link::request(b, 0, 0) || !link::request(a, 0, 0) { return false; }
    if !link::request(b, 0, 0) { return false; }
    // The countdown may have advanced between the two samples.
    if a.state[1] != 1 || b.state[1] != 1 || a.state[5..] != b.state[5..] { return false; }
    if a.state[match_state::LEFT + 8] != a.choice || b.state[match_state::RIGHT + 8] != b.choice || b.state[3] != a.arena { return false; }
    if a.state[match_state::STATUS..match_state::shot(0)] != [1, 0, 0, 0, 2, 0, 0, 0] { return false; }
    for i in match_state::shot(0)..match_state::ITEMS { if a.state[i] != 0 { return false; } }
    return true;
}

fn desktop_pair(port: i32) -> bool {
    var a = link::Client { port: port, id: 101, choice: 12, arena: 4, .. };
    var b = link::Client { port: port, id: 102, choice: 10, .. };
    if !join_pair(a, b) { return false; }
    // Send movement as a held command and the attack as a tap. The other
    // seat must see both the dash and its contact in the guest simulation.
    let start = clock_ns();
    var tapped = false;
    var hit = false;
    var turned = false;
    var burst = false;
    var finisher = false;
    var down = false;
    var checked_drop = false;
    let p1 = match_state::STATUS;
    let p2 = match_state::status(1);
    while clock_ns() - start < 9000000000 {
        sleep_ms(25);
        let held = if !tapped { duel::DASH | 2 } else { if !burst { duel::CHARGE } else { 0 } };
        if !link::request(a, 0, held) { return false; }
        if !link::request(b, 0, 0) { return false; }
        if b.state[1] != 2 { continue; }
        if !tapped && b.state[match_state::LEFT + 6] == duel::RUN && b.state[match_state::RIGHT] - b.state[match_state::LEFT] <= 180 {
            if !link::request(a, 5, duel::DASH | 18) { return false; }
            tapped = true;
        }
        if tapped && b.state[match_state::LEFT + 6] == duel::DASH_STRIKE && b.state[match_state::RIGHT + 2] < duel::MAX_HP { hit = true; }
        if hit && !turned && b.state[match_state::RIGHT + 9] == 0 {
            if !link::request(b, 5, duel::TURN) { return false; }
            turned = true;
        }
        if turned && !burst && a.state[p2] == 1 && a.state[match_state::LEFT + 3] == 100 {
            if !link::request(a, 5, duel::BURST) { return false; }
            burst = true;
        }
        // Tick plus remaining ticks is the same deadline even if the host
        // advanced between the two client requests.
        if a.state[match_state::LEFT + 4] <= 1 && burst && !finisher && a.state[p1 + 1] > 0 && b.state[p1 + 1] > 0 {
            if a.state[match_state::TICK] + a.state[p1 + 1] != b.state[match_state::TICK] + b.state[p1 + 1] { return false; }
            if !link::request(a, 5, duel::SUPER) { return false; }
            finisher = true;
        }
        if finisher && a.state[p2 + 2] > 0 && b.state[p2 + 2] > 0 {
            if a.state[match_state::TICK] + a.state[p2 + 2] != b.state[match_state::TICK] + b.state[p2 + 2] { return false; }
            down = true;
        }
        if a.state[match_state::TICK] >= 40 && b.state[match_state::TICK] >= 40 {
            // Both peers have passed the first scheduled practice supply.
            for i in match_state::ITEMS..match_state::CONTROLLER {
                if a.state[i] != 0 || b.state[i] != 0 { return false; }
            }
            if down && a.state[p2 + 3] > 0 && b.state[p2 + 3] > 0 {
                if a.state[match_state::TICK] + a.state[p2 + 3] != b.state[match_state::TICK] + b.state[p2 + 3] { return false; }
                checked_drop = true;
                break;
            }
        }
    }
    if !hit || !checked_drop { return false; }
    if !link::request(b, 2, 0) || !link::request(a, 0, 0) || a.state[8] != 0 { return false; }
    return link::request(a, 2, 0);
}

// P2 runs left, releases the controls and slides through one contact.
// Both peers must report the same low action without a second damage tick.
fn slide_pair(port: i32) -> bool {
    var a = link::Client { port: port, id: 221, choice: 2, arena: 2, .. };
    var b = link::Client { port: port, id: 222, choice: 10, .. };
    if !join_pair(a, b) { return false; }
    let left = match_state::LEFT;
    let right = match_state::RIGHT;
    let start = clock_ns();
    let run = duel::DASH | 1;
    let lane = b.state[right + 1];
    var sent = false;
    var seen: i64 = 0;
    while clock_ns() - start < 6000000000 {
        sleep_ms(19);
        if !link::request(b, 0, if sent { 0 } else { run }) || !link::request(a, 0, 0) { return false; }
        if a.state[1] != 2 { continue; }
        if !sent {
            if a.state[right + 6] == duel::RUN && a.state[right] - a.state[left] <= 204 {
                if !link::request(b, 5, run | 8 | 16) { return false; }
                sent = true;
            }
            continue;
        }
        for i in 2 {
            let s = if i == 0 { a.state[..] } else { b.state[..] };
            if s[right + 1] != lane || s[right + 6] == duel::DASH_STRIKE || s[right + 14] > 1 { return false; }
            if s[left + 2] == duel::MAX_HP { continue; }
            if s[left + 2] != duel::MAX_HP - 10 { return false; }
            if s[right + 6] == duel::RUSH && s[right + 14] == 1 { seen |= 1 << i; }
        }
        if seen == 3 && a.state[right + 4] == 0 && b.state[right + 4] == 0 {
            return link::request(b, 2, 0) && link::request(a, 2, 0);
        }
    }
    return false;
}

fn aerial_error(c: const link::Client&, hits: i64, reason: const u8[:]) -> bool {
    print("LAN aerial failure: ", reason, ", port ", c.port, ", client ", c.id, ", seq ", c.seq, ", verified hits ", hits);
    if c.state.len == match_state::PACKET {
        let s = c.state[..];
        let a = match_state::LEFT;
        let b = match_state::RIGHT;
        print("phase ", s[1], ", tick ", s[match_state::TICK], ", gap ", s[b] - s[a], ", chain ", s[a + 14],
            ", target HP ", s[b + 2], ", modes ", s[a + 6], "/", s[b + 6], ", lock ", s[a + 4],
            ", airborne ", s[a + 7], "/", s[b + 7], ", down ", s[match_state::status(1) + 2]);
    }
    flush_stdout();
    return false;
}

// Validate every sample on each seat, even if a host tick splits a pair
// of requests. Neither client may skip a damage event or an airborne link.
fn aerial_read(c: link::Client&, hits: i64&, op: i64, keys: i64) -> bool {
    if !link::request(c, op, keys) { return aerial_error(c, hits, str("request failed, op ", op, ", keys ", keys)); }
    if c.state.len != match_state::PACKET { return aerial_error(c, hits, "unexpected lobby"); }
    let s = c.state[..];
    if s[1] == 1 { return true; }
    if s[1] != 2 { return aerial_error(c, hits, "unexpected phase"); }
    let a = match_state::LEFT;
    let b = match_state::RIGHT;
    let count = s[a + 14];
    if count < hits || count > hits + 1 || count > 6 { return aerial_error(c, hits, "broken hit sequence"); }
    let launch = technique::profile(s[a + 8], technique::LAUNCH);
    let loss = if count == 0 { 0 } else { launch.damage + (count - 1) * 5 };
    if s[b + 2] != duel::MAX_HP - loss { return aerial_error(c, hits, str("expected target HP ", duel::MAX_HP - loss)); }
    if count == 0 { return true; }
    if count > hits {
        let attack = if count == 1 { technique::LAUNCH } else { duel::AIR_STRIKE };
        // The final recovery tick of an air strike has a neutral pose.
        let recovery = count > 1 && s[a + 4] == 1 && s[a + 6] == 0;
        if (s[a + 6] != attack && !recovery) || s[b + 6] != 5 { return aerial_error(c, hits, "unexpected contact pose"); }
        hits = count;
    }
    let down = s[match_state::status(1) + 2];
    if hits < 6 && (down != 0 || s[a + 7] == 0 || s[b + 7] == 0) { return aerial_error(c, hits, "early landing"); }
    if hits == 6 && down == 0 { return aerial_error(c, hits, "missing knockdown"); }
    return true;
}

fn aerial_pair(port: i32) -> bool {
    var a = link::Client { port: port, id: 201, choice: 10, arena: 2, .. };
    var b = link::Client { port: port, id: 202, choice: 2, arena: 2, .. };
    if !join_pair(a, b) { return aerial_error(a, 0, "join or countdown failed"); }
    let left = match_state::LEFT;
    let right = match_state::RIGHT;
    let tick = match_state::TICK;
    let buttons: i64[6] = [technique::RISE, 16, 16, 16, 16, 16];
    var sent:   i64 = -1;
    var first:  i64 = 0;
    var second: i64 = 0;
    let deadline = clock_ns() + 9000000000;
    while clock_ns() < deadline {
        // Wait for the launch recovery before starting the aerial string.
        let tap = sent >= 0 && sent < buttons.len && (sent != 1 || first == 1 && a.state[left + 4] <= 1);
        if !tap { sleep_ms(10); }
        let held = if sent < 0 { duel::DASH | 2 } else { 0 };
        if tap {
            if !aerial_read(a, first, 5, buttons[sent]) { return false; }
            sent += 1;
        } else if !aerial_read(a, first, 0, held) { return false; }
        if !aerial_read(b, second, 0, 0) { return false; }
        // Catch the older reader up immediately. Never replay a key-down.
        while a.state[tick] != b.state[tick] {
            if clock_ns() >= deadline { return aerial_error(a, first, str("could not align with P2 tick ", b.state[tick])); }
            if a.state[tick] < b.state[tick] {
                if !aerial_read(a, first, 0, held) { return false; }
            } else if !aerial_read(b, second, 0, 0) { return false; }
        }
        if a.state[1] == 1 && b.state[1] == 1 { continue; }
        // Compare every field except seat ownership on each shared tick.
        for i in 1..match_state::PACKET {
            if a.state[i] != b.state[i] { return aerial_error(a, first, str("mismatch at field ", i, ", P1 ", a.state[i], ", P2 ", b.state[i])); }
        }
        if sent < 0 && a.state[right] - a.state[left] <= 120 { sent = 0; }
        if first == 6 && second == 6 && a.state[left + 7] == 0 && a.state[right + 7] == 0 {
            if !link::request(b, 2, 0) || !link::request(a, 2, 0) { return aerial_error(a, first, "leave failed"); }
            return true;
        }
    }
    return aerial_error(a, first, str("timeout, sent ", sent, ", P2 verified hits ", second));
}

fn run_host<Exercise: fn(i32) -> bool>() -> bool {
    let argv = args();
    assert(argv.len == 4);
    let probe = net::listen_tcp("127.0.0.1", 0);
    assert(probe > 0);
    let port = net::local_port(probe);
    net::close(probe);
    var cmd: u8[>..] = [];
    format(cmd, argv[1], "\0", argv[2], "\0", argv[3], "\0", "127.0.0.1\0", port, "\0localhost\0");
    let pid = proc_spawn_ex(cmd, "", "", true, "", true, false);
    if pid < 0 { print("LAN host spawn failed on port ", port); return false; }
    let passed = Exercise(port);
    let _ = proc_kill(pid, 15);
    let _ = proc_wait(pid);
    proc_close(pid);
    if !passed { print("LAN host test failed on port ", port); flush_stdout(); }
    return passed;
}

fn main() {
    protocol();
    projectile_roundtrip();
    assert(run_host(desktop_pair));
    print("ok desktop pair, dash hit, turn, burst, knockdown, recovery, no PK drops and return to waiting");
    assert(run_host(slide_pair));
    print("ok LAN P2 running S+J slide, matching lane and single damage event on both clients");
    assert(run_host(aerial_pair));
    print("ok LAN Zhao Yun launch, five airborne strikes, knockdown and landing on both clients");
    assert(run_host(exercise));
    print("ok LAN host, two clients, spectator, synchronized result and rematch");
}
