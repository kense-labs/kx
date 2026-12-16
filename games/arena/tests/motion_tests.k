import games.arena.presentation.zhao;
import games.arena.domain.footwork;
import games.arena.domain.technique;
import games.arena.domain.spin;
import games.arena.presentation.sequence;
import games.arena.presentation.choreography;
import games.arena.application.snapshot;
import games.arena.presentation.motion;
import games.arena.presentation.stance;
import games.arena.presentation.regalia;
import games.arena.presentation.appearance;
import games.arena.presentation.stride;
import games.arena.domain.duel;

fn flow_checks(n: i64) {
    var a = motion::Track { .. };
    var d: i64[match_state::WIDTH] = [0; match_state::WIDTH];
    d[2] = duel::MAX_HP; d[8] = n; d[6] = duel::RUN;
    let _ = motion::sample(a, d, 0, true);
    let stride = motion::flow(a, n, 83);
    assert(stride.lift > 0 && stride.trail > 0 && motion::flow(a, n, 166).lift == 0);
    // A strike takes over mid-stride without snapping to a standing pose.
    d[6] = duel::SLIDE; d[4] = 6;
    assert(motion::sample(a, d, 83, false));
    let start = motion::flow(a, n, 83);
    assert(start.forward == stride.forward && start.lift == stride.lift && start.trail == stride.trail);
    d[6] = duel::RUSH; d[4] = 5;
    assert(!motion::sample(a, d, 133, false));
    assert(a.at == 83 && a.move == duel::RUSH && motion::pose(a, n, 161) == 3);
    assert(motion::flow(a, n, 161).lift < 0);
    let before = motion::flow(a, n, 167);
    d[6] = 5; d[9] = 3;
    let _ = motion::sample(a, d, 167, false);
    assert(motion::flow(a, n, 167).lift == before.lift);
    assert(motion::flow(a, n, 232).trail == 0);
    d[6] = 0; d[7] = 1; d[9] = 0;
    let _ = motion::sample(a, d, 500, false);
    d[7] = 0;
    let _ = motion::sample(a, d, 550, false);
    assert(motion::flow(a, n, 550).lift == 0 && motion::flow(a, n, 618).lift < 0);
    assert(motion::flow(a, n, 706).lift == 0);
    // A replay or round reset must discard all momentum.
    let _ = motion::sample(a, d, 0, true);
    let idle = motion::flow(a, n, 12);
    assert(idle.forward == 0 && idle.lift == 0 && idle.trail == 0);
}

fn contact_time() {
    var pair:     motion::Track[2] = [motion::Track { .. }; 2];
    var attacker: i64[18]          = [0; 18];
    var defender: i64[18]          = [0; 18];
    attacker[0] = 350; attacker[2] = duel::MAX_HP; attacker[8] = 10;
    defender[0] = 460; defender[1] = 420; defender[2] = duel::MAX_HP; defender[8] = 16;
    let _ = motion::sample(pair[0], attacker, 0, true);
    let _ = motion::sample(pair[1], defender, 0, true, -1);
    attacker[6] = 6; attacker[4] = 8;
    defender[6] = 5; defender[2] -= 14; defender[0] += 64;
    assert(motion::sample(pair[0], attacker, 100, false));
    let _ = motion::sample(pair[1], defender, 100, false, -1);
    motion::synchronize(pair, 100);
    assert(pair[1].impact == 136 && pair[1].impactX == 439 && pair[1].impactY == 469);
    assert(motion::shake(pair, 135) == 0 && motion::shake(pair, 136) > 0);
    assert(motion::offset(pair[1], 184) == -64 && motion::offset(pair[1], 326) == 0);
    assert(motion::local(pair[0], 161) == 136 && motion::local(pair[0], 190) == 142);
    assert(motion::fall(pair[1], 83) == 0 && motion::fall(pair[1], 400) == 400);
    assert(motion::pose(pair[0], 10, 135) == 1 && motion::pose(pair[0], 10, 136) == 2);
    assert(motion::sample(pair[0], attacker, 200, true));
    assert(motion::local(pair[0], 200) == 200);
}

