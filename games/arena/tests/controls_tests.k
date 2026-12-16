import games.arena.domain.technique;
import games.arena.domain.spin;
import games.arena.domain.projectile;
import games.arena.domain.advance;
import gfx;
import games.arena.interfaces.controls;
import games.arena.domain.duel;

fn key(name: const u8[:], down: bool) {
    assert(gfx::inject_key(name, down));
}

fn tap(name: const u8[:]) { key(name, true); key(name, false); }

fn commands() {
    var held:    i64      = 0;
    var pending: i64[>..] = [];
    key("O", true); key("P", true); key("C", true);
    assert(gfx::frame());
    controls::input_events(pending, held, 10);
    assert(held == duel::CHARGE && pending.len == 2 && pending[0] == duel::BURST && pending[1] == duel::TURN);
    pending.clear();
    assert(gfx::frame());
    controls::input_events(pending, held, 42);
    assert(held == duel::CHARGE && pending.len == 0);
    key("O", false); key("P", false); key("C", false);
    key("S", true); tap("J"); key("S", false);
    key("S", true); key("D", true); key("S", false); tap("J"); key("D", false);
    tap("S"); tap("W"); tap("J"); tap("J");
    assert(gfx::frame());
    controls::input_events(pending, held, 60);
    assert(held == 0 && pending.len == 4 && pending[0] == 24 && pending[1] == technique::DRIVE && pending[2] == technique::RISE && pending[3] == 16);
    pending.clear();
    tap("Down"); tap("Left"); tap("J");
    tap("Down"); tap("Up"); tap("J");
    assert(gfx::frame());
    controls::input_events(pending, held, 400, -1, false);
    assert(pending.len == 2 && pending[0] == technique::DRIVE && pending[1] == technique::RISE);
    pending.clear();
    tap("Up"); tap("Down"); tap("J");
    tap("Down"); tap("Up"); tap("U"); tap("Z"); tap("X"); tap("V");
    assert(gfx::frame());
    controls::input_events(pending, held, 500, -1, false);
    assert(pending[..] == [technique::REVERSE, duel::SUPER, technique::RISE, technique::DRIVE, technique::REVERSE]);
    pending.clear();
    tap("D"); tap("A"); tap("U"); tap("R");
    assert(gfx::frame());
    controls::input_events(pending, held, 590, -1, false);
    assert(pending[..] == [spin::BUTTON, spin::BUTTON]);
    pending.clear();
    tap("E"); key("D", true); tap("E"); key("D", false); tap("J"); tap("Y");
    assert(gfx::frame());
    controls::input_events(pending, held, 640, 1, false);
    assert(pending[..] == [advance::BUTTON, advance::BUTTON | 2, 16, projectile::BUTTON]);
    pending.clear();
    // The back tap turns the actor before the next sample.
    tap("A");
    assert(gfx::frame());
    controls::input_events(pending, held, 700, 1, true);
    tap("D"); tap("J");
    assert(gfx::frame());
    controls::input_events(pending, held, 785, -1, true);
    assert(pending.len == 1 && pending[0] == 64);
    pending.clear();
    tap("D"); tap("A"); tap("J");
    tap("S"); tap("A"); tap("U"); tap("J");
    assert(gfx::frame());
    controls::input_events(pending, held, 810, -1, true);
    assert(pending.len == 3 && pending[0] == 64 && pending[1] == 512 && pending[2] == 16);
    pending.clear();
    tap("A"); tap("D"); tap("J");
    tap("S"); tap("D"); tap("H"); tap("J");
    assert(gfx::frame());
    controls::input_events(pending, held, 1100, 1, false);
    assert(pending.len == 3 && pending[0] == 16 && pending[1] == 1024 && pending[2] == 16);
    pending.clear();
    tap("S"); tap("W");
    assert(gfx::frame());
    controls::input_events(pending, held, 1200);
    tap("J");
    assert(gfx::frame());
    controls::input_events(pending, held, 1500);
    assert(pending.len == 1 && pending[0] == 16);
    key("Space", true); tap("J");
    assert(gfx::frame());
    controls::input_events(pending, held, 1550);
    assert(held == 128 && pending.len == 0);
    key("Space", false);
    controls::reset();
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
        tap("Right"); tap("Right");
        assert(gfx::frame());
        let now = 5000 + scenario * 500;
        controls::input_events(pending, held, now);
        assert(held == 0 && pending.len == 0);
        if scenario == 0 { tap("Left"); }
        if scenario == 1 { tap("Space"); }
        if scenario == 2 { controls::reset(); }
        if scenario == 3 {
            assert(gfx::inject_focus(false));
            assert(gfx::inject_focus(true));
        }
        if scenario == 4 { tap("Y"); }
        if scenario == 5 { key("Down", true); }
        tap("J");
        if scenario == 5 { key("Down", false); }
        assert(gfx::frame());
        controls::input_events(pending, held, now + (if scenario == 6 { 141 } else { 30 }));
        if scenario == 4 { assert(pending[..] == [projectile::BUTTON, 16]); }
        else if scenario == 5 { assert(pending[..] == [24]); }
        else { assert(pending[..] == [16]); }
    }
    controls::reset();
}

fn main() {
    assert(gfx::open_headless(64, 64, 0));
    defer gfx::close();
    assert(gfx::inject_focus(true));
    commands();
    let directions: const u8[:][4] = ["Left", "Right", "A", "D"];
    for i in directions.len {
        released_sprint(directions[i], i % 2 + 1, "J", 16);
        released_sprint(directions[i], i % 2 + 1, "U", 512);
    }
    cancel_sprint();
    var held:    i64      = 0;
    var pending: i64[>..] = [];
    key("D", true); key("D", false);
    assert(gfx::frame());
    controls::input_events(pending, held, 2000);
    key("D", true); key("J", true); key("J", false);
    assert(gfx::frame());
    controls::input_events(pending, held, 2190);
    assert(held == (2 | duel::DASH));
    assert(pending.len == 1 && pending[0] == (18 | duel::DASH));
    pending.clear();
    key("D", false);
    key("J", true); key("J", false);
    key("U", true); key("U", false);
    key("U", true); key("U", false);
    key("L", true); key("L", false);
    assert(gfx::frame());
    controls::input_events(pending, held, 2220);
    assert(pending.len == 4 && pending[0] == 16 && pending[1] == 512 && pending[2] == 512 && pending[3] == 64);
    pending.clear();
    key("Left Shift", true); key("Left", true); key("U", true);
    assert(gfx::frame());
    controls::input_events(pending, held, 2600);
    assert(pending.len == 1 && pending[0] == (513 | duel::DASH));
    assert(gfx::inject_focus(false));
    assert(gfx::frame());
    controls::input_events(pending, held, 2700);
    assert(pending.len == 0 && held == 0);
    print("ok desktop inputs, charge, burst, facing, command motions, guard, sprint, released slides on both sides, combos and focus loss");
}
