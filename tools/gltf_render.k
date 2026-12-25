// Headless glTF smoke test. Optional arguments select a GLB/glTF, PNG and sample time.
import std;
import os;
import vec;
import engine.application.render3d;
import engine.domain.gltf;
import engine.domain.terrain;
import engine.domain.particles;
import gfx;

let ARM = "engine/tests/assets/inspection_arm.gltf";
let PARCEL = "sim/robot/assets/parcel.gltf";

fn pose_test(r: render3d::Renderer3D&, ground: terrain::Field&, pool: particles::Pool&) {
    var bytes: u8[>..] = [];
    let origin = float3 { 0.0, 1.2, 0.0 };
    let moved = float3 { 0.65, 1.2, 0.0 };
    let identity = float4 { 0.0, 0.0, 0.0, 1.0 };
    render3d::unload_asset(r);
    assert(!render3d::pose_asset(r, origin, identity));
    assert(read_file(PARCEL, bytes) && render3d::load_asset(r, bytes, origin, 3.5));
    assert(r.asset_parts.len == 5 && r.asset_draws.len == 5);
    let handles = render3d::live_handles(r);
    let vb = r.asset_vb.id;
    let ib = r.asset_ib.id;
    let inst = r.asset_instances.id;
    var baseline: u8[>..] = [];
    var translated: u8[>..] = [];
    var frame: i64 = 0;
    while gfx::frame() {
        if frame == 1 { assert(render3d::pose_asset(r, moved, identity)); }
        if frame == 2 { assert(render3d::pose_asset(r, moved, float4 { 0, 1, 0, 1 })); }
        if frame == 3 {
            assert(render3d::pose_asset(r, origin, identity));
            assert(!render3d::pose_asset(r, moved, float4 { 0, 0, 0, 0 }));
        }
        assert(render3d::live_handles(r) == handles);
        assert(vb == r.asset_vb.id && ib == r.asset_ib.id && inst == r.asset_instances.id);
        for part in r.asset_parts {
            assert(part.half.x == 3.5 && part.half.y == 3.5 && part.half.z == 3.5);
            assert(part.position.x == (if frame == 1 || frame == 2 { moved.x } else { origin.x }));
        }
        render3d::render(r, [], [], [], [], [], [], [], ground, pool, float3 { 1.6, 2.2, 3.0 }, origin,
                         0.5, render3d::DEBUG_ALBEDO, 0.0, 1.0 / 60.0, 0, 0.0, [], false);
        let pixels = gfx::read_pixels(gfx::screen());
        if frame == 0 { baseline.append(pixels); }
        if frame == 1 || frame == 2 {
            var changed: i64 = 0;
            for i in pixels.len / 4 {
                let p = i * 4;
                let prev = if frame == 1 { baseline[p] } else { translated[p] };
                if abs(pixels[p] as i64 - prev) > 20 { changed += 1; }
            }
            print("glTF rigid pose step ", frame, " changed ", changed, " red-channel samples");
            assert(changed > 1000);
            if frame == 1 { translated.append(pixels); }
        }
        if frame == 3 { assert(pixels == baseline); break; }
        frame += 1;
    }
    assert(frame == 3);
    print("ok multi-material pose, stable buffers and exact return to origin");
}

fn arm_test(r: render3d::Renderer3D&, ground: terrain::Field&, pool: particles::Pool&) {
    var bytes: u8[>..] = [];
    var arm = gltf::Asset { .. };
    assert(read_file(ARM, bytes) && gltf::parse_asset(bytes, arm));
    assert(arm.skins.len == 1 && arm.skins[0].count == 4 && arm.animations.len == 1);
    assert(render3d::upload_asset(r, arm, float3 { 0.0, 0.0, 0.0 }, 3.5));
    let handles = render3d::live_handles(r);
    let id = r.asset_vb.id;
    var baseline: u8[>..] = [];
    var frame: i64 = 0;
    while gfx::frame() {
        assert(render3d::animate_asset(r, arm, 0, frame));
        assert(render3d::live_handles(r) == handles && r.asset_vb.id == id);
        render3d::render(r, [], [], [], [], [], [], [], ground, pool,
                         float3 { 2.2, 1.9, 4.2 }, float3 { 0.45, 1.1, 0.0 }, 0.5,
                         render3d::DEBUG_ALBEDO, 0.0, 1.0 / 60.0, 0, 0.0, [], false);
        let pixels = gfx::read_pixels(gfx::screen());
        if frame == 0 { baseline.append(pixels); }
        if frame == 1 {
            var moved: i64 = 0;
            for i in pixels.len / 4 {
                let k = i * 4;
                if abs(pixels[k] as i64 - baseline[k]) > 20 { moved += 1; }
            }
            assert(moved > 500);
            print("glTF skin animation at 1 s changed ", moved, " red-channel samples");
        }
        if frame == 2 { assert(pixels == baseline); break; }
        frame += 1;
    }
    assert(frame == 2);
    print("ok 4-joint GPU playback, stable handles and exact 2 s loop");
}