// The initial run and either delayed sample can produce the same hit.
// Keep one animation clock, then bridge to the next command 150 ms later.
fn running_contact(n: i64, pending: i64, delay: i64) {
    let high = pending == duel::DASH_PENDING;
    let hit = if high { duel::DASH_STRIKE } else { duel::RUSH };
    assert(sequence::visual_mode(pending) == hit && sequence::attack(pending));
    var pair: motion::Track[2]        = [motion::Track { .. }; 2];
    var a:    i64[match_state::WIDTH] = [0; match_state::WIDTH];
    var b:    i64[match_state::WIDTH] = [0; match_state::WIDTH];
    a[0] = 320; a[2] = duel::MAX_HP; a[6] = duel::RUN; a[8] = n;
    b[0] = 456; b[1] = 420; b[2] = duel::MAX_HP; b[8] = n;
    let _ = motion::sample(pair[0], a, 0, true);
    let _ = motion::sample(pair[1], b, 0, true, -1);
    for tick in delay + 1 {
        let now = 100 + tick * 50;
        a[6] = if tick == delay { hit } else { pending };
        a[4] = if tick == delay { 3 } else { 6 - tick };
        if tick == delay { a[14] = 1; b[6] = 5; b[2] -= 9; b[9] = 3; }
        assert(motion::sample(pair[0], a, now, false) == (tick == 0));
        assert(!motion::sample(pair[1], b, now, false, -1));
        motion::synchronize(pair, now);
        assert(pair[0].at == 100 && pair[0].step == 100 && pair[0].move == hit);
    }
    let impact = 100 + (if delay == 0 { motion::contact(hit) } else { delay * 50 });
    assert(pair[1].impact == impact && pair[1].impactY == (if high { 469 } else { 537 }));
    assert(motion::local(pair[0], impact + 10) == impact);
    let pose = motion::pose(pair[0], n, impact);
    assert(pose == (if high { 2 } else { 3 }));
    let expected = if !high && stride::slot(n) >= 0 { 24 } else { stride::combat(n, pose) };
    assert(stride::cel(pair[0], n, impact - 100, pose) == expected);
    let drive = motion::flow(pair[0], n, 190);
    assert(drive.forward >= 18 && (if high { drive.lift >= 12 } else { drive.lift <= -6 }));
    let next = 100 + delay * 50 + 150;
    let prior = motion::local(pair[0], next);
    let bridge = stride::cel(pair[0], n, prior - 100, motion::pose(pair[0], n, prior));
    a[6] = 2; a[4] = 3; a[14] = 2;
    assert(motion::sample(pair[0], a, next, false));
    assert(pair[0].linked && pair[0].series == 1);
    assert(stride::cel(pair[0], n, 0, motion::pose(pair[0], n, next)) == bridge);
}

fn numbered_hits(n: i64) {
    // Deliberately hold the route progress at zero. The move sequence
    // follows the confirmed count and also cycles on missed attacks.
    for action in [2, 6] {
        for confirmed in 2 {
            var a = motion::Track { .. };
            var d: i64[match_state::WIDTH] = [0; match_state::WIDTH];
            d[2] = duel::MAX_HP; d[8] = n;
            var seen: i64 = 0;
            for step in 4 {
                let t = step * 400;
                d[6] = action; d[4] = 5; d[14] = confirmed * (step + 1);
                assert(motion::sample(a, d, t, step == 0));
                let base = motion::pose(a, n, t + 57);
                let pose = stride::cel(a, n, 57, base);
                assert((seen & (1 << pose)) == 0);
                seen |= 1 << pose;
                assert(motion::closing(a) == (step == 3 && confirmed == 1));
                if confirmed == 1 && step >= 1 {
                    let later = stride::cel(a, n, 151, motion::pose(a, n, t + 151));
                    assert(later != pose);
                    if step == 3 { assert(a.effect.power == 2 && motion::span(a) == 372); }
                } else { assert(a.effect.power == 0); }
                d[6] = 0; d[4] = 0;
                let _ = motion::sample(a, d, t + 200, false);
            }
        }
    }
}

