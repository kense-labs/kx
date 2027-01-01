// Pure-K UE5.5 Substrate Vertical Slab Layering, Thin-Film Iridescence & Local Fog Optics (KRun-safe).
// Implements physically energy-conserving multi-slab vertical layering (Beer-Lambert medium absorption +
// Airy thin-film spectral interference Fresnel + anisotropic GGX roughness decomposition).
namespace substrate_slab;

import std;
import vec;
import math;

let MAX_SLABS: i64 = 4;

// --- Formally Verified Contracts (Native K Built-In SMT Prover: 6 Obligations) ---

fn clamp_film_thickness_nm(nm: i64) -> i64
    ensures result >= 100 && result <= 1200
{
    if nm < 100 { return 100; }
    if nm > 1200 { return 1200; }
    return nm;
}

fn clamp_ior_milli(ior: i64) -> i64
    ensures result >= 1000 && result <= 2600
{
    if ior < 1000 { return 1000; }
    if ior > 2600 { return 2600; }
    return ior;
}

fn clamp_aniso_milli(a: i64) -> i64
    ensures result >= -1000 && result <= 1000
{
    if a < -1000 { return -1000; }
    if a > 1000 { return 1000; }
    return a;
}

// Energy-conserving vertical slab layering: combined reflectance never exceeds 1000 milli (1.0).
fn energy_conserve_layer_milli(top_refl: i64, base_refl: i64) -> i64
    requires top_refl >= 0 && top_refl <= 1000 && base_refl >= 0 && base_refl <= 1000
    ensures result >= 0 && result <= 1000 && result >= top_refl
{
    let rem = 1000 - top_refl;
    let add = if base_refl < rem { base_refl } else { rem };
    return top_refl + add;
}

// Piecewise-linear Beer-Lambert transmittance bound in milli-units [0..1000].
fn slab_transmittance_bounded(opt_depth_milli: i64) -> i64
    requires opt_depth_milli >= 0 && opt_depth_milli <= 100000
    ensures result >= 0 && result <= 1000
{
    if opt_depth_milli >= 1000 { return 0; }
    return 1000 - opt_depth_milli;
}

fn valid_slab_count(cnt: i64) -> bool
    ensures result == (cnt >= 1 && cnt <= MAX_SLABS)
{
    return cnt >= 1 && cnt <= MAX_SLABS;
}

// Scalar/vec-only struct (ClassDB / MCP reflection-ready!).
struct SlabSpec {
    base_rgb:    float3 = float3 { 0.85, 0.82, 0.78 },
    ior_milli:   i64    = 1500,
    film_nm:     i64    = 420,
    rough_milli: i64    = 220,
    aniso_milli: i64    = 0,
    trans_milli: i64    = 800,
    fog_density: f32    = 0.0,
    fog_height:  f32    = 2.5,
}

// Burley / Disney anisotropic GGX roughness axes (ax, ay).
fn aniso_roughness_axes(rough_milli: i64, aniso_milli: i64) -> f32, f32 {
    let rf: f32 = clamp(rough_milli, 30, 1000);
    let af: f32 = clamp_aniso_milli(aniso_milli);
    let r: f32 = rf * 0.001;
    let a: f32 = af * 0.001;
    let aspect: f32 = sqrt(max(0.1, 1.0 - 0.9 * abs(a)));
    let r2: f32 = r * r;
    let ax: f32 = if a >= 0.0 { r2 / aspect } else { r2 * aspect };
    let ay: f32 = if a >= 0.0 { r2 * aspect } else { r2 / aspect };
    return max(0.002, ax), max(0.002, ay);
}

