// Filesystem boundary for persistent glTF visuals. A scene supplies only a
// portable relative filename. No parser callback ever resolves an external URI.
namespace scene_assets;

import std;
import os;
import engine.domain.gltf;
import games.breach.domain.scenarios;

fn directory(path: const u8[:]) -> const u8[:] {
    var i = path.len;
    while i > 0 {
        i -= 1;
        if path[i] == '/' || path[i] == '\\' {
            if i == 0 { return path[..1]; }
            return path[..i];
        }
    }
    return ".";
}

fn read_visual(scene_path: const u8[:], file: const u8[:], bytes: u8[>..]&) -> bool {
    bytes.clear();
    if !scenarios::valid_visual_file(file) || stat_kind(scene_path, false) == 3 { return false; }
    var root: u8[>..] = [];
    if !realpath(directory(scene_path), root) || stat_kind(root, false) != 2 { return false; }
    // Reject symlinks at every component, including a symlink to a regular
    // file in another directory. The extension, separators and dot components
    // have already been checked by the portable scene decoder.
    var path: u8[>..] = [];
    path.append(root);
    for part in split(file, '/') {
        if path[path.len-1] != '/' { path.push('/'); }
        path.append(part);
        let kind = stat_kind(path, false);
        if kind != 1 && kind != 2 { return false; }
    }
    if stat_kind(path, false) != 1 { return false; }
    let size = stat_size(path, false);
    return size > 0 && size <= gltf::MAX_BYTES && read_file(path, bytes) && bytes.len == size;
}

// Also exercise mesh baking. Metadata-only glTF can parse successfully but
// cannot provide the replacement triangles needed by the game renderer.
fn available(scene_path: const u8[:], v: scenarios::Visual) -> bool {
    if v.uid == 0 { return true; }
    var bytes: u8[>..] = [];
    var model = gltf::Asset { .. };
    if !read_visual(scene_path, v.file[..], bytes) || !gltf::parse_asset(bytes, model) { return false; }
    var verts: gltf::SurfaceVertex[>..] = [];
    var indices: u32[>..] = [];
    var draws: gltf::DrawRange[>..] = [];
    return gltf::bake(model, verts, indices, draws) && draws.len > 0;
}

fn all_available(scene_path: const u8[:], bp: const scenarios::Blueprint&) -> bool {
    for v in bp.visuals {
        if !scenarios::valid_visual(bp,v) || !available(scene_path,v) { return false; }
    }
    return true;
}