fn transitions(n: i64) {
    var a = motion::Track { .. };
    var d: i64[match_state::WIDTH] = [0; match_state::WIDTH];
    d[2] = duel::MAX_HP; d[8] = n;
    let _ = motion::sample(a, d, 0, true);
    for i in 4 {
        let start = 100 + i * 150;
        let prior = motion::pose(a, n, start);
        let old = stride::cel(a, n, start - a.at, prior);
        d[4] = 3; d[6] = 2; d[14] = i + 1;
        assert(motion::sample(a, d, start, false));
        if i > 0 {
            assert(a.linked && stride::cel(a, n, 0, motion::pose(a, n, start)) == old);
        }
        for t in 15 {
            let pose = stride::cel(a, n, t * 10, motion::pose(a, n, start + t * 10));
            assert((pose >= 12) == (stride::slot(n) >= 0) && pose < 28);
        }
        d[4] = 1;
        assert(!motion::sample(a, d, start + 100, false));
    }
    d[6] = duel::PARRY; d[4] = 0;
    assert(!motion::sample(a, d, 710, false));
    assert(a.last == 4 && a.move == 0 && a.parry == 710 && a.hit == 710 && a.loss == 0);
    d[6] = 4;
    assert(!motion::sample(a, d, 760, false) && a.parry == 710 && a.hit == 710);
}

fn elements() {
    var seen: i64                     = 0;
    var d:    i64[match_state::WIDTH] = [0; match_state::WIDTH];
    d[0] = 702; d[1] = 420; d[2] = duel::MAX_HP;
    for n in 40 {
        d[8] = n;
        var a = motion::Track { .. };
        for mode in [3, technique::LAUNCH, technique::FIRST, technique::SLAM, spin::RELEASE, duel::FORM] {
            d[6] = mode;
            assert(motion::sample(a, d, 1000, true, -1));
            let fx = a.effect;
            if n == 10 && mode == technique::FIRST { assert(fx.power == 0); continue; }
            assert(fx.dir == -1 && fx.x == 586 && fx.ground == 560 && fx.at == 1000 + motion::contact(mode));
            assert(fx.power == (if mode == 3 { 3 } else { if mode == technique::FIRST || mode == technique::LAUNCH { 1 } else { 2 } }));
            assert(fx.kind >= 0 && fx.kind <= 6);
            if mode == 3 { seen |= 1 << fx.kind; }
            d[6] = 0;
            assert(!motion::sample(a, d, 1040, false) && a.effect.at == fx.at);
            assert(!motion::sample(a, d, 0, true) && a.effect.power == 0);
        }
        for prior in n {
            var different = false;
            for j in 4 { if sequence::variant(n, 2, j) != sequence::variant(prior, 2, j) { different = true; } }
            assert(different);
        }
    }
    assert(seen == 127);
}

fn fixed_proportions() {
    for id in 6 {
        let idle = regalia::placement(id, 0, stride::scaleUnits[id]);
        assert(idle.dx == 1.0 && idle.dy == 0.0);
        for k in 16 {
            let unit = if k < 12 { stride::scaleUnits[id] } else { stride::accentUnits[id] };
            let axis = regalia::placement(id, k, unit);
            let endX = axis.x + axis.dx * axis.extent;
            let endY = axis.y + axis.dy * axis.extent;
            assert(axis.x >= 0 && axis.y >= 0 && axis.y < 416);
            assert(endX < 512 && endY >= 0 && endY < 416);
            let x = (endX - axis.x) * 176 / unit;
            let y = (endY - axis.y) * 176 / unit;
            let length = regalia::span[id];
            let error = x * x + y * y - length * length;
            assert(error > -0.001 && error < 0.001);
        }
    }
}

fn contact_drawing(n: i64, mode: i64, step: i64, wide: bool) -> i64 {
    let onset = motion::contact(mode);
    return choreography::pose(n, mode, step, onset, onset, wide);
}

