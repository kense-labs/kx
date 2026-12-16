import games.arena.domain.agility;
import games.arena.domain.technique;
import games.arena.domain.spin;
import games.arena.domain.projectile;
import games.arena.domain.advance;
import engine.domain.input;
import gfx;
import games.arena.interfaces.controls;
import games.arena.domain.duel;

fn key(name: const u8[:], down: bool) {
    assert(gfx::inject_key(name, down));
}

fn tap(name: const u8[:]) { key(name, true); key(name, false); }

fn sample(pending: i64[>..]&, held: i64&, now: i64, face: i64 = 1, boosted: bool = false) {
    assert(gfx::frame());
    controls::input_events(pending, held, now, face, boosted);
}

fn guard_input() {
    controls::reset();
    var pending: i64[>..] = [16];
    var held:    i64      = 0;
    var channel = input::Channel { .. };
    // Even a press and release between two frames must reach the host
    // as a held mask. A queued attack cannot take the packet's place.
    tap("I"); tap("L");
    sample(pending, held, 1000);
    assert(pending.len == 0 && held == 128);
    sample(pending, held, 1050);
    assert(input::submit(channel, 1, held, 1050));
    assert(input::sample(channel, 1100, 500) == 128);
    sample(pending, held, 1119);
    assert(pending.len == 0 && held == 128);
    sample(pending, held, 1120);
    assert(held == 0);
    assert(input::submit(channel, 2, held, 1120));
    assert(input::sample(channel, 1150, 500) == 0);

    key("I", true);
    sample(pending, held, 1200);
    key("I", false);
    sample(pending, held, 1217);
    assert(held == 128);
    key("A", true);
    sample(pending, held, 1300);
    assert(held == 129 && pending.len == 0);
    key("A", false);
    sample(pending, held, 1320);
    assert(held == 0);

    key("I", true);
    sample(pending, held, 1400);
    key("D", true); tap("J");
    sample(pending, held, 2000);
    assert(held == 130 && pending.len == 0);
    key("D", false); key("I", false); key("S", true); tap("K"); key("S", false);
    sample(pending, held, 2010);
    assert(held == 0 && pending[..] == [duel::CROUCH_KEYS]);
    pending.clear();

    // Neither a buffered tap nor a key still down may arm the next round.
    key("I", true);
    sample(pending, held, 2100);
    controls::reset();
    sample(pending, held, 2110);
    assert(held == 0 && pending.len == 0);
    key("I", false); tap("I");
    sample(pending, held, 2120);
    assert(held == 128);
    assert(gfx::inject_focus(false));
    assert(gfx::inject_focus(true));
    sample(pending, held, 2130);
    assert(held == 0 && pending.len == 0);
}

fn extended_motions() {
    for i in 2 {
        controls::reset();
        var pending: i64[>..] = [];
        var held:    i64      = 0;
        let face = if i % 2 == 0 { 1 } else { -1 };
        let front = ["D", "A"][i];
        let back = ["A", "D"][i];
        let up = "W";
        let down = "S";
        // Discrete taps, including repeated directions in one sample.
        tap(down); tap(front); tap(up); tap("J");
        tap(up); tap(down); tap(down); tap("J");
        tap(up); tap(down); tap(up); tap(down); tap("J");
        tap("J");
        sample(pending, held, 100, face);
        assert(held == 0 && pending[..] == [technique::RISE, technique::DRIVE, technique::DRIVE, 16]);
        pending.clear();
        // An overlapping prefix still works on its own.
        tap(down); tap(front); tap("J");
        tap(down); tap(up); tap("J");
        tap(up); tap(down); tap("J");
        tap(back); tap(front); tap("L");
        sample(pending, held, 200, face);
        assert(pending[..] == [technique::DOWN_FORWARD, technique::RISE, technique::REVERSE, spin::BUTTON]);
        pending.clear();

        // Roll from down through forward to up. The actor may change
        // facing during the command. Both timing limits are inclusive.
        key(down, true);
        sample(pending, held, 300, face);
        key(front, true); key(down, false);
        sample(pending, held, 560, -face);
        key(up, true); key(front, false);
        sample(pending, held, 790, -face);
        tap("J"); key(up, false);
        sample(pending, held, 950, -face);
        assert(held == 0 && pending[..] == [technique::RISE]);
        pending.clear();

        key(up, true); key(down, true); key(up, false);
        sample(pending, held, 1100, face);
        key(down, false); key(down, true); tap("J"); key(down, false);
        sample(pending, held, 1230, face);
        assert(held == 0 && pending[..] == [technique::DRIVE]);
        pending.clear();
        key(up, true); key(down, true); key(up, false);
        sample(pending, held, 1400, face);
        key(up, true); key(down, false);
        sample(pending, held, 1580, face);
        key(down, true); key(up, false); tap("J"); key(down, false);
        sample(pending, held, 1710, face);
        assert(held == 0 && pending[..] == [technique::DRIVE]);
    }
}

