// The first project-owned material. A fixed seed keeps calibration runs comparable.
import std;
import os;
import math;
import kx;

let W: i32 = 1024;
let H: i32 = 576;

fn wet_slate(albedo: u8[>..]&, orm: u8[>..]&, heights: f32[>..]&) {
    var seed = rng { 0x4B58534C415445 };
    for y in H {
        for x in W {
            let row = y / 144;
            let stagger = x + (row % 2) * 128;
            let u = stagger % 256;
            let v = y % 144;
            let edge = min(min(u, 255 - u), min(v, 143 - v));
            let id = (row * 8 + stagger / 256) as u32;
            let tile = kx::noise_2d(0.0, 0.0, 7919 + id);
            let grain = rand_f32(seed) - 0.5;
            let chip = kx::noise_2d(x * 0.16, y * 0.16, id + 43);
            let bevel = clamp((edge + chip * 4.0 + grain - 2.5) / 4.0, 0.0, 1.0);
            let bend = kx::noise_2d(x * 0.021, y * 0.028, id + 71);
            let strata = y + x * (0.12 + tile * 0.25) + bend * 18.0;
            let slab = kx::noise_2d(x * 0.012, strata * 0.048, id + 97);
            let flake = kx::noise_2d(x * 0.073, strata * 0.27, id + 131);
            let basin = kx::noise_2d(x * 0.006, y * 0.011, 251);
            let water = clamp((basin - slab * 0.12 - 0.39) * 6.0, 0.0, 1.0);
            let base = (111.0 + tile * 38.0 + slab * 41.0 + flake * 15.0 + grain * 14.0 -
                        water * 33.0) * (0.54 + bevel * 0.46);
            albedo.push((base + tile * 23.0) as u8);
            albedo.push((base + 7.0) as u8);
            albedo.push((base + 8.0 - tile * 13.0) as u8);
            albedo.push(255);
            orm.push((105.0 + bevel * 150.0) as u8);
            orm.push((210.0 - water * 190.0) as u8);
            orm.push(0);
            orm.push(255);
            let texture = 1.6 * slab + 0.64 * flake + 0.42 * chip + grain * 0.12;
            heights.push(bevel * 2.8 + texture * (1.0 - 0.65 * water));
        }
    }
}

fn main() {
    let argv = args();
    // Nsight may finish recording before the last GPU batches are exported.
    // Run extra frames only when tracing. They are outside the timed sample.
    let trace = argv.len == 6 && argv[4] == "profile" && argv[5] == "--trace";
    let show = argv.len == 5 && argv[4] == "show";
    if (argv.len != 5 && !trace) || (!show && argv[4] != "profile" && argv[4] != "check") {
        print("usage: flagship WIDTH HEIGHT FRAMES check|show|profile [--trace]");
        exit(2);
    }
    let width, w_ok = parse_int(argv[1]);
    let height, h_ok = parse_int(argv[2]);
    let frames, f_ok = parse_int(argv[3]);
    let drain: i64 = if trace { 8 } else { 0 };
    if !w_ok || !h_ok || !f_ok || width < 1 || height < 1 || width > 8192 ||
       height > 8192 || frames < 1 || frames > 1000000 - drain { exit(2); }

    let cfg = kx::Preview { width: width as i32, height: height as i32, frames: frames + drain,
                            hidden: !show, check: argv[4] == "check" };
    let start = clock_ns();
    var albedo: u8[>..] = [];
    var orm: u8[>..] = [];
    var heights: f32[>..] = [];
    var baked: u8[>..] = [];
    wet_slate(albedo, orm, heights);
    let generated = clock_ns();
    if !kx::bake_relief(W, H, heights[..], albedo[..], orm[..], baked) { exit(1); }
    let lit = clock_ns();
    var samples: kx::Frame[>..] = [];
    let result = kx::preview_material(cfg, W, H, baked[..], orm[..], samples);
    if !result.ok {
        print("native material preview failed backend=", result.backend, " handles=", result.handles);
        exit(1);
    }
    print("KX material generation_ns=", generated - start, " bake_ns=", lit - generated);
    if show { return; }
    if trace { print("KX trace drain=", drain); }
    print("kx_m0_begin backend=", result.backend, " width=", width, " height=", height, " mode=", argv[4]);
    for i in frames {
        let f = samples[i];
        print("kx_m0_frame index=", i, " serial=", f.serial, " width=", f.width, " height=", f.height,
              " elapsed_ns=", f.elapsed_us * 1000, " gpu_ns=-1 present_ns=-1");
    }
    print("kx_m0_end frames=", frames, " handles=", result.handles);
}
