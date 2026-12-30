// Compiled in an isolated SDK without any game directory.
import kx;

fn main() {
    var samples: kx::Frame[>..] = [];
    let colors: u8[16] = [255, 64, 32, 255, 32, 192, 255, 255,
                          32, 192, 255, 255, 255, 64, 32, 255];
    let orm: u8[16] = [255, 190, 0, 255, 255, 20, 0, 255,
                       255, 20, 0, 255, 255, 190, 0, 255];
    let cfg = kx::Preview { width: 640, height: 360, frames: 2, .. };
    let relief: f32[4] = [0.0, 0.4, 0.3, 0.1];
    var lit: u8[>..] = [];
    assert(!kx::bake_relief(2, 2, relief[..3], colors[..], orm[..], lit));
    assert(kx::bake_relief(2, 2, relief[..], colors[..], orm[..], lit));
    assert(lit.len == colors.len && lit[..] != colors[..] && lit[3] == 255);
    let invalid = kx::preview_material(cfg, 2, 2, colors[0..15], orm[..], samples);
    assert(!invalid.ok && samples.len == 0 && invalid.handles == 0);
    let result = kx::preview_material(cfg, 2, 2, lit[..], orm[..], samples);
    assert(result.ok && result.handles == 0 && samples.len == 2);
    assert(samples[1].serial > samples[0].serial);
    print("ok standalone KX native material backend=", result.backend);
}