fn zhao_commands() {
    for face in [-1, 1] {
        for last in ["W", if face > 0 { "D" } else { "A" }] {
            controls::reset();
            var pending: i64[>..] = [];
            var held:    i64      = 0;
            tap("W"); sample(pending, held, 100, face);
            tap("S"); sample(pending, held, 300, -face);
            tap(last); sample(pending, held, 590, -face);
            tap("J"); sample(pending, held, 750, -face);
            assert(held == 0 && pending[..] == [if last == "W" { technique::RISE } else { technique::DRIVE }]);
        }
    }
    controls::reset();
    var q: i64[>..] = []; var h: i64 = 0;
    // An unrelated key must neither impersonate forward nor disturb W S.
    tap("W"); tap("S"); tap("F"); tap("J");
    sample(q, h, 800);
    assert(q[..] == [technique::REVERSE] && h == 0);
    q.clear();
    tap("F"); tap("J"); tap("W"); tap("S"); tap("F");
    sample(q, h, 900); tap("J"); sample(q, h, 1061);
    assert(q[..] == [16, 16] && h == 0);
}
fn interrupted_motions() {
    controls::reset();
    var pending: i64[>..] = [];
    var held:    i64      = 0;
    tap("W"); tap("S"); tap("W"); tap("J");
    tap("S"); tap("D"); tap("A"); tap("J");
    tap("S"); tap("D"); tap("W"); tap("L"); tap("J");
    sample(pending, held, 100);
    assert(pending[..] == [technique::RISE, 16, 512, 16]);
    pending.clear();
    tap("W"); tap("S"); tap("L"); tap("S"); tap("J");
    tap("S"); tap("D"); tap("K"); tap("W"); tap("J");
    sample(pending, held, 200);
    assert(pending[..] == [512, 16, 32, 16]);
    pending.clear();
    tap("S"); tap("D");
    sample(pending, held, 300);
    tap("W");
    sample(pending, held, 791);
    tap("J");
    sample(pending, held, 951);
    assert(pending[..] == [16]); // 651 ms total.
    pending.clear();
    tap("W"); tap("S"); tap("S");
    sample(pending, held, 1000);
    tap("J");
    sample(pending, held, 1161);
    assert(pending[..] == [16]); // 161 ms after the last direction.
    pending.clear();
    tap("S"); tap("D"); tap("I");
    sample(pending, held, 1250);
    tap("W"); tap("J");
    sample(pending, held, 1370);
    assert(held == 0 && pending[..] == [16]);
    pending.clear();
    // A stale down press must not eat the start of a fresh up-down.
    tap("S");
    sample(pending, held, 1500);
    tap("W");
    sample(pending, held, 1781);
    tap("S"); tap("J");
    sample(pending, held, 1850);
    assert(pending[..] == [technique::REVERSE]);
}

