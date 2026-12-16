namespace affinity;

import games.arena.domain.duel;
import games.arena.domain.spin;
import games.arena.domain.technique;

// 0 fissure, 1 rock, 2 wind, 3 fire, 4 rain, 5 snow, 6 lightning.
// The effect stays at the point of contact as either character moves away.
struct Effect {
    at:     i64 = -1000,
    kind:   i64 = 0,
    x:      i64 = 0,
    ground: i64 = 0,
    dir:    i64 = 1,
    power:  i64 = 0,
}

let channel: i64[40] = [
    6, 5, 6, 2, 4, 5, 0, 1, 0, 6,
    6, 5, 2, 1, 0, 2, 0, 6, 5, 4,
    3, 3, 4, 4, 3, 3, 1, 6, 5, 2,
    6, 4, 1, 5, 2, 2, 0, 5, 3, 1,
];

fn cast(n: i64, m: i64, at: i64, x: i64, ground: i64, dir: i64) -> Effect {
    let base = channel[n];
    var fx = Effect { at: at, kind: base, x: duel::clamp(x + dir * 116, 40, 920), ground: ground, dir: dir, .. };
    if m == 3 { fx.power = 3; }
    if m == duel::FORM { fx.power = 2; }
    if m == technique::SLAM {
        fx.power = 2;
        fx.kind = if base == 0 || base == 3 || base == 6 { 0 } else { 1 };
    }
    if m == spin::RELEASE {
        fx.power = 2;
        fx.kind = if base == 4 || base == 5 { 5 } else { 2 };
    }
    if m == technique::LAUNCH {
        fx.power = 1;
        fx.kind = if base == 0 || base == 1 { 1 } else { if base == 6 { 6 } else { 2 } };
    }
    if m == technique::FIRST {
        fx.power = 1;
        fx.kind = if base == 4 || base == 2 { 4 } else { base };
    }
    return fx;
}
