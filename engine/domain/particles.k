// Pure-K 3D VFX particle pool, transient blast point-light flashes, and camera trauma.
namespace particles;

import std;
import vec;
import math;

let KIND_FIRE:  i64 = 0; // Additive turbulent HDR fireball / muzzle flash
let KIND_SPARK: i64 = 1; // Additive gravity-affected molten sparks
let KIND_SMOKE: i64 = 2; // Alpha-blended 3D-shaded billowing smoke plume
let KIND_DUST:  i64 = 3; // Alpha-blended concrete/rubble dust
let KIND_RING:  i64 = 4; // Expanding horizontal ground shockwave dust ring

let MAX_PARTICLES: i64 = 4096;
let MAX_LIGHTS:    i64 = 4;

struct Particle {
    pos:   float3 = float3 { 0.0, 0.0, 0.0 },
    vel:   float3 = float3 { 0.0, 0.0, 0.0 },
    size:  f32    = 0.2,
    grow:  f32    = 0.0,
    age:   f32    = 0.0,
    life:  f32    = 1.0,
    color: float4 = float4 { 1.0, 1.0, 1.0, 1.0 },
    kind:  i64    = 0,
}

struct FlashLight {
    pos:       float3 = float3 { 0.0, 0.0, 0.0 },
    color:     float3 = float3 { 4.5, 2.1, 0.7 },
    intensity: f32    = 0.0,
    radius:    f32    = 12.0,
    age:       f32    = 0.0,
    life:      f32    = 0.35,
}

root struct Pool {
    items:          Particle[>..] = [],
    lights:         FlashLight[4] = [FlashLight { .. }; 4],
    next_light:     i64           = 0,
    trauma:         f32           = 0.0,
    exposure_flash: f32           = 0.0,
    seed:           u64           = 20261220,
}

fn reset(p: Pool&) {
    p.items.clear();
    for i in MAX_LIGHTS { p.lights[i] = FlashLight { .. }; }
    p.next_light = 0;
    p.trauma = 0.0;
    p.exposure_flash = 0.0;
}

fn next_u32(p: Pool&) -> u32 {
    // Deterministic xorshift64*
    var x = p.seed;
    if x == 0 { x = 88172645463325252; }
    x ^= x >> 12;
    x ^= x << 25;
    x ^= x >> 27;
    p.seed = x;
    return ((x * 2685821657736338717) >> 32) as u32;
}

fn randf(p: Pool&, lo: f32, hi: f32) -> f32 {
    let u = (next_u32(p) & 16777215) as f32 / 16777215.0;
    return lo + (hi - lo) * u;
}

fn rand_dir(p: Pool&) -> float3 {
    let v = float3 { randf(p, -1.0, 1.0), randf(p, -1.0, 1.0), randf(p, -1.0, 1.0) };
    let n = length(v);
    if n < 0.0001 { return float3 { 0.0, 1.0, 0.0 }; }
    return v * float3 { 1.0 / n, 1.0 / n, 1.0 / n };
}

fn spawn(p: Pool&, item: Particle) {
    if p.items.len < MAX_PARTICLES {
        p.items.push(item);
    } else {
        // Evict the oldest particle slot deterministically.
        let idx = next_u32(p) % MAX_PARTICLES;
        p.items[idx] = item;
    }
}

fn add_flash(p: Pool&, pos: float3, color: float3, intensity: f32, radius: f32, life: f32) {
    let slot = p.next_light % MAX_LIGHTS;
    p.next_light += 1;
    p.lights[slot] = FlashLight {
        pos: pos, color: color, intensity: intensity,
        radius: radius, age: 0.0, life: max(0.05, life),
    };
}

fn add_trauma(p: Pool&, amount: f32) {
    p.trauma = clamp(p.trauma + amount, 0.0, 1.0);
}

