// Pure-K UE5 Procedural Biome Foliage Ecosystem (Multi-Species Ecology, Moisture/Slope/Shade & HLOD Impostors, Wave 11 V3).
// Evaluates elevation, slope, moisture, canopy shade exclusion, and mother-tree sapling clustering
// across up to 8 ecological species for open-world procedural forests & meadows!
namespace biome_foliage;

import std;
import vec;
import math;

let MAX_SPECIES: i64        = 8;
let MAX_FOLIAGE_INSTS: i64  = 256;

// --- Native K Formal Verification Contracts (6 LIA SMT obligations) ---

fn valid_species_idx(idx: i64, count: i64) -> bool
    requires count >= 0 && count <= MAX_SPECIES
    ensures result == (idx >= 0 && idx < count)
{
    return idx >= 0 && idx < count;
}

fn valid_species_count(count: i64) -> bool
    ensures result == (count >= 0 && count <= MAX_SPECIES)
{
    return count >= 0 && count <= MAX_SPECIES;
}

fn valid_foliage_idx(idx: i64, count: i64) -> bool
    requires count >= 0 && count <= MAX_FOLIAGE_INSTS
    ensures result == (idx >= 0 && idx < count)
{
    return idx >= 0 && idx < count;
}

fn valid_foliage_count(count: i64) -> bool
    ensures result == (count >= 0 && count <= MAX_FOLIAGE_INSTS)
{
    return count >= 0 && count <= MAX_FOLIAGE_INSTS;
}

fn clamp_moisture_pct(pct: i64) -> i64
    ensures result >= 0 && result <= 100
{
    if pct < 0 { return 0; }
    if pct > 100 { return 100; }
    return pct;
}

// Distance-based foliage wind animation LOD: 2=full skeletal/vertex wind, 1=simple bend, 0=static impostor.
fn foliage_wind_lod(dist_m: i64) -> i64
    ensures result >= 0 && result <= 2
{
    if dist_m >= 60 { return 0; }
    if dist_m >= 25 { return 1; }
    return 2;
}

struct SpeciesRule {
    species_id:       i64 = 0,
    min_alt:          f32 = 0.0,
    max_alt:          f32 = 100.0,
    max_slope_deg:    f32 = 35.0,
    opt_moisture:     f32 = 0.5, // 0 = desert, 1 = wetland
    canopy_radius:    f32 = 2.0,
    impostor_dist:    f32 = 55.0,
    sapling_count:    i64 = 2,
    min_scale:        f32 = 0.8,
    max_scale:        f32 = 1.35,
}

struct FoliageInstance {
    species_idx:   i64    = 0,
    pos:           float3 = float3 { 0.0, 0.0, 0.0 },
    yaw_rad:       f32    = 0.0,
    scale:         f32    = 1.0,
    canopy_r:      f32    = 2.0,
    impostor_dist: f32    = 55.0,
    is_sapling:    bool   = false,
}

struct Ecosystem {
    species:       SpeciesRule[8]       = [SpeciesRule { .. }; 8],
    species_count: i64                  = 0,
    instances:     FoliageInstance[256] = [FoliageInstance { .. }; 256],
    inst_count:    i64                  = 0,
}

fn add_species(eco: Ecosystem&, rule: SpeciesRule) -> i64 {
    if !valid_species_count(eco.species_count) || eco.species_count >= MAX_SPECIES { return -1; }
    let idx = eco.species_count;
    eco.species[idx] = rule;
    eco.species_count += 1;
    return idx;
}

fn hash_u32(x: u32) -> u32 {
    var v = x ^ 0x9E3779B9;
    v = (v ^ (v >> 16)) * 2246822519;
    v = (v ^ (v >> 13)) * 3266489917;
    return v ^ (v >> 16);
}

fn rand01(seed: u32&) -> f32 {
    seed = hash_u32(seed + 1013904223);
    let m: u32 = seed & 16777215;
    let mf: f32 = m;
    return mf / 16777216.0;
}

