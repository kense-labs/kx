// Two distinct rigid models, two shadow cascades and a legacy animated asset.
import std;
import math;
import vec;
import gfx;
import engine.application.render3d;
import engine.domain.gltf;
import engine.domain.materials;
import engine.domain.particles;
import engine.domain.terrain;

let WIDTH: i64 = 480;
let HEIGHT: i64 = 270;
let IDENTITY = float4 { 0,0,0,1 };

fn put32(out: u8[>..]&, n: i64) {
    for i in 4 { out.push(((n >> (8*i)) & 255) as u8); }
}

// Wrap an embedded-buffer glTF in a GLB JSON chunk.
fn cube_container(out: u8[>..]&) {
    let data = embed_file("assets/two_materials.gltf");
    let padded = (data.len + 3) / 4 * 4;
    out.append("glTF"); put32(out,2); put32(out,20 + padded);
    put32(out,padded); out.append("JSON"); out.append(data);
    while out.len % 4 != 0 { out.push(' '); }
}

fn draw(r: render3d::Renderer3D&, tf: terrain::Field&, x: f32 = 0,
        mode: i32 = render3d::DEBUG_ALBEDO) -> u8[>..] {
    assert(gfx::frame());
    let pool = particles::Pool { .. };
    let floor = [render3d::BoxInstance {
        position: float3 { x,-0.1,0 }, half: float3 { 8,0.1,6 }, rotation: IDENTITY,
        color: [152,156,160,render3d::MAT_TAG_PBR], material: float4 { 0.62,0.1,0,0 },
    }];
    render3d::render(r, floor, [], [], [], [], [], [], tf, pool,
        float3 { x,3.8,6.5 }, float3 { x,1,0 }, 0.82, mode, 0, 0,
        0,0,[],false,2,float3 { 0,1,0 },0.96,[],true);
    assert(!r.models_dirty);
    let pixels = gfx::read_pixels(gfx::screen());
    assert(pixels.len == WIDTH * HEIGHT * 4);
    return pixels;
}

fn difference(a: const u8[:], b: const u8[:], side: i64) -> i64 {
    var changed: i64 = 0;
    for y in HEIGHT {
        for x in WIDTH / 2 {
            let at = (y*WIDTH + x + side*WIDTH/2)*4;
            for c in 3 {
                if abs(a[at+c] as i64 - b[at+c]) > 12 { changed += 1; break; }
            }
        }
    }
    return changed;
}

// Only count shadows on unchanged receiver pixels, never pixels on the mesh.
fn shadows(r: render3d::Renderer3D&, tf: terrain::Field&, x: f32, cube: const u8[:], arm: const u8[:]) {
    let floor = draw(r,tf,x);
    let lit = draw(r,tf,x,render3d::DEBUG_SHADOW);
    assert(render3d::load_model(r,0,cube,float3 { x-2,1.1,0 }));
    assert(render3d::load_model(r,7,arm,float3 { x+1.2,0.55,0 },2.0));
    let albedo = draw(r,tf,x);
    let shaded = draw(r,tf,x,render3d::DEBUG_SHADOW);
    var count: i64[2] = [0,0];
    for i in WIDTH * HEIGHT {
        let p = i*4;
        if abs(albedo[p] as i64 - floor[p]) < 3 && abs(albedo[p+1] as i64 - floor[p+1]) < 3
            && abs(albedo[p+2] as i64 - floor[p+2]) < 3 && lit[p] as i64 - shaded[p] > 14 {
            count[(i % WIDTH)/(WIDTH/2)] += 1;
        }
    }
    print("CSM floor pixels x=",x," left=",count[0]," right=",count[1]);
    assert(count[0] > 35 && count[1] > 35);
    render3d::unload_models(r);
}

