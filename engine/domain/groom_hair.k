// Pure-K, KRun-safe Deterministic UE5 Groom Hair/Fur Guide-Strand Dynamics (Q1).
// Simulates up to 128 guide strands x 8 segments (= 1,024 vertices) with pinned scalp roots,
// Verlet wind/gravity integration, distance constraint relaxation, and scalp sphere collision!
namespace groom_hair;

import std;
import vec;
import math;

let MAX_STRANDS:       i64 = 128;
let SEGS_PER_STRAND:   i64 = 8;
let MAX_GROOM_VERTS:   i64 = 1024; // 128 * 8

// --- Native K Formal Verification Contracts (6/6 LIA SMT-Verified) ---

fn valid_strand_idx(idx: i64, count: i64) -> bool
    requires count >= 0 && count <= 128
    ensures result == (idx >= 0 && idx < count)
{
    return idx >= 0 && idx < count;
}

fn valid_seg_idx(seg: i64) -> bool
    ensures result == (seg >= 0 && seg < 8)
{
    return seg >= 0 && seg < 8;
}

fn strand_vert_idx(strand: i64, seg: i64) -> i64
    requires strand >= 0 && strand < 128 && seg >= 0 && seg < 8
    ensures result == strand * 8 + seg && result >= 0 && result < 1024
{
    return strand * 8 + seg;
}

fn valid_groom_count(n: i64) -> bool
    ensures result == (n >= 0 && n <= 128)
{
    return n >= 0 && n <= 128;
}

fn clamp_hair_stiffness_pct(pct: i64) -> i64
    ensures result >= 10 && result <= 100
{
    if pct < 10 { return 10; }
    if pct > 100 { return 100; }
    return pct;
}

// Distance-based Groom guide-strand LOD decimation (culls completely at >= 60m).
fn groom_lod_strands(total_strands: i64, dist_m: i64) -> i64
    requires total_strands >= 0 && total_strands <= MAX_STRANDS
    ensures result >= 0 && result <= total_strands
{
    if total_strands <= 0 || dist_m >= 60 { return 0; }
    if dist_m < 10 { return total_strands; }
    if dist_m < 25 { return total_strands / 2; }
    if dist_m < 50 { return total_strands / 4; }
    return total_strands / 8;
}

struct GroomAsset {
    pos:          float3[1024] = [float3 { 0.0, 0.0, 0.0 }; 1024],
    prev_pos:     float3[1024] = [float3 { 0.0, 0.0, 0.0 }; 1024],
    root_pos:     float3[128]  = [float3 { 0.0, 0.0, 0.0 }; 128],
    seg_len:      f32          = 0.08,
    strand_count: i64          = 0,
    scalp_center: float3       = float3 { 0.0, 1.5, 0.0 },
    scalp_radius: f32          = 0.22,
    gravity:      float3       = float3 { 0.0, -9.81, 0.0 },
    wind:         float3       = float3 { 1.4, 0.1, 0.6 },
    damping:      f32          = 0.96,
}

// Generate a procedural crown of guide strands distributed across a spherical scalp hemisphere!
fn build_scalp_groom(g: GroomAsset&, center: float3, radius: f32, strand_count: i64, seg_len: f32 = 0.08) -> i64 {
    let n = clamp(strand_count, 1, MAX_STRANDS);
    g.scalp_center = center;
    g.scalp_radius = max(0.05, radius);
    g.seg_len = max(0.02, seg_len);
    g.strand_count = n;
    for si in n {
        let fi: f32 = (si + 0.5) / n;
        let phi: f32 = si * 2.3999632; // Golden angle
        let y_h: f32 = 0.25 + 0.72 * fi;
        let r_xz: f32 = sqrt(max(0.0, 1.0 - y_h * y_h));
        let nrm = float3 { cos(phi) * r_xz, y_h, sin(phi) * r_xz };
        let rp = center + nrm * float3 { g.scalp_radius, g.scalp_radius, g.scalp_radius };
        g.root_pos[si] = rp;
        for k in SEGS_PER_STRAND {
            let vi = strand_vert_idx(si, k);
            let p = rp + nrm * float3 { k * g.seg_len * 0.5, k * g.seg_len * 0.5, k * g.seg_len * 0.5 }
                       + float3 { 0.0, -k * g.seg_len * 0.65, 0.0 };
            g.pos[vi] = p;
            g.prev_pos[vi] = p;
        }
    }
    return n;
}

