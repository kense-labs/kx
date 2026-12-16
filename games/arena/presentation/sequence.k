namespace sequence;
import games.arena.domain.footwork;
import games.arena.domain.technique;
import games.arena.domain.projectile;

import games.arena.domain.duel;
import games.arena.domain.spin;

fn visual_mode(m: i64) -> i64 {
    // Pending and confirmed contact share a single animation and sound.
    if m == duel::PARRY { return 4; }
    return duel::running_pose(m);
}

// The sprite, portrait and mixer must all see the same attack, including
// the two extra samples where a running contact is still pending.
fn attack(m: i64) -> bool {
    return basic(m) || m == 3 || m == projectile::CAST || spin::active(m) ||
        technique::active(m) || duel::running_attack(m) || m == duel::AIR_STRIKE || m == duel::SWEEP;
}

fn basic(m: i64) -> bool {
    return m == 2 || m == 6 || m == duel::THRUST || m == duel::FORM;
}

fn variant(n: i64, m: i64, step: i64) -> i64 {
    if m == duel::FORM { return spin::style(n).path; }
    if duel::running_attack(m) { return if duel::running_pose(m) == duel::RUSH { footwork::LOW } else { footwork::CROSS }; }
    if m == duel::THRUST && step == 0 { return footwork::BOUND; }
    if m >= technique::FIRST && m <= technique::THIRD { return footwork::form(n, m - technique::FIRST, false); }
    return footwork::form(n, step, m == 6);
}
