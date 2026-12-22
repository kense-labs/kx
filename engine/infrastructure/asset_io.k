// Infrastructure I/O for Voyager World Engine: bounded reading of `.kxworld`, `.glb`, `.gltf`,
// `.obj` files, content hashing for live hot-reload, and JSON inspection report writing.
namespace asset_io;

import std;
import os;

let MAX_FILE_BYTES: i64 = 16777216; // 16 MiB hard safety cap

fn load_bytes(path: const u8[:], out: u8[>..]&) -> bool {
    out.clear();
    if path.len == 0 { return false; }
    var raw: u8[>..] = [];
    if !read_file(path, raw) { return false; }
    if raw.len <= 0 || raw.len > MAX_FILE_BYTES { return false; }
    out.append(raw);
    return true;
}

fn save_text(path: const u8[:], text: const u8[:]) -> bool {
    if path.len == 0 { return false; }
    return write_file(path, text);
}

fn ensure_dir(path: const u8[:]) -> bool {
    if path.len == 0 { return false; }
    return make_dir_all(path);
}

// Fast FNV-1a 64-bit content digest for cross-platform live `.kxworld` hot-reload detection!
fn file_digest(path: const u8[:]) -> u64 {
    var raw: u8[>..] = [];
    if !load_bytes(path, raw) { return 0; }
    var h: u64 = 14695981039346656037;
    for b in raw {
        h = (h ^ b) * 1099511628211;
    }
    return h;
}