fn commands() {
    var held:    i64      = 0;
    var pending: i64[>..] = [];
    for i in 2 {
        controls::reset();
        let face = if i == 0 { 1 } else { -1 };
        let front = ["D", "A"][i];
        let back = ["A", "D"][i];
        key("S", true); tap("J"); key("S", false);
        key("S", true); key(front, true); key("S", false); tap("J"); key(front, false);
        tap("S"); tap("W"); tap("J"); tap("J");
        sample(pending, held, 100, face);
        assert(held == 0 && pending[..] == [24, technique::DOWN_FORWARD, technique::RISE, 16]);
        pending.clear();
        tap("W"); tap("S"); tap("J");
        tap("S"); tap("W"); tap("L");
        tap(back); tap(front); tap("L");
        sample(pending, held, 300, face);
        assert(pending[..] == [technique::REVERSE, duel::SUPER, spin::BUTTON]);
        pending.clear();

        // Facing belongs to the first direction, even after a turn.
        tap(back);
        sample(pending, held, 700, face, true);
        tap(front); tap("J");
        sample(pending, held, 785, -face, true);
        assert(pending[..] == [64]);
        pending.clear();
        tap(back); tap(front); tap("J");
        tap("S"); tap(front); tap("L"); tap("J");
        sample(pending, held, 1100, face);
        assert(pending[..] == [16, 512, 16]);
        pending.clear();
        tap("S"); tap("W");
        sample(pending, held, 1200, face);
        tap("J");
        sample(pending, held, 1500, face);
        assert(pending[..] == [16]);
        pending.clear();
    }
}

fn helpers() {
    controls::reset();
    var held:    i64      = 0;
    var pending: i64[>..] = [];
    key("W", true); tap("K"); tap("L"); key("W", false);
    key("S", true); tap("K"); tap("L"); key("S", false);
    tap("K"); tap("L");
    sample(pending, held, 150);
    assert(held == 0 && pending[..] == [advance::BUTTON, 1024, duel::CROUCH_KEYS, projectile::BUTTON, 32, 512]);
    pending.clear();
    for i in 2 {
        let dir = ["A", "D"][i];
        key(dir, true); key("W", true); tap("K"); key("W", false); key(dir, false);
        sample(pending, held, 450 + i * 300);
        assert(held == 0 && pending[..] == [advance::BUTTON | (i + 1)]);
        pending.clear();
    }
    // Hold either side of an I chord first, then release cleanly.
    for i in 2 {
        let now = 1400 + i * 1000;
        let first = ["S", "I"][i];
        let second = ["I", "S"][i];
        key(first, true);
        sample(pending, held, now);
        key(second, true);
        sample(pending, held, now + 30);
        assert(held == duel::CHARGE && pending.len == 0);
        sample(pending, held, now + 300);
        assert(held == duel::CHARGE && pending.len == 0);
        key(first, false); key(second, false);
        sample(pending, held, now + 350);
        assert(held == 0 && pending.len == 0);
        let a = ["W", "I"][i];
        let b = ["I", "W"][i];
        key(a, true);
        sample(pending, held, now + 500);
        key(b, true);
        sample(pending, held, now + 530);
        assert(pending[..] == [duel::BURST] && (held & 128) == 0);
        pending.clear();
        sample(pending, held, now + 680);
        assert(pending.len == 0);
        key(a, false); key(b, false);
        sample(pending, held, now + 710);
        assert(held == 0 && pending.len == 0);
    }
}

fn chords() {
    var held:    i64      = 0;
    var pending: i64[>..] = [];
    for i in 4 {
        let a = ["J", "K", "J", "L"][i];
        let b = ["K", "J", "L", "J"][i];
        for direction in 4 {
            controls::reset();
            let dir = ["", "A", "D", "W"][direction];
            if direction != 0 { key(dir, true); }
            key(a, true);
            sample(pending, held, 200);
            assert(pending.len == 0);
            if direction != 0 { key(dir, false); }
            sample(pending, held, 222);
            assert(pending.len == 0 && held == 0);
            key(b, true);
            sample(pending, held, 200 + controls::CHORD);
            let expected = if i < 2 { agility::BUTTON | [0, 1, 2, 4][direction] } else { 64 };
            assert(pending[..] == [expected]);
            pending.clear();
            key(b, false); key(a, false);
            sample(pending, held, 390);
            assert(held == 0 && pending.len == 0);
        }
        // One millisecond outside the chord window yields two attacks.
        controls::reset();
        key(a, true);
        sample(pending, held, 500);
        tap(b); key(a, false);
        sample(pending, held, 501 + controls::CHORD);
        assert(pending[..] == [[16, 32, 16, 512][i], [32, 16, 512, 16][i]]);
        pending.clear();
    }
    // A same-frame chord and adjacent released taps remain distinct.
    key("J", true); tap("K"); key("J", false);
    key("L", true); tap("J"); key("L", false);
    tap("J"); tap("K"); tap("L");
    sample(pending, held, 880);
    assert(pending[..] == [agility::BUTTON, 64, 16, 32, 512]);
    pending.clear();
    key("J", true);
    sample(pending, held, 1000);
    assert(pending.len == 0);
    assert(gfx::inject_focus(false));
    assert(gfx::inject_focus(true));
    key("J", false);
    sample(pending, held, 1030);
    sample(pending, held, 1100);
    assert(pending.len == 0 && held == 0);
}

