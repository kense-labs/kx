// Deterministic Headless AI Playtest & Gameplay Balance Harness (Wave 14 Z3).
namespace ai_playtest;

import std;
import vec;
import engine.domain.world_ir;
import engine.domain.gas_abilities;
import engine.domain.narrative_graph;
import engine.domain.inventory_craft;
import engine.domain.squad_tactics;

const MAX_PLAYTEST_TICKS: i64 = 4096;
const SCENARIO_DEFAULT:   i64 = 0;
const SCENARIO_COMBAT:    i64 = 1;
const SCENARIO_QUEST:     i64 = 2;

fn clamp_playtest_ticks(t: i64) -> i64
    ensures result >= 1 && result <= MAX_PLAYTEST_TICKS
{
    if t < 1 { return 1; }
    if t > MAX_PLAYTEST_TICKS { return MAX_PLAYTEST_TICKS; }
    return t;
}

fn playtest_step_bounded(step: i64, budget: i64) -> bool
    requires budget >= 1 && budget <= MAX_PLAYTEST_TICKS
    ensures result == (step >= 0 && step < budget)
{
    return step >= 0 && step < budget;
}

fn playtest_win_requires_zero_errors(invariants_broken: i64, ticks_run: i64) -> bool
    requires invariants_broken >= 0 && ticks_run >= 0
    ensures result == (invariants_broken == 0 && ticks_run > 0)
{
    return invariants_broken == 0 && ticks_run > 0;
}

fn valid_scenario_kind(kind: i64) -> bool
    ensures result == (kind >= SCENARIO_DEFAULT && kind <= SCENARIO_QUEST)
{
    return kind >= SCENARIO_DEFAULT && kind <= SCENARIO_QUEST;
}

fn playtest_progress_monotone(prev_done: i64, next_done: i64) -> bool
    requires prev_done >= 0 && next_done >= 0
    ensures result == (next_done >= prev_done)
{
    return next_done >= prev_done;
}

fn hash_mix_nonneg(acc: i64, v: i64) -> i64
    requires acc >= 0 && acc <= 1000000000
    requires v >= 0 && v <= 1000000
    ensures result >= 0
{
    return (acc * 31 + v + 7) % 1000000007;
}

struct PlaytestReport {
    ticks_run:         i64  = 0,
    abilities_fired:   i64  = 0,
    quests_completed:  i64  = 0,
    crafts_ok:         i64  = 0,
    squad_flanks:      i64  = 0,
    invariants_broken: i64  = 0,
    state_hash:        i64  = 0,
    passed:            bool = false,
}

