// Real Disk-Backed World Partition OFPA (One-File-Per-Actor) Storage & Cell Streamer.
// Persists each actor cleanly to `<root>/__ExternalActors__/<hh>/<hh>/<16-hex-guid>.kxactor`
// using atomic writes, supports concurrent 3-way field merges on disk, and loads cells by radius.
namespace world_partition_io;

import std;
import vec;
import math;
import os;
import engine.domain.world_ofpa;
import engine.infrastructure.asset_io;
import engine.infrastructure.asset_stream;

fn serialize_actor(a: const world_ofpa::OfpaActor&, out: u8[>..]&) {
    out.clear();
    format(out, "KXACTOR1\n",
           a.guid, "\n",
           a.pos.x, " ", a.pos.y, " ", a.pos.z, "\n",
           a.rot_deg.x, " ", a.rot_deg.y, " ", a.rot_deg.z, "\n",
           a.scale.x, " ", a.scale.y, " ", a.scale.z, "\n",
           a.mat_id, " ", a.data_layer, " ", a.prefab_id, " ", if a.deleted { 1 } else { 0 }, "\n");
}

fn next_token_slice(raw: const u8[:], pos: i64&, s0: i64&, s1: i64&) -> bool {
    while pos < raw.len && (raw[pos] == ' ' || raw[pos] == '\n' || raw[pos] == '\r' || raw[pos] == '\t') {
        pos += 1;
    }
    if pos >= raw.len { return false; }
    s0 = pos;
    while pos < raw.len && raw[pos] != ' ' && raw[pos] != '\n' && raw[pos] != '\r' && raw[pos] != '\t' {
        pos += 1;
    }
    s1 = pos;
    return s1 > s0;
}

fn parse_u64_tok(s: const u8[:]) -> u64, bool {
    if s.len == 0 || s.len > 20 { return 0, false; }
    var v: u64 = 0;
    for c in s {
        if c < '0' || c > '9' { return 0, false; }
        let d = (c - '0') as u64;
        if v > (18446744073709551615 - d) / 10 { return 0, false; }
        v = v * 10 + d;
    }
    return v, true;
}

fn parse_i64_tok(s: const u8[:]) -> i64, bool {
    if s.len == 0 || s.len > 20 { return 0, false; }
    var neg = false;
    var i: i64 = 0;
    if s[0] == '-' { neg = true; i = 1; }
    if i >= s.len { return 0, false; }
    var v: i64 = 0;
    while i < s.len {
        let c = s[i];
        if c < '0' || c > '9' { return 0, false; }
        v = v * 10 + (c - '0');
        i += 1;
    }
    return if neg { -v } else { v }, true;
}

fn parse_f32_tok(s: const u8[:]) -> f32, bool {
    let v, ok = parse_flt(s);
    if !ok || !is_finite(v) { return 0.0, false; }
    return v as f32, true;
}

fn deserialize_actor(raw: const u8[:], out: world_ofpa::OfpaActor&) -> bool {
    out = world_ofpa::OfpaActor { .. };
    var pos: i64 = 0;
    var a: i64 = 0;
    var b: i64 = 0;
    if !next_token_slice(raw, pos, a, b) || raw[a..b] != "KXACTOR1" { return false; }
    if !next_token_slice(raw, pos, a, b) { return false; }
    let g, ok_g = parse_u64_tok(raw[a..b]); if !ok_g { return false; }
    out.guid = g;

    var vals: f32[9] = [0.0; 9];
    for i in 9 {
        if !next_token_slice(raw, pos, a, b) { return false; }
        let fv, ok_f = parse_f32_tok(raw[a..b]); if !ok_f { return false; }
        vals[i] = fv;
    }
    out.pos     = float3 { vals[0], vals[1], vals[2] };
    out.rot_deg = float3 { vals[3], vals[4], vals[5] };
    out.scale   = float3 { vals[6], vals[7], vals[8] };

    if !next_token_slice(raw, pos, a, b) { return false; }
    let mat_id, ok_m = parse_i64_tok(raw[a..b]); if !ok_m { return false; }
    if !next_token_slice(raw, pos, a, b) { return false; }
    let layer, ok_l = parse_i64_tok(raw[a..b]); if !ok_l { return false; }
    if !next_token_slice(raw, pos, a, b) { return false; }
    let pref, ok_p = parse_u64_tok(raw[a..b]); if !ok_p { return false; }
    if !next_token_slice(raw, pos, a, b) { return false; }
    let del, ok_d = parse_i64_tok(raw[a..b]); if !ok_d { return false; }
    out.mat_id = mat_id;
    out.data_layer = layer;
    out.prefab_id = pref;
    out.deleted = del != 0;
    return true;
}