fn main() {
    let argv = args();
    let sample = argv.len < 2;
    let path = if sample { "engine/tests/assets/two_materials.gltf" } else { argv[1] };
    var seconds: f32 = 0.0;
    if argv.len > 3 {
        let t, ok = parse_flt(argv[3]);
        assert(ok && t >= 0.0 && t < 1.0e8);
        seconds = t as f32;
    }
    var buf: u8[>..] = [];
    var asset = gltf::Asset { .. };
    assert(read_file(path, buf) && gltf::parse_asset(buf, asset));
    assert(gfx::open_headless(640, 360));
    defer gfx::close();
    var r = render3d::Renderer3D { .. };
    var ground = terrain::Field { .. };
    var pool = particles::Pool { .. };
    terrain::init(ground);
    render3d::init(r);
    let center = if path == ARM { float3 { 0.45, 1.1, 0.0 } }
                 else if path == PARCEL { float3 { 0.0, 1.55, 0.0 } }
                 else { float3 { 0.0, 1.2, 0.0 } };
    let eye = if path == ARM { float3 { 2.2, 1.9, 4.2 } } else { float3 { 3.6, 3.2, 4.8 } };
    let origin = if path == ARM { float3 { 0.0, 0.0, 0.0 } } else { center };
    let scale: f32 = if path == ARM { 3.5 } else if path == PARCEL { 7.5 } else { 2.4 };
    var before: u8[>..] = [];
    var frames: i64 = 0;
    while gfx::frame() {
        if frames == 1 {
            let handles = render3d::live_handles(r);
            assert(render3d::load_asset(r, buf, origin, scale));
            assert(render3d::upload_asset(r, asset, origin, scale));
            assert(!render3d::load_asset(r, "malformed", origin, scale));
            if asset.animations.len > 0 { assert(render3d::animate_asset(r, asset, 0, seconds, false)); }
            assert(render3d::live_handles(r) == handles + 3 && r.asset_draws.len > 0);
        }
        let debug = if frames == 2 { render3d::DEBUG_PBR } else { render3d::DEBUG_ALBEDO };
        render3d::render(r, [], [], [], [], [], [], [], ground, pool, eye, center, 0.5,
                         debug, 0.0, 1.0 / 60.0, 0, 0.0, [], false);
        if frames == 0 { before = gfx::read_pixels(gfx::screen()); }
        if frames == 1 {
            let after = gfx::read_pixels(gfx::screen());
            assert(after.len == before.len && after.len == 640 * 360 * 4);
            var changed: i64 = 0;
            var red: i64 = 0;
            var blue: i64 = 0;
            for i in after.len / 4 {
                let p = i * 4;
                if abs(after[p] as i64 - before[p]) + abs(after[p+2] as i64 - before[p+2]) < 20 { continue; }
                changed += 1;
                if after[p] > after[p+2] as i64 + 80 { red += 1; }
                if after[p+2] > after[p] as i64 + 80 { blue += 1; }
            }
            print("glTF draw ranges=", r.asset_draws.len, " changed pixels=", changed, " red=", red, " blue=", blue);
            assert(changed > 100);
            if sample { assert(r.asset_draws.len == 2 && red > 500 && blue > 500); }
        }
        frames += 1;
        if frames == 3 {
            if argv.len > 2 { assert(gfx::screenshot(argv[2])); }
            break;
        }
    }
    assert(frames == 3);
    if sample {
        pose_test(r, ground, pool);
        arm_test(r, ground, pool);
    }
    render3d::shutdown(r);
    assert(render3d::live_handles(r) == 0);
    print("ok glTF GPU upload, material draw ranges, failed reload and cleanup");
}
