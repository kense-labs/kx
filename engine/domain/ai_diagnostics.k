// AI-Native Visual, Narrative DAG, Crafting, GAS & Scene Budget Self-Diagnostics Engine (Wave 14 Z2).
namespace ai_diagnostics;

import std;
import math;
import engine.domain.world_ir;

const MAX_DIAGS:     i64 = 64;
const SEV_INFO:      i64 = 0;
const SEV_WARN:      i64 = 1;
const SEV_ERROR:     i64 = 2;

const DIAG_OK:              i64 = 0;
const DIAG_TOO_DARK:        i64 = 101;
const DIAG_OVEREXPOSED:     i64 = 102;
const DIAG_FLAT_FRAME:      i64 = 103;
const DIAG_QUEST_CYCLE:     i64 = 201;
const DIAG_QUEST_BAD_PREREQ: i64 = 202;
const DIAG_RECIPE_FREE_ITEM: i64 = 301;
const DIAG_RECIPE_SELF_LOOP: i64 = 302;
const DIAG_GAS_UNPAYABLE:   i64 = 401;
const DIAG_GAS_FREE_SPAM:   i64 = 402;
const DIAG_WORLD_NO_CAMERA: i64 = 501;

fn valid_diag_idx(idx: i64, count: i64) -> bool
    requires count >= 0 && count <= MAX_DIAGS
    ensures result == (idx >= 0 && idx < count)
{
    return idx >= 0 && idx < count;
}

fn valid_severity(sev: i64) -> bool
    ensures result == (sev >= SEV_INFO && sev <= SEV_ERROR)
{
    return sev >= SEV_INFO && sev <= SEV_ERROR;
}

fn clamp_luma_pct(p: i64) -> i64
    ensures result >= 0 && result <= 100
{
    if p < 0 { return 0; }
    if p > 100 { return 100; }
    return p;
}

fn classify_exposure_health(mean_luma_pct: i64) -> i64
    requires mean_luma_pct >= 0 && mean_luma_pct <= 100
    ensures (mean_luma_pct < 8 && result == DIAG_TOO_DARK)
         || (mean_luma_pct > 92 && result == DIAG_OVEREXPOSED)
         || (mean_luma_pct >= 8 && mean_luma_pct <= 92 && result == DIAG_OK)
{
    if mean_luma_pct < 8 { return DIAG_TOO_DARK; }
    if mean_luma_pct > 92 { return DIAG_OVEREXPOSED; }
    return DIAG_OK;
}

fn audit_passed_iff_no_errors(error_count: i64) -> bool
    requires error_count >= 0
    ensures result == (error_count == 0)
{
    return error_count == 0;
}

fn dag_order_acyclic(visited: i64, total: i64) -> bool
    requires visited >= 0 && total >= 0 && visited <= total
    ensures result == (visited == total)
{
    return visited == total;
}

struct DiagEntry {
    code:          i64 = 0,
    severity:      i64 = SEV_INFO,
    subject_idx:   i64 = -1,
    suggested_val: i64 = 0, // integer-scaled suggestion (e.g. exposure % or item id)
}

struct DiagReport {
    entries:       DiagEntry[64] = [DiagEntry { .. }; 64],
    count:         i64           = 0,
    error_count:   i64           = 0,
    warn_count:    i64           = 0,
    mean_luma_pct: i64           = 0,
    dark_px_pct:   i64           = 0,
    bright_px_pct: i64           = 0,
    passed:        bool          = true,
}

fn push_diag(rep: DiagReport&, code: i64, sev: i64, subj: i64, sug: i64) {
    if !valid_severity(sev) { return; }
    if sev == SEV_ERROR { rep.error_count += 1; }
    else if sev == SEV_WARN { rep.warn_count += 1; }
    if rep.count < MAX_DIAGS {
        rep.entries[rep.count] = DiagEntry { code: code, severity: sev, subject_idx: subj, suggested_val: sug };
        rep.count += 1;
    }
    rep.passed = audit_passed_iff_no_errors(rep.error_count);
}

// Audit a rendered RGBA8 framebuffer for under-exposure, blow-out, or flat single-color defects!
fn audit_framebuffer_visual(rgba: const u8[:], rep: DiagReport&) -> i64 {
    let np = rgba.len / 4;
    if np <= 0 {
        push_diag(rep, DIAG_FLAT_FRAME, SEV_ERROR, -1, 100);
        return rep.error_count;
    }
    var sum_l: f64 = 0.0;
    var dark_n: i64 = 0;
    var bright_n: i64 = 0;
    var min_l: i64 = 255;
    var max_l: i64 = 0;
    for i in np {
        let o = i * 4;
        let r: i64 = rgba[o];
        let g: i64 = rgba[o + 1];
        let b: i64 = rgba[o + 2];
        let l = (r * 21 + g * 72 + b * 7) / 100;
        let lf: f64 = l;
        sum_l += lf;
        if l < 12 { dark_n += 1; }
        if l > 245 { bright_n += 1; }
        if l < min_l { min_l = l; }
        if l > max_l { max_l = l; }
    }
    let np_f: f64 = np;
    let mean_pct = clamp_luma_pct(round((sum_l / np_f) * (100.0 / 255.0)) as i64);
    rep.mean_luma_pct = mean_pct;
    rep.dark_px_pct = clamp_luma_pct((dark_n * 100) / np);
    rep.bright_px_pct = clamp_luma_pct((bright_n * 100) / np);

    let health = classify_exposure_health(mean_pct);
    if health == DIAG_TOO_DARK {
        push_diag(rep, DIAG_TOO_DARK, SEV_ERROR, 0, 200); // suggest 2.0x exposure boost
    } else if health == DIAG_OVEREXPOSED {
        push_diag(rep, DIAG_OVEREXPOSED, SEV_ERROR, 0, 50); // suggest 0.5x exposure cut
    }
    if (max_l - min_l) < 6 {
        push_diag(rep, DIAG_FLAT_FRAME, SEV_WARN, 0, 125); // suggest contrast boost
    }
    return rep.error_count;
}