// Compare the actual sets, not only their order. A simple permutation
// would pass numbered_hits while still showing the same four drawings.
fn gestures(n: i64) {
    let wide = stride::slot(n) >= 0;
    var j:       i64 = 0;
    var l:       i64 = 0;
    var air:     i64 = 0;
    var pursuit: i64 = 0;
    for step in 4 {
        let light = contact_drawing(n, 2, step, wide);
        let heavy = contact_drawing(n, 6, step, wide);
        let form = footwork::form(n, step, false);
        assert(light == (if wide { [24, 25, 26, 27, 18][form] } else { [3, 11, 2, 10, 6][form] }));
        assert(light != heavy);
        j |= 1 << light;
        l |= 1 << heavy;
        for m in [2, 6, duel::FORM, technique::FIRST, technique::SECOND, technique::THIRD] {
            let a = motion::Track { at: 0, move: m, series: step, last: m, .. };
            let age = motion::contact(m);
            let base = motion::pose(a, n, age);
            assert(base == contact_drawing(n, m, step, false));
            let expected = if n == 10 && m == technique::FIRST { 12 } else { contact_drawing(n, m, step, wide) };
            assert(stride::cel(a, n, age, base) == expected);
        }
    }
    assert(j != l);
    let finish = contact_drawing(n, duel::FORM, 2, wide);
    assert(finish != contact_drawing(n, 2, 0, wide) && finish != contact_drawing(n, 2, 1, wide));
    for k in 3 {
        let hit = contact_drawing(n, technique::FIRST + k, k, wide);
        assert((pursuit & (1 << hit)) == 0);
        pursuit |= 1 << hit;
    }
    for k in 2..(technique::AIR_LIMIT + 1) {
        let hit = contact_drawing(n, duel::AIR_STRIKE, k, wide);
        let a = motion::Track { at: 0, move: duel::AIR_STRIKE, last: duel::AIR_STRIKE, streak: k, .. };
        let age = motion::contact(duel::AIR_STRIKE);
        let base = motion::pose(a, n, age);
        assert(base == contact_drawing(n, duel::AIR_STRIKE, k, false));
        assert(stride::cel(a, n, age, base) == hit);
        if k == 2 { assert(hit != (if wide { 25 } else { 11 })); }
        assert((air & (1 << hit)) == 0);
        air |= 1 << hit;
        if k == technique::AIR_LIMIT { assert(hit == (if wide { 27 } else { 10 })); }
    }
}

