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

// Glass-local metres relative to the driver's neutral eye. Each bead stores
// (x, y, radius, age). CPU sweep tests and the GPU use this same array.
let WIPER_BASE: f32 = -0.219;
let WIPER_INNER: f32 = 0.075;
let WIPER_OUTER: f32 = 0.516;
let WIPER_HALF: f32 = 0.006;
struct Windshield {
    beads: float4[64] = [float4 { 0.0, 0.0, 0.0, 0.0 }; 64],
    count: i64 = 0,
    hits: i64 = 0,
    wiped: i64 = 0,
    drained: i64 = 0,
    angle: f32 = -1.39,
    phase: f32 = 0.0,
    reversing: bool = false,
    seed: u64 = 20261220 ^ 0x51460315,
}

root struct Pool {
    items:          Particle[>..] = [],
    lights:         FlashLight[4] = [FlashLight { .. }; 4],
    next_light:     i64           = 0,
    trauma:         f32           = 0.0,
    exposure_flash: f32           = 0.0,
    seed:           u64           = 20261220,
    weather_seed:   u64           = 20261220 ^ 0x31415926,
    audio_seed:     u64           = 20261220 ^ 0x27182818,
    glass:          Windshield    = Windshield { .. },
}

// Formal particle-pool, flash-light ring & windshield bead-slot bounds (native K compiler + SMT verified).
fn next_flash_slot(cur: i64) -> i64
    requires cur >= 0 && cur < MAX_LIGHTS
    ensures result >= 0 && result < MAX_LIGHTS
{
    if cur + 1 >= MAX_LIGHTS { return 0; }
    return cur + 1;
}

fn checked_particle_slot(count: i64) -> i64
    requires count >= 0
    ensures result == -1 || (result >= 0 && result < MAX_PARTICLES)
{
    if count >= MAX_PARTICLES { return -1; }
    return count;
}

fn checked_bead_slot(count: i64) -> i64
    requires count >= 0
    ensures result == -1 || (result >= 0 && result < 64)
{
    if count >= 64 { return -1; }
    return count;
}

fn reset(p: Pool&, seed: u64 = 20261220) {
    p.items.clear();
    for i in MAX_LIGHTS { p.lights[i] = FlashLight { .. }; }
    p.next_light = 0;
    p.trauma = 0.0;
    p.exposure_flash = 0.0;
    p.seed = seed;
    p.weather_seed = seed ^ 0x31415926;
    p.audio_seed = seed ^ 0x27182818;
    p.glass = Windshield { seed: seed ^ 0x51460315, .. };
}

fn advance(seed: u64&) -> u32 {
    // Deterministic xorshift64*
    var x = seed;
    if x == 0 { x = 88172645463325252; }
    x ^= x >> 12;
    x ^= x << 25;
    x ^= x >> 27;
    seed = x;
    return ((x * 2685821657736338717) >> 32) as u32;
}

fn next_u32(p: Pool&) -> u32 {
    return advance(p.seed);
}

// Separate streams let weather edits preserve particle paths and audio pitch.
fn weather_random(p: Pool&) -> f32 {
    return (advance(p.weather_seed) & 16777215) as f32 / 16777215.0;
}

fn audio_random(p: Pool&) -> f32 {
    return (advance(p.audio_seed) & 16777215) as f32 / 16777215.0;
}

fn glass_random(g: Windshield&) -> f32 {
    return (advance(g.seed) & 16777215) as f32 / 16777215.0;
}

// Use the entire swept angle, including the width of the blade. Testing just
// the final blade segment would skip beads near its tip at high angular speed.
fn swept(bead: float4, a: f32, b: f32) -> bool {
    let y = bead.y - WIPER_BASE;
    let distance = sqrt(bead.x * bead.x + y * y);
    if distance < WIPER_INNER - bead.z || distance > WIPER_OUTER + bead.z { return false; }
    let margin = asin(clamp((WIPER_HALF + bead.z) / distance, 0.0, 1.0));
    let theta = atan2(bead.x, y);
    return theta >= min(a, b) - margin && theta <= max(a, b) + margin;
}

