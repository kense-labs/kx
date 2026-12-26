// Versioned PSO manifest envelope shared by kx_cook and the live renderer.
// The inner PSO table remains source-compatible with the legacy PSO1 codec,
// while this envelope adds backend identity, compiler identity and SHA-256.
namespace pso_manifest;

import std;
import gfx;
import engine.domain.patch_manifest;
import engine.domain.pso_cache;

let MANIFEST_MAGIC: u32 = 0x3250534B; // "KPS2"
let MANIFEST_VERSION: u32 = 2;
let HEADER_BYTES: i64 = 72;
let MAX_MANIFEST_BYTES: i64 = 1048576;
let SDL_BACKEND_ID: u32 = 0;
let DEVICE_ID_HASH: u64 = 0x4B585F53444C5F31; // "KX_SDL_1"
let COMPILER_ID_HASH: u64 = 0x4B58475F56325F31; // "KXG_V2_1"

fn push_u32(out: u8[>..]&, v: u32) {
    out.push((v & 255) as u8); out.push(((v >> 8) & 255) as u8);
    out.push(((v >> 16) & 255) as u8); out.push(((v >> 24) & 255) as u8);
}

fn push_u64(out: u8[>..]&, v: u64) {
    push_u32(out, (v & 4294967295) as u32);
    push_u32(out, ((v >> 32) & 4294967295) as u32);
}

fn read_u32(buf: const u8[:], off: i64) -> u32 {
    (buf[off] as u32) | ((buf[off + 1] as u32) << 8) |
    ((buf[off + 2] as u32) << 16) | ((buf[off + 3] as u32) << 24)
}

fn read_u64(buf: const u8[:], off: i64) -> u64 {
    read_u32(buf, off) as u64 | ((read_u32(buf, off + 4) as u64) << 32)
}

fn digest_is_zero(d: gfx::ArtifactDigest256) -> bool {
    d.word0 == 0 && d.word1 == 0 && d.word2 == 0 && d.word3 == 0 &&
    d.word4 == 0 && d.word5 == 0 && d.word6 == 0 && d.word7 == 0
}

fn encode(cache: const pso_cache::Cache, out: u8[>..]&) -> bool {
    var body: u8[>..] = [];
    if !pso_cache::serialize_manifest(cache, body) { return false; }
    if body.len <= 0 || body.len > MAX_MANIFEST_BYTES { return false; }
    let digest = gfx::artifact_digest256(body[..]);
    if digest_is_zero(digest) { return false; }
    out.clear();
    push_u32(out, MANIFEST_MAGIC);
    push_u32(out, MANIFEST_VERSION);
    push_u32(out, SDL_BACKEND_ID);
    push_u32(out, cache.count as u32);
    push_u64(out, DEVICE_ID_HASH);
    push_u64(out, COMPILER_ID_HASH);
    push_u32(out, body.len as u32);
    push_u32(out, 0);
    push_u32(out, digest.word0); push_u32(out, digest.word1);
    push_u32(out, digest.word2); push_u32(out, digest.word3);
    push_u32(out, digest.word4); push_u32(out, digest.word5);
    push_u32(out, digest.word6); push_u32(out, digest.word7);
    for b in body { out.push(b); }
    out.len == HEADER_BYTES + body.len
}

// Reads v2 envelopes and legacy PSO1 payloads. A v2 identity mismatch or
// digest error fails closed before the cache is returned to the renderer.
fn decode(buf: const u8[:], out_cache: pso_cache::Cache&) -> bool {
    if buf.len < 8 { return false; }
    if read_u32(buf, 0) == pso_cache::PSO_MAGIC {
        return pso_cache::deserialize_manifest(buf, out_cache);
    }
    if buf.len < HEADER_BYTES || buf.len > HEADER_BYTES + MAX_MANIFEST_BYTES { return false; }
    if read_u32(buf, 0) != MANIFEST_MAGIC || read_u32(buf, 4) != MANIFEST_VERSION { return false; }
    if read_u32(buf, 8) != SDL_BACKEND_ID || read_u64(buf, 16) != DEVICE_ID_HASH ||
       read_u64(buf, 24) != COMPILER_ID_HASH { return false; }
    let body_len = read_u32(buf, 32) as i64;
    if body_len <= 0 || body_len > MAX_MANIFEST_BYTES || buf.len != HEADER_BYTES + body_len { return false; }
    let expected = gfx::ArtifactDigest256 {
        word0: read_u32(buf, 40), word1: read_u32(buf, 44),
        word2: read_u32(buf, 48), word3: read_u32(buf, 52),
        word4: read_u32(buf, 56), word5: read_u32(buf, 60),
        word6: read_u32(buf, 64), word7: read_u32(buf, 68),
    };
    let actual = gfx::artifact_digest256(buf[HEADER_BYTES..]);
    if digest_is_zero(expected) || !gfx::artifact_digest_equal(expected, actual) { return false; }
    pso_cache::deserialize_manifest(buf[HEADER_BYTES..], out_cache)
}