fn retired_keys() {
    controls::reset();
    var held:    i64      = 0;
    var pending: i64[>..] = [];
    for name in ["Up", "Down", "Left", "Right", "Space", "Left Shift", "Right Shift", "F", "Q", "U", "O", "P", "H", "C", "Z", "X", "V", "R", "E", "Y"] {
        key(name, true);
        sample(pending, held, 1000);
        assert(held == 0 && pending.len == 0);
        key(name, false);
        sample(pending, held, 1050);
        assert(held == 0 && pending.len == 0);
    }
    key("Left Shift", true); key("D", true); tap("J");
    sample(pending, held, 1200);
    assert(held == 2 && pending[..] == [18]);
    key("Left Shift", false); key("D", false);
    sample(pending, held, 1240);
}

fn held_sprint(direction: const u8[:], bit: i64) {
    let face = if bit == 1 { -1 } else { 1 };
    let run = bit | duel::DASH;
    for scenario in 6 {
        controls::reset();
        var held:    i64      = 0;
        var pending: i64[>..] = [];
        tap(direction);
        sample(pending, held, 100, face);
        key(direction, true);
        sample(pending, held, 240, face);
        assert(held == run && pending.len == 0);
        let low = scenario >= 2;
        if scenario == 5 { key(direction, false); }
        if low && scenario != 3 {
            key("S", true);
            sample(pending, held, 350, face);
            assert(held == (if scenario == 5 { 8 } else { run | 8 }) && pending.len == 0);
        }
        // Releasing direction just before pressing J during a diagonal
        // run retains the same forward slide for a single attack.
        if scenario == 4 { key(direction, false); }
        let attack = if scenario == 1 { "L" } else { "J" };
        key(attack, true);
        sample(pending, held, 400, face);
        if scenario == 3 {
            key("S", true);
            sample(pending, held, 440, face);
        }
        assert(pending.len == 0 && (held & 8) == 0);
        key(attack, false);
        if low { key("S", false); }
        if scenario < 4 { key(direction, false); }
        sample(pending, held, 445, face);
        let code = if low { 24 } else { if scenario == 1 { 512 } else { 16 } };
        assert(pending[..] == [run | code] && held == 0);
    }
}

fn released_sprint(direction: const u8[:], bit: i64, attack: const u8[:], code: i64) {
    controls::reset();
    var held:    i64      = 0;
    var pending: i64[>..] = [];
    let face = if bit == 1 { -1 } else { 1 };
    tap(direction);
    assert(gfx::frame());
    controls::input_events(pending, held, 3000, face);
    key(direction, true);
    assert(gfx::frame());
    controls::input_events(pending, held, 3160, face);
    assert(held == (bit | duel::DASH));
    key(direction, false);
    assert(gfx::frame());
    controls::input_events(pending, held, 3180, face);
    assert(held == 0 && pending.len == 0);
    // Preserve one attack on the final millisecond of the grace period.
    tap(attack); tap(attack);
    assert(gfx::frame());
    controls::input_events(pending, held, 3320, face);
    assert(pending[..] == [bit | duel::DASH | code, code] && held == 0);
    pending.clear();
    // Press, release and attack between samples must retain their order.
    tap(direction); tap(direction); tap(attack);
    assert(gfx::frame());
    controls::input_events(pending, held, 3600, face);
    assert(pending[..] == [bit | duel::DASH | code] && held == 0);
    pending.clear();
    // A strike started during the run already consumed its direction.
    tap(direction); key(direction, true); tap(attack);
    assert(gfx::frame());
    controls::input_events(pending, held, 3950, face);
    key(direction, false); tap(attack);
    assert(gfx::frame());
    controls::input_events(pending, held, 3980, face);
    assert(pending[..] == [bit | duel::DASH | code, code] && held == 0);
}