fn emit_explosion(p: Pool&, origin: float3, power: f32) {
    let scale = clamp(power / 100.0, 0.4, 2.5);
    // Punchy warm-orange Frostbite dynamic point light illuminating surrounding walls & wet ground
    add_flash(p, origin + float3 { 0.0, 1.4, 0.0 }, float3 { 1.0, 0.48, 0.14 },
              38.0 * scale, 24.0 * scale, 0.68);
    add_trauma(p, 0.55 * scale);
    p.exposure_flash = min(0.32, p.exposure_flash + 0.08 * scale);

    // 1. Expanding broken ground-hug dirt shockwave (linear HDR dark soil dust!)
    spawn(p, Particle {
        pos: float3 { origin.x, max(0.16, min(origin.y, 0.85)), origin.z },
        vel: float3 { 0.0, 0.18, 0.0 },
        size: 1.4 * scale,
        grow: 13.5 * scale,
        age: 0.0,
        life: 0.50,
        color: float4 { 0.032, 0.026, 0.020, 0.28 },
        kind: KIND_RING,
    });
    // 2. Ground-hugging gritty concrete & rubble dust cloud (linear HDR!)
    for i in 18 {
        var dir = rand_dir(p);
        dir.y = abs(dir.y) * 0.25 + 0.05;
        let spd = randf(p, 2.2, 6.2) * scale;
        let shade = randf(p, 0.024, 0.052);
        spawn(p, Particle {
            pos: float3 { origin.x + dir.x * 1.1, max(0.35, origin.y * 0.5), origin.z + dir.z * 1.1 },
            vel: dir * float3 { spd, spd * 0.45, spd },
            size: randf(p, 1.1, 2.0) * scale,
            grow: randf(p, 1.2, 2.0) * scale,
            age: 0.0,
            life: randf(p, 1.4, 2.8),
            color: float4 { shade, shade * 0.88, shade * 0.72, 0.68 },
            kind: KIND_DUST,
        });
    }
    // 3. Dense opaque billowing dark-charcoal volcanic combat smoke column (true linear HDR soot: 0.004..0.016!)
    for i in 38 {
        var dir = rand_dir(p);
        dir.y = abs(dir.y) * 0.95 + 0.25;
        let spd = randf(p, 0.8, 3.8) * scale;
        let shade = randf(p, 0.004, 0.016);
        spawn(p, Particle {
            pos: origin + dir * float3 { 0.75, 0.65, 0.75 },
            vel: dir * float3 { spd, spd, spd },
            size: randf(p, 1.35, 2.65) * scale,
            grow: randf(p, 1.15, 1.95) * scale,
            age: 0.0,
            life: randf(p, 2.2, 4.0),
            color: float4 { shade, shade * 0.94, shade * 0.88, 0.94 },
            kind: KIND_SMOKE,
        });
    }
    // 4. Multi-layered alpha-blended pyrotechnic fireball lobes (spawned AFTER smoke/dust so crimson/amber flames burst boldly OUT of the dark soot column!)
    for i in 22 {
        var dir = rand_dir(p);
        dir.y = abs(dir.y) * 0.82 + 0.16;
        let spd = randf(p, 1.2, 5.4) * scale;
        spawn(p, Particle {
            pos: origin + dir * float3 { 0.75, 0.55, 0.75 },
            vel: dir * float3 { spd, spd, spd },
            size: randf(p, 1.25, 2.35) * scale,
            grow: 2.0 * scale,
            age: 0.0,
            life: randf(p, 0.55, 0.92),
            color: float4 { 1.0, 1.0, 1.0, 0.96 },
            kind: KIND_FIRE,
        });
    }
    // 5. Sparse realistic hot molten sparks
    for i in 12 {
        var dir = rand_dir(p);
        dir.y = abs(dir.y) * 0.85 + 0.15;
        let spd = randf(p, 5.5, 14.0) * scale;
        spawn(p, Particle {
            pos: origin,
            vel: dir * float3 { spd, spd, spd },
            size: randf(p, 0.06, 0.13),
            grow: -0.04,
            age: 0.0,
            life: randf(p, 0.28, 0.65),
            color: float4 { 4.8, 2.1, 0.5, 0.95 },
            kind: KIND_SPARK,
        });
    }
}

