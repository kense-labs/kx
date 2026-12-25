// Check the shared cylinder/sphere mesh and its actual instanced GPU draws.
import std;
import vec;
import math;
import gfx;
import engine.application.render3d;
import engine.domain.materials;
import engine.domain.particles;
import engine.domain.terrain;

fn mesh() {
    var verts: render3d::Vertex[>..] = [];
    var indices: u16[>..] = [];
    render3d::build_cylinder(verts,indices);
    let base = verts.len;
    let start = indices.len;
    assert(start == 32 * 12);
    render3d::build_sphere(verts,indices);
    assert(verts.len - base == 482 && indices.len - start == 960 * 3);
    for v in verts[base..] {
        assert(abs(length(v.pos) - 1) < 0.00001 && length(v.normal - v.pos) < 0.00001);
    }
    for i in indices[start..] { assert(i >= base && i < verts.len); }
    for i in 960 {
        let at = start + i * 3;
        let a = verts[indices[at]].pos;
        let b = verts[indices[at+1]].pos;
        let c = verts[indices[at+2]].pos;
        assert(dot(cross(b-a,c-a),a) > 0); // Outward, including both pole fans.
    }
}

fn object(p: float3, rgb: u8[3]) -> render3d::BoxInstance {
    return render3d::BoxInstance {
        position: p, half: float3 { 0.8,0.8,0.8 }, rotation: float4 { 0,0,0,1 },
        color: [rgb[0],rgb[1],rgb[2],render3d::MAT_TAG_PBR], material: float4 { 0.4,0.2,0,0 },
    };
}

fn draw(r: render3d::Renderer3D&, tf: terrain::Field&, spheres: const render3d::BoxInstance[:]) -> u8[>..] {
    assert(gfx::frame());
    let pool = particles::Pool { .. };
    let cylinders = [object(float3 { -1.25,2,0 },[15,20,250])];
    render3d::render(r, [], cylinders, [], [], [], [], [], tf, pool,
                     float3 { 0,2,6 }, float3 { 0,2,0 }, 0.76, render3d::DEBUG_ALBEDO, 1.0, 0.0,
                     0, 0.0, [], false, 2, float3 { 0,1,0 }, 0.96, spheres);
    return gfx::read_pixels(gfx::screen());
}

fn main() {
    mesh();
    assert(gfx::open_headless(320,180,0));
    defer gfx::close();
    var r = render3d::Renderer3D { .. };
    render3d::init(r);
    assert(r.ready && r.cyl_indices == 384 && r.sphere_indices == 2880);
    let handles = render3d::live_handles(r);
    var tf = terrain::Field { .. };
    terrain::init(tf);
    for i in tf.heights.len { tf.heights[i] = -5; }
    var lib = materials::Library { .. };
    materials::init_defaults(lib);
    render3d::upload_materials(r,lib);
    let _ = draw(r,tf,[]);
    let baseline = r.last_draw_calls;
    assert(r.last_drawn == 1 && r.last_culled == 0);
    let red = object(float3 { 1.25,2,0 },[250,15,15]);
    let hidden = object(float3 { 0,2,12 },[20,250,20]);
    let pixels = draw(r,tf,[hidden,red]);
    assert(r.last_draw_calls == baseline + 1 && r.last_drawn == 2 && r.last_culled == 1);
    assert(r.cull_spheres.len == 1 && pixels.len == 320 * 180 * 4);
    var reds: i64 = 0;
    var blues: i64 = 0;
    for y in 65..115 {
        for x in 90..230 {
            let i = (y*320+x)*4;
            if x > 160 && pixels[i] > pixels[i+2] * 1.5 { reds += 1; }
            if x < 160 && pixels[i+2] > pixels[i] * 1.5 { blues += 1; }
        }
    }
    print("sphere pixels=",reds," cylinder pixels=",blues);
    assert(reds > 750 && blues > 750);
    var full: render3d::BoxInstance[>..] = [];
    for i in render3d::MAX_SPHERES { full.push(red); }
    let _ = draw(r,tf,full);
    assert(r.last_drawn == render3d::MAX_SPHERES + 1 && r.last_draw_calls == baseline + 1);
    let _ = draw(r,tf,[hidden]);
    assert(r.last_drawn == 1 && r.last_draw_calls == baseline && r.cull_spheres.len == 0);
    assert(render3d::live_handles(r) == handles);
    render3d::shutdown(r);
    assert(render3d::live_handles(r) == 0);
    print("ok sphere geometry, mixed GPU batches, culling and cleanup");
}
