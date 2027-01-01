// Pure-K UE5 Gameplay Ability System (GAS): Abilities, Cooldowns, Costs & Duration/Periodic Effects (Wave 10 U6).
// Atomic activation gating (cooldown, required tags, blocked tags, non-negative resource cost)
// plus deterministic periodic DOT/HoT ticks and automatic expiration of temporary GameplayEffects.
namespace gas_abilities;

import std;

let MAX_ABILITIES:      i64 = 32;
let MAX_ACTIVE_EFFECTS: i64 = 32;
let MAX_RESOURCE_VAL:   i64 = 10000;

// --- Native K Formal Verification Contracts (6 LIA SMT obligations) ---

fn valid_ability_idx(idx: i64, count: i64) -> bool
    requires count >= 0 && count <= MAX_ABILITIES
    ensures result == (idx >= 0 && idx < count)
{
    return idx >= 0 && idx < count;
}

fn valid_ability_count(count: i64) -> bool
    ensures result == (count >= 0 && count <= MAX_ABILITIES)
{
    return count >= 0 && count <= MAX_ABILITIES;
}

fn valid_effect_idx(idx: i64) -> bool
    ensures result == (idx >= 0 && idx < MAX_ACTIVE_EFFECTS)
{
    return idx >= 0 && idx < MAX_ACTIVE_EFFECTS;
}

fn can_pay_cost(resource: i64, cost: i64) -> bool
    requires resource >= 0 && cost >= 0
    ensures result == (resource >= cost)
{
    return resource >= cost;
}

fn cooldown_ready(rem_ms: i64) -> bool
    requires rem_ms >= 0
    ensures result == (rem_ms == 0)
{
    return rem_ms == 0;
}

fn clamp_resource_val(v: i64, max_v: i64) -> i64
    requires max_v >= 0 && max_v <= MAX_RESOURCE_VAL
    ensures result >= 0 && result <= max_v
{
    if v < 0 { return 0; }
    if v > max_v { return max_v; }
    return v;
}

struct AbilitySpec {
    ability_id:         i64 = 0,
    required_tags:      u64 = 0,
    blocked_tags:       u64 = 0,
    grant_tags:         u64 = 0,
    cost_resource:      i64 = 0,
    cooldown_ms:        i64 = 1000,
    cooldown_rem_ms:    i64 = 0,
    effect_duration_ms: i64 = 0,
    effect_period_ms:   i64 = 500,
    effect_hp_delta:    i64 = 0, // <0 = DOT burn/poison, >0 = HoT heal
}

struct ActiveEffect {
    active:          bool = false,
    source_ability:  i64  = -1,
    grant_tags:      u64  = 0,
    rem_ms:          i64  = 0,
    period_ms:       i64  = 500,
    accum_ms:        i64  = 0,
    hp_delta:        i64  = 0,
    ticks_fired:     i64  = 0,
}

struct AbilitySystem {
    abilities:     AbilitySpec[32]  = [AbilitySpec { .. }; 32],
    ability_count: i64              = 0,
    effects:       ActiveEffect[32] = [ActiveEffect { .. }; 32],
    base_tags:     u64              = 0,
    active_tags:   u64              = 0,
    hp:            i64              = 100,
    max_hp:        i64              = 100,
    resource:      i64              = 100, // Mana / Stamina / Energy
    max_resource:  i64              = 100,
    activations:   i64              = 0,
}

fn rebuild_tags(sys: AbilitySystem&) {
    var t = sys.base_tags;
    for i in MAX_ACTIVE_EFFECTS {
        if sys.effects[i].active { t = t | sys.effects[i].grant_tags; }
    }
    sys.active_tags = t;
}

fn grant_ability(sys: AbilitySystem&, spec: AbilitySpec) -> i64 {
    if !valid_ability_count(sys.ability_count) || sys.ability_count >= MAX_ABILITIES { return -1; }
    let idx = sys.ability_count;
    var s = spec;
    s.cost_resource = max(0, s.cost_resource);
    s.cooldown_ms = max(0, s.cooldown_ms);
    s.cooldown_rem_ms = 0;
    sys.abilities[idx] = s;
    sys.ability_count += 1;
    return idx;
}

fn spawn_effect(sys: AbilitySystem&, ability_idx: i64, grant_tags: u64,
                duration_ms: i64, period_ms: i64, hp_delta: i64) -> bool {
    if duration_ms <= 0 { return false; }
    for i in MAX_ACTIVE_EFFECTS {
        if !sys.effects[i].active {
            sys.effects[i] = ActiveEffect {
                active: true,
                source_ability: ability_idx,
                grant_tags: grant_tags,
                rem_ms: duration_ms,
                period_ms: max(50, period_ms),
                accum_ms: 0,
                hp_delta: hp_delta,
                ticks_fired: 0,
            };
            rebuild_tags(sys);
            return true;
        }
    }
    return false;
}

