// Self-contained fixtures, including an interleaved cube generated from six faces.
// No network, filesystem, third-party samples or GPU needed for these regressions.
import std;
import vec;
import math;
import engine.domain.gltf;

fn put32(out: u8[>..]&, n: i64) {
    for i in 4 { out.push(((n >> (8*i)) & 255) as u8); }
}

fn container(src: const u8[:], bin: const u8[:], out: u8[>..]&) {
    out.clear();
    let js = (src.len + 3) / 4 * 4;
    let bs = (bin.len + 3) / 4 * 4;
    out.append("glTF"); put32(out, 2); put32(out, 28 + js + bs);
    put32(out, js); out.append("JSON"); out.append(src);
    while out.len % 4 != 0 { out.push(' '); }
    put32(out, bs); out.append([66, 73, 78, 0]); out.append(bin);
    while out.len % 4 != 0 { out.push(0); }
}

// All supported KX target architectures are little-endian.
fn cube() {
    var a = gltf::Asset { .. };
    var bytes: u8[>..] = [];
    var glb: u8[>..] = [];
    let axes: float3[3] = [float3 { 1.0, 0.0, 0.0 }, float3 { 0.0, 1.0, 0.0 }, float3 { 0.0, 0.0, 1.0 }];
    for f in 6 {
        let dir: f32 = if f % 2 == 0 { 1.0 } else { -1.0 };
        let n = axes[f / 2] * float3 { dir, dir, dir };
        let u = axes[(f / 2 + 1) % 3];
        let v = cross(n, u);
        let points: float3[4] = [n-u-v, n+u-v, n+u+v, n-u+v];
        for p in points {
            let data: f32[6] = [p.x, p.y, p.z, n.x, n.y, n.z];
            bytes.append(bytes_of(data));
        }
    }
    for f in 6 {
        let x = (f * 4) as u16;
        let face: u16[6] = [x, x+1, x+2, x, x+2, x+3];
        bytes.append(bytes_of(face));
    }
    assert(bytes.len == 648);
    let src = """
        {"asset":{"version":"2.0"},"scene":0,"scenes":[{"nodes":[1]}],
         "nodes":[{"mesh":0},{"matrix":[1,0,0,0,0,0,-1,0,0,1,0,0,0,3,0,1],"children":[0]},{"mesh":0}],
         "meshes":[{"primitives":[{"attributes":{"NORMAL":2,"POSITION":1},"indices":0,"material":1}]}],
         "accessors":[{"bufferView":0,"componentType":5123,"count":36,"type":"SCALAR"},
             {"bufferView":1,"componentType":5126,"count":24,"type":"VEC3","min":[-1,-1,-1],"max":[1,1,1]},
             {"bufferView":1,"byteOffset":12,"componentType":5126,"count":24,"type":"VEC3"}],
         "materials":[{},{"pbrMetallicRoughness":{"baseColorFactor":[8e-1,0,0,1],"metallicFactor":0,"roughnessFactor":0.25}}],
         "bufferViews":[{"buffer":0,"byteOffset":576,"byteLength":72,"target":34963},
                        {"buffer":0,"byteLength":576,"byteStride":24,"target":34962}],
         "buffers":[{"byteLength":648}]}
    """;
    container(src, bytes, glb);
    assert(gltf::parse_glb(glb, a) && a.valid && a.mesh_count == 1 && a.accessor_count == 3);
    assert(a.positions.len == 24 && a.normals.len == 24 && a.indices.len == 36);
    assert(a.indices[35] == 23 && a.positions[0].x == 1.0 && a.normals[0].x == 1.0);
    assert(a.materials.len == 2 && a.materials[0].metallic == 1.0 && a.materials[1].metallic == 0.0);
    assert(abs(a.materials[1].base_color.x - 0.8) < 0.0001 && a.materials[1].roughness == 0.25);
    assert(a.nodes[0].parent == 1 && a.nodes[2].parent == -1 && !a.nodes[2].active);
    var vertices: gltf::SurfaceVertex[>..] = [];
    var indices: u32[>..] = [];
    var draws: gltf::DrawRange[>..] = [];
    assert(gltf::bake(a, vertices, indices, draws));
    assert(draws.len == 1 && draws[0].material == 1 && vertices.len == 24 && indices.len == 36);
    assert(vertices[8].normal.z == -1.0 && vertices[8].pos.y == 2.0);
    assert(!gltf::parse_glb(glb[..glb.len-1], a) && !a.valid && a.positions.len == 0);
    bytes[576] = 24;
    container(src, bytes, glb);
    assert(!gltf::parse_glb(glb, a) && a.indices.len == 0);
    bytes[576] = 0;
    bytes[2] = 192; bytes[3] = 127; // NaN position
    container(src, bytes, glb);
    assert(!gltf::parse_glb(glb, a) && a.buffer_bytes.len == 0);
    print("ok GLB 24 vertices / 24 normals / 36 indices, scene hierarchy, material, bad index, NaN, truncation");
}

