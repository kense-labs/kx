// Content-Addressed On-Disk Derived Data Cache (DDC) backed by `ddc_cache` + `compress_lz` + atomic async IO.
// Stores cooked Nanite pages, Mesh-SDF bricks, GLSL material variants & asset artifacts under a sharded directory.
namespace ddc_store;

import std;
import os;
import engine.domain.ddc_cache;
import engine.domain.compress_lz;
import engine.infrastructure.asset_io;
import engine.infrastructure.asset_stream;

fn build_full_path(root_dir: const u8[:], key: ddc_cache::DdcKey, out_dir: u8[>..]&, out_file: u8[>..]&) {
    var rel: u8[>..] = [];
    ddc_cache::key_rel_path(key, rel);
    out_dir.clear();
    out_dir.append(root_dir);
    if root_dir.len > 0 && root_dir[root_dir.len - 1] != '/' { out_dir.push('/'); }
    out_dir.push(rel[0]);
    out_dir.push(rel[1]);
    out_file.clear();
    out_file.append(out_dir[..]);
    out_file.push('/');
    out_file.append(rel[3..]);
}

// Atomically compress and persist a derived artifact into the content-addressed DDC directory.
fn store_artifact(idx: ddc_cache::DdcIndex&, root_dir: const u8[:], key: ddc_cache::DdcKey,
                  payload: const u8[:], pinned: bool = false) -> bool {
    if root_dir.len == 0 { return false; }
    var compressed: u8[>..] = [];
    if !compress_lz::compress(payload, compressed) { return false; }
    var dir_p: u8[>..] = [];
    var file_p: u8[>..] = [];
    build_full_path(root_dir, key, dir_p, file_p);
    if !asset_io::ensure_dir(dir_p[..]) { return false; }
    if !asset_stream::save_atomic_async(file_p[..], compressed[..]) { return false; }
    return ddc_cache::put(idx, key, compressed.len, pinned);
}

// Fetch and verify a derived artifact from disk DDC; automatically updates hit/miss stats!
fn fetch_artifact(idx: ddc_cache::DdcIndex&, root_dir: const u8[:], key: ddc_cache::DdcKey,
                  out_payload: u8[>..]&) -> bool {
    out_payload.clear();
    if root_dir.len == 0 { return false; }
    var dir_p: u8[>..] = [];
    var file_p: u8[>..] = [];
    build_full_path(root_dir, key, dir_p, file_p);
    if !asset_stream::load_compressed_async(file_p[..], out_payload) {
        let _ = ddc_cache::lookup(idx, key); // records miss
        return false;
    }
    if ddc_cache::lookup(idx, key) < 0 {
        // Warm disk hit not yet in memory index: register it now.
        let _ = ddc_cache::put(idx, key, out_payload.len, false);
    }
    return true;
}
