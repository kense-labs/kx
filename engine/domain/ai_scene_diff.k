// AI-Native Semantic Scene Diff & Destructive Change Safety Guard (Wave 15 AA4).
namespace ai_scene_diff;

import std;
import math;
import vec;
import engine.domain.world_ir;

const MAX_DIFF_ENTRIES: i64 = 64;
const DIFF_NODE_ADDED:   i64 = 1;
const DIFF_NODE_REMOVED: i64 = 2;
const DIFF_NODE_MOVED:   i64 = 3;

fn diff_count_nonneg(added: i64, removed: i64, moved: i64) -> i64
    requires added >= 0 && added <= 10000 && removed >= 0 && removed <= 10000 && moved >= 0 && moved <= 10000
    ensures result == added + removed + moved && result >= 0
{
    return added + removed + moved;
}

fn diff_is_empty_iff_zero(total_changes: i64) -> bool
    requires total_changes >= 0
    ensures result == (total_changes == 0)
{
    return total_changes == 0;
}

fn destructive_drop_detected(before_nodes: i64, removed_nodes: i64) -> bool
    requires before_nodes >= 0 && before_nodes <= 100000 && removed_nodes >= 0 && removed_nodes <= before_nodes
    ensures result == (before_nodes > 0 && removed_nodes * 2 > before_nodes)
{
    return before_nodes > 0 && removed_nodes * 2 > before_nodes;
}

fn valid_diff_entry(idx: i64, count: i64) -> bool
    requires count >= 0 && count <= MAX_DIFF_ENTRIES
    ensures result == (idx >= 0 && idx < count)
{
    return idx >= 0 && idx < count;
}

fn budget_delta_bounded(before_n: i64, after_n: i64) -> i64
    requires before_n >= 0 && before_n <= 100000 && after_n >= 0 && after_n <= 100000
    ensures result == after_n - before_n && result >= -100000 && result <= 100000
{
    return after_n - before_n;
}

fn patch_reversible_count(base_n: i64, added: i64, removed: i64) -> i64
    requires base_n >= 0 && base_n <= 100000 && added >= 0 && added <= 100000 && removed >= 0 && removed <= base_n
    ensures result == base_n + added - removed && result >= 0
{
    return base_n + added - removed;
}

struct DiffEntry {
    kind:     i64    = 0,
    node_idx: i64    = -1,
    delta_m:  f32    = 0.0,
}

struct SceneDiff {
    nodes_added:      i64           = 0,
    nodes_removed:    i64           = 0,
    nodes_moved:      i64           = 0,
    lights_delta:     i64           = 0,
    post_vol_delta:   i64           = 0,
    quests_delta:     i64           = 0,
    destructive_warn: bool          = false,
    is_empty:         bool          = true,
    entries:          DiffEntry[64] = [DiffEntry { .. }; 64],
    entry_count:      i64           = 0,
}

fn eq_node_id(a: const world_ir::NodeSpec&, b: const world_ir::NodeSpec&) -> bool {
    if a.id_len != b.id_len || a.id_len <= 0 { return false; }
    for i in a.id_len {
        if a.id[i] != b.id[i] { return false; }
    }
    return true;
}

fn push_diff(d: SceneDiff&, kind: i64, idx: i64, dm: f32) {
    if d.entry_count < MAX_DIFF_ENTRIES {
        d.entries[d.entry_count] = DiffEntry { kind: kind, node_idx: idx, delta_m: dm };
        d.entry_count += 1;
    }
}

// Compute semantic diff between `before` and `after` Worlds for safe AI transactional review!
fn diff_worlds(before: const world_ir::World&, after: const world_ir::World&, out_d: SceneDiff&) -> i64 {
    out_d = SceneDiff { .. };
    let bn = min(before.nodes.len, 10000);
    let an = min(after.nodes.len, 10000);

    for i in bn {
        var found: i64 = -1;
        for j in an {
            if eq_node_id(before.nodes[i], after.nodes[j]) { found = j; break; }
        }
        if found < 0 {
            out_d.nodes_removed += 1;
            push_diff(out_d, DIFF_NODE_REMOVED, i, 0.0);
        } else {
            let dm = length(after.nodes[found].pos - before.nodes[i].pos);
            if dm > 0.01 {
                out_d.nodes_moved += 1;
                push_diff(out_d, DIFF_NODE_MOVED, found, dm);
            }
        }
    }
    for j in an {
        var found = false;
        for i in bn {
            if eq_node_id(before.nodes[i], after.nodes[j]) { found = true; break; }
        }
        if !found {
            out_d.nodes_added += 1;
            push_diff(out_d, DIFF_NODE_ADDED, j, 0.0);
        }
    }

    out_d.lights_delta   = budget_delta_bounded(min(before.lights.len, 100000), min(after.lights.len, 100000));
    out_d.post_vol_delta = budget_delta_bounded(min(before.post_volumes.len, 100000), min(after.post_volumes.len, 100000));
    out_d.quests_delta   = budget_delta_bounded(min(before.quests.len, 100000), min(after.quests.len, 100000));
    out_d.destructive_warn = destructive_drop_detected(bn, min(out_d.nodes_removed, bn));
    let _ = patch_reversible_count(bn, out_d.nodes_added, min(out_d.nodes_removed, bn));

    let total = diff_count_nonneg(out_d.nodes_added, out_d.nodes_removed, out_d.nodes_moved)
              + abs(out_d.lights_delta) + abs(out_d.post_vol_delta) + abs(out_d.quests_delta);
    out_d.is_empty = diff_is_empty_iff_zero(total);
    return total;
}

fn diff_to_json(d: const SceneDiff&, out: u8[>..]&) {
    out.clear();
    out.append("{\"is_empty\":");
    out.append(if d.is_empty { "true" } else { "false" });
    out.append(",\"destructive_warn\":");
    out.append(if d.destructive_warn { "true" } else { "false" });
    format(out, ",\"nodes_added\":", d.nodes_added, ",\"nodes_removed\":", d.nodes_removed,
           ",\"nodes_moved\":", d.nodes_moved, ",\"lights_delta\":", d.lights_delta,
           ",\"post_vol_delta\":", d.post_vol_delta, ",\"quests_delta\":", d.quests_delta, "}");
}