fn skin() {
    let src = """
        {"asset":{"version":"2.0"},"nodes":[{"mesh":0,"skin":0},{"translation":[1,0,0],"children":[2]},{"translation":[0,2,0]}],
         "meshes":[{"primitives":[{"attributes":{"POSITION":0,"JOINTS_0":1,"WEIGHTS_0":2,"TEXCOORD_0":3},"indices":4}]}],
         "skins":[{"joints":[1,2],"inverseBindMatrices":5}],
         "animations":[
            {"samplers":[{"input":6,"output":7},{"input":6,"output":8,"interpolation":"LINEAR"},
                         {"input":6,"output":9,"interpolation":"STEP"}],
             "channels":[{"sampler":0,"target":{"node":2,"path":"translation"}},
                         {"sampler":1,"target":{"node":2,"path":"rotation"}},
                         {"sampler":2,"target":{"node":2,"path":"scale"}}]},
            {"samplers":[{"input":6,"output":8,"interpolation":"STEP"},{"input":6,"output":9}],
             "channels":[{"sampler":0,"target":{"node":1,"path":"rotation"}},
                         {"sampler":1,"target":{"node":1,"path":"scale"}}]}],
         "accessors":[{"bufferView":0,"componentType":5126,"count":3,"type":"VEC3","min":[0,0,0],"max":[1,1,0]},
                      {"bufferView":0,"byteOffset":12,"componentType":5123,"count":3,"type":"VEC4"},
                      {"bufferView":0,"byteOffset":20,"componentType":5121,"count":3,"type":"VEC4","normalized":true},
                      {"bufferView":0,"byteOffset":24,"componentType":5123,"count":3,"type":"VEC2","normalized":true},
                      {"bufferView":1,"componentType":5125,"count":3,"type":"SCALAR"},
                      {"bufferView":2,"componentType":5126,"count":2,"type":"MAT4"},
                      {"bufferView":3,"componentType":5126,"count":3,"type":"SCALAR","min":[0],"max":[2]},
                      {"bufferView":4,"componentType":5126,"count":3,"type":"VEC3"},
                      {"bufferView":5,"componentType":5126,"count":3,"type":"VEC4"},
                      {"bufferView":6,"componentType":5126,"count":3,"type":"VEC3"}],
         "bufferViews":[{"buffer":0,"byteLength":84,"byteStride":28},{"buffer":0,"byteOffset":84,"byteLength":12},
                        {"buffer":0,"byteOffset":96,"byteLength":128},{"buffer":0,"byteOffset":224,"byteLength":12},
                        {"buffer":0,"byteOffset":236,"byteLength":36},{"buffer":0,"byteOffset":272,"byteLength":48},
                        {"buffer":0,"byteOffset":320,"byteLength":36}],
         "buffers":[{"uri":"rig.bin","byteLength":356}]}
    """;
    var bytes: u8[>..] = [];
    for i in 3 {
        let p: f32[3] = [if i == 1 { 1.0 } else { 0.0 }, if i == 2 { 1.0 } else { 0.0 }, 0.0];
        bytes.append(bytes_of(p));
        bytes.append([0,0, 1,0, 0,0, 0,0, 85,170,0,0, 255,255,0,0]);
    }
    for i in 3 { put32(bytes, i); }
    for i in 2 {
        let inv: f32[16] = [1.0,0.0,0.0,0.0, 0.0,1.0,0.0,0.0, 0.0,0.0,1.0,0.0, -1.0,-2.0*i,0.0,1.0];
        bytes.append(bytes_of(inv));
    }
    let keys: f32[33] = [0.0,1.0,2.0,
        0.0,2.0,0.0, 0.0,5.0,0.0, 0.0,2.0,0.0,
        0.0,0.0,0.0,1.0, 0.0,0.0,0.70710678,0.70710678, 0.0,0.0,0.0,-1.0,
        1.0,1.0,1.0, 2.0,1.0,1.0, 1.0,1.0,1.0];
    bytes.append(bytes_of(keys));
    var a = gltf::Asset { .. };
    assert(!gltf::parse_gltf(src, a));
    assert(gltf::parse_gltf_external(src, bytes, a));
    assert(a.skins.len == 1 && a.joint_nodes[1] == 2 && a.joints[0][1] == 1 && a.texcoords[1].x == 1.0);
    assert(abs(a.weights[0].y - 2.0/3.0) < 0.001 && a.indices[2] == 2);
    var vertices: gltf::SurfaceVertex[>..] = [];
    var indices: u32[>..] = [];
    var draws: gltf::DrawRange[>..] = [];
    assert(gltf::bake(a, vertices, indices, draws));
    assert(vertices[0].pos.y == 0.0 && vertices[0].normal.z == 1.0);
    a.nodes[2].translation.y += 3.0;
    assert(gltf::update_world(a) && gltf::bake(a, vertices, indices, draws));
    assert(abs(vertices[0].pos.y - 2.0) < 0.001);
    assert(a.animations.len == 2 && a.animations[0].duration == 2.0);
    assert(!gltf::sample_animation(a, 2, 0.0));
    assert(gltf::sample_animation(a, 0, 0.5) && gltf::bake(a, vertices, indices, draws));
    assert(abs(a.nodes[2].translation.y - 3.5) < 0.001 && a.nodes[2].scale.x == 1.0);
    assert(abs(a.nodes[2].rotation.z - 0.38268343) < 0.0001 && abs(vertices[0].pos.x - 1.13807) < 0.001);
    assert(gltf::sample_animation(a, 0, 1.0) && a.nodes[2].scale.x == 2.0);
    assert(gltf::sample_animation(a, 0, 1.5) && abs(a.nodes[2].rotation.z - 0.38268343) < 0.0001);
    assert(gltf::sample_animation(a, 0, 2.5, true) && a.nodes[2].translation.y == 3.5);
    assert(gltf::sample_animation(a, 1, 0.5) && a.nodes[2].translation.y == 2.0);
    assert(a.nodes[1].scale.x == 1.5 && a.nodes[1].rotation.z == 0.0);
    assert(gltf::sample_animation(a, 1, 1.0) && abs(a.nodes[1].rotation.z - 0.7071) < 0.001);
    assert(gltf::sample_animation(a, 0, 10.0) && a.nodes[2].translation.y == 2.0);
    bytes[230] = 0; bytes[231] = 0; // duplicate 0.0 at second sample
    assert(!gltf::parse_gltf_external(src, bytes, a) && a.animations.len == 0);
    bytes[230] = 128; bytes[231] = 63;
    bytes[14] = 2;
    assert(!gltf::parse_gltf_external(src, bytes, a) && a.joints.len == 0);
    print("ok glTF external BIN, u32 indices, UV, inverse binds, skinning, LINEAR/STEP, shortest arc and seeking");
}