// Compute ecological fitness score [0..1] for species `r` at `(alt, slope_deg, moisture)`.
fn species_fitness(r: SpeciesRule, alt: f32, slope_deg: f32, moisture: f32) -> f32 {
    if alt < r.min_alt || alt > r.max_alt || slope_deg > r.max_slope_deg { return 0.0; }
    let m_pct: f32 = clamp_moisture_pct(round(moisture * 100.0) as i64);
    let m = m_pct * 0.01;
    let m_diff = abs(m - clamp(r.opt_moisture, 0.0, 1.0));
    let m_score = max(0.0, 1.0 - m_diff * 1.8);
    let mid_alt = (r.min_alt + r.max_alt) * 0.5;
    let half_alt = max(1.0, (r.max_alt - r.min_alt) * 0.5);
    let alt_score = max(0.15, 1.0 - abs(alt - mid_alt) / half_alt * 0.65);
    return m_score * alt_score;
}

fn shade_conflict(eco: const Ecosystem&, p: float3, radius: f32) -> bool {
    let cnt = min(eco.inst_count, MAX_FOLIAGE_INSTS);
    for i in cnt {
        let e = eco.instances[i];
        let dx = p.x - e.pos.x;
        let dz = p.z - e.pos.z;
        let min_r = (radius + e.canopy_r) * 0.72;
        if (dx * dx + dz * dz) < (min_r * min_r) { return true; }
    }
    return false;
}

// Deterministic Multi-Species Ecological Scatter + Mother-Tree Sapling Clustering!
fn populate_biome_patch(eco: Ecosystem&, area_min: float2, area_max: float2,
                        attempts: i64, seed_in: u32) -> i64 {
    eco.inst_count = 0;
    if eco.species_count <= 0 { return 0; }
    var seed = seed_in;
    let n_att = clamp(attempts, 1, 512);

    for _ in n_att {
        if eco.inst_count >= MAX_FOLIAGE_INSTS { break; }
        let rx = rand01(seed);
        let rz = rand01(seed);
        let wx = area_min.x + (area_max.x - area_min.x) * rx;
        let wz = area_min.y + (area_max.y - area_min.y) * rz;

        // Deterministic procedural terrain altitude, slope & river-valley moisture
        let alt = 12.0 + sin(wx * 0.06) * 8.0 + cos(wz * 0.05) * 6.0;
        let gx = cos(wx * 0.06) * 0.48;
        let gz = -sin(wz * 0.05) * 0.30;
        let slope_deg = atan(sqrt(gx * gx + gz * gz)) * 57.29578;
        let moisture = clamp(0.55 - (alt - 10.0) * 0.025 + sin((wx + wz) * 0.04) * 0.25, 0.0, 1.0);

        // Pick best-fit competing species at this micro-habitat
        var best_si: i64 = -1;
        var best_fit: f32 = 0.15;
        for si in min(eco.species_count, MAX_SPECIES) {
            let f = species_fitness(eco.species[si], alt, slope_deg, moisture);
            if f > best_fit { best_fit = f; best_si = si; }
        }
        if best_si < 0 { continue; }
        let sp = eco.species[best_si];
        let p = float3 { wx, alt, wz };
        if shade_conflict(eco, p, sp.canopy_radius) { continue; }

        let sc = sp.min_scale + (sp.max_scale - sp.min_scale) * rand01(seed);
        let yaw = rand01(seed) * 6.2831853;
        eco.instances[eco.inst_count] = FoliageInstance {
            species_idx: best_si, pos: p, yaw_rad: yaw, scale: sc,
            canopy_r: sp.canopy_radius * sc, impostor_dist: sp.impostor_dist, is_sapling: false,
        };
        eco.inst_count += 1;

        // Spawn clustered saplings around mother tree canopy perimeter
        let saps = clamp(sp.sapling_count, 0, 3);
        for _k in saps {
            if eco.inst_count >= MAX_FOLIAGE_INSTS { break; }
            let ang = rand01(seed) * 6.2831853;
            let dist = sp.canopy_radius * (1.15 + rand01(seed) * 0.85);
            let sp_pos = float3 { wx + cos(ang) * dist, alt, wz + sin(ang) * dist };
            let sap_r = sp.canopy_radius * 0.45;
            if !shade_conflict(eco, sp_pos, sap_r) {
                eco.instances[eco.inst_count] = FoliageInstance {
                    species_idx: best_si, pos: sp_pos, yaw_rad: rand01(seed) * 6.2831853,
                    scale: sc * 0.52, canopy_r: sap_r, impostor_dist: sp.impostor_dist * 0.7, is_sapling: true,
                };
                eco.inst_count += 1;
            }
        }
    }
    return eco.inst_count;
}
