// Verify that .kmat edits affect the actual pixels. Keep the scene, coverage,
// light, time and camera fixed and turn off temporal jitter.
import std;
import vec;
import gfx;
import engine.domain.materials;
import engine.domain.particles;
import engine.domain.terrain;
import engine.application.render3d;

fn render_patch(r: render3d::Renderer3D&, lib: const materials::Library&, tf: terrain::Field&,
                vfx: const particles::Pool&) -> u8[>..] {
    assert(gfx::frame());
    render3d::upload_materials(r, lib);
    let boxes: render3d::BoxInstance[1] = [render3d::BoxInstance {
        position: float3 { 0.0, 2.0, 0.0 },
        half: float3 { 2.0, 2.0, 2.0 },
        rotation: float4 { 0.0, 0.0, 0.0, 1.0 },
        color: [172, 128, 104, render3d::MAT_TAG_CONCRETE],
        material: float4 { 0.86, 0.04, 0.0, 0.0 },
    }];
    render3d::render(r, boxes, [], [], [], [], [], [], tf, vfx,
                     float3 { 0.5, 4.5, -8.0 }, float3 { 0.0, 2.0, 0.0 }, 0.42,
                     render3d::DEBUG_PBR, 1.0, 0.0, render3d::WEATHER_GOLDEN, 0.0, [], false, 3);
    return gfx::read_pixels(gfx::screen());
}

fn different(a: const u8[:], b: const u8[:]) -> i64 {
    assert(a.len == 320 * 180 * 4 && a.len == b.len);
    var pixels: i64 = 0;
    for y in 65..115 {
        for x in 135..185 {
            let at = (y * 320 + x) * 4;
            for c in 3 {
                let delta = (a[at + c] as i64) - b[at + c];
                if delta > 2 || delta < -2 { pixels += 1; break; }
            }
        }
    }
    return pixels;
}

fn main() {
    assert(gfx::open_headless(320, 180, 0));
    defer gfx::close();
    var r = render3d::Renderer3D { .. };
    render3d::init(r);
    defer render3d::shutdown(r);
    var tf = terrain::Field { .. };
    terrain::init(tf);
    var vfx = particles::Pool { .. };
    var lib = materials::Library { .. };
    materials::init_defaults(lib);
    let _ = render_patch(r, lib, tf, vfx);
    let base = render_patch(r, lib, tf, vfx);
    assert(materials::parse_kmat("M 0 1 1 1 0.05 0.04 0.062 0", lib) == 1);
    let smooth = render_patch(r, lib, tf, vfx);
    assert(materials::parse_kmat("M 0 1 1 1 0.84 0.99 0.062 0", lib) == 1);
    let metal = render_patch(r, lib, tf, vfx);
    assert(materials::parse_kmat("M 0 1 1 1 0.84 0.04 0.062 0", lib) == 1);
    let restored = render_patch(r, lib, tf, vfx);
    let rough_pixels = different(base, smooth);
    let metal_pixels = different(base, metal);
    let drift = different(base, restored);
    print("material pixel changes: roughness=", rough_pixels, " metal=", metal_pixels, " restored=", drift);
    assert(rough_pixels > 250 && metal_pixels > 250 && drift < 25);
}