// Atomic UE5 GAS Ability Activation (checks cooldown, tags, and non-negative cost before committing!)
fn try_activate(sys: AbilitySystem&, ability_idx: i64) -> bool {
    if !valid_ability_count(sys.ability_count) || !valid_ability_idx(ability_idx, sys.ability_count) { return false; }
    rebuild_tags(sys);
    let ab = sys.abilities[ability_idx];
    if !cooldown_ready(ab.cooldown_rem_ms) { return false; }
    if (sys.active_tags & ab.required_tags) != ab.required_tags { return false; }
    if (sys.active_tags & ab.blocked_tags) != 0 { return false; }
    let cur_res = clamp_resource_val(sys.resource, min(sys.max_resource, MAX_RESOURCE_VAL));
    let cost = max(0, ab.cost_resource);
    if !can_pay_cost(cur_res, cost) { return false; }

    sys.resource = clamp_resource_val(cur_res - cost, min(sys.max_resource, MAX_RESOURCE_VAL));
    sys.abilities[ability_idx].cooldown_rem_ms = max(0, ab.cooldown_ms);
    sys.activations += 1;

    if ab.effect_duration_ms > 0 {
        let _ = spawn_effect(sys, ability_idx, ab.grant_tags,
                             ab.effect_duration_ms, ab.effect_period_ms, ab.effect_hp_delta);
    } else if ab.effect_hp_delta != 0 {
        sys.hp = clamp_resource_val(sys.hp + ab.effect_hp_delta, min(sys.max_hp, MAX_RESOURCE_VAL));
    }
    return true;
}

// Advance all cooldowns, fire periodic DOT/HoT effects, and expire finished GameplayEffects!
fn tick_abilities(sys: AbilitySystem&, dt_ms: i64) -> i64 {
    if dt_ms <= 0 { return 0; }
    let ac = min(sys.ability_count, MAX_ABILITIES);
    for i in ac {
        if sys.abilities[i].cooldown_rem_ms > 0 {
            sys.abilities[i].cooldown_rem_ms = max(0, sys.abilities[i].cooldown_rem_ms - dt_ms);
        }
    }
    var periodic_fires: i64 = 0;
    let hp_cap = min(sys.max_hp, MAX_RESOURCE_VAL);
    for i in MAX_ACTIVE_EFFECTS {
        if !sys.effects[i].active { continue; }
        let step_ms = min(dt_ms, sys.effects[i].rem_ms);
        sys.effects[i].rem_ms -= step_ms;
        sys.effects[i].accum_ms += step_ms;
        let per = max(50, sys.effects[i].period_ms);
        while sys.effects[i].accum_ms >= per {
            sys.effects[i].accum_ms -= per;
            sys.effects[i].ticks_fired += 1;
            periodic_fires += 1;
            if sys.effects[i].hp_delta != 0 {
                sys.hp = clamp_resource_val(sys.hp + sys.effects[i].hp_delta, hp_cap);
            }
        }
        if sys.effects[i].rem_ms <= 0 {
            sys.effects[i].active = false;
        }
    }
    rebuild_tags(sys);
    return periodic_fires;
}

// --- Client Prediction & Authoritative Server Rollback ---

fn valid_prediction_key(key: i64) -> bool
    ensures result == (key > 0)
{
    return key > 0;
}

struct PredictionSnapshot {
    prediction_key:    i64  = 0,
    ability_idx:       i64  = -1,
    saved_resource:    i64  = 0,
    saved_hp:          i64  = 0,
    saved_cooldown_ms: i64  = 0,
    saved_activations: i64  = 0,
    pending:           bool = false,
}

fn predict_activate(sys: AbilitySystem&, ability_idx: i64, pred_key: i64, snap: PredictionSnapshot&) -> bool {
    snap = PredictionSnapshot { .. };
    if !valid_prediction_key(pred_key) || !valid_ability_idx(ability_idx, min(sys.ability_count, MAX_ABILITIES)) {
        return false;
    }
    let saved_res = sys.resource;
    let saved_hp = sys.hp;
    let saved_cd = sys.abilities[ability_idx].cooldown_rem_ms;
    let saved_act = sys.activations;
    if !try_activate(sys, ability_idx) { return false; }
    snap = PredictionSnapshot {
        prediction_key:    pred_key,
        ability_idx:       ability_idx,
        saved_resource:    saved_res,
        saved_hp:          saved_hp,
        saved_cooldown_ms: saved_cd,
        saved_activations: saved_act,
        pending:           true,
    };
    return true;
}

fn confirm_prediction(snap: PredictionSnapshot&) -> bool {
    if !snap.pending { return false; }
    snap.pending = false;
    return true;
}

fn rollback_prediction(sys: AbilitySystem&, snap: PredictionSnapshot&) -> bool {
    if !snap.pending || !valid_ability_idx(snap.ability_idx, min(sys.ability_count, MAX_ABILITIES)) {
        return false;
    }
    sys.resource = clamp_resource_val(snap.saved_resource, min(sys.max_resource, MAX_RESOURCE_VAL));
    sys.hp = clamp_resource_val(snap.saved_hp, min(sys.max_hp, MAX_RESOURCE_VAL));
    sys.abilities[snap.ability_idx].cooldown_rem_ms = max(0, snap.saved_cooldown_ms);
    sys.activations = max(0, snap.saved_activations);
    for i in MAX_ACTIVE_EFFECTS {
        if sys.effects[i].active && sys.effects[i].source_ability == snap.ability_idx {
            sys.effects[i].active = false;
        }
    }
    rebuild_tags(sys);
    snap.pending = false;
    return true;
}
