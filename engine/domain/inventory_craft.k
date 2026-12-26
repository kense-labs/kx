// Pure-K UE5 Inventory, Equipment Modifiers & Atomic Multi-Ingredient Crafting Engine (Wave 11 V5).
// Stackable 64-slot inventory, 8 typed equipment slots with aggregated combat stats,
// durability decay, and two-phase atomic crafting (all-or-nothing ingredient conservation!).
namespace inventory_craft;

import std;

let MAX_INV_SLOTS: i64   = 64;
let MAX_EQUIP_SLOTS: i64 = 8;
let MAX_RECIPES: i64     = 32;
let MAX_STACK_SIZE: i64  = 999;
let MAX_DURABILITY: i64  = 1000;

// --- Native K Formal Verification Contracts (6 LIA SMT obligations) ---

fn valid_inv_slot(idx: i64) -> bool
    ensures result == (idx >= 0 && idx < MAX_INV_SLOTS)
{
    return idx >= 0 && idx < MAX_INV_SLOTS;
}

fn valid_equip_slot(idx: i64) -> bool
    ensures result == (idx >= 0 && idx < MAX_EQUIP_SLOTS)
{
    return idx >= 0 && idx < MAX_EQUIP_SLOTS;
}

fn valid_recipe_idx(idx: i64, count: i64) -> bool
    requires count >= 0 && count <= MAX_RECIPES
    ensures result == (idx >= 0 && idx < count)
{
    return idx >= 0 && idx < count;
}

fn clamp_stack_add(cur: i64, add: i64, max_stack: i64) -> i64
    requires cur >= 0 && add >= 0 && max_stack >= 1 && max_stack <= MAX_STACK_SIZE && cur <= max_stack
    ensures result >= cur && result <= max_stack
{
    let room = max_stack - cur;
    if add >= room { return max_stack; }
    return cur + add;
}

fn craft_has_ingredient(have: i64, need: i64) -> bool
    requires have >= 0 && need >= 0
    ensures result == (have >= need)
{
    return have >= need;
}

fn clamp_durability(d: i64) -> i64
    ensures result >= 0 && result <= MAX_DURABILITY
{
    if d < 0 { return 0; }
    if d > MAX_DURABILITY { return MAX_DURABILITY; }
    return d;
}

struct ItemStack {
    item_id:    i64 = 0, // 0 = empty
    count:      i64 = 0,
    max_stack:  i64 = 99,
    durability: i64 = 1000,
    atk_bonus:  i64 = 0,
    def_bonus:  i64 = 0,
}

struct CraftRecipe {
    in_item:     i64[3] = [0, 0, 0],
    in_count:    i64[3] = [0, 0, 0],
    out_item:    i64    = 0,
    out_count:   i64    = 1,
    out_max_stk: i64    = 99,
    out_atk:     i64    = 0,
    out_def:     i64    = 0,
}

struct Inventory {
    slots:        ItemStack[64] = [ItemStack { .. }; 64],
    equip:        ItemStack[8]  = [ItemStack { .. }; 8],
    crafts_ok:    i64           = 0,
    crafts_fail:  i64           = 0,
}

fn count_item(inv: const Inventory&, item_id: i64) -> i64 {
    if item_id <= 0 { return 0; }
    var total: i64 = 0;
    for i in MAX_INV_SLOTS {
        if inv.slots[i].item_id == item_id && inv.slots[i].count > 0 {
            total += inv.slots[i].count;
        }
    }
    return total;
}

fn can_fit_item(inv: const Inventory&, item_id: i64, amount: i64, max_stack: i64) -> bool {
    if item_id <= 0 || amount <= 0 { return false; }
    let ms = clamp(max_stack, 1, MAX_STACK_SIZE);
    var rem = amount;
    for i in MAX_INV_SLOTS {
        if inv.slots[i].item_id == item_id && inv.slots[i].count < ms {
            rem -= (ms - inv.slots[i].count);
            if rem <= 0 { return true; }
        }
    }
    for i in MAX_INV_SLOTS {
        if inv.slots[i].item_id == 0 || inv.slots[i].count <= 0 {
            rem -= ms;
            if rem <= 0 { return true; }
        }
    }
    return false;
}

