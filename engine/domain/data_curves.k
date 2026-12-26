// Pure-K UE5 CurveTable Data Asset, O(1) Vose Alias Weighted Loot Table & Procedural 3D Lightning Arcs (Wave 12 X6).
// Designer-driven Hermite/Linear/Step scaling tables, strict O(1) probability distribution sampling,
// and recursive midpoint-displacement 3D lightning/beam ribbon geometry!
namespace data_curves;

import std;
import vec;
import math;

let MAX_CURVE_KEYS:   i64 = 32;
let MAX_ALIAS_ITEMS:  i64 = 32;
let MAX_ARC_DEPTH:    i64 = 5;  // 2^5 + 1 = 33 segments max

let CURVE_STEP:    i64 = 0;
let CURVE_LINEAR:  i64 = 1;
let CURVE_HERMITE: i64 = 2;
let CURVE_MODE_MAX: i64 = 2;

// --- Native K Formal Verification Contracts (5 LIA SMT obligations) ---

fn valid_curve_key(idx: i64, count: i64) -> bool
    requires count >= 0 && count <= MAX_CURVE_KEYS
    ensures result == (idx >= 0 && idx < count)
{
    return idx >= 0 && idx < count;
}

fn valid_curve_mode(mode: i64) -> bool
    ensures result == (mode >= CURVE_STEP && mode <= CURVE_MODE_MAX)
{
    return mode >= CURVE_STEP && mode <= CURVE_MODE_MAX;
}

fn valid_alias_entry(idx: i64, count: i64) -> bool
    requires count >= 0 && count <= MAX_ALIAS_ITEMS
    ensures result == (idx >= 0 && idx < count)
{
    return idx >= 0 && idx < count;
}

fn valid_arc_depth(depth: i64) -> bool
    ensures result == (depth >= 1 && depth <= MAX_ARC_DEPTH)
{
    return depth >= 1 && depth <= MAX_ARC_DEPTH;
}

fn clamp_weight_val(w: i64) -> i64
    ensures result >= 0 && result <= 100000
{
    if w < 0 { return 0; }
    if w > 100000 { return 100000; }
    return w;
}

// --- 1. UE5 CurveTable Data Asset ---

struct CurveKey {
    t:       f32 = 0.0,
    val:     f32 = 0.0,
    tangent: f32 = 0.0,
}

struct CurveTable {
    keys:  CurveKey[32] = [CurveKey { .. }; 32],
    count: i64          = 0,
    mode:  i64          = CURVE_HERMITE,
}

fn curve_add_key(ct: CurveTable&, t: f32, val: f32, tangent: f32 = 0.0) -> bool {
    if ct.count >= MAX_CURVE_KEYS { return false; }
    if ct.count > 0 && t < ct.keys[ct.count - 1].t { return false; }
    ct.keys[ct.count] = CurveKey { t: t, val: val, tangent: tangent };
    ct.count += 1;
    return true;
}

fn curve_eval(ct: const CurveTable&, x: f32) -> f32 {
    let n = min(ct.count, MAX_CURVE_KEYS);
    if n <= 0 { return 0.0; }
    if n == 1 || x <= ct.keys[0].t { return ct.keys[0].val; }
    if x >= ct.keys[n - 1].t { return ct.keys[n - 1].val; }
    var i: i64 = 0;
    while i + 1 < n && ct.keys[i + 1].t < x { i += 1; }
    let k0 = ct.keys[i];
    let k1 = ct.keys[i + 1];
    if ct.mode == CURVE_STEP { return k0.val; }
    let span = max(1.0e-5, k1.t - k0.t);
    let u = clamp((x - k0.t) / span, 0.0, 1.0);
    if ct.mode == CURVE_LINEAR { return k0.val + (k1.val - k0.val) * u; }
    // Cubic Hermite Spline
    let u2 = u * u;
    let u3 = u2 * u;
    let h00 =  2.0 * u3 - 3.0 * u2 + 1.0;
    let h10 =        u3 - 2.0 * u2 + u;
    let h01 = -2.0 * u3 + 3.0 * u2;
    let h11 =        u3 -       u2;
    return h00 * k0.val + h10 * span * k0.tangent + h01 * k1.val + h11 * span * k1.tangent;
}

// --- 2. Vose Alias Method O(1) Weighted Loot / Drop Table ---

struct AliasTable {
    item_ids: i64[32] = [0; 32],
    prob:     f32[32] = [1.0; 32],
    alias:    i64[32] = [0; 32],
    count:    i64     = 0,
}