// Run a deterministic headless AI playtest against declarative `.kxworld` IR v2 gameplay blocks!
fn run_headless_playtest(w: const world_ir::World&, max_ticks_in: i64, scenario_kind: i64,
                         out_rep: PlaytestReport&) -> bool {
    out_rep = PlaytestReport { .. };
    let budget = clamp_playtest_ticks(max_ticks_in);
    let _ = valid_scenario_kind(scenario_kind);

    // 1. Hydrate GAS abilities from World IR v2 (or default test kit if empty)
    var gas = gas_abilities::AbilitySystem { hp: 100, max_hp: 100, resource: 100, max_resource: 100, .. };
    if w.abilities.len > 0 {
        for i in min(w.abilities.len, 16) {
            let a = w.abilities[i];
            let _ = gas_abilities::grant_ability(gas, gas_abilities::AbilitySpec {
                ability_id: a.ability_id, cost_resource: a.cost_resource, cooldown_ms: a.cooldown_ms,
                effect_duration_ms: a.duration_ms, effect_period_ms: a.period_ms, effect_hp_delta: a.hp_delta,
                blocked_tags: a.blocked_tags, grant_tags: a.grant_tags, ..
            });
        }
    } else {
        let _ = gas_abilities::grant_ability(gas, gas_abilities::AbilitySpec {
            ability_id: 1, cost_resource: 20, cooldown_ms: 400, effect_duration_ms: 400, effect_period_ms: 200, effect_hp_delta: -5, ..
        });
    }

    // 2. Hydrate Quest DAG
    var nar = narrative_graph::NarrativeState { .. };
    if w.quests.len > 0 {
        for i in min(w.quests.len, 16) {
            let q = w.quests[i];
            let _ = narrative_graph::add_quest_objective(nar, q.obj_id, q.prereq_idx, max(1, q.target_count));
        }
    } else {
        let q0 = narrative_graph::add_quest_objective(nar, 1, -1, 1);
        let _ = narrative_graph::add_quest_objective(nar, 2, q0, 1);
    }

    // 3. Hydrate Inventory + Craft Recipes
    var inv = inventory_craft::Inventory { .. };
    let _ = inventory_craft::add_item(inv, 1, 10);
    let _ = inventory_craft::add_item(inv, 2, 10);

    // 4. Hydrate AI Squad Tactics
    var sq = squad_tactics::Squad { .. };
    let sq_members = if w.squads.len > 0 { clamp(w.squads[0].member_count, 1, 8) } else { 4 };
    for si in sq_members {
        let _ = squad_tactics::add_member(sq, si + 1, float3 { si * 1.5, 0.0, 0.0 });
    }

    var h: i64 = 17;
    var prev_q_done: i64 = 0;
    for t in budget {
        if !playtest_step_bounded(t, budget) { break; }
        // Regenerate resource slowly & try firing ability 0
        if gas.resource < gas.max_resource { gas.resource = min(gas.max_resource, gas.resource + 5); }
        if gas.ability_count > 0 && gas_abilities::try_activate(gas, 0) {
            out_rep.abilities_fired += 1;
        }
        let _ = gas_abilities::tick_abilities(gas, 100);
        if gas.resource < 0 || gas.hp < 0 { out_rep.invariants_broken += 1; }

        // Advance first active quest objective
        for qi in nar.obj_count {
            if nar.objs[qi].state == narrative_graph::OBJ_ACTIVE {
                if narrative_graph::advance_objective(nar, qi) { break; }
            }
        }
        var cur_q_done: i64 = 0;
        for qi in nar.obj_count {
            if nar.objs[qi].state == narrative_graph::OBJ_COMPLETED { cur_q_done += 1; }
        }
        if !playtest_progress_monotone(prev_q_done, cur_q_done) { out_rep.invariants_broken += 1; }
        prev_q_done = cur_q_done;

        // Run one crafting test on tick 0
        if t == 0 {
            if w.recipes.len > 0 {
                let r0 = w.recipes[0];
                let cr = inventory_craft::CraftRecipe {
                    in_item: r0.in_item, in_count: r0.in_count, out_item: r0.out_item,
                    out_count: max(1, r0.out_count), out_max_stk: 10, out_atk: r0.out_atk, out_def: r0.out_def,
                };
                if inventory_craft::try_craft(inv, cr) { out_rep.crafts_ok += 1; }
            } else {
                let cr = inventory_craft::CraftRecipe {
                    in_item: [1, 2, 0], in_count: [2, 1, 0], out_item: 99, out_count: 1, out_max_stk: 10, ..
                };
                if inventory_craft::try_craft(inv, cr) { out_rep.crafts_ok += 1; }
            }
            out_rep.squad_flanks = squad_tactics::assign_flank_orders(sq, float3 { 0.0, 0.0, -18.0 }, 7.0);
        }

        h = hash_mix_nonneg(h, max(0, gas.hp + gas.resource + cur_q_done * 10));
        out_rep.ticks_run += 1;
        out_rep.quests_completed = cur_q_done;
        if cur_q_done == nar.obj_count && out_rep.abilities_fired >= 2 && t >= 10 {
            break;
        }
    }

    out_rep.state_hash = h;
    out_rep.passed = playtest_win_requires_zero_errors(out_rep.invariants_broken, out_rep.ticks_run);
    return out_rep.passed;
}

fn playtest_to_json(rep: const PlaytestReport&, out: u8[>..]&) {
    out.clear();
    out.append("{\"passed\":");
    out.append(if rep.passed { "true" } else { "false" });
    format(out, ",\"ticks_run\":", rep.ticks_run, ",\"abilities_fired\":", rep.abilities_fired,
           ",\"quests_completed\":", rep.quests_completed, ",\"crafts_ok\":", rep.crafts_ok,
           ",\"squad_flanks\":", rep.squad_flanks, ",\"invariants_broken\":", rep.invariants_broken,
           ",\"state_hash\":", rep.state_hash, "}");
}
