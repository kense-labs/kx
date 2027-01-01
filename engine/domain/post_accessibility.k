// Pure-K UE5.5 Post-Process Accessibility (CVD Colorblind 3x3 LMS Matrices, WCAG 2.1 Audit & Depth Outlines).
// Provides deterministic Viénot/Machado color vision deficiency simulation/correction,
// WCAG 2.1 relative luminance contrast ratio verification, and depth-edge outline gating.
namespace post_accessibility;

import std;
import vec;

let CVD_NONE:         i64 = 0;
let CVD_DEUTERANOPIA: i64 = 1;
let CVD_PROTANOPIA:   i64 = 2;
let CVD_TRITANOPIA:   i64 = 3;

// --- Formally Verified Contracts (Native K Built-In SMT Prover: 7 Obligations) ---

fn valid_cvd_mode(m: i64) -> bool
    ensures result == (m >= CVD_NONE && m <= CVD_TRITANOPIA)
{
    return m >= CVD_NONE && m <= CVD_TRITANOPIA;
}

fn clamp_cvd_strength_milli(s: i64) -> i64
    ensures result >= 0 && result <= 1000
{
    if s < 0 { return 0; }
    if s > 1000 { return 1000; }
    return s;
}

fn clamp_outline_milli(s: i64) -> i64
    ensures result >= 0 && result <= 1000
{
    if s < 0 { return 0; }
    if s > 1000 { return 1000; }
    return s;
}

fn clamp_luma_milli(l: i64) -> i64
    ensures result >= 0 && result <= 1000
{
    if l < 0 { return 0; }
    if l > 1000 { return 1000; }
    return l;
}

fn wcag_contrast_passes_aa(ratio_x10: i64) -> bool
    requires ratio_x10 >= 10 && ratio_x10 <= 210
    ensures result == (ratio_x10 >= 45)
{
    return ratio_x10 >= 45;
}

fn outline_edge_triggered(grad_milli: i64, thresh_milli: i64) -> bool
    requires grad_milli >= 0 && thresh_milli >= 1 && thresh_milli <= 1000
    ensures result == (grad_milli >= thresh_milli)
{
    return grad_milli >= thresh_milli;
}

// Accessibility motion-sickness cap: clamps camera shake/blur to <= 15% when reduce_motion is enabled.
fn accessible_motion_milli(requested_milli: i64, reduce_motion: bool) -> i64
    ensures result >= 0 && result <= 1000
{
    var m = requested_milli;
    if m < 0 { m = 0; }
    if m > 1000 { m = 1000; }
    if reduce_motion && m > 150 { return 150; }
    return m;
}

// Scalar-only struct (ClassDB / MCP reflection-ready!).
struct AccessProfile {
    cvd_mode:             i64 = CVD_NONE,
    cvd_strength_milli:   i64 = 0,
    outline_strength:     f32 = 0.0,
    outline_depth_thresh: f32 = 0.015,
    wcag_min_ratio_x10:   i64 = 45,
}

// Viénot / Machado 3x3 Color Vision Deficiency transform on linear RGB [0..1].
fn eval_cvd_rgb(rgb: float3, mode: i64, strength_in: f32) -> float3 {
    let s = clamp(strength_in, 0.0, 1.0);
    if !valid_cvd_mode(mode) || mode == CVD_NONE || s <= 0.0001 { return rgb; }
    var sim = rgb;
    if mode == CVD_DEUTERANOPIA {
        sim = float3 {
            rgb.x * 0.625 + rgb.y * 0.375,
            rgb.x * 0.700 + rgb.y * 0.300,
            rgb.y * 0.300 + rgb.z * 0.700,
        };
    } else if mode == CVD_PROTANOPIA {
        sim = float3 {
            rgb.x * 0.567 + rgb.y * 0.433,
            rgb.x * 0.558 + rgb.y * 0.442,
            rgb.y * 0.242 + rgb.z * 0.758,
        };
    } else {
        sim = float3 {
            rgb.x * 0.950 + rgb.y * 0.050,
            rgb.y * 0.433 + rgb.z * 0.567,
            rgb.y * 0.475 + rgb.z * 0.525,
        };
    }
    return float3 {
        clamp(rgb.x * (1.0 - s) + sim.x * s, 0.0, 1.0),
        clamp(rgb.y * (1.0 - s) + sim.y * s, 0.0, 1.0),
        clamp(rgb.z * (1.0 - s) + sim.z * s, 0.0, 1.0),
    };
}

// Compute WCAG 2.1 contrast ratio x10 (e.g. 45 = 4.5:1 AA, 210 = 21.0:1 black/white).
fn eval_wcag_contrast_x10(fg: float3, bg: float3) -> i64 {
    let lf = clamp(fg.x * 0.2126 + fg.y * 0.7152 + fg.z * 0.0722, 0.0, 1.0);
    let lb = clamp(bg.x * 0.2126 + bg.y * 0.7152 + bg.z * 0.0722, 0.0, 1.0);
    let hi = max(lf, lb);
    let lo = min(lf, lb);
    let ratio = (hi + 0.05) / (lo + 0.05);
    return clamp(round(ratio * 10.0) as i64, 10, 210);
}
