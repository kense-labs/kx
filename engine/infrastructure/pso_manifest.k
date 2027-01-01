// Versioned PSO manifest envelope shared by kx_cook and the live renderer.
// KPS3 adds explicit backend identity, device/compiler hashes, and required
// pass-mask coverage (Graphics + Compute) with SHA-256 integrity. KPS2 and
// legacy PSO1 payloads remain read-compatible for diagnostics and migration.
namespace pso_manifest;

import std;
import gfx;
import engine.domain.patch_manifest;
import engine.domain.pso_cache;

let MANIFEST_MAGIC:      u32 = 0x3250534B; // "KPS2"
let MANIFEST_VERSION:    u32 = 2;
let HEADER_BYTES:        i64 = 72;

let MANIFEST_MAGIC_V3:   u32 = 0x3350534B; // "KPS3"
let MANIFEST_VERSION_V3: u32 = 3;
let HEADER_BYTES_V3:     i64 = 76;

let MAX_MANIFEST_BYTES:  i64 = 1048576;
let SDL_BACKEND_ID:      u32 = 0;
let DEVICE_ID_HASH:      u64 = 0x4B585F53444C5F31; // "KX_SDL_1"
let COMPILER_ID_HASH:    u64 = 0x4B58475F56325F31; // "KXG_V2_1"

// Pass coverage bits for KPS3 manifests.
let PASS_MASK_GBUFFER: u32 = 1;
let PASS_MASK_SHADOW:  u32 = 2;
let PASS_MASK_NANITE:  u32 = 4;
let PASS_MASK_LUMEN:   u32 = 8;
let PASS_MASK_POST:    u32 = 16;
let PASS_MASK_WET:     u32 = 32;
let PASS_MASK_ALL_UE5: u32 = 63;

struct PsoIdentity {
    backend_kind:     u32 = SDL_BACKEND_ID,
    device_id_hash:   u64 = DEVICE_ID_HASH,
    compiler_id_hash: u64 = COMPILER_ID_HASH,
    pass_mask:        u32 = PASS_MASK_GBUFFER,
}

fn default_identity() -> PsoIdentity {
    PsoIdentity {
        backend_kind:     SDL_BACKEND_ID,
        device_id_hash:   DEVICE_ID_HASH,
        compiler_id_hash: COMPILER_ID_HASH,
        pass_mask:        PASS_MASK_GBUFFER,
    }
}

fn backend_identity(backend_kind: i32, pass_mask: u32) -> PsoIdentity {
    let bk: u32 = if backend_kind < 0 { 0 } else { backend_kind as u32 };
    let dev_hash: u64 = DEVICE_ID_HASH ^ ((bk as u64) * 0x9e3779b97f4a7c15);
    PsoIdentity {
        backend_kind:     bk,
        device_id_hash:   dev_hash,
        compiler_id_hash: COMPILER_ID_HASH,
        pass_mask:        pass_mask,
    }
}

fn push_u32(out: u8[>..]&, v: u32) {
    out.push((v & 255) as u8); out.push(((v >> 8) & 255) as u8);
    out.push(((v >> 16) & 255) as u8); out.push(((v >> 24) & 255) as u8);
}

fn push_u64(out: u8[>..]&, v: u64) {
    push_u32(out, (v & 4294967295) as u32);
    push_u32(out, ((v >> 32) & 4294967295) as u32);
}

fn read_u32(buf: const u8[:], off: i64) -> u32 {
    let b0: u32 = buf[off];
    let b1: u32 = buf[off + 1];
    let b2: u32 = buf[off + 2];
    let b3: u32 = buf[off + 3];
    b0 | (b1 << 8) | (b2 << 16) | (b3 << 24)
}

