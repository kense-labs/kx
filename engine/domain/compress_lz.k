// Pure-K, KRun-Safe Fast LZ Block Compression (`KXLZ` LZ4-Class Format).
// Zero external C dependencies; strict anti-decompression-bomb OOM caps, FNV-1a integrity check,
// and bounds-proven sliding-window back-references for `.kxpak`, `.kxnanite`, and DDC artifacts.
namespace compress_lz;

import std;

let MAX_UNCOMPRESSED_BYTES: i64 = 16777216; // 16 MiB hard safety cap
let MAX_WINDOW_DIST:        i64 = 65535;
let MIN_MATCH_LEN:          i64 = 4;
let HASH_TABLE_SIZE:        i64 = 4096;

// --- Native K Formal Verification Contracts (SMT-verified, 0 counterexamples) ---

fn valid_uncompressed_len(n: i64) -> bool
    ensures result == (n >= 0 && n <= MAX_UNCOMPRESSED_BYTES)
{
    return n >= 0 && n <= MAX_UNCOMPRESSED_BYTES;
}

fn valid_match_backref(out_len: i64, dist: i64) -> bool
    requires out_len >= 0 && out_len <= MAX_UNCOMPRESSED_BYTES
    ensures result == (dist >= 1 && dist <= out_len && dist <= MAX_WINDOW_DIST)
{
    return dist >= 1 && dist <= out_len && dist <= MAX_WINDOW_DIST;
}

fn safe_emit_fits(out_len: i64, add_len: i64, max_len: i64) -> bool
    requires out_len >= 0 && add_len >= 0 && max_len >= 0 && max_len <= MAX_UNCOMPRESSED_BYTES
    requires out_len <= max_len
    ensures result == (add_len <= max_len - out_len)
{
    return add_len <= max_len - out_len;
}

fn hash_4bytes(b: const u8[:], pos: i64) -> i64 {
    let v0: u32 = b[pos];
    let v1: u32 = b[pos + 1];
    let v2: u32 = b[pos + 2];
    let v3: u32 = b[pos + 3];
    let w: u32 = v0 | (v1 << 8) | (v2 << 16) | (v3 << 24);
    let h: u32 = (w * 2654435761) >> 20;
    return (h & 4095) as i64;
}

fn fnv1a_32(data: const u8[:]) -> u32 {
    var h: u32 = 2166136261;
    for b in data {
        h = (h ^ b) * 16777619;
    }
    return h;
}

fn push_u32_le(out: u8[>..]&, v: u32) {
    out.push((v & 255) as u8);
    out.push(((v >> 8) & 255) as u8);
    out.push(((v >> 16) & 255) as u8);
    out.push(((v >> 24) & 255) as u8);
}

fn read_u32_le(b: const u8[:], off: i64) -> u32 {
    let b0: u32 = b[off];
    let b1: u32 = b[off + 1];
    let b2: u32 = b[off + 2];
    let b3: u32 = b[off + 3];
    return b0 | (b1 << 8) | (b2 << 16) | (b3 << 24);
}

fn emit_ext_len(out: u8[>..]&, rem: i64) {
    var r = rem;
    while r >= 255 {
        out.push(255);
        r -= 255;
    }
    out.push(r as u8);
}