fn layouts() {
    var a = gltf::Asset { .. };
    // An odd length for buffer 0 does not affect float alignment in buffer 1.
    let split = """
        {"asset":{"version":"2.0"},"nodes":[{"mesh":0,"scale":[-1,2,1]}],
         "meshes":[{"primitives":[{"attributes":{"POSITION":1},"indices":0}]}],
         "accessors":[{"bufferView":0,"componentType":5121,"count":3,"type":"SCALAR"},
                      {"bufferView":1,"componentType":5126,"count":3,"type":"VEC3","min":[0,0,0],"max":[1,1,0]}],
         "buffers":[{"byteLength":3,"uri":"data:application/octet-stream;base64,AAEC"},
                    {"byteLength":36,"uri":"data:application/octet-stream;base64,AAAAAAAAAAAAAAAAAACAPwAAAAAAAAAAAAAAAAAAgD8AAAAA"}],
         "bufferViews":[{"buffer":0,"byteLength":3},{"buffer":1,"byteLength":36}]}
    """;
    assert(gltf::parse_gltf(split, a) && a.indices[1] == 1);
    var vertices: gltf::SurfaceVertex[>..] = [];
    var indices: u32[>..] = [];
    var draws: gltf::DrawRange[>..] = [];
    assert(gltf::bake(a, vertices, indices, draws));
    assert(vertices[1].pos.y == 2.0 && vertices[2].pos.x == -1.0 && vertices[0].normal.z == 1.0);
    var doc: u8[>..] = [];
    let prefix = """
        {"asset":{"version":"2.0"},"meshes":[{"primitives":[{"attributes":{"POSITION":0}}]}],
         "accessors":[{"bufferView":0,"componentType":5126,"count":3,"type":"VEC3","min":[0,0,0],"max":[1,1,0]}],
         "buffers":[{"byteLength":36,"uri":"data:application/octet-stream;base64,AAAAAAAAAAAAAAAAAACAPwAAAAAAAAAAAAAAAAAAgD8AAAAA"}],
         "bufferViews":[{"buffer":0,
    """;
    doc.append(prefix);
    doc.append("\"byteLength\":36}]}");
    assert(gltf::parse_gltf(doc, a) && a.positions[1].x == 1.0 && a.indices[2] == 2);
    let tails = ["\"byteLength\":35}]}", "\"byteLength\":37}]}", "\"byteLength\":36,\"byteStride\":8}]}",
                 "\"byteLength\":36,\"byteStride\":13}]}", "\"byteLength\":36,\"byteOffset\":-1}]}"];
    for i in tails.len {
        let bad = str(prefix, tails[i]);
        assert(!gltf::parse_gltf(bad, a) && !a.valid && a.positions.len == 0);
    }
    assert(!gltf::parse_gltf("{\"extras\":{\"version\":\"2.0\"}}", a));
    assert(!gltf::parse_gltf("{\"asset\":{\"version\":\"2.0\"},\"nodes\":[{\"children\":[1]},{\"children\":[0]}]}", a));
    assert(!gltf::parse_gltf("{\"asset\":{\"version\":\"2.0\"},\"nodes\":[{\"children\":[2]},{\"children\":[2]},{}]}", a));
    assert(!gltf::parse_gltf("{\"asset\":{\"version\":\"2.0\"},\"meshes\":[{\"primitives\":[{}]}]}", a));
    assert(!gltf::decode_base64("AA=A", doc) && !gltf::decode_base64("A===", doc));
    print("ok embedded glTF, implicit indices, view bounds, invalid stride, malformed data, cycles and multiple parents");
}

fn main() {
    cube();
    skin();
    layouts();
}