fn read_u64(buf: const u8[:], off: i64) -> u64 {
    let lo: u64 = read_u32(buf, off);
    let hi: u64 = read_u32(buf, off + 4);
    lo | (hi << 32)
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

fn encode_v3(cache: const pso_cache::Cache, id: PsoIdentity, out: u8[>..]&) -> bool {
    if id.device_id_hash == 0 || id.compiler_id_hash == 0 || id.pass_mask == 0 { return false; }
    var body: u8[>..] = [];
    if !pso_cache::serialize_manifest(cache, body) { return false; }
    if body.len <= 0 || body.len > MAX_MANIFEST_BYTES { return false; }
    let digest = gfx::artifact_digest256(body[..]);
    if digest_is_zero(digest) { return false; }
    out.clear();
    push_u32(out, MANIFEST_MAGIC_V3);
    push_u32(out, MANIFEST_VERSION_V3);
    push_u32(out, id.backend_kind);
    push_u32(out, cache.count as u32);
    push_u64(out, id.device_id_hash);
    push_u64(out, id.compiler_id_hash);
    push_u32(out, body.len as u32);
    push_u32(out, id.pass_mask);
    push_u32(out, digest.word0); push_u32(out, digest.word1);
    push_u32(out, digest.word2); push_u32(out, digest.word3);
    push_u32(out, digest.word4); push_u32(out, digest.word5);
    push_u32(out, digest.word6); push_u32(out, digest.word7);
    push_u32(out, 0);
    for b in body { out.push(b); }
    out.len == HEADER_BYTES_V3 + body.len
}

// Reads KPS3 (verified against expected backend/device/compiler/pass_mask),
// KPS2, and legacy PSO1 payloads. Any identity mismatch or digest corruption
// fails closed before returning to the renderer.
fn decode_verified(buf: const u8[:], expected: PsoIdentity, out_cache: pso_cache::Cache&) -> bool {
    if buf.len < 8 { return false; }
    let magic = read_u32(buf, 0);
    if magic == pso_cache::PSO_MAGIC {
        return pso_cache::deserialize_manifest(buf, out_cache);
    }
    if magic == MANIFEST_MAGIC_V3 {
        if buf.len < HEADER_BYTES_V3 || buf.len > HEADER_BYTES_V3 + MAX_MANIFEST_BYTES { return false; }
        if read_u32(buf, 4) != MANIFEST_VERSION_V3 { return false; }
        let backend_kind = read_u32(buf, 8);
        let dev_hash = read_u64(buf, 16);
        let comp_hash = read_u64(buf, 24);
        let body_len = read_u32(buf, 32) as i64;
        let pass_mask = read_u32(buf, 36);
        if backend_kind != expected.backend_kind ||
           dev_hash != expected.device_id_hash ||
           comp_hash != expected.compiler_id_hash {
            return false;
        }
        if (pass_mask & expected.pass_mask) != expected.pass_mask { return false; }
        if body_len <= 0 || body_len > MAX_MANIFEST_BYTES || buf.len != HEADER_BYTES_V3 + body_len { return false; }
        let expected_digest = gfx::ArtifactDigest256 {
            word0: read_u32(buf, 40), word1: read_u32(buf, 44),
            word2: read_u32(buf, 48), word3: read_u32(buf, 52),
            word4: read_u32(buf, 56), word5: read_u32(buf, 60),
            word6: read_u32(buf, 64), word7: read_u32(buf, 68),
        };
        let actual = gfx::artifact_digest256(buf[HEADER_BYTES_V3..]);
        if digest_is_zero(expected_digest) || !gfx::artifact_digest_equal(expected_digest, actual) { return false; }
        return pso_cache::deserialize_manifest(buf[HEADER_BYTES_V3..], out_cache);
    }
    if buf.len < HEADER_BYTES || buf.len > HEADER_BYTES + MAX_MANIFEST_BYTES { return false; }
    if magic != MANIFEST_MAGIC || read_u32(buf, 4) != MANIFEST_VERSION { return false; }
    if read_u32(buf, 8) != SDL_BACKEND_ID || read_u64(buf, 16) != DEVICE_ID_HASH ||
       read_u64(buf, 24) != COMPILER_ID_HASH { return false; }
    let body_len = read_u32(buf, 32) as i64;
    if body_len <= 0 || body_len > MAX_MANIFEST_BYTES || buf.len != HEADER_BYTES + body_len { return false; }
    let expected_digest = gfx::ArtifactDigest256 {
        word0: read_u32(buf, 40), word1: read_u32(buf, 44),
        word2: read_u32(buf, 48), word3: read_u32(buf, 52),
        word4: read_u32(buf, 56), word5: read_u32(buf, 60),
        word6: read_u32(buf, 64), word7: read_u32(buf, 68),
    };
    let actual = gfx::artifact_digest256(buf[HEADER_BYTES..]);
    if digest_is_zero(expected_digest) || !gfx::artifact_digest_equal(expected_digest, actual) { return false; }
    pso_cache::deserialize_manifest(buf[HEADER_BYTES..], out_cache)
}

fn decode(buf: const u8[:], out_cache: pso_cache::Cache&) -> bool {
    decode_verified(buf, default_identity(), out_cache)
}