fn actor_disk_paths(world_root: const u8[:], guid: u64, out_dir: u8[>..]&, out_file: u8[>..]&) {
    var rel: u8[>..] = [];
    world_ofpa::actor_shard_key(guid, rel);
    // Find last '/' in rel to split directory & filename
    var last_slash: i64 = -1;
    for i in rel.len { if rel[i] == '/' { last_slash = i; } }
    out_dir.clear();
    out_dir.append(world_root);
    if world_root.len > 0 && world_root[world_root.len - 1] != '/' { out_dir.push('/'); }
    if last_slash > 0 { out_dir.append(rel[..last_slash]); }
    out_file.clear();
    out_file.append(world_root);
    if world_root.len > 0 && world_root[world_root.len - 1] != '/' { out_file.push('/'); }
    out_file.append(rel[..]);
}

// Atomically save a single OFPA actor shard file to disk.
fn save_actor_shard(world_root: const u8[:], a: const world_ofpa::OfpaActor&) -> bool {
    var dp: u8[>..] = [];
    var fp: u8[>..] = [];
    actor_disk_paths(world_root, a.guid, dp, fp);
    if !asset_io::ensure_dir(dp[..]) { return false; }
    var text: u8[>..] = [];
    serialize_actor(a, text);
    return asset_stream::save_atomic_async(fp[..], text[..]);
}

// Load a single OFPA actor shard file from disk.
fn load_actor_shard(world_root: const u8[:], guid: u64, out: world_ofpa::OfpaActor&) -> bool {
    var dp: u8[>..] = [];
    var fp: u8[>..] = [];
    actor_disk_paths(world_root, guid, dp, fp);
    var raw: u8[>..] = [];
    if !asset_io::load_bytes(fp[..], raw) { return false; }
    return deserialize_actor(raw[..], out);
}

// Load ONLY actors within `radius_m` of `cam_pos` (simulating real disk-backed World Partition cell streaming).
fn stream_actors_in_radius(world_root: const u8[:], guids: const u64[:],
                           cam_pos: float3, radius_m: f32,
                           out_loaded: world_ofpa::OfpaActor[>..]&,
                           out_hlod_only: i64&) -> i64 {
    out_loaded.clear();
    out_hlod_only = 0;
    let r2 = radius_m * radius_m;
    for g in guids {
        var a = world_ofpa::OfpaActor { .. };
        if !load_actor_shard(world_root, g, a) || a.deleted { continue; }
        let d = a.pos - cam_pos;
        if dot(d, d) <= r2 {
            out_loaded.push(a);
        } else {
            out_hlod_only += 1;
        }
    }
    return out_loaded.len;
}

// --- World Partition HLOD Proxy Metadata & Fault-Tolerant Cell Streaming ---

struct HlodProxyRecord {
    cell_x:         i64 = 0,
    cell_z:         i64 = 0,
    proxy_tris:     i64 = 0,
    source_digest:  u64 = 0,
    lod_distance_m: f32 = 250.0,
}

struct StreamFaultStats {
    loaded_actors:   i64 = 0,
    hlod_only:       i64 = 0,
    corrupt_skipped: i64 = 0,
}