// Returns this tick's new impact for the mixer. No second audio RNG draw.
fn step_glass(g: Windshield&, dt: f32, rain: bool) -> float4 {
    let none = float4 { 0.0, 0.0, 0.0, 0.0 };
    g.reversing = false;
    if dt <= 0.0 { return none; }
    if !rain {
        g.drained += g.count;
        g.count = 0;
        g.phase = 0.0;
        g.angle = -1.39;
        return none;
    }
    let last = g.angle;
    let prev = g.phase;
    g.phase += dt * 4.8;
    if g.phase >= 6.2831853 { g.phase -= 6.2831853; }
    g.reversing = g.phase < prev || (prev < 3.14159265 && g.phase >= 3.14159265);
    g.angle = -1.39 * cos(g.phase);
    var kept: i64 = 0;
    for i in g.count {
        var b = g.beads[i];
        b.w += dt;
        b.y -= dt * (0.006 + b.z * b.z * 850.0) * min(1.0, b.w * 4.0);
        if b.y <= -0.21 || b.w > 1.2 { g.drained += 1; continue; }
        if swept(b, last, g.angle) { g.wiped += 1; continue; }
        g.beads[kept] = b;
        kept += 1;
    }
    g.count = kept;
    if kept == g.beads.len { return none; }
    let x = glass_random(g) * 0.96 - 0.48;
    let y = glass_random(g) * 0.49 - 0.20;
    let r = 0.0018 + glass_random(g) * 0.0054;
    let hit = float4 { x, y, r, 0.0 };
    if swept(hit, g.angle, g.angle) { return none; }
    g.beads[g.count] = hit;
    g.count += 1;
    g.hits += 1;
    return hit;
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
    // Punchy warm-orange Frostbite dynamic point light illuminating surrounding walls, rubble, IFV & pad!
    add_flash(p, origin + float3 { 0.0, 1.6, 0.0 }, float3 { 1.0, 0.46, 0.12 },
              95.0 * scale, 26.0 * scale, 0.72);
    add_trauma(p, 0.55 * scale);
    p.exposure_flash = min(0.32, p.exposure_flash + 0.08 * scale);

    // 1. Expanding broken ground-hug dirt shockwave (linear HDR dark soil dust!)
    spawn(p, Particle {
        pos: float3 { origin.x, max(0.20, min(origin.y, 0.90)), origin.z },
        vel: float3 { 0.0, 0.20, 0.0 },
        size: 1.8 * scale,
        grow: 16.5 * scale,
        age: 0.0,
        life: 0.65,
        color: float4 { 0.055, 0.044, 0.032, 0.56 },
        kind: KIND_RING,
    });
    // 2. Ground-hugging gritty concrete & rubble shockwave dust skirt (expands across helipad!)
    for i in 26 {
        var dir = rand_dir(p);
        dir.y = abs(dir.y) * 0.22 + 0.06;
        let spd = randf(p, 3.0, 8.2) * scale;
        let shade = randf(p, 0.032, 0.068);
        spawn(p, Particle {
            pos: float3 { origin.x + dir.x * 1.4, max(0.45, origin.y * 0.45), origin.z + dir.z * 1.4 },
            vel: dir * float3 { spd, spd * 0.40, spd },
            size: randf(p, 1.35, 2.55) * scale,
            grow: randf(p, 1.55, 2.65) * scale,
            age: 0.0,
            life: randf(p, 2.2, 3.8),
            color: float4 { shade, shade * 0.88, shade * 0.72, 0.84 },
            kind: KIND_DUST,
        });
    }
    // 3. Towering rising Frostbite sunlit charcoal combat smoke column (rises cleanly above the scorched crater!)
    for i in 38 {
        var dir = rand_dir(p);
        dir.y = abs(dir.y) * 1.45 + 0.65;
        let spd = randf(p, 2.2, 6.4) * scale;
        let shade = randf(p, 0.05, 0.12);
        spawn(p, Particle {
            pos: origin + float3 { dir.x * 1.05, 1.2 + abs(dir.y) * 1.15, dir.z * 1.05 },
            vel: float3 { dir.x * spd * 0.56, dir.y * spd * 1.22, dir.z * spd * 0.56 },
            size: randf(p, 1.25, 2.35) * scale,
            grow: randf(p, 1.45, 2.45) * scale,
            age: 0.0,
            life: randf(p, 3.2, 5.4),
            color: float4 { shade, shade * 0.96, shade * 0.92, 0.84 },
            kind: KIND_SMOKE,
        });
    }
    // 4. Fierce turbulent inner incandescent fire tongues bursting visibly through the charcoal smoke column!
    for i in 18 {
        var dir = rand_dir(p);
        dir.y = abs(dir.y) * 0.95 + 0.25;
        let spd = randf(p, 1.4, 4.8) * scale;
        spawn(p, Particle {
            pos: origin + float3 { dir.x * 0.72, 0.55 + abs(dir.y) * 0.65, dir.z * 0.72 },
            vel: dir * float3 { spd, spd, spd },
            size: randf(p, 0.82, 1.48) * scale,
            grow: 1.35 * scale,
            age: 0.0,
            life: randf(p, 0.55, 0.95),
            color: float4 { 1.0, 1.0, 1.0, 0.94 },
            kind: KIND_FIRE,
        });
    }
    // 5. Crisp flying molten sparks & glowing embers
    for i in 24 {
        var dir = rand_dir(p);
        dir.y = abs(dir.y) * 0.85 + 0.15;
        let spd = randf(p, 5.5, 16.0) * scale;
        spawn(p, Particle {
            pos: origin + float3 { 0.0, 0.4, 0.0 },
            vel: dir * float3 { spd, spd, spd },
            size: randf(p, 0.07, 0.15),
            grow: -0.04,
            age: 0.0,
            life: randf(p, 0.35, 0.85),
            color: float4 { 6.5, 2.8, 0.55, 0.98 },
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
    let count = clamp(floor(intensity * 1.5) as i64, 1, 3);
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
