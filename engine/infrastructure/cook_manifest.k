// Deterministic incremental cook manifest used by kx_cook and runtime tooling.
// The manifest records the complete dependency graph, reachable closure and
// source identity. It is deliberately bounded and rejects partial/corrupt data.
namespace cook_manifest;

import std;
import gfx;
import engine.domain.asset_cooker;

let MANIFEST_MAGIC: u32 = 0x334D434B; // "KCM3"
let MANIFEST_VERSION: u32 = 3;
let HEADER_BYTES: i64 = 96;
let ASSET_RECORD_BYTES: i64 = 32;
let EDGE_RECORD_BYTES: i64 = 16;
let MAX_MANIFEST_BYTES: i64 = 1048576;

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

fn push_digest(out: u8[>..]&, d: gfx::ArtifactDigest256) {
    push_u32(out, d.word0); push_u32(out, d.word1);
    push_u32(out, d.word2); push_u32(out, d.word3);
    push_u32(out, d.word4); push_u32(out, d.word5);
    push_u32(out, d.word6); push_u32(out, d.word7);
}

fn read_digest(buf: const u8[:], off: i64) -> gfx::ArtifactDigest256 {
    gfx::ArtifactDigest256 {
        word0: read_u32(buf, off), word1: read_u32(buf, off + 4),
        word2: read_u32(buf, off + 8), word3: read_u32(buf, off + 12),
        word4: read_u32(buf, off + 16), word5: read_u32(buf, off + 20),
        word6: read_u32(buf, off + 24), word7: read_u32(buf, off + 28),
    }
}

fn digest_nonzero(d: gfx::ArtifactDigest256) -> bool {
    d.word0 != 0 || d.word1 != 0 || d.word2 != 0 || d.word3 != 0 ||
    d.word4 != 0 || d.word5 != 0 || d.word6 != 0 || d.word7 != 0
}

fn body_bytes(g: const asset_cooker::CookGraph&, out: u8[>..]&) -> bool {
    let ac = min(g.assets.len, asset_cooker::MAX_COOK_ASSETS);
    let ec = min(g.edges.len, asset_cooker::MAX_COOK_EDGES);
    if ac <= 0 || ac > asset_cooker::MAX_COOK_ASSETS || ec < 0 { return false; }
    out.clear();
    for i in ac {
        let a = g.assets[i];
        if a.kind < asset_cooker::ASSET_MESH || a.kind > asset_cooker::ASSET_AUDIO ||
           a.byte_size < 0 || a.byte_size > 4294967295 ||
           !asset_cooker::source_digest_valid(a.source_digest) { return false; }
        for j in i {
            if g.assets[j].id == a.id { return false; }
        }
        push_u64(out, a.id);
        push_u32(out, a.kind as u32);
        push_u32(out, a.byte_size as u32);
        push_u32(out, if a.exists { 1 } else { 0 });
        push_u32(out, if a.is_root { 1 } else { 0 });
        // The final 64-bit field is the source digest, not a structural hash.
        // This makes per-asset cache reuse independent of unrelated world edits.
        push_u64(out, a.source_digest);
    }
    for i in ec {
        let e = g.edges[i];
        if !asset_cooker::valid_cook_asset_idx(e.from_idx, ac) ||
           !asset_cooker::valid_cook_asset_idx(e.to_idx, ac) { return false; }
        push_u64(out, e.from_idx as u64);
        push_u64(out, e.to_idx as u64);
    }
    out.len == ac * ASSET_RECORD_BYTES + ec * EDGE_RECORD_BYTES
}

fn encode(g: const asset_cooker::CookGraph&, platform: i32,
          source_digest: gfx::ArtifactDigest256,
          out: u8[>..]&) -> bool {
    let rep = asset_cooker::analyze_and_treeshake(g);
    if !rep.ok || platform < 0 { return false; }
    var body: u8[>..] = [];
    if !body_bytes(g, body) || body.len <= 0 { return false; }
    let body_digest = gfx::artifact_digest256(body[..]);
    if !digest_nonzero(source_digest) || !digest_nonzero(body_digest) { return false; }
    out.clear();
    push_u32(out, MANIFEST_MAGIC);
    push_u32(out, MANIFEST_VERSION);
    push_u32(out, platform as u32);
    push_u32(out, rep.total_assets as u32);
    push_u32(out, g.edges.len as u32);
    push_u32(out, rep.reachable_count as u32);
    push_digest(out, source_digest);
    push_u64(out, body.len as u64);
    push_digest(out, body_digest);
    for b in body { out.push(b); }
    out.len == HEADER_BYTES + body.len && out.len <= MAX_MANIFEST_BYTES
}