// Compare sampled movement as well as contact drawings. Two officers
// with the same timing and travel should fail even if their art differs.
fn phrasing() {
    assert(motion::duration(2) == 269 && motion::duration(6) == 334);
    var samples: i64[4][40] = [[0; 4]; 40];
    for n in 40 {
        let wide = stride::slot(n) >= 0;
        gestures(n);
        var reach:  i64 = 0;
        var height: i64 = 0;
        for m in [2, 6, duel::FORM, duel::THRUST, duel::AIR_STRIKE, technique::FIRST, technique::SECOND, technique::THIRD] {
            let onset = motion::contact(m);
            let end = motion::duration(m);
            var hits: i64 = 0;
            let count = if m == duel::AIR_STRIKE { technique::AIR_LIMIT + 1 } else { 4 };
            for step in count {
                let lead = choreography::pose(n, m, step, onset - 1, onset, wide);
                let hit = choreography::pose(n, m, step, onset, onset, wide);
                assert(lead != hit && hit == choreography::pose(n, m, step, 57, onset, wide));
                if m == 2 || m == 6 {
                    assert((hits & (1 << hit)) == 0);
                    hits |= 1 << hit;
                }
                var released: i64 = 0;
                var passing:  i64 = 0;
                var prior = choreography::flow(n, m, step, 0, onset, end, false);
                for tick in 1..(end / 10 + 1) {
                    let age = tick * 10;
                    let frame = choreography::pose(n, m, step, age, onset, wide);
                    assert(frame >= 0 && frame < 28 && (frame >= 12) == wide);
                    assert(frame != 7 && frame != 8 && frame != 19 && frame != 20);
                    let local = frame - (if wide { 12 } else { 0 });
                    passing = if local == 4 || local == 5 || local == 9 { passing + 1 } else { 0 };
                    assert(passing <= 4);
                    if age > onset && frame != hit && released == 0 { released = age; }
                    if released > 0 { assert(frame != hit); }
                    let p = choreography::flow(n, m, step, age, onset, end, false);
                    if m == 2 || m == 6 {
                        reach = max(reach, p.forward);
                        height = max(height, p.lift);
                    }
                    assert(p.forward >= -10 && p.forward <= 26 && p.lift >= -10 && p.lift <= 46);
                    assert(p.trail >= 0 && p.trail <= 100);
                    assert(duel::distance(p.forward - prior.forward) <= 5);
                    assert(duel::distance(p.lift - prior.lift) <= 6);
                    if m == 2 && age == 90 { samples[n][step] = (p.forward + 10) * 64 + p.lift + 10; }
                    prior = p;
                }
                assert(released > onset && released < end);
                if m == 2 { assert(released - onset >= 75); samples[n][step] += released * 4096; }
                if m == 6 { assert(released - onset >= 59); }
                let neutral = choreography::flow(n, m, step, end, onset, end, true);
                assert(neutral.forward == 0 && neutral.lift == 0 && neutral.trail == 0);
            }
        }
        assert(reach >= 16 && height >= 20);
        for prior in n {
            var unique = false;
            for i in 4 { if samples[n][i] != samples[prior][i] { unique = true; } }
            assert(unique);
        }
    }
}

fn sustained_motion() {
    for victim in [true, false] {
        for i in 1..2401 {
            let delta = zhao::height(i, victim) - zhao::height(i - 1, victim);
            assert(if i <= 1040 { delta >= 0 } else { delta <= 0 });
        }
        assert(zhao::height(2400, victim) == (if victim { 72 } else { 60 }));
    }
    assert(zhao::height(1040, true) > zhao::height(1040, false) + 90);
    assert(zhao::spin(1260) - zhao::spin(0) == 3 * 96);
    assert(zhao::sweep(0) > 0 && zhao::sweep(900) < -20 && zhao::sweep(1700) > 10 && zhao::sweep(2400) < 0);
    for i in 1..2401 {
        let change = zhao::sweep(i) - zhao::sweep(i - 1);
        assert(if i <= 1120 || i > 1750 { change <= 0 } else { change >= 0 });
    }
    for mode in [technique::FIRST, technique::LAUNCH] {
        let duration = technique::profile(10, mode).recovery * 50;
        var last = zhao::phase(mode, 0);
        var changes: i64 = 0;
        var stopped: i64 = 0;
        var prev:    i64 = 0;
        for i in 1..(duration / 10) {
            let p = zhao::phase(mode, i * 10);
            if p.cel != last.cel { changes += 1; }
            assert(p.lean >= 0 && p.lean <= 4);
            let height = if mode == technique::LAUNCH { zhao::height(i * 10, false) } else { 0 };
            stopped = if height == prev && p.forward == last.forward && p.lift == last.lift && p.cel == last.cel { stopped + 1 } else { 0 };
            if mode == technique::LAUNCH { assert(stopped < 10); }
            prev = height; last = p;
        }
        assert(changes >= (if mode == technique::LAUNCH { 6 } else { 5 }));
    }
}