fn add_item(inv: Inventory&, item_id: i64, amount: i64, max_stack: i64 = 99,
            atk_bonus: i64 = 0, def_bonus: i64 = 0) -> bool {
    if !can_fit_item(inv, item_id, amount, max_stack) { return false; }
    let ms = clamp(max_stack, 1, MAX_STACK_SIZE);
    var rem = amount;
    // Pass 1: top up existing partial stacks
    for i in MAX_INV_SLOTS {
        if rem <= 0 { break; }
        if inv.slots[i].item_id == item_id && inv.slots[i].count >= 0 && inv.slots[i].count < ms {
            let next_c = clamp_stack_add(inv.slots[i].count, rem, ms);
            rem -= (next_c - inv.slots[i].count);
            inv.slots[i].count = next_c;
        }
    }
    // Pass 2: occupy empty slots
    for i in MAX_INV_SLOTS {
        if rem <= 0 { break; }
        if inv.slots[i].item_id == 0 || inv.slots[i].count <= 0 {
            let put = min(rem, ms);
            inv.slots[i] = ItemStack {
                item_id: item_id, count: put, max_stack: ms,
                durability: MAX_DURABILITY, atk_bonus: atk_bonus, def_bonus: def_bonus,
            };
            rem -= put;
        }
    }
    return rem == 0;
}

fn consume_item(inv: Inventory&, item_id: i64, amount: i64) -> bool {
    if amount <= 0 { return true; }
    let have = count_item(inv, item_id);
    if !craft_has_ingredient(have, amount) { return false; }
    var rem = amount;
    for i in MAX_INV_SLOTS {
        if rem <= 0 { break; }
        if inv.slots[i].item_id == item_id && inv.slots[i].count > 0 {
            let take = min(rem, inv.slots[i].count);
            inv.slots[i].count -= take;
            rem -= take;
            if inv.slots[i].count == 0 { inv.slots[i] = ItemStack { .. }; }
        }
    }
    return rem == 0;
}

// Two-Phase Atomic Multi-Ingredient Crafting (NEVER consumes partial ingredients if recipe or capacity fails!)
fn try_craft(inv: Inventory&, rec: CraftRecipe) -> bool {
    if rec.out_item <= 0 || rec.out_count <= 0 {
        inv.crafts_fail += 1;
        return false;
    }
    // Phase 1: Validate ALL 3 ingredients AND output stack space BEFORE any mutation!
    for k in 3 {
        if rec.in_item[k] > 0 && rec.in_count[k] > 0 {
            let have = count_item(inv, rec.in_item[k]);
            if !craft_has_ingredient(have, rec.in_count[k]) {
                inv.crafts_fail += 1;
                return false;
            }
        }
    }
    if !can_fit_item(inv, rec.out_item, rec.out_count, rec.out_max_stk) {
        inv.crafts_fail += 1;
        return false;
    }
    // Phase 2: Commit ingredient deduction + output insertion atomically
    for k in 3 {
        if rec.in_item[k] > 0 && rec.in_count[k] > 0 {
            let _ = consume_item(inv, rec.in_item[k], rec.in_count[k]);
        }
    }
    let _ = add_item(inv, rec.out_item, rec.out_count, rec.out_max_stk, rec.out_atk, rec.out_def);
    inv.crafts_ok += 1;
    return true;
}

fn equip_from_slot(inv: Inventory&, inv_idx: i64, eq_idx: i64) -> bool {
    if !valid_inv_slot(inv_idx) || !valid_equip_slot(eq_idx) { return false; }
    if inv.slots[inv_idx].item_id <= 0 || inv.slots[inv_idx].count <= 0 { return false; }
    let prev_eq = inv.equip[eq_idx];
    inv.equip[eq_idx] = inv.slots[inv_idx];
    inv.equip[eq_idx].count = 1;
    inv.slots[inv_idx].count -= 1;
    if inv.slots[inv_idx].count <= 0 { inv.slots[inv_idx] = prev_eq; }
    else if prev_eq.item_id > 0 { let _ = add_item(inv, prev_eq.item_id, 1, prev_eq.max_stack, prev_eq.atk_bonus, prev_eq.def_bonus); }
    return true;
}

fn total_equip_stats(inv: const Inventory&) -> i64, i64 {
    var atk: i64 = 0;
    var def: i64 = 0;
    for i in MAX_EQUIP_SLOTS {
        if inv.equip[i].item_id > 0 && inv.equip[i].durability > 0 {
            atk += inv.equip[i].atk_bonus;
            def += inv.equip[i].def_bonus;
        }
    }
    return atk, def;
}

fn damage_equip_durability(inv: Inventory&, eq_idx: i64, wear: i64) -> i64 {
    if !valid_equip_slot(eq_idx) { return 0; }
    inv.equip[eq_idx].durability = clamp_durability(inv.equip[eq_idx].durability - max(0, wear));
    return inv.equip[eq_idx].durability;
}
