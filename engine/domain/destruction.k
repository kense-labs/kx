// Pure-K structural destruction domain model: material presets, block health,
// stress-weld bookkeeping, radial blast attenuation, and chain detonations.
namespace destruction;

import std;
import vec;
import math;

let MAT_CONCRETE:  i64 = 0;
let MAT_BRICK:     i64 = 1;
let MAT_STEEL:     i64 = 2;
let MAT_WOOD:      i64 = 3;
let MAT_EXPLOSIVE: i64 = 4;
let MAT_GROUND:    i64 = 5;

struct Material {
    density:          f32,
    friction:         f32,
    restitution:      f32,
    max_hp:           f32,
    force_threshold:  f32,
    torque_threshold: f32,
    explosion_scale:  f32,
    roughness:        f32,
    metallic:         f32,
    albedo:           u8[4],
}

fn material(kind: i64) -> Material {
    match kind {
        1 => Material {
            density: 1.8, friction: 0.72, restitution: 0.08, max_hp: 55.0,
            force_threshold: 2800.0, torque_threshold: 1800.0, explosion_scale: 1.25,
            roughness: 0.88, metallic: 0.02, albedo: [168, 86, 66, 255],
        },
        2 => Material {
            density: 4.5, friction: 0.45, restitution: 0.12, max_hp: 160.0,
            force_threshold: 16000.0, torque_threshold: 12000.0, explosion_scale: 0.75,
            roughness: 0.34, metallic: 0.82, albedo: [92, 102, 114, 255],
        },
        3 => Material {
            density: 0.7, friction: 0.65, restitution: 0.14, max_hp: 35.0,
            force_threshold: 1400.0, torque_threshold: 900.0, explosion_scale: 1.5,
            roughness: 0.82, metallic: 0.0, albedo: [152, 112, 74, 255],
        },
        4 => Material {
            density: 1.1, friction: 0.55, restitution: 0.15, max_hp: 20.0,
            force_threshold: 900.0, torque_threshold: 600.0, explosion_scale: 1.4,
            roughness: 0.38, metallic: 0.45, albedo: [216, 48, 36, 255],
        },
        5 => Material {
            density: 0.0, friction: 0.82, restitution: 0.05, max_hp: 99999.0,
            force_threshold: 999999.0, torque_threshold: 999999.0, explosion_scale: 0.0,
            roughness: 0.92, metallic: 0.0, albedo: [104, 108, 102, 255],
        },
        _ => Material {
            density: 2.4, friction: 0.76, restitution: 0.06, max_hp: 95.0,
            force_threshold: 8500.0, torque_threshold: 6500.0, explosion_scale: 1.0,
            roughness: 0.86, metallic: 0.04, albedo: [158, 156, 148, 255],
        },
    }
}

struct Block {
    mat:          i64  = 0,
    hp:           f32  = 100.0,
    max_hp:       f32  = 100.0,
    load_bearing: bool = false,
    explosive:    bool = false,
    detonated:    bool = false,
    detached:     bool = false,
    fuse_sec:     f32  = -1.0,
}

struct Weld {
    a:      i64  = -1,
    b:      i64  = -1,
    intact: bool = true,
}

root struct State {
    blocks:       Block[>..] = [],
    welds:        Weld[>..]  = [],
    broken_welds: i64        = 0,
    detonations:  i64        = 0,
    initial_hp:   f32        = 0.0,
}

fn clear(s: State&) {
    s.blocks.clear();
    s.welds.clear();
    s.broken_welds = 0;
    s.detonations = 0;
    s.initial_hp = 0.0;
}

fn register_block(s: State&, mat_kind: i64, load_bearing: bool = false) -> i64 {
    let m = material(mat_kind);
    let hp = if load_bearing { m.max_hp * 1.35 } else { m.max_hp };
    let id = s.blocks.len;
    s.blocks.push(Block {
        mat: mat_kind,
        hp: hp,
        max_hp: hp,
        load_bearing: load_bearing,
        explosive: mat_kind == MAT_EXPLOSIVE,
        ..
    });
    if mat_kind != MAT_GROUND { s.initial_hp += hp; }
    return id;
}

