// Desktop composition root. The host owns time, admission and simulation.
// This process owns the native window, audio and unacknowledged key events.
import games.arena.application.snapshot;
import gfx;
import audio;
import ui;
import os;
import net;
import games.arena.interfaces.desktop_link;
import games.arena.presentation.motion;
import games.arena.domain.duel;
import games.arena.domain.advance;
import games.arena.presentation.screen;
import games.arena.presentation.sound;
import games.arena.interfaces.controls;

fn send(client: link::Client&, pending: i64[>..]&, held: i64, now: i64) -> bool {
    if pending.len == 0 { return link::begin(client, 0, held, now); }
    if !link::begin(client, 5, pending[0], now) { return false; }
    for i in 1..pending.len { pending[i - 1] = pending[i]; }
    pending.resize(pending.len - 1, 0);
    true
}

fn main() {
    let argv = args();
    let smoke = argv.len > 1 && argv[1] == "--smoke";
    let alternate = smoke && argv.len > 3 && argv[3] == "--alternate";
    // Exercise the same packaged client offscreen while a player is active.
    let offscreen = smoke && argv[argv.len - 1] == "--offscreen";
    let dir = resource_dir();
    assert(chdir(dir));
    assert(setenv("KRUN_KNIX_BIN", str(dir, "knix")));
    if offscreen { assert(gfx::open_headless(1440, 1080, 0)); }
    else if !gfx::open("三国 · 风云再起", 1440, 1080, gfx::WINDOW_RESIZABLE) { print(gfx::error()); return; }
    defer gfx::close();
    screen::init();
    sound::init();
    defer sound::close();
    var client = link::Client { .. };
    if smoke { client.port = 19865; sound::enabled = argv.len > 2 && argv[2] == "--audio"; }
    if alternate { client.choice = 10; client.arena = 4; }
    sound::play(4);
    defer link::disconnect(client);
    var local: u8[>..] = [];
    if !net::outbound_ip(local) { local.append("127.0.0.1"); }
    var cursor: i64 = 0;
    var editing = false;
    var help = false;
    var auto = false;
    var menuAt: i64 = -1;
    var latch = false;
    var failed = false;
    var result_seen = false;
    var next: i64    = 0;
    var last: i64    = 0;
    var tick: i64    = -1;
    var pos:  i64[4] = [0; 4];
    var previous = pos;
    var actors:   motion::Track[2] = [motion::Track { .. }; 2];
    var ending:   i64              = 0;
    var held:     i64              = 0;
    var pending:  i64[>..]         = [];
    var moved:    i64              = 0;
    var moveName: i64              = -1;
    var finishing = false;
    var until: i64 = 0;
    var frame: i64 = 0;
    var shot:  i64 = 0;
    var combo_sent = false;
    var finisher = false;
    var heard = false;
    var playFrames: i64 = 0;
    var playStart:  i64 = 0;
    let begin = clock_ns() / 1000000;
    while gfx::frame() {
        let now = clock_ns() / 1000000;
        frame += 1;
        if smoke && now - begin > 36000 { print("timeout ", shot, " ", tick); break; }
        let viewport = gfx::screen_size();
        let scale = if viewport.x * 3 < viewport.y * 4 { viewport.x / 960.0 } else { viewport.y / 720.0 };
        if scale <= 0.0 { continue; }
        let scale32 = scale as! f32;
        screen::ox = (((viewport.x / scale) - 960.0) * 0.5) as! i64;
        screen::oy = (((viewport.y / scale) - 720.0) * 0.5) as! i64;
        let inBattle = client.state.len > 0 && client.state[1] == 2;
        let openMenu = gfx::key_down("A") && gfx::key_down("D");
        if !openMenu { menuAt = -1; latch = false; }
        if openMenu && menuAt < 0 { menuAt = now; }
        let menuBefore = help;
        if !smoke && !help && !editing && ((inBattle && openMenu && !latch && now - menuAt >= 400) ||
            (client.state.len == 0 && gfx::key_pressed("L"))) {
            help = true; latch = true; held = 0; pending.clear(); controls::reset();
        }
        let confirm = !smoke && !menuBefore && !help && gfx::key_pressed("J");
        if menuBefore {
            if gfx::key_pressed("J") { help = false; }
            if gfx::key_pressed("W") { sound::music = !sound::music; }
            if gfx::key_pressed("S") { sound::enabled = !sound::enabled; sound::silence(); sound::play(0); }
            if gfx::key_pressed("I") { let _ = gfx::set_fullscreen(!gfx::fullscreen()); }
            if inBattle && !openMenu && gfx::key_pressed("A") { auto = !auto; help = false; }
            if inBattle && gfx::key_pressed("L") && client.state[0] == 1 && client.state[client.state.len - 1] > 0 {
                let _ = link::request(client, 6, 0); help = false; auto = false;
            }
        }
        if !smoke && gfx::key_pressed("K") && (!inBattle || menuBefore) {
            if editing { editing = false; }
            else if client.state.len > 0 {
                link::disconnect(client); pending.clear(); held = 0; controls::reset(); sound::silence();
                tick = -1; auto = false;
            } else if !help { break; }
            help = false; failed = false; continue;
        }
        if client.state.len == 0 && !help && !menuBefore {
            var go = false;
            if editing {
                if gfx::key_pressed("A") && client.address.len > 0 { client.address.resize(client.address.len - 1, 0); }
                if gfx::key_pressed("D") && client.address.len < 15 { client.address.push(48); }
                if gfx::key_pressed("W") || gfx::key_pressed("S") {
                    if client.address.len == 0 { client.address.push(48); }
                    let at = client.address.len - 1;
                    let old = if client.address[at] == 46 { 10 } else { (client.address[at] as i64) - 48 };
                    let n = (old + (if gfx::key_pressed("W") { 1 } else { 10 })) % 11;
                    client.address[at] = if n == 10 { 46 } else { (n + 48) as u8 };
                }
                if gfx::key_pressed("L") {
                    client.address.clear();
                    for b in gfx::clipboard() { if ((b >= 48 && b <= 57) || b == 46) && client.address.len < 15 { client.address.push(b); } }
                }
                go = confirm && client.address.len > 0;
            } else {
                if !smoke && gfx::key_pressed("W") { cursor = (cursor + 2) % 3; sound::play(0); }
                if !smoke && gfx::key_pressed("S") { cursor = (cursor + 1) % 3; sound::play(0); }
                if confirm || (smoke && frame == 6) {
                    if cursor == 2 { editing = true; client.address.clear(); client.address.push(48); }
                    else { go = true; }
                }
            }
            if go {
                failed = !link::enter(client, cursor != 2, cursor == 0);
                if !failed { auto = false; editing = false; next = 0; last = now; result_seen = false; tick = -1; }
            }
        }
        if smoke && frame == 12 { assert(link::request(client, 6, 0)); }
        if client.state.len > 0 {
            if link::poll(client, now) == 1 { last = now; }
            if client.state[0] == 0 || now - last > 2200 {
                link::disconnect(client); failed = true; pending.clear(); sound::silence(); continue;
            }
            let phase = client.state[1];
            let slot = client.state[0];
            if slot == 2 { client.arena = client.state[3]; }
            if phase == 0 && client.state[8] == 0 { client.ready = false; }
            if phase == 3 && !result_seen && now - ending >= 620 && confirm { result_seen = true; client.ready = false; sound::silence(); }
            else if (phase == 0 || result_seen) && client.state[8] == 1 {
                let old = client.choice;
                if !smoke && !client.ready && !help {
                    var step: i64 = 0;
                    if gfx::key_pressed("A") { step = -1; }
                    if gfx::key_pressed("D") { step = 1; }
                    if gfx::key_pressed("W") || gfx::key_pressed("S") { step = 5; }
                    client.choice = old / 10 * 10 + (old % 10 + step + 10) % 10;
                    if gfx::key_pressed("L") { client.choice = (old + 10) % 40; }
                    if slot == 1 && gfx::key_pressed("I") { client.arena = (client.arena + 1) % duel::STAGES; }
                    if old != client.choice { sound::play(0); next = 0; }
                }
                if confirm || (smoke && frame == 28) {
                    client.ready = !client.ready;
                    sound::play(4); next = 0;
                }
            }
            if phase == 2 {
                if help || menuBefore { held = 0; pending.clear(); controls::reset(); }
                else if auto { held = 256; }
                else if !smoke {
                    let status = match_state::status(slot - 1);
                    let actor = match_state::actor(slot - 1);
                    if duel::committed(client.state[actor + 6], client.state[actor + 4]) {
                        controls::reset(); pending.clear(); held = 0;
                    } else { controls::input_events(pending, held, now, if client.state[status] == 2 { -1 } else { 1 }, client.state[status + 1] > 0); }
                }
                if smoke {
                    if playStart == 0 { playStart = now; }
                    playFrames += 1;
                    let gap = duel_distance(client.state[match_state::LEFT], client.state[match_state::RIGHT]);
                    held = 0;
                    if !combo_sent && gap > 115 { held = if gap > 190 { 2 | duel::DASH } else { 2 }; }
                    else if !combo_sent {
                        if alternate { pending.append([16, 16, 18, 64]); }
                        else { pending.append([16, 512, 512, 64]); }
                        combo_sent = true;
                    } else if finisher { held = 256; }
                }
            } else { pending.clear(); held = 0; controls::reset(); auto = false; help = false; }
            if client.inflight == 0 && (now >= next || pending.len > 0) {
                if send(client, pending, held, now) {
                    next = now + (if phase == 2 { 13 } else { 52 });
                } else { next = now + 40; }
            }
            if client.state[1] == 1 || client.state[1] == 2 { result_seen = false; client.ready = false; }
        }
        let c = screen::c;
        let _ = ui::set_scale(c, scale32);
        ui::input_begin(c); ui::input_end(c);
        if ui::begin(c, "arena", screen::bounds(-5, -5, 970, 730), ui::WINDOW_NO_SCROLLBAR) {
            let s = client.state[..];
            sound::frame(s);
            if s.len == 0 { screen::start(cursor, client.address, editing, failed); }
            else if s[8] == 0 { screen::wait_room(local); }
            else if s[1] == 0 || result_seen {
                tick = -1;
                screen::select(s, client.choice, client.arena, client.ready, now);
            } else {
                if tick != s[match_state::TICK] {
                    let reset = tick < 0 || s[match_state::TICK] < tick;
                    tick = s[match_state::TICK]; moved = now; previous = pos;
                    if reset {
                        moveName = -1; ending = 0; sound::play(4);
                    }
                    for i in 2 {
                        let k = match_state::actor(i);
                        pos[i * 2] = s[k]; pos[i * 2 + 1] = s[k + 1] * 4 / 3;
                        if reset || s[k + 6] == 5 || !advance::active(s[k + 6]) && duel_distance(pos[2 * i], previous[2 * i]) > 60 { previous[2 * i] = pos[2 * i]; previous[2 * i + 1] = pos[2 * i + 1]; }
                        let mode = s[k + 6];
                        let n = s[k + 8];
                        let facing = if s[match_state::status(i)] == 1 { 1 } else { -1 };
                        let strike = motion::sample(actors[i], s[k..k + match_state::WIDTH], now, reset, facing);
                        if s[match_state::status(i) + 1] == duel::BURST_TICKS {
                            motion::burst(actors[i], if mode == 5 { previous[i * 2] + actors[i].knock } else { pos[i * 2] }, pos[i * 2 + 1], now);
                        }
                        if !reset && strike && mode == 3 {
                            finishing = s[k + 17] > 0;
                            moveName = n; until = now + 1100;
                        }
                    }
                    if !reset { motion::synchronize(actors, now); }
                    if s[1] == 3 { ending = now; }
                }
                let t = if now - moved >= 50 { 50 } else { now - moved };
                var xy = pos;
                for j in 4 { xy[j] = previous[j] + (pos[j] - previous[j]) * t / 50; }
                for i in 2 { xy[2 * i] += motion::offset(actors[i], now); }
                let shake = motion::shake(actors, now);
                // Keep the announced move stable after the hit flash expires.
                screen::battle(s, actors, xy, now, t, shake, if now < until { moveName } else { -1 }, now - ending, finishing);
            }
            if auto && !help { screen::label(480, 77, "托管", screen::jade); }
            if help {
                let fighting = s.len > 0 && s[1] == 2;
                let base = match_state::actor(if fighting && s[0] == 2 { 1 } else { 0 });
                screen::guide(if fighting { s[base + 8] } else { if s.len > 0 { client.choice } else { -1 } }, if fighting { s[base + 16] } else { 0 });
            }
            if !smoke { screen::audio_status(sound::enabled, sound::opened); }
        }
        ui::end(c);
        gfx::begin_screen(float4 { 0.0, 0.0, 0.0, 1.0 }); gfx::end_pass();
        ui::render(c); ui::clear(c);
        if smoke {
            if sound::enabled && audio::voice_position(sound::track) > 0.05 { heard = true; }
            if tick >= 0 && client.state[match_state::LEFT + 17] > 0 { finisher = true; }
            if frame == 4 || frame == 23 || (tick >= 4 && shot == 2) || (finisher && shot == 3 && now - actors[0].at >= 116) || (client.state.len > 0 && client.state[1] == 3 && now - ending >= 650) {
                assert(gfx::screenshot(str("/tmp/kx-screen-", shot, ".png")));
                shot += 1;
                if shot == 5 {
                    assert(finisher);
                    if sound::enabled {
                        print("Audio effects ", sound::played, ", soundtrack advanced ", heard);
                        assert(heard && sound::played >= 8);
                    }
                    if playStart > 0 { print("render frames ", playFrames, ", gameplay ms ", ending - playStart); }
                    print("desktop smoke passed, buffered ", if alternate { "J J forward-J J+L" } else { "J L L J+L" });
                    break;
                }
            }
        }
    }
    if smoke { link::disconnect(client); assert(shot == 5); }
}
fn duel_distance(a: i64, b: i64) -> i64 { if a < b { return b - a; } a - b }