fn main() {
    assert(gfx::open_headless(WIDTH,HEIGHT,0));
    defer gfx::close();
    var r = render3d::Renderer3D { .. };
    render3d::init(r);
    var lib = materials::Library { .. };
    materials::init_defaults(lib);
    render3d::upload_materials(r,lib);
    var tf = terrain::Field { .. };
    var cube: u8[>..] = [];
    cube_container(cube);
    let arm = embed_file("assets/inspection_arm.gltf");
    let left = float3 { -1.8,1.2,0 };
    let right = float3 { 1.2,0.4,0 };
    let base = render3d::live_handles(r);
    let empty = draw(r,tf);
    let calls = r.last_draw_calls;
    assert(!render3d::load_model(r,-1,cube,left));
    assert(!render3d::load_model(r,render3d::MAX_MODELS,cube,left));
    assert(!render3d::pose_model(r,0,left,IDENTITY));
    assert(render3d::load_model(r,0,cube,left));
    assert(render3d::load_model(r,7,arm,right,2.0));
    let both = draw(r,tf);
    assert(r.last_drawn == 7 && r.last_draw_calls == calls + 6);
    assert(difference(empty,both,0) > 750 && difference(empty,both,1) > 350);
    assert(r.models[0].count == 2 && r.models[7].count == 4);
    let stream = r.model_instances.id;
    let vb = r.models[0].vb.id;
    let ib = r.models[7].ib.id;
    let handles = render3d::live_handles(r);
    assert(handles == base + 5);
    assert(render3d::pose_model(r,0,float3 { -2.4,1.5,0 },float4 { 0,1,0,1 }));
    let moved = draw(r,tf);
    assert(difference(both,moved,0) > 300 && difference(both,moved,1) == 0);
    assert(render3d::pose_model(r,7,right,float4 { 0,2,0,0 }));
    let rotated = draw(r,tf);
    assert(difference(moved,rotated,1) > 150 && difference(moved,rotated,0) == 0);
    assert(!render3d::load_model(r,7,cube[..cube.len-1],left));
    assert(!render3d::load_model(r,0,arm,left,0));
    assert(!render3d::pose_model(r,0,left,float4 { 0,0,0,0 }));
    assert(!render3d::pose_model(r,1,left,IDENTITY));
    assert(render3d::live_handles(r) == handles && r.model_instances.id == stream);
    assert(r.models[0].vb.id == vb && r.models[7].ib.id == ib && draw(r,tf) == rotated);
    assert(render3d::pose_model(r,7,float3 { 0,2,20 },IDENTITY));
    let hidden = draw(r,tf);
    assert(r.last_culled == 4 && r.last_drawn == 3 && r.last_draw_calls == calls + 2);
    assert(difference(empty,hidden,1) == 0 && difference(rotated,hidden,0) == 0);
    assert(render3d::pose_model(r,0,left,IDENTITY) && render3d::pose_model(r,7,right,IDENTITY));
    assert(draw(r,tf) == both && r.model_instances.id == stream);
    // A differently sized replacement and subsequent removal must preserve slot 7.
    assert(render3d::load_model(r,0,arm,left));
    assert(r.model_draws.len == 8 && r.models[7].first == 0 && r.models[7].ib.id == ib);
    assert(difference(both,draw(r,tf),1) == 0);
    render3d::unload_model(r,7);
    render3d::unload_model(r,7);
    let one = draw(r,tf);
    assert(difference(empty,one,0) > 80 && difference(empty,one,1) == 0);
    assert(r.model_parts.len == 4 && r.models[0].first == 0 && render3d::live_handles(r) == base+3);
    render3d::unload_model(r,0);
    assert(draw(r,tf) == empty && render3d::live_handles(r) == base);
    shadows(r,tf,0,cube,arm);
    shadows(r,tf,20,cube,arm);
    // The independently animated legacy slot can coexist with a full rigid set.
    var animated = gltf::Asset { .. };
    assert(gltf::parse_asset(arm,animated) && render3d::upload_asset(r,animated,right,1.5));
    for i in render3d::MAX_MODELS {
        assert(render3d::load_model(r,i,cube,float3 { (i%4)-3.5,(i/4)*0.75+0.4,0 },0.5));
    }
    let full = draw(r,tf);
    assert(render3d::live_handles(r) == base+4+2*render3d::MAX_MODELS);
    assert(render3d::animate_asset(r,animated,0,1));
    let animated_frame = draw(r,tf);
    assert(difference(full,animated_frame,1) > 80 && difference(full,animated_frame,0) == 0);
    render3d::unload_asset(r);
    assert(r.model_draws.len == 2*render3d::MAX_MODELS);
    render3d::init(r);
    assert(render3d::live_handles(r) == base && r.model_parts.len == 0);
    assert(render3d::load_model(r,0,cube,left));
    render3d::shutdown(r);
    render3d::shutdown(r);
    assert(render3d::live_handles(r) == 0);
    print("ok independent GLB/glTF poses, failed replacement, slot removal, CSM, legacy animation and cleanup");
}