fn build_alias_table(ids: const i64[:], weights: const i64[:], out_at: AliasTable&) -> bool {
    out_at = AliasTable { .. };
    let n = min(min(ids.len, weights.len), MAX_ALIAS_ITEMS);
    if n <= 0 { return false; }
    var sum_w: f64 = 0.0;
    var scaled: f32[32] = [0.0; 32];
    for i in n {
        let w_i = clamp_weight_val(weights[i]);
        let wf: f64 = w_i;
        sum_w += wf;
        out_at.item_ids[i] = ids[i];
    }
    if sum_w <= 0.0 { return false; }

    var small: i64[32] = [0; 32];
    var large: i64[32] = [0; 32];
    var sn: i64 = 0;
    var ln: i64 = 0;
    let nf: f64 = n;
    for i in n {
        let w_i = clamp_weight_val(weights[i]);
        let wf: f64 = w_i;
        let sc = ((wf * nf) / sum_w) as f32;
        scaled[i] = sc;
        if sc < 1.0 { small[sn] = i; sn += 1; }
        else { large[ln] = i; ln += 1; }
    }
    while sn > 0 && ln > 0 {
        sn -= 1; let s = small[sn];
        ln -= 1; let l = large[ln];
        out_at.prob[s] = scaled[s];
        out_at.alias[s] = l;
        scaled[l] = (scaled[l] + scaled[s]) - 1.0;
        if scaled[l] < 1.0 { small[sn] = l; sn += 1; }
        else { large[ln] = l; ln += 1; }
    }
    while ln > 0 { ln -= 1; let l = large[ln]; out_at.prob[l] = 1.0; out_at.alias[l] = l; }
    while sn > 0 { sn -= 1; let s = small[sn]; out_at.prob[s] = 1.0; out_at.alias[s] = s; }
    out_at.count = n;
    return true;
}

// Strict O(1) weighted draw using 2 uniform random values `u_col`, `u_coin` in [0..1).
fn sample_alias_o1(at: const AliasTable&, u_col: f32, u_coin: f32) -> i64 {
    if at.count <= 0 || at.count > MAX_ALIAS_ITEMS { return -1; }
    let nf: f32 = at.count;
    let col = clamp(floor(clamp(u_col, 0.0, 0.99999) * nf) as i64, 0, at.count - 1);
    if clamp(u_coin, 0.0, 0.99999) < at.prob[col] { return at.item_ids[col]; }
    let al = at.alias[col];
    if !valid_alias_entry(al, at.count) { return at.item_ids[col]; }
    return at.item_ids[al];
}

// --- 3. Procedural 3D Lightning / Beam Midpoint-Displacement Polyline ---

fn arc_rand_signed(seed: u32&) -> f32 {
    var x = seed ^ 0x9E3779B9;
    x = (x ^ (x >> 16)) * 2246822519;
    x = (x ^ (x >> 13)) * 3266489917;
    seed = x ^ (x >> 16);
    let m: u32 = seed & 65535;
    let mf: f32 = m;
    return (mf / 32767.5) - 1.0;
}

fn build_lightning_arc(start_pt: float3, end_pt: float3, depth: i64, jitter: f32,
                       seed_in: u32, out_pts: float3[>..]&) -> i64 {
    out_pts.clear();
    let d = clamp(depth, 1, MAX_ARC_DEPTH);
    var segs: i64 = 1;
    for _ in d { segs *= 2; }
    out_pts.resize(segs + 1, float3 { 0.0, 0.0, 0.0 });
    out_pts[0] = start_pt;
    out_pts[segs] = end_pt;

    let axis = normalize(end_pt - start_pt);
    let up_ref = if abs(axis.y) < 0.95 { float3 { 0.0, 1.0, 0.0 } } else { float3 { 1.0, 0.0, 0.0 } };
    let r_dir = normalize(cross(axis, up_ref));
    let u_dir = normalize(cross(r_dir, axis));

    var seed = seed_in;
    var step = segs;
    var amp = max(0.01, jitter);
    while step > 1 {
        let half = step / 2;
        var i: i64 = 0;
        while i < segs {
            let mid = (out_pts[i] + out_pts[i + step]) * float3 { 0.5, 0.5, 0.5 };
            let ox = arc_rand_signed(seed) * amp;
            let oy = arc_rand_signed(seed) * amp;
            out_pts[i + half] = mid + r_dir * float3 { ox, ox, ox } + u_dir * float3 { oy, oy, oy };
            i += step;
        }
        step = half;
        amp *= 0.55;
    }
    return out_pts.len;
}