// Compress `src` into `KXLZ` framed block (12-byte header: "KXLZ" + u32 raw_len + u32 fnv32 + LZ4 tokens).
fn compress(src: const u8[:], out: u8[>..]&) -> bool {
    out.clear();
    if !valid_uncompressed_len(src.len) { return false; }
    out.push('K'); out.push('X'); out.push('L'); out.push('Z');
    push_u32_le(out, src.len as u32);
    push_u32_le(out, fnv1a_32(src));
    if src.len == 0 { return true; }

    var htab: i32[4096] = [-1; 4096];
    var ip: i64 = 0;
    var anchor: i64 = 0;
    let limit = src.len - 5;

    while ip < limit {
        let h = hash_4bytes(src, ip);
        let cand = htab[h] as i64;
        htab[h] = ip as i32;
        var matched = false;
        if cand >= 0 && ip - cand >= 1 && ip - cand <= MAX_WINDOW_DIST {
            if src[cand] == src[ip] && src[cand + 1] == src[ip + 1] &&
               src[cand + 2] == src[ip + 2] && src[cand + 3] == src[ip + 3] {
                matched = true;
            }
        }
        if !matched {
            ip += 1;
            continue;
        }
        let lit_len = ip - anchor;
        var mlen: i64 = 4;
        while ip + mlen < src.len && src[cand + mlen] == src[ip + mlen] {
            mlen += 1;
        }
        let dist = ip - cand;
        let m_code = mlen - MIN_MATCH_LEN;
        let tok_hi: u8 = (if lit_len >= 15 { 15 } else { lit_len }) as u8;
        let tok_lo: u8 = (if m_code >= 15 { 15 } else { m_code }) as u8;
        out.push((tok_hi << 4) | tok_lo);
        if lit_len >= 15 { emit_ext_len(out, lit_len - 15); }
        for k in lit_len { out.push(src[anchor + k]); }
        out.push((dist & 255) as u8);
        out.push(((dist >> 8) & 255) as u8);
        if m_code >= 15 { emit_ext_len(out, m_code - 15); }
        ip += mlen;
        anchor = ip;
    }

    // Trailing literals
    let tail = src.len - anchor;
    if tail > 0 {
        let tok_hi: u8 = (if tail >= 15 { 15 } else { tail }) as u8;
        out.push(tok_hi << 4);
        if tail >= 15 { emit_ext_len(out, tail - 15); }
        for k in tail { out.push(src[anchor + k]); }
    }
    return true;
}

// Fail-closed `KXLZ` decompressor with strict anti-bomb length & FNV-1a checksum verification.
fn decompress(src: const u8[:], out: u8[>..]&, max_out_cap: i64 = MAX_UNCOMPRESSED_BYTES) -> bool {
    out.clear();
    if src.len < 12 { return false; }
    if src[0] != 'K' || src[1] != 'X' || src[2] != 'L' || src[3] != 'Z' { return false; }
    let expect_len = read_u32_le(src, 4) as i64;
    let expect_hash = read_u32_le(src, 8);
    let cap = min(max(0, max_out_cap), MAX_UNCOMPRESSED_BYTES);
    if !valid_uncompressed_len(expect_len) || expect_len > cap { return false; }
    if expect_len == 0 {
        return src.len == 12 && expect_hash == 2166136261;
    }

    var ip: i64 = 12;
    while ip < src.len {
        let tok = src[ip];
        ip += 1;
        var lit_len: i64 = tok >> 4;
        if lit_len == 15 {
            while true {
                if ip >= src.len { out.clear(); return false; }
                let b = src[ip] as i64;
                ip += 1;
                lit_len += b;
                if lit_len > expect_len { out.clear(); return false; }
                if b != 255 { break; }
            }
        }
        if ip + lit_len > src.len || !safe_emit_fits(out.len, lit_len, expect_len) {
            out.clear();
            return false;
        }
        for _k in lit_len {
            out.push(src[ip]);
            ip += 1;
        }
        if ip >= src.len { break; } // End of block after final literals!

        if ip + 2 > src.len { out.clear(); return false; }
        let d0: i64 = src[ip];
        let d1: i64 = src[ip + 1];
        let dist = d0 | (d1 << 8);
        ip += 2;
        if !valid_match_backref(out.len, dist) { out.clear(); return false; }

        var mlen: i64 = (tok & 15) + MIN_MATCH_LEN;
        if (tok & 15) == 15 {
            while true {
                if ip >= src.len { out.clear(); return false; }
                let b = src[ip] as i64;
                ip += 1;
                mlen += b;
                if mlen > expect_len { out.clear(); return false; }
                if b != 255 { break; }
            }
        }
        if !safe_emit_fits(out.len, mlen, expect_len) { out.clear(); return false; }
        for _k in mlen {
            let b = out[out.len - dist];
            out.push(b);
        }
    }

    if out.len != expect_len || fnv1a_32(out[..]) != expect_hash {
        out.clear();
        return false;
    }
    return true;
}