// Kahn topological audit for Quest Objective DAG (detects self-loops, dangling prereqs, and cycles).
fn audit_quest_dag(quests: const world_ir::QuestObjSpec[:], rep: DiagReport&) -> i64 {
    let n = min(quests.len, 32);
    if n <= 0 { return 0; }
    var indeg: i64[32] = [0; 32];
    for i in n {
        let pr = quests[i].prereq_idx;
        if pr == i {
            push_diag(rep, DIAG_QUEST_CYCLE, SEV_ERROR, i, pr);
            indeg[i] = 1;
        } else if pr >= 0 {
            if pr >= n {
                push_diag(rep, DIAG_QUEST_BAD_PREREQ, SEV_ERROR, i, pr);
            } else {
                indeg[i] += 1;
            }
        }
    }
    var done: bool[32] = [false; 32];
    var visited: i64 = 0;
    for _ in n {
        var pick: i64 = -1;
        for i in n {
            if !done[i] && indeg[i] == 0 { pick = i; break; }
        }
        if pick < 0 { break; }
        done[pick] = true;
        visited += 1;
        for j in n {
            if !done[j] && quests[j].prereq_idx == pick { indeg[j] -= 1; }
        }
    }
    if !dag_order_acyclic(visited, n) {
        push_diag(rep, DIAG_QUEST_CYCLE, SEV_ERROR, -1, n - visited);
    }
    return rep.error_count;
}

fn audit_craft_recipes(recipes: const world_ir::CraftRecipeSpec[:], rep: DiagReport&) -> i64 {
    let n = min(recipes.len, 32);
    for i in n {
        let r = recipes[i];
        var total_in: i64 = 0;
        var self_loop = false;
        for k in 3 {
            if r.in_item[k] > 0 && r.in_count[k] > 0 {
                total_in += r.in_count[k];
                if r.in_item[k] == r.out_item { self_loop = true; }
            }
        }
        if r.out_item > 0 && total_in <= 0 {
            push_diag(rep, DIAG_RECIPE_FREE_ITEM, SEV_ERROR, i, r.out_item);
        }
        if self_loop {
            push_diag(rep, DIAG_RECIPE_SELF_LOOP, SEV_ERROR, i, r.out_item);
        }
    }
    return rep.error_count;
}

fn audit_gas_abilities(abilities: const world_ir::AbilityDefSpec[:], max_resource: i64, rep: DiagReport&) -> i64 {
    let n = min(abilities.len, 32);
    for i in n {
        let a = abilities[i];
        if a.cost_resource < 0 || a.cost_resource > max_resource {
            push_diag(rep, DIAG_GAS_UNPAYABLE, SEV_ERROR, i, a.cost_resource);
        }
        if a.cost_resource == 0 && a.cooldown_ms <= 0 {
            push_diag(rep, DIAG_GAS_FREE_SPAM, SEV_WARN, i, a.ability_id);
        }
    }
    return rep.error_count;
}

fn audit_world_full(w: const world_ir::World&, rep: DiagReport&) -> i64 {
    rep = DiagReport { .. };
    if w.cameras.len == 0 {
        push_diag(rep, DIAG_WORLD_NO_CAMERA, SEV_ERROR, -1, 1);
    }
    let _ = audit_quest_dag(w.quests[..], rep);
    let _ = audit_craft_recipes(w.recipes[..], rep);
    let _ = audit_gas_abilities(w.abilities[..], 100, rep);
    rep.passed = audit_passed_iff_no_errors(rep.error_count);
    return rep.error_count;
}

fn report_to_json(rep: const DiagReport&, out: u8[>..]&) {
    out.clear();
    out.append("{\"passed\":");
    out.append(if rep.passed { "true" } else { "false" });
    format(out, ",\"errors\":", rep.error_count, ",\"warnings\":", rep.warn_count,
           ",\"mean_luma_pct\":", rep.mean_luma_pct, ",\"dark_px_pct\":", rep.dark_px_pct,
           ",\"bright_px_pct\":", rep.bright_px_pct, ",\"diagnostics\":[");
    let n = min(rep.count, MAX_DIAGS);
    for i in n {
        if !valid_diag_idx(i, n) { continue; }
        if i > 0 { out.push(','); }
        let d = rep.entries[i];
        format(out, "{\"code\":", d.code, ",\"severity\":", d.severity,
               ",\"subject\":", d.subject_idx, ",\"suggested\":", d.suggested_val, "}");
    }
    out.append("]}");
}