fn emit_chip(p: Pool&, point: float3, normal: float3) {
    for i in 6 {
        let dir = normalize(normal + rand_dir(p) * float3 { 0.7, 0.7, 0.7 });
        let spd = randf(p, 3.0, 9.0);
        spawn(p, Particle {
            pos: point,
            vel: dir * float3 { spd, spd, spd },
            size: randf(p, 0.06, 0.12),
            grow: 0.0,
            age: 0.0,
            life: randf(p, 0.16, 0.38),
            color: float4 { 3.2, 2.1, 0.9, 1.0 },
            kind: KIND_SPARK,
        });
    }
    for i in 5 {
        let dir = normalize(normal + rand_dir(p) * float3 { 0.8, 0.8, 0.8 });
        let spd = randf(p, 0.6, 2.2);
        spawn(p, Particle {
            pos: point,
            vel: dir * float3 { spd, spd, spd },
            size: randf(p, 0.22, 0.42),
            grow: 0.85,
            age: 0.0,
            life: randf(p, 0.45, 0.95),
            color: float4 { 0.036, 0.032, 0.027, 0.48 },
            kind: KIND_DUST,
        });
    }
}

fn emit_collapse_dust(p: Pool&, point: float3, intensity: f32) {
    let count = clamp((intensity * 1.5) as i64, 1, 3);
    for i in count {
        var dir = rand_dir(p);
        dir.y = abs(dir.y) * 0.5 + 0.15;
        let spd = randf(p, 0.6, 2.0);
        spawn(p, Particle {
            pos: point,
            vel: dir * float3 { spd, spd, spd },
            size: randf(p, 0.28, 0.55),
            grow: 0.55,
            age: 0.0,
            life: randf(p, 0.5, 1.1),
            color: float4 { 0.028, 0.024, 0.020, 0.30 },
            kind: KIND_DUST,
        });
    }
}

fn step(p: Pool&, dt: f32) {
    if dt <= 0.0 { return; }
    var write: i64 = 0;
    for i in p.items.len {
        var item = p.items[i];
        item.age += dt;
        if item.age >= item.life { continue; }
        if item.kind == KIND_RING {
            item.vel = float3 { 0.0, 0.15, 0.0 };
        } else if item.kind == KIND_SPARK {
            item.vel.y -= 14.0 * dt;
            item.vel = item.vel * float3 { 1.0 - min(0.5, dt * 1.4), 1.0, 1.0 - min(0.5, dt * 1.4) };
        } else if item.kind == KIND_SMOKE || item.kind == KIND_DUST {
            let drag = max(0.2, 1.0 - dt * 1.6);
            item.vel = item.vel * float3 { drag, drag, drag };
            item.vel.y += (if item.kind == KIND_SMOKE { 1.4 } else { 0.35 }) * dt;
        } else {
            let drag = max(0.1, 1.0 - dt * 3.2);
            item.vel = item.vel * float3 { drag, drag, drag };
            item.vel.y += 2.2 * dt;
        }
        item.pos = item.pos + item.vel * float3 { dt, dt, dt };
        item.size = max(0.02, item.size + item.grow * dt);
        p.items[write] = item;
        write += 1;
    }
    p.items.resize(write, Particle { .. });

    for i in MAX_LIGHTS {
        var l = p.lights[i];
        if l.intensity <= 0.0 { continue; }
        l.age += dt;
        if l.age >= l.life { l.intensity = 0.0; }
        p.lights[i] = l;
    }
    p.trauma = max(0.0, p.trauma - dt * 1.45);
    p.exposure_flash = max(0.0, p.exposure_flash - dt * 2.4);
}

fn light_intensity(l: const FlashLight&) -> f32 {
    if l.intensity <= 0.0 || l.life <= 0.0 { return 0.0; }
    let t = clamp(1.0 - l.age / l.life, 0.0, 1.0);
    return l.intensity * t * t;
}

fn shake_offset(p: Pool&, time_sec: f32) -> float3 {
    let mag = p.trauma * p.trauma * 0.42;
    if mag <= 0.0001 { return float3 { 0.0, 0.0, 0.0 }; }
    return float3 {
        sin(time_sec * 47.0) * mag,
        cos(time_sec * 59.0) * mag,
        sin(time_sec * 37.0 + 1.3) * mag * 0.6,
    };
}