fn register_weld(s: State&, a: i64, b: i64) -> i64 {
    let id = s.welds.len;
    s.welds.push(Weld { a: a, b: b, intact: true });
    return id;
}

// Formal index & intact-weld invariant guards (native K compiler + SMT verified).
fn checked_index(id: i64, count: i64) -> i64
    requires count >= 0
    ensures result == -1 || (result >= 0 && result < count)
{
    if id < 0 || id >= count { return -1; }
    return id;
}

fn remaining_welds(total: i64, broken: i64) -> i64
    requires total >= 0 && broken >= 0 && broken <= total
    ensures result >= 0 && result <= total && result == total - broken
{
    return total - broken;
}

fn mark_weld_broken(s: State&, weld_id: i64) -> bool {
    let wid = checked_index(weld_id, s.welds.len);
    if wid < 0 || !s.welds[wid].intact { return false; }
    s.welds[wid].intact = false;
    s.broken_welds += 1;
    let a = checked_index(s.welds[wid].a, s.blocks.len);
    let b = checked_index(s.welds[wid].b, s.blocks.len);
    if a >= 0 { s.blocks[a].detached = true; }
    if b >= 0 { s.blocks[b].detached = true; }
    return true;
}

fn intact_welds(s: const State&) -> i64 {
    if s.broken_welds < 0 || s.broken_welds > s.welds.len { return 0; }
    return remaining_welds(s.welds.len, s.broken_welds);
}

// Smooth quadratic radial blast damage falloff inside radius.
fn blast_damage(distance: f32, radius: f32, power: f32) -> f32 {
    if radius <= 0.0 || distance >= radius || power <= 0.0 { return 0.0; }
    let t = 1.0 - distance / radius;
    return power * t * t;
}

// Apply damage to a block. Returns true if an explosive block was newly primed.
fn apply_damage(s: State&, block_id: i64, amount: f32, chain_delay: f32 = 0.08) -> bool {
    let bid = checked_index(block_id, s.blocks.len);
    if bid < 0 || amount <= 0.0 { return false; }
    var b = s.blocks[bid];
    if b.mat == MAT_GROUND { return false; }
    b.hp = max(0.0, b.hp - amount);
    var primed = false;
    if b.explosive && !b.detonated && b.hp <= b.max_hp * 0.5 && b.fuse_sec < 0.0 {
        b.fuse_sec = max(0.01, chain_delay);
        primed = true;
    }
    s.blocks[block_id] = b;
    return primed;
}

// Advance primed explosive fuses. Appends newly detonated block IDs into `fired`.
fn step_fuses(s: State&, dt: f32, fired: i64[>..]&) {
    fired.clear();
    if dt <= 0.0 { return; }
    for i in s.blocks.len {
        var b = s.blocks[i];
        if !b.explosive || b.detonated || b.fuse_sec < 0.0 { continue; }
        b.fuse_sec -= dt;
        if b.fuse_sec <= 0.0 {
            b.detonated = true;
            b.hp = 0.0;
            b.fuse_sec = -1.0;
            s.detonations += 1;
            fired.push(i);
        }
        s.blocks[i] = b;
    }
}

fn damage_ratio(s: const State&, block_id: i64) -> f32 {
    let bid = checked_index(block_id, s.blocks.len);
    if bid < 0 { return 0.0; }
    let b = s.blocks[bid];
    if b.max_hp <= 0.0 { return 0.0; }
    return clamp(1.0 - b.hp / b.max_hp, 0.0, 1.0);
}

// Structural integrity [0..1] combines intact weld ratio (65%) and remaining block HP (35%).
fn integrity_ratio(s: const State&) -> f32 {
    var hp_now: f32 = 0.0;
    for i in s.blocks.len {
        if s.blocks[i].mat != MAT_GROUND { hp_now += s.blocks[i].hp; }
    }
    let hp_frac = if s.initial_hp > 0.0 { clamp(hp_now / s.initial_hp, 0.0, 1.0) } else { 1.0 };
    if s.welds.len == 0 { return hp_frac; }
    let weld_frac = clamp(intact_welds(s) as f32 / s.welds.len, 0.0, 1.0);
    return weld_frac * 0.65 + hp_frac * 0.35;
}