fn decode_graph_impl(buf: const u8[:], expected_platform: i32,
                     out_graph: asset_cooker::CookGraph&,
                     out_source_digest: gfx::ArtifactDigest256&) -> bool {
    out_graph.clear();
    if buf.len < HEADER_BYTES || buf.len > MAX_MANIFEST_BYTES { return false; }
    if read_u32(buf, 0) != MANIFEST_MAGIC || read_u32(buf, 4) != MANIFEST_VERSION { return false; }
    if read_u32(buf, 8) as i32 != expected_platform { return false; }
    let source_digest = read_digest(buf, 24);
    if !digest_nonzero(source_digest) { return false; }
    let asset_count = read_u32(buf, 12) as i64;
    let edge_count = read_u32(buf, 16) as i64;
    let reachable_count = read_u32(buf, 20) as i64;
    let body_len = read_u64(buf, 56) as i64;
    let body_digest = read_digest(buf, 64);
    if asset_count <= 0 || asset_count > asset_cooker::MAX_COOK_ASSETS ||
       edge_count < 0 || edge_count > asset_cooker::MAX_COOK_EDGES ||
       reachable_count <= 0 || reachable_count > asset_count ||
       body_len != asset_count * ASSET_RECORD_BYTES + edge_count * EDGE_RECORD_BYTES ||
       buf.len != HEADER_BYTES + body_len || !digest_nonzero(body_digest) ||
       !gfx::artifact_digest_equal(gfx::artifact_digest256(buf[HEADER_BYTES..]), body_digest) {
        return false;
    }

    var off: i64 = HEADER_BYTES;
    for i in asset_count {
        if off + ASSET_RECORD_BYTES > buf.len { out_graph.clear(); return false; }
        let id = read_u64(buf, off);
        let kind = read_u32(buf, off + 8) as i64;
        let byte_size = read_u32(buf, off + 12) as i64;
        let exists_flag = read_u32(buf, off + 16);
        let root_flag = read_u32(buf, off + 20);
        let source_u64 = read_u64(buf, off + 24);
        if kind < asset_cooker::ASSET_MESH || kind > asset_cooker::ASSET_AUDIO ||
           exists_flag > 1 || root_flag > 1 || !asset_cooker::source_digest_valid(source_u64) {
            out_graph.clear(); return false;
        }
        for j in i {
            if out_graph.assets[j].id == id { out_graph.clear(); return false; }
        }
        let idx = asset_cooker::add_asset(out_graph, id, kind, byte_size,
                                          exists_flag == 1, root_flag == 1);
        if idx != i || !asset_cooker::set_source_digest(out_graph, idx, source_u64) {
            out_graph.clear(); return false;
        }
        off += ASSET_RECORD_BYTES;
    }
    for i in edge_count {
        if off + EDGE_RECORD_BYTES > buf.len { out_graph.clear(); return false; }
        let from_u64 = read_u64(buf, off);
        let to_u64 = read_u64(buf, off + 8);
        if from_u64 >= asset_count as u64 || to_u64 >= asset_count as u64 {
            out_graph.clear(); return false;
        }
        if !asset_cooker::add_dep(out_graph, from_u64 as i64, to_u64 as i64) {
            out_graph.clear(); return false;
        }
        off += EDGE_RECORD_BYTES;
    }
    if off != buf.len { out_graph.clear(); return false; }
    let rep = asset_cooker::analyze_and_treeshake(out_graph);
    if !rep.ok || rep.reachable_count != reachable_count {
        out_graph.clear(); return false;
    }
    out_source_digest = source_digest;
    return true;
}

// Decode the previous graph only when all structural, digest and reachability
// checks pass. Callers must treat false as a cold, fail-closed cook.
fn decode_graph(buf: const u8[:], expected_platform: i32,
                out_graph: asset_cooker::CookGraph&,
                out_source_digest: gfx::ArtifactDigest256&) -> bool {
    return decode_graph_impl(buf, expected_platform, out_graph, out_source_digest);
}

fn validate(buf: const u8[:], expected_platform: i32) -> bool {
    var graph = asset_cooker::CookGraph { .. };
    var source_digest = gfx::ArtifactDigest256 { .. };
    return decode_graph_impl(buf, expected_platform, graph, source_digest);
}