fn cancel_sprint() {
    var held:    i64      = 0;
    var pending: i64[>..] = [];
    for scenario in 7 {
        controls::reset();
        pending.clear();
        tap("D"); tap("D");
        assert(gfx::frame());
        let now = 5000 + scenario * 500;
        controls::input_events(pending, held, now);
        assert(held == 0 && pending.len == 0);
        if scenario == 0 { tap("A"); }
        if scenario == 1 { tap("I"); }
        if scenario == 2 { controls::reset(); }
        if scenario == 3 {
            assert(gfx::inject_focus(false));
            assert(gfx::inject_focus(true));
        }
        if scenario == 4 { key("S", true); tap("L"); key("S", false); }
        if scenario == 5 { key("S", true); }
        tap("J");
        if scenario == 5 { key("S", false); }
        assert(gfx::frame());
        controls::input_events(pending, held, now + (if scenario == 6 { 141 } else { 10 }));
        if scenario == 1 {
            assert(held == 128 && pending.len == 0);
            tap("J");
            sample(pending, held, now + 130);
            assert(held == 0 && pending[..] == [16]);
        }
        else if scenario == 4 { assert(pending[..] == [projectile::BUTTON, 16]); }
        else if scenario == 5 { assert(pending[..] == [duel::DASH | 2 | 24]); }
        else { assert(pending[..] == [16]); }
    }
    controls::reset();
}

fn crouch_input() {
    controls::reset();
    var held:    i64      = 0;
    var pending: i64[>..] = [];
    key("S", true);
    sample(pending, held, 100);
    assert(held == 8 && pending.len == 0);
    for i in 2 {
        let dir = ["A", "D"][i];
        key(dir, true);
        sample(pending, held, 450 + i * 350);
        assert(held == 9 + i && pending.len == 0);
        key(dir, false);
        sample(pending, held, 500 + i * 350);
        assert(held == 8 && pending.len == 0);
    }
    key("S", false);
    sample(pending, held, 1000);
    assert(held == 0 && pending.len == 0);
    for i in 2 {
        let a = if i == 0 { "S" } else { "K" };
        let b = if i == 0 { "K" } else { "S" };
        let t = 1100 + i * 500;
        key(a, true); sample(pending, held, t);
        key(b, true); sample(pending, held, t + 40);
        assert(held == duel::CROUCH_KEYS && pending.len == 0);
        sample(pending, held, t + 300);
        assert(held == duel::CROUCH_KEYS && pending.len == 0);
        key(b, false); sample(pending, held, t + 320);
        assert(held == (if i == 0 { 8 } else { 0 }) && pending.len == 0);
        key(a, false); sample(pending, held, t + 350);
        assert(held == 0 && pending.len == 0);
    }
}

fn main() {
    assert(gfx::open_headless(64, 64, 0));
    defer gfx::close();
    assert(gfx::inject_focus(true));
    commands();
    guard_input();
    extended_motions();
    zhao_commands();
    interrupted_motions();
    helpers();
    chords();
    retired_keys();
    crouch_input();
    for i in 2 {
        let direction = ["A", "D"][i];
        held_sprint(direction, i + 1);
        released_sprint(direction, i + 1, "J", 16);
        released_sprint(direction, i + 1, "L", 512);
    }
    cancel_sprint();
    print("ok eight-key controls, both facings, charge and burst, J+K and J+L chords, guard taps, air and ground motions, running strikes and slides, focus loss and disabled legacy keys");
}