// Airy thin-film spectral interference Fresnel (RGB wavelengths 650/510/475 nm).
fn eval_thin_film_fresnel(ndotv_in: f32, film_nm_in: i64, ior_milli_in: i64) -> float3 {
    let ndotv = clamp(ndotv_in, 0.02, 1.0);
    let nm: f32 = clamp_film_thickness_nm(film_nm_in);
    let ior_f: f32 = clamp_ior_milli(ior_milli_in);
    let ior: f32 = ior_f * 0.001;
    let sin2_t = max(0.0, 1.0 - ndotv * ndotv) / max(1.0, ior * ior);
    let cos_t = sqrt(max(0.04, 1.0 - sin2_t));
    let opd = 2.0 * ior * nm * cos_t;
    let two_pi: f32 = 6.2831853;
    let ir_r = 0.5 + 0.5 * cos(two_pi * opd / 650.0);
    let ir_g = 0.5 + 0.5 * cos(two_pi * opd / 510.0);
    let ir_b = 0.5 + 0.5 * cos(two_pi * opd / 475.0);
    let f0 = ((ior - 1.0) / (ior + 1.0)) * ((ior - 1.0) / (ior + 1.0));
    let om = 1.0 - ndotv;
    let om5 = om * om * om * om * om;
    let schlick = f0 + (1.0 - f0) * om5;
    return float3 {
        clamp(schlick + (1.0 - schlick) * ir_r * 0.45, 0.0, 1.0),
        clamp(schlick + (1.0 - schlick) * ir_g * 0.45, 0.0, 1.0),
        clamp(schlick + (1.0 - schlick) * ir_b * 0.45, 0.0, 1.0),
    };
}

// Evaluate vertical 2-slab Substrate stack: top iridescent/clearcoat slab over base slab (energy-conserving!).
fn eval_substrate_layered(top: const SlabSpec&, base: const SlabSpec&, ndotv: f32) -> float3, f32 {
    let f_top = eval_thin_film_fresnel(ndotv, top.film_nm, top.ior_milli);
    let tr_f: f32 = slab_transmittance_bounded(clamp(1000 - top.trans_milli, 0, 1000));
    let tr: f32 = tr_f * 0.001;
    let out_rgb = float3 {
        clamp(f_top.x * top.base_rgb.x + (1.0 - f_top.x) * tr * base.base_rgb.x, 0.0, 1.0),
        clamp(f_top.y * top.base_rgb.y + (1.0 - f_top.y) * tr * base.base_rgb.y, 0.0, 1.0),
        clamp(f_top.z * top.base_rgb.z + (1.0 - f_top.z) * tr * base.base_rgb.z, 0.0, 1.0),
    };
    let top_m = clamp(round((f_top.x + f_top.y + f_top.z) * 333.0) as i64, 0, 1000);
    let base_m = clamp(round((base.base_rgb.x + base.base_rgb.y + base.base_rgb.z) * 333.0) as i64, 0, 1000);
    let te_f: f32 = energy_conserve_layer_milli(top_m, base_m);
    let total_e: f32 = te_f * 0.001;
    return out_rgb, total_e;
}

// --- Substrate Incremental PSO Permutation Key ---

let SUBSTRATE_FEAT_THIN_FILM:    i64 = 1;
let SUBSTRATE_FEAT_ANISO:        i64 = 2;
let SUBSTRATE_FEAT_LOCAL_FOG:    i64 = 4;
let SUBSTRATE_FEAT_TRANSMISSION: i64 = 8;

fn valid_perm_feature_bits(bits: i64) -> bool
    ensures result == (bits >= 0 && bits <= 15)
{
    return bits >= 0 && bits <= 15;
}

struct SubstratePermKey {
    slab_count:   i64 = 1,
    feature_bits: i64 = 0,
    perm_hash:    u64 = 0,
}

fn compute_permutation_key(spec: const SlabSpec&, slab_count: i64) -> SubstratePermKey {
    let sc = clamp(slab_count, 1, MAX_SLABS);
    var bits: i64 = 0;
    if spec.film_nm > 100 { bits |= SUBSTRATE_FEAT_THIN_FILM; }
    if spec.aniso_milli != 0 { bits |= SUBSTRATE_FEAT_ANISO; }
    if spec.fog_density > 0.0 { bits |= SUBSTRATE_FEAT_LOCAL_FOG; }
    if spec.trans_milli > 0 { bits |= SUBSTRATE_FEAT_TRANSMISSION; }
    var h: u64 = 14695981039346656037;
    h = (h ^ (sc as u64)) * 1099511628211;
    h = (h ^ (bits as u64)) * 1099511628211;
    return SubstratePermKey { slab_count: sc, feature_bits: bits, perm_hash: h };
}