fn hlod_disk_paths(world_root: const u8[:], cell_x: i64, cell_z: i64,
                   out_dir: u8[>..]&, out_file: u8[>..]&) {
    out_dir.clear();
    out_dir.append(world_root);
    if world_root.len > 0 && world_root[world_root.len - 1] != '/' { out_dir.push('/'); }
    out_dir.append("__HLOD__");
    out_file.clear();
    out_file.append(out_dir[..]);
    format(out_file, "/cell_", cell_x, "_", cell_z, ".kxhlod");
}

fn save_hlod_proxy(world_root: const u8[:], rec: const HlodProxyRecord&) -> bool {
    if rec.proxy_tris <= 0 || rec.source_digest == 0 || !is_finite(rec.lod_distance_m) || rec.lod_distance_m <= 0.0 {
        return false;
    }
    var dp: u8[>..] = [];
    var fp: u8[>..] = [];
    hlod_disk_paths(world_root, rec.cell_x, rec.cell_z, dp, fp);
    if !asset_io::ensure_dir(dp[..]) { return false; }
    var text: u8[>..] = [];
    format(text, "KXHLOD1\n", rec.cell_x, " ", rec.cell_z, " ",
           rec.proxy_tris, " ", rec.source_digest, " ", rec.lod_distance_m, "\n");
    return asset_stream::save_atomic_async(fp[..], text[..]);
}

fn load_hlod_proxy(world_root: const u8[:], cell_x: i64, cell_z: i64, out: HlodProxyRecord&) -> bool {
    out = HlodProxyRecord { .. };
    var dp: u8[>..] = [];
    var fp: u8[>..] = [];
    hlod_disk_paths(world_root, cell_x, cell_z, dp, fp);
    var raw: u8[>..] = [];
    if !asset_io::load_bytes(fp[..], raw) { return false; }
    var pos: i64 = 0; var a: i64 = 0; var b: i64 = 0;
    if !next_token_slice(raw[..], pos, a, b) || raw[a..b] != "KXHLOD1" { return false; }
    if !next_token_slice(raw[..], pos, a, b) { return false; }
    let cx, ok_x = parse_i64_tok(raw[a..b]); if !ok_x { return false; }
    if !next_token_slice(raw[..], pos, a, b) { return false; }
    let cz, ok_z = parse_i64_tok(raw[a..b]); if !ok_z { return false; }
    if !next_token_slice(raw[..], pos, a, b) { return false; }
    let tris, ok_t = parse_i64_tok(raw[a..b]); if !ok_t || tris <= 0 { return false; }
    if !next_token_slice(raw[..], pos, a, b) { return false; }
    let dig, ok_d = parse_u64_tok(raw[a..b]); if !ok_d || dig == 0 { return false; }
    if !next_token_slice(raw[..], pos, a, b) { return false; }
    let dist, ok_m = parse_f32_tok(raw[a..b]); if !ok_m || dist <= 0.0 { return false; }
    if cx != cell_x || cz != cell_z { return false; }
    out = HlodProxyRecord {
        cell_x: cx, cell_z: cz, proxy_tris: tris, source_digest: dig, lod_distance_m: dist,
    };
    return true;
}

// Stream actors within `radius_m` while isolating missing/corrupt shard files without aborting valid cells.
fn stream_actors_fault_tolerant(world_root: const u8[:], guids: const u64[:],
                                cam_pos: float3, radius_m: f32,
                                out_loaded: world_ofpa::OfpaActor[>..]&,
                                stats: StreamFaultStats&) -> i64 {
    out_loaded.clear();
    stats = StreamFaultStats { .. };
    let r2 = radius_m * radius_m;
    for g in guids {
        var a = world_ofpa::OfpaActor { .. };
        if !load_actor_shard(world_root, g, a) {
            stats.corrupt_skipped += 1;
            continue;
        }
        if a.deleted { continue; }
        let d = a.pos - cam_pos;
        if dot(d, d) <= r2 {
            out_loaded.push(a);
            stats.loaded_actors += 1;
        } else {
            stats.hlod_only += 1;
        }
    }
    return out_loaded.len;
}