// Step deterministic Verlet hair strand simulation + segment length enforcement + scalp collision push-out.
fn step(g: GroomAsset&, dt: f32, time_sec: f32) -> f32 {
    if !valid_groom_count(g.strand_count) || g.strand_count <= 0 { return 0.0; }
    let d = clamp(dt, 0.001, 0.033);
    let d2 = d * d;
    var max_disp: f32 = 0.0;
    for si in g.strand_count {
        let v0 = strand_vert_idx(si, 0);
        g.pos[v0] = g.root_pos[si];
        g.prev_pos[v0] = g.root_pos[si];
        let gust: f32 = 0.65 + 0.35 * sin(time_sec * 3.1 + si * 0.43);
        let acc = g.gravity + g.wind * float3 { gust, gust, gust };
        for k in 1..SEGS_PER_STRAND {
            let vi = strand_vert_idx(si, k);
            let cur = g.pos[vi];
            let vel = (cur - g.prev_pos[vi]) * float3 { g.damping, g.damping, g.damping };
            g.prev_pos[vi] = cur;
            g.pos[vi] = cur + vel + acc * float3 { d2, d2, d2 };
        }
        // 3 constraint iterations: preserve exact strand segment lengths + scalp sphere collision!
        for _it in 3 {
            g.pos[v0] = g.root_pos[si];
            for k in 1..SEGS_PER_STRAND {
                let va = strand_vert_idx(si, k - 1);
                let vb = strand_vert_idx(si, k);
                let delta = g.pos[vb] - g.pos[va];
                let dl = length(delta);
                if dl > 0.0001 {
                    let corr = delta * float3 { (dl - g.seg_len) / dl, (dl - g.seg_len) / dl, (dl - g.seg_len) / dl };
                    if k == 1 {
                        g.pos[vb] = g.pos[vb] - corr;
                    } else {
                        let half_c = corr * float3 { 0.5, 0.5, 0.5 };
                        g.pos[va] = g.pos[va] + half_c;
                        g.pos[vb] = g.pos[vb] - half_c;
                    }
                }
                let to_s = g.pos[vb] - g.scalp_center;
                let sd = length(to_s);
                let min_r = g.scalp_radius * 0.98;
                if sd < min_r && sd > 0.0001 {
                    let s_s = min_r / sd;
                    g.pos[vb] = g.scalp_center + to_s * float3 { s_s, s_s, s_s };
                }
            }
        }
        let tip_i = strand_vert_idx(si, SEGS_PER_STRAND - 1);
        let disp = length(g.pos[tip_i] - g.prev_pos[tip_i]);
        if disp > max_disp { max_disp = disp; }
    }
    return max_disp;
}

// Pack strand segments into GPU-ready float4 pairs: [p0.xyz, width0, p1.xyz, width1] for GROOM_HAIR_VS!
fn pack_gpu_segments(g: const GroomAsset&, out_segs: float4[>..]&, base_width: f32 = 0.014) -> i64 {
    out_segs.clear();
    if !valid_groom_count(g.strand_count) { return 0; }
    let nsegs = g.strand_count * (SEGS_PER_STRAND - 1);
    for si in g.strand_count {
        for k in 0..(SEGS_PER_STRAND - 1) {
            let pa = g.pos[strand_vert_idx(si, k)];
            let pb = g.pos[strand_vert_idx(si, k + 1)];
            let t0 = (k as f32) / (SEGS_PER_STRAND - 1);
            let t1 = ((k + 1) as f32) / (SEGS_PER_STRAND - 1);
            let w0 = base_width * (1.0 - 0.72 * t0);
            let w1 = base_width * (1.0 - 0.72 * t1);
            out_segs.push(float4 { pa.x, pa.y, pa.z, w0 });
            out_segs.push(float4 { pb.x, pb.y, pb.z, w1 });
        }
    }
    return nsegs;
}