fn main() {
    sustained_motion();
    phrasing();
    fixed_proportions();
    elements();
    contact_time();
    for n in 40 {
        let look = appearance::looks[n];
        assert(stance::column(n, 0) == n % 5 && stance::column(n, -1) + stance::column(n, 1) == 9);
        assert(stance::column(n, stance::facing[n]) == n % 5);
        assert(look.height >= 160 && look.height <= 192 && look.radius >= 80 && look.radius <= 160);
        for other in n { assert(look.dress != appearance::looks[other].dress); }
        flow_checks(n);
        for delay in 3 {
            running_contact(n, duel::DASH_PENDING, delay);
            running_contact(n, duel::SLIDE, delay);
        }
        numbered_hits(n);
        transitions(n);
        var a = motion::Track { .. };
        var d: i64[match_state::WIDTH] = [0; match_state::WIDTH];
        d[2] = duel::MAX_HP; d[8] = n;
        assert(!motion::sample(a, d, 0, true));
        assert(motion::pose(a, n, 0) == 0);
        for t in [0, 500, 5000] {
            assert(stride::cel(a, n, t - a.at, motion::pose(a, n, t)) == stride::combat(n, 0));
        }
        d[6] = duel::RUN;
        assert(!motion::sample(a, d, 50, false));
        assert(stride::cel(a, n, 50 - a.at, motion::pose(a, n, 50)) == stride::combat(n, 4));
        assert(motion::pose(a, n, 50) == 4 && motion::pose(a, n, 134) == 5);
        d[6] = 4;
        let _ = motion::sample(a, d, 200, false);
        assert(motion::pose(a, n, 200) == 8);
        d[6] = 0; d[7] = 12;
        let _ = motion::sample(a, d, 250, false);
        assert(motion::pose(a, n, 250) == 6);
        d[7] = 0;
        let actions: i64[8] = [2, 6, duel::RUSH, duel::THRUST, duel::SWEEP, duel::AIR_STRIKE, 3, duel::DASH_STRIKE];
        for i in actions.len {
            d[6] = actions[i]; d[4] = 3;
            let t = 500 + i * 500;
            assert(motion::sample(a, d, t, false));
            let start = motion::pose(a, n, t);
            d[4] = 2;
            assert(!motion::sample(a, d, t + 50, false));
            assert(motion::pose(a, n, t + 60) != start);
            var turns: i64 = 0;
            for j in 90 {
                let time = t + j * 10;
                let pose = motion::pose(a, n, time);
                assert(pose >= 0 && pose < 12);
                if pose == 9 { turns += 1; }
                let f = motion::flow(a, n, time);
                assert(f.trail >= 0 && f.trail <= 100 && f.forward >= -10 && f.forward <= 26);
                assert(f.lift >= -10 && f.lift <= 46);
                let next = motion::flow(a, n, time + 10);
                assert(duel::distance(next.lift - f.lift) <= 6 && duel::distance(next.forward - f.forward) <= 5);
            }
            assert(turns <= 4 && (actions[i] == 3 || a.form == footwork::CROSS || turns == 0));
            let done = motion::flow(a, n, t + 899);
            assert(done.forward == 0 && done.lift == 0 && done.trail == 0);
            assert(motion::pose(a, n, t + 899) == 0);
        }
        d[6] = 2; d[4] = 3;
        assert(motion::sample(a, d, 4000, false));
        d[4] = 1;
        assert(!motion::sample(a, d, 4100, false));
        d[4] = 3; d[16] = 2;
        assert(motion::sample(a, d, 4150, false));
        assert(a.series == 1 && a.form == footwork::form(n, 1, false));
        assert(motion::pose(a, n, 4200) == [3, 11, 2, 10, 6][a.form]);
        d[6] = 5; d[9] = 2; d[0] = 128;
        let _ = motion::sample(a, d, 4220, false);
        assert(motion::pose(a, n, 4220) == 7 && a.move == 0);
        assert(motion::offset(a, 4220) == -128);
        assert(motion::offset(a, 4310) > -128 && motion::offset(a, 4310) < 0);
        assert(motion::offset(a, 4390) == 0);
        for other in n {
            var unique = false;
            for k in 5 {
                if motion::flourish[other][k] != motion::flourish[n][k] { unique = true; }
            }
            assert(unique);
        }
    }
    print("ok 40 animation tracks, four distinct light and heavy contacts, rigid sprite continuity, footwork, landings and hit-stop");
}
