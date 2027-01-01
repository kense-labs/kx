// Pure-K, KRun-Safe Bounded Binary OpenUSD Crate (`.usdc`) Reader.
// Validates PXR-USDC magic, version range, TOC offset, and section-count bounds
// fail-closed before exposing parsed metadata to `usd_stage`.
namespace usdc_reader;

import std;

let MAX_USDC_BYTES:    i64 = 67108864; // 64 MiB hard file bound
let MAX_USDC_SECTIONS: i64 = 64;
let HEADER_BYTES:      i64 = 88;
let MAX_MAJOR_VERSION: i64 = 1;
let MAX_MINOR_VERSION: i64 = 16;

// --- Formally Verified Contracts (Native K Built-In SMT Prover: 4 Obligations) ---

fn valid_section_count(count: i64) -> bool
    ensures result == (count >= 0 && count <= MAX_USDC_SECTIONS)
{
    return count >= 0 && count <= MAX_USDC_SECTIONS;
}

fn valid_span(offset: i64, size: i64, total: i64) -> bool
    requires total >= 0 && total <= MAX_USDC_BYTES
    ensures result == (offset >= 0 && size >= 0 && offset <= total && size <= total - offset)
{
    return offset >= 0 && size >= 0 && offset <= total && size <= total - offset;
}

fn valid_version(major: i64, minor: i64, patch: i64) -> bool
    ensures result == (major >= 0 && major <= MAX_MAJOR_VERSION &&
                       minor >= 0 && minor <= MAX_MINOR_VERSION &&
                       patch >= 0 && patch <= 255 &&
                       (major > 0 || minor > 0))
{
    return major >= 0 && major <= MAX_MAJOR_VERSION &&
           minor >= 0 && minor <= MAX_MINOR_VERSION &&
           patch >= 0 && patch <= 255 &&
           (major > 0 || minor > 0);
}

fn clamp_section_count(count: i64) -> i64
    ensures result >= 0 && result <= MAX_USDC_SECTIONS
{
    if count < 0 { return 0; }
    if count > MAX_USDC_SECTIONS { return MAX_USDC_SECTIONS; }
    return count;
}

fn toc_within_file(toc_offset: i64, max_offset: i64) -> bool {
    return max_offset >= HEADER_BYTES && max_offset <= MAX_USDC_BYTES &&
           toc_offset >= HEADER_BYTES && toc_offset <= max_offset;
}

struct UsdcHeader {
    major:       u8   = 0,
    minor:       u8   = 0,
    patch:       u8   = 0,
    toc_offset:  i64  = 0,
    section_cnt: i64  = 0,
    valid:       bool = false,
}

fn read_u64_le(buf: const u8[:], off: i64) -> u64 {
    var v: u64 = 0;
    for i in 8 {
        let b: u64 = buf[off + i];
        v |= (b << ((i * 8) as u64));
    }
    return v;
}

fn push_u64_le(out: u8[>..]&, v: u64) {
    for i in 8 {
        out.push(((v >> ((i * 8) as u64)) & 255) as u8);
    }
}

fn magic_matches(buf: const u8[:]) -> bool {
    if buf.len < 8 { return false; }
    buf[0] == 'P' && buf[1] == 'X' && buf[2] == 'R' && buf[3] == '-' &&
    buf[4] == 'U' && buf[5] == 'S' && buf[6] == 'D' && buf[7] == 'C'
}

// Parse and validate a binary PXR-USDC header + TOC section count fail-closed.
fn parse_header(buf: const u8[:], out: UsdcHeader&) -> bool {
    out = UsdcHeader { .. };
    if buf.len < HEADER_BYTES + 8 || buf.len > MAX_USDC_BYTES { return false; }
    if !magic_matches(buf) { return false; }
    let major: i64 = buf[8];
    let minor: i64 = buf[9];
    let patch: i64 = buf[10];
    if !valid_version(major, minor, patch) { return false; }
    let toc_raw = read_u64_le(buf, 16);
    if toc_raw > (MAX_USDC_BYTES as u64) { return false; }
    let toc_off = toc_raw as i64;
    if !toc_within_file(toc_off, buf.len - 8) { return false; }
    let sec_raw = read_u64_le(buf, toc_off);
    if sec_raw > (MAX_USDC_SECTIONS as u64) { return false; }
    let sec_cnt = sec_raw as i64;
    if !valid_section_count(sec_cnt) || sec_cnt <= 0 { return false; }
    out = UsdcHeader {
        major:       buf[8],
        minor:       buf[9],
        patch:       buf[10],
        toc_offset:  toc_off,
        section_cnt: sec_cnt,
        valid:       true,
    };
    return true;
}

// Encode a minimal valid PXR-USDC crate header + TOC count for deterministic round-trip tests.
fn encode_minimal_crate(major: u8, minor: u8, patch: u8, section_cnt: i64, out: u8[>..]&) -> bool {
    out.clear();
    if !valid_version(major, minor, patch) || !valid_section_count(section_cnt) || section_cnt <= 0 {
        return false;
    }
    out.append("PXR-USDC");
    out.push(major);
    out.push(minor);
    out.push(patch);
    for _ in 5 { out.push(0); }
    push_u64_le(out, HEADER_BYTES as u64);
    while out.len < HEADER_BYTES { out.push(0); }
    push_u64_le(out, section_cnt as u64);
    return out.len == HEADER_BYTES + 8;
}
