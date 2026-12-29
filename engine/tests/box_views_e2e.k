// Compare an unculled reference against actual probe faces and screen frames.
import std;
import os;
import vec;
import math;
import gfx;
import engine.infrastructure.task_graph;
import engine.domain.geometry;
import engine.domain.hdr_exr;
import engine.domain.terrain;
import engine.domain.particles;
import engine.domain.materials;
import engine.application.render3d;
import engine.application.shaders_env;
import engine.application.shaders_post;
import engine.application.shaders_pbr;
import engine.application.shaders_texgen;

let CELL_TEST = """
    layout(local_size_x = 8, local_size_y = 8, local_size_z = 1) in;
    layout(r32f, set = 1, binding = 0) writeonly uniform image2D noise_dst;
    void main() {
        ivec2 p = ivec2(gl_GlobalInvocationID.xy);
        ivec2 cell = ivec2(p.x % 64 - 32, p.y - 32);
        float h = p.x < 64 ? atm_hash21(vec2(cell)) : lattice_value(cell, 2246822519u);
        if (p.x >= 128) h = material_cell2(vec2(cell));
        if (p.x >= 192) h = hash31(vec3(vec2(cell), float(cell.x - cell.y)));
        vec2 seed = vec2(cell) * vec2(3.7, 7.3) + vec2(5.5, -2.1);
        if (p.x >= 256) h = h12(seed);
        if (p.x >= 320) h = h22(seed).x;
        if (p.x >= 384) h = h22(seed).y;
        if (p.x >= 448) h = film_sample(cell, 0.0);
        if (p.x >= 512) h = film_sample(cell, 0.625);
        if (p.x >= 576) h = film_sample(cell, 1.625);
        if (p.x >= 640) h = film_sample(cell, -0.125);
        if (p.x >= 704) h = rain_sample(cell, 0);
        if (p.x >= 768) h = rain_sample(cell, 1);
        if (p.x >= 832) h = film_sample(cell, -1.0);
        if (p.x >= 896) h = film_sample(cell, -1.125);
        imageStore(noise_dst, p, vec4(h, 0.0, 0.0, 0.0));
    }
""";

fn check_cells() {
    let test = gfx::compute_pipeline(embed_shader("comp", shaders_env::LATTICE_LIB, shaders_env::ATMOSPHERE_LIB, shaders_pbr::MATERIAL_CELLS, shaders_texgen::BAKE_CELLS, shaders_post::CAMERA_NOISE, CELL_TEST));
    let noise = gfx::texture2d(960, 64, gfx::R32F, gfx::COMPUTE_WRITE | gfx::SAMPLED);
    assert(test.id != 0 && noise.id != 0);
    let dst: gfx::Texture[1] = [noise];
    let empty: gfx::Buffer[>..] = [];
    assert(gfx::frame());
    assert(gfx::begin_compute(empty, dst[..]));
    gfx::bind(test);
    gfx::dispatch(120, 8, 1);
    gfx::end_compute();
    var raw: u8[>..] = [];
    raw.resize(960 * 64 * 4, 0);
    assert(gfx::read_texture(noise, gfx::Region { .. }, raw[..]));
    var expected: f32[>..] = [];
    for y in 64 {
        for x in 960 {
            let cx = (x % 64 - 32) as i32;
            let cy = (y - 32) as i32;
            if x < 128 { expected.push(shaders_env::sky_cell(cx, cy, x >= 64)); }
            else if x >= 832 {
                let phase: u32 = if x >= 896 { 14680064 } else { 0 };
                expected.push(shaders_env::lattice_value(cx, cy, 1013904223 ^ phase));
            }
            else if x >= 704 {
                let delta: i32 = if x >= 768 { 37 } else { 0 };
                expected.push(shaders_env::lattice_value(cx + delta, cy + delta, 1664525));
            }
            else if x >= 448 {
                // 0.625 and 1.625 share phase 5/8, -0.125 wraps to 7/8.
                var phase: u32 = 0;
                if x >= 512 { phase = 10485760; }
                if x >= 640 { phase = 14680064; }
                expected.push(shaders_env::lattice_value(cx, cy, 1013904223 ^ phase));
            }
            else if x >= 256 {
                var salt: u32 = 374761393;
                if x >= 320 { salt = 668265263; }
                if x >= 384 { salt = 1274126177; }
                expected.push(shaders_env::lattice_value(cx * 37 + 55, cy * 73 - 21, salt));
            }
            else {
                var seed: u32 = 3266489917;
                if x >= 192 { seed = (shaders_pbr::material_slice(cx - cy) as u32) * 277803737; }
                expected.push(shaders_env::lattice_value(cx, cy, seed));
            }
        }
    }
    let ref = bytes_of(expected);
    assert(ref.len == raw.len);
    if raw[..] != ref {
        var mismatches: i64[15] = [0; 15];
        for i in expected.len {
            let b = i * 4;
            let tile = (i % 960) / 64;
            if raw[b..b+4] != ref[b..b+4] {
                if mismatches[tile] == 0 {
                    print("noise tile=", tile, " x=", i % 960, " y=", i / 960, " expected=", expected[i],
                          " got bytes=", raw[b], " ", raw[b+1], " ", raw[b+2], " ", raw[b+3]);
                }
                mismatches[tile] += 1;
            }
        }
        for i in 15 {
            if mismatches[i] > 0 { print("noise tile=", i, " mismatches=", mismatches[i]); }
        }
    }
    assert(raw[..] == bytes_of(expected));
    gfx::release(test);
    gfx::release(noise);
    print("ok sky cells=8192 material cells=8192 bake cells=12288 grain cells=24576 rain cells=8192");
}

// A depth attachment cannot be downloaded directly through gfx. Preserve
// the hardware depth sample, without interpolation or linearization.
let COPY_DEPTH = """
    layout(local_size_x = 8, local_size_y = 8, local_size_z = 1) in;
    layout(set = 0, binding = 0) uniform sampler2D depth_src;
    layout(r32f, set = 1, binding = 0) writeonly uniform image2D depth_dst;
    void main() {
        ivec2 p = ivec2(gl_GlobalInvocationID.xy);
        if (any(greaterThanEqual(p, textureSize(depth_src,0)))) return;
        imageStore(depth_dst, p, vec4(texelFetch(depth_src, p, 0).r, 0.0, 0.0, 0.0));
    }
""";

fn check_shadow_indices() {
    var r = render3d::Renderer3D { .. };
    var verts: render3d::Vertex[>..] = [];
    var ids: u16[>..] = [];
    render3d::build_cube(verts, ids);
    render3d::init_shadow_faces(r, verts[..], ids);
    var variants: i64 = 0;
    for mask in 64 {
        let subset = r.shadow_faces[mask];
        if mask == 63 || (mask & 3) == 0 || (mask & 12) == 0 || (mask & 48) == 0 {
            assert(subset.count == 0);
            continue;
        }
        var at = subset.first;
        assert(at >= 324 && at + subset.count <= ids.len);
        for side in 6 {
            if (mask & (1 << side)) == 0 { continue; }
            for i in 54 {
                assert(ids[at] == ids[side*54+i]);
                at += 1;
            }
        }
        assert(at == subset.first + subset.count);
        variants += 1;
    }
    assert(variants == 26);
    let a = float2 { 0,0 };
    let b = float2 { 10,0 };
    assert(render3d::shadow_backface(a,b,float2 { 0,-4 }));
    assert(!render3d::shadow_backface(a,b,float2 { 0,4 }));
    assert(!render3d::shadow_backface(a,b,float2 { 0,-0.05 }));
    let unit = render3d::BoxInstance { rotation: float4 { 0,0,0,1 }, half: float3 { 1,1,1 }, .. };
    var atypical = unit;
    atypical.position.z = 129;
    assert(!render3d::same_shadow_shape(atypical, unit));
    atypical = unit;
    atypical.color[3] = 144;
    assert(!render3d::same_shadow_shape(atypical, unit));
    atypical = unit;
    atypical.half.x = 0.99;
    assert(!render3d::same_shadow_shape(atypical, unit));
    atypical = unit;
    atypical.rotation.z = 0.001;
    assert(!render3d::same_shadow_shape(atypical, unit));
    var perspective = gfx::mat4_identity;
    perspective.c2.w = 1;
    assert(render3d::shadow_face_range(r,unit,perspective).count == 0);
    print("ok shadow facing variants=", variants, " static_index_bytes=", ids.len*2);
}

fn read_cascade(r: const render3d::Renderer3D&, level: i64, copy: gfx::ComputePipeline,
                target: gfx::Texture, raw: u8[>..]&) {
    let edge = render3d::SHADOW_SIZE;
    let dst: gfx::Texture[1] = [target];
    let empty: gfx::Buffer[>..] = [];
    let src = if level == 0 { r.csm_c0 } else { r.csm_c1 };
    assert(gfx::begin_compute(empty, dst[..]));
    gfx::bind(copy);
    gfx::bind_texture(gfx::COMPUTE, 0, src, r.nearest_clamp);
    gfx::dispatch(edge/8, edge/8, 1);
    gfx::end_compute();
    raw.resize(edge*edge*4, 0);
    assert(gfx::read_texture(target, gfx::Region { .. }, raw[..]));
    // Also reject cleared or uniform maps, even if they happen to match.
    var textured = false;
    for i in 1..edge*edge {
        if raw[4*i..4*i+4] != raw[..4] { textured = true; break; }
    }
    assert(textured);
}

fn check_front_order() {
    assert(render3d::box_front_enabled(render3d::BOX_ORDER_AUTO, "metal"));
    assert(!render3d::box_front_enabled(render3d::BOX_ORDER_AUTO, "direct3d12"));
    assert(render3d::box_front_enabled(render3d::BOX_ORDER_FRONT, "direct3d12"));
    assert(!render3d::box_front_enabled(render3d::BOX_ORDER_FRONT, "vulkan"));
    assert(!render3d::box_front_enabled(render3d::BOX_ORDER_FRONT, "unknown"));
    assert(!render3d::box_front_enabled(-1, "metal"));
    assert(!render3d::box_front_enabled(render3d::BOX_ORDER_SOURCE, "metal"));
    let eye = float3 { 0,0,0 };
    var source: render3d::BoxInstance[>..] = [];
    for x in [-80.0, -9.0, -2.5, 2.5, 9.0, 65.0] {
        source.push(render3d::BoxInstance { position: float3 { x as f32, 0, 0 },
            half: float3 { 0.5, 0.5, 0.5 }, rotation: float4 { 0,0,0,1 }, .. });
    }
    var boxes: render3d::BoxInstance[>..] = [];
    boxes.append(source[..]);
    assert(render3d::order_front_boxes(boxes, eye) == 4 && boxes.len == 6);
    let expected: i64[6] = [2,3,1,4,0,5];
    for i in expected.len {
        let j = expected[i];
        assert(bytes_of(boxes[i..i+1]) == bytes_of(source[j..j+1]));
    }
    // A single unsafe record rejects the entire permutation, even at the tail.
    for which in 7 {
        boxes.clear();
        boxes.append(source[..]);
        if which == 0 { boxes[5].position.x = 9.0; }
        if which == 1 { boxes[5].position.z = 0.2; }
        if which == 2 { boxes[5].half.x = 3.0; }
        if which == 3 { boxes[5].rotation.y = 0.01; }
        if which == 4 { boxes[5].color[3] = 144; }
        if which == 5 { boxes[5].position.z = -2.0; }
        if which == 6 { boxes[5].position.x = 10.01; }
        var original: u8[>..] = [];
        original.append(bytes_of(boxes));
        assert(render3d::order_front_boxes(boxes, eye) == 0);
        assert(bytes_of(boxes) == original[..]);
    }
}

fn read_front_view(r: const render3d::Renderer3D&, copy: gfx::ComputePipeline, depth: gfx::Texture,
                   result: u8[>..]&) {
    result.clear();
    let dst: gfx::Texture[1] = [depth];
    let empty: gfx::Buffer[>..] = [];
    assert(gfx::begin_compute(empty, dst[..]));
    gfx::bind(copy);
    gfx::bind_texture(gfx::COMPUTE, 0, r.hdr_depth, r.nearest_clamp);
    gfx::dispatch(40,23,1);
    gfx::end_compute();
    var raw: u8[>..] = [];
    raw.resize(320*180*4, 0);
    assert(gfx::read_texture(depth, gfx::Region { .. }, raw[..]));
    result.append(raw);
    raw.resize(320*180*8, 0);
    let planes: gfx::Texture[4] = [r.gbuf_alb_metal, r.gbuf_norm_rough, r.gbuf_vel_extra, r.hdr_direct];
    for t in planes {
        assert(gfx::read_texture(t, gfx::Region { .. }, raw[..]));
        result.append(raw);
    }
}

fn check_shadow_depth() {
    var r = render3d::Renderer3D { .. };
    render3d::init(r);
    assert(r.ready && !r.rhi_native_frame_path);
    let supported = gfx::driver() == "metal" || gfx::driver() == "direct3d12";
    let edge = render3d::SHADOW_SIZE;
    let copy = gfx::compute_pipeline(embed_shader("comp", COPY_DEPTH));
    let target = gfx::texture2d(edge, edge, gfx::R32F, gfx::COMPUTE_WRITE | gfx::SAMPLED);
    let depth = gfx::texture2d(320, 180, gfx::R32F, gfx::COMPUTE_WRITE | gfx::SAMPLED);
    assert(copy.id != 0 && target.id != 0 && depth.id != 0);
    var tf = terrain::Field { .. };
    terrain::init(tf);
    var pool = particles::Pool { .. };
    var cfg = render3d::RenderSettings { taa_enabled: false, draw_terrain: false,
                                        draw_mountains: false, use_scene_probe: false, .. };
    var boxes: render3d::BoxInstance[>..] = [];
    var near: u8[>..] = [];
    var mid: u8[>..] = [];
    var actual: u8[>..] = [];
    var reordered: u8[>..] = [];
    var original: u8[>..] = [];
    for scenario in 5 {
        boxes.clear();
        let n: i64 = if scenario == 0 { 100000 } else { 8193 };
        let width: i64 = if scenario == 0 { 400 } else { 128 };
        cfg.sun_azimuth = if scenario == 0 { -1.58 } else { 0.32 + scenario * 0.85 };
        for i in n {
            var box = render3d::BoxInstance {
                position: float3 { (i%width-width/2)*0.42, 1, (i/width-n/width/2)*0.42 },
                half: float3 { 0.18,0.18,0.18 }, rotation: float4 { 0,0,0,1 },
                color: [210,180,140,255], ..
            };
            if scenario == 1 || scenario == 2 {
                box.half = float3 { 0.13, 0.41, if scenario == 1 { 0.24 } else { -0.24 } };
                box.rotation = float4 { 0,0.6,0,0.8 };
                if i % 80 == 40 { box.half.x = 0.21; }
            }
            if scenario == 3 { box.color[3] = 144; }
            if scenario == 4 && i % 16 == 5 { box.rotation.x = 0.3; }
            boxes.push(box);
        }
        // Populate the cache, capture the packed draw, compare against the
        // same culling with full indices, then against a full caster redraw.
        for frame in 4 {
            cfg.disable_box_groups = frame == 3;
            cfg.full_shadow_indices = frame == 2;
            cfg.box_order = if frame == 0 { render3d::BOX_ORDER_AUTO }
                            else if frame == 1 { render3d::BOX_ORDER_FRONT }
                            else { render3d::BOX_ORDER_SOURCE };
            assert(gfx::frame());
            render3d::render_frame(r, boxes[..], [], [], [], [], [], [], [], [], tf, pool,
                float3 { 0,3,8 }, float3 { 0,1,0 }, 0.5, 0.016, [], cfg);
            assert(r.frame_pipeline.frames_submitted == scenario*4 + frame + 1 + (if scenario > 0 { 12 } else { 0 }));
            let ordered = (frame == 0 && gfx::driver() == "metal") || (frame == 1 && supported);
            assert((r.last_box_front_count > 0) == (scenario == 0 && ordered));
            if scenario == 0 && frame == 1 {
                read_front_view(r, copy, depth, reordered);
                print("box front count=", r.last_box_front_count, " visible=", r.last_drawn);
            }
            if scenario == 0 && frame >= 2 {
                read_front_view(r, copy, depth, original);
                assert(original.len == 320*180*36 && original[..] == reordered[..]);
            }
            if frame == 1 {
                assert(r.last_shadow_packed == (scenario != 3));
                let used = supported && scenario <= 2;
                print("shadow case=", scenario, " reduced=", r.last_shadow_reduced,
                      " indices_saved=", r.last_shadow_indices_saved, " extra_draws=", r.last_shadow_extra_draws);
                assert((r.last_shadow_reduced > 0) == used && (r.last_shadow_indices_saved > 0) == used);
                if used {
                    assert(r.shadow_subsets[0].faces.count > 0 && r.shadow_subsets[1].faces.count > 0);
                    assert(r.last_shadow_extra_draws <= 3);
                    for subset in r.shadow_subsets {
                        assert(subset.begin < subset.end);
                    }
                }
                read_cascade(r,0,copy,target,near);
                read_cascade(r,1,copy,target,mid);
            } else {
                assert(r.last_shadow_reduced == 0 && r.last_shadow_indices_saved == 0 && r.last_shadow_extra_draws == 0);
            }
            if frame >= 2 {
                assert(r.last_shadow_packed == (frame == 2 && scenario != 3));
                read_cascade(r,0,copy,target,actual);
                assert(near[..] == actual[..]);
                read_cascade(r,1,copy,target,actual);
                assert(mid[..] == actual[..]);
            }
        }
        if scenario == 0 {
            // Exercise off-axis views and the stable distant tail with
            // distinct colors. Prime motion history at each new camera.
            let cameras: float3[4] = [float3 { 6,3,6 }, float3 { 8,3,0 },
                float3 { -5,3,-6 }, float3 { 0,3,-8 }];
            for i in boxes.len { boxes[i].color[0] = (i % 251) as u8; }
            cfg.disable_box_groups = false;
            cfg.full_shadow_indices = false;
            for camera in cameras {
                for pass in 3 {
                    cfg.box_order = if pass == 1 { render3d::BOX_ORDER_FRONT } else { render3d::BOX_ORDER_SOURCE };
                    assert(gfx::frame());
                    render3d::render_frame(r, boxes[..], [], [], [], [], [], [], [], [], tf, pool,
                        camera, float3 { 0,1,0 }, 0.5, 0.016, [], cfg);
                    assert(r.last_drawn + r.last_culled == boxes.len);
                    assert((r.last_box_front_count > 0) == (supported && pass == 1));
                    if pass == 1 { read_front_view(r, copy, depth, reordered); }
                    if pass == 2 {
                        read_front_view(r, copy, depth, original);
                        assert(original.len == 320*180*36 && original[..] == reordered[..]);
                    }
                }
            }
            print("ok front order depth and G-buffer identical views=5 instances=", boxes.len);
        }
    }
    gfx::release(depth);
    gfx::release(target);
    gfx::release(copy);
    render3d::shutdown(r);
    assert(render3d::live_handles(r) == 0);
    print("ok shadow depth equal texels=", 20*edge*edge, " handles=0");
}

// Diffuse IBL stores irradiance divided by pi. Constant radiance must be
// preserved at every output direction and in each channel, including seams.
fn check_diffuse_energy(r: const render3d::Renderer3D&) {
    let source = gfx::texture(gfx::TextureDesc {
        kind: gfx::TEXTURE_CUBE, format: gfx::RGBA16F, usage: gfx::SAMPLED,
        width: 16, height: 16, mips: 3,
    });
    assert(source.id != 0 && gfx::frame());
    let color: u16[4] = [13312, 14336, 15360, 15360]; // 0.25, 0.50, 1, 1
    var pixels: u8[>..] = [];
    for i in 32*32 { pixels.append(bytes_of(color)); }
    for face in 6 {
        for mip in 3 {
            let size = 16 >> mip;
            assert(gfx::update_texture(source, gfx::Region { mip: mip as i32, layer: face as i32 },
                                        pixels[0..size*size*8]));
        }
    }
    var read: u8[>..] = [];
    read.resize(pixels.len, 0);
    for face in 6 {
        var pd = gfx::PassDesc { layer: face as i32, clear_color: face == 0, clear_depth: false };
        pd.color[0] = r.irrad_cube;
        assert(gfx::begin_pass(pd));
        gfx::bind(r.irrad_pipe);
        gfx::bind_texture(gfx::FRAGMENT, 0, source, r.linear_clamp);
        gfx::uniforms(gfx::FRAGMENT, 0, render3d::CubeBakeUBO {
            sun_dir: float4 { 0, 1, 0, face }, env_info: float4 { 0, 0, 0, 0 },
        });
        gfx::draw(3);
        gfx::end_pass();
        assert(gfx::read_texture(r.irrad_cube, gfx::Region { layer: face as i32 }, read[..]));
        if read[..] != pixels[..] {
            print("irradiance mismatch face=", face, " unit_f16=", read[4] as i64 + 256*(read[5] as i64));
        }
        assert(read[..] == pixels[..]);
    }
    gfx::release(source);
    print("ok diffuse IBL constant RGB texels=6144");
}

// Exercise receiver rejection with an in-range gap, a projected tap
// either side of a pixel boundary, near/far endpoints and both axes.
let CONTACT_TEST = """
    layout(local_size_x = 8, local_size_y = 8) in;
    layout(r32f, set = 1, binding = 0) writeonly uniform image2D mask;
    void main() {
        ivec2 p = ivec2(gl_GlobalInvocationID.xy);
        ivec2 receiver = ivec2(169, 95);
        vec2 pos = vec2(receiver) + vec2(0.5);
        if (p.x == 1) pos.y -= 0.49975;
        if (p.x == 2) pos.y -= 0.50025;
        if (p.x == 3) pos.y += 1.0;
        if (p.x == 4) pos.x -= 1.0;
        if (p.x == 5) pos.x += 1.0;
        if (p.x == 6) pos = vec2(-1.0);
        if (p.x == 7) pos = vec2(320.0, 180.0);
        ivec2 tap = contact_texel(pos / vec2(320.0, 180.0), ivec2(320, 180));
        float gaps[8] = float[8](-1.0, 0.0, 0.020, 0.021528, 0.14, 0.339, 0.34, 0.35);
        float hit = contact_blocker(receiver, tap, gaps[p.y]) ? 1.0 : 0.0;
        imageStore(mask, p, vec4(float(tap.x + tap.y * 320) + hit * 65536.0));
    }
""";

fn check_contact_shadow() {
    let pipe = gfx::compute_pipeline(embed_shader("comp", shaders_post::CONTACT_SHADOW_LIB, CONTACT_TEST));
    let tex = gfx::texture2d(8, 8, gfx::R32F, gfx::COMPUTE_WRITE | gfx::SAMPLED);
    assert(pipe.id != 0 && tex.id != 0);
    let targets: gfx::Texture[1] = [tex];
    let empty: gfx::Buffer[>..] = [];
    assert(gfx::frame() && gfx::begin_compute(empty, targets[..]));
    gfx::bind(pipe);
    gfx::dispatch(1, 1, 1);
    gfx::end_compute();
    var raw: u8[256] = [0; 256];
    assert(gfx::read_texture(tex, gfx::Region { .. }, raw[..]));
    let addresses: i64[8] = [30569, 30569, 30249, 30889, 30568, 30570, 0, 57599];
    var expected: f32[>..] = [];
    for y in 8 {
        for x in 8 {
            let hit = x >= 2 && y >= 3 && y <= 5;
            expected.push((addresses[x] + (if hit { 65536 } else { 0 })) as f32);
        }
    }
    assert(raw[..] == bytes_of(expected));
    gfx::release(pipe);
    gfx::release(tex);
    print("ok contact shadow taps=64");
}

// The three vertex normals are orthogonal. Screen barycentrics are
// (1-u-v, u, v). With q = 1/clip_w at the vertices, the unnormalized
// affine normal is ((1-u-v)*q.x, u*q.y, v*q.z). The position interpolant
// is (u,v,0) divided by the sum of these three components.
let GRADIENT_VS = """
    layout(set = 1, binding = 0) uniform Projection { vec4 clip; };
    layout(location = 0) out vec3 n;
    layout(location = 1) out vec3 p;
    layout(location = 2) out float clip_w;
    void main() {
        vec2 uv = vec2(gl_VertexIndex == 1 ? 1.0 : 0.0,
                       gl_VertexIndex == 2 ? 1.0 : 0.0);
        n = vec3(1.0 - uv.x - uv.y, uv);
        float w = dot(n, clip.xyz);
        p = vec3(uv * w, 0.0);
        clip_w = w;
        gl_Position = vec4(4.0 * uv.x - 1.0, 1.0 - 4.0 * uv.y, 0.5, 1.0) * w;
    }
""";
let GRADIENT_FS = """
    layout(location = 0) in vec3 n;
    layout(location = 1) in vec3 p;
    layout(location = 2) in float clip_w;
    layout(location = 0) out vec4 result;
    void main() {
        result = surface_gradients(n, p, clip_w);
    }
""";

fn check_surface_gradients() {
    let pipe = gfx::pipeline(embed_shader("vert", GRADIENT_VS),
        embed_shader("frag", shaders_pbr::SURFACE_GRADIENTS, GRADIENT_FS),
        gfx::PipelineDesc { cull: gfx::CULL_NONE, depth_test: false, depth_write: false });
    let target = gfx::texture2d(16, 16, gfx::RGBA32F, gfx::SAMPLED | gfx::COLOR_TARGET);
    assert(pipe.id != 0 && target.id != 0);
    let clips: float4[3] = [float4 { 1,1,1,0 }, float4 { 1,2,4,0 }, float4 { 8,4,2,0 }];
    let h: f32 = 1.0 / 32.0;
    var worst: f32 = 0;
    for clip in clips {
        assert(gfx::frame());
        var pass = gfx::PassDesc { clear_depth: false };
        pass.color[0] = target;
        assert(gfx::begin_pass(pass));
        gfx::bind(pipe);
        gfx::uniforms(gfx::VERTEX, 0, clip);
        gfx::draw(3);
        gfx::end_pass();
        var pixels: float4[>..] = [];
        assert(gfx::read_texture(target, pixels) && pixels.len == 256);
        let q = float3 { 1.0/clip.x, 1.0/clip.y, 1.0/clip.z };
        let du = float3 { -q.x, q.y, 0 };
        let dv = float3 { -q.x, 0, q.z };
        for i in 256 {
            let u: f32 = (i % 16 + 0.5) * h;
            let v: f32 = (i / 16 + 0.5) * h;
            let a = float3 { (1.0-u-v)*q.x, u*q.y, v*q.z };
            let a2 = dot(a,a);
            let r = a.x + a.y + a.z;
            let pixel = pixels[i];
            let actual: f32[4] = [pixel.x, pixel.y, pixel.z, pixel.w];
            for axis in 2 {
                let d = if axis == 0 { du } else { dv };
                let dr = d.x + d.y + d.z;
                // Squared derivative of a normalized vector and quotient rule.
                let ad = dot(a,d);
                let normal = h*h * (dot(d,d)*a2 - ad*ad) / (a2*a2);
                let px = (if axis == 0 { r } else { 0.0 }) - u*dr;
                let py = (if axis == 1 { r } else { 0.0 }) - v*dr;
                let position = h*h * (px*px + py*py) / (r*r*r*r);
                assert(normal > 0.0 && position > 0.0);
                let dn = abs(actual[axis] - normal) / normal;
                let dp = abs(actual[axis+2] - position) / position;
                if !(dn <= 0.0001 && dp <= 0.0001) {
                    print("gradient mismatch w0=", clip.x, " pixel=", i, " axis=", axis,
                          " normal=", actual[axis], "/", normal, " position=", actual[axis+2], "/", position);
                }
                assert(dn <= 0.0001 && dp <= 0.0001);
                worst = max(worst, max(dn, dp));
            }
        }
    }
    gfx::release(target);
    gfx::release(pipe);
    print("ok surface gradients samples=3072 max_relative=", worst);
}

// Integrate the half-plane x + k*y + d/4 > 0 over a unit pixel. At the
// center the covered area grows linearly. Near either corner the uncovered
// triangle has legs (h-|d|)/4 and (h-|d|)/(4*k). Reflect the area for d<0.
fn edge_coverage(d: i64, k: i64) -> f32 {
    let h = 2 * (k + 1);
    let q = abs(d);
    if q >= h { return if d < 0 { 0.0 } else { 1.0 }; }
    let span = k as f32;
    let corner = (h - q) as f32;
    let area: f32 = if q <= h - 4 { 0.5 + q / (4.0 * span) }
                    else { 1.0 - (corner * corner) / (32.0 * span) };
    return if d < 0 { 1.0 - area } else { area };
}

fn edge_code(coverage: f32) -> i64 {
    // Integrate linear radiance before applying the ACES curve and gamma.
    let dark: f32 = 0.029998779296875; // half-float 10158
    let v = dark + (0.5 - dark)*coverage;
    let tone = v*(2.51*v + 0.03) / (v*(2.43*v + 0.59) + 0.14);
    let gamma: f32 = 1.0/2.2;
    return (255.0 * pow(tone,gamma) + 0.5) as i64;
}

fn edge_distance(tile: i64, x: i64, y: i64) -> i64 {
    let k = 2 + (tile/4)%2;
    let u = if tile%2 == 0 { x-20 } else { y-20 };
    let v = if tile%2 == 0 { y-20 } else { x-20 };
    let sign = if (tile/2)%2 == 0 { 1 } else { -1 };
    return 4*(u + sign*k*v) + (if tile < 8 { 1 } else { -1 });
}

fn edge_index(tile: i64, x: i64, y: i64) -> i64 {
    return 4*((16 + (tile/8)*108 + y)*320 + (tile%8)*40 + x);
}

fn check_slanted_edges(screen: const u8[:]) {
    var total: i64 = 0;
    var unfiltered: i64 = 0;
    for orientation in 8 {
        var measured: i64 = 0;
        var baseline: i64 = 0;
        for phase in 2 {
            let tile = phase*8 + orientation;
            let k = 2 + orientation/4;
            // Four texels of separation protect the 32x32 core from the
            // neighboring patches. Compare only green to exclude dispersion.
            for y in 4..36 {
                for x in 4..36 {
                    let d = edge_distance(tile,x,y);
                    let target = edge_code(edge_coverage(d,k));
                    let center = edge_code(if d > 0 { 1.0 } else { 0.0 });
                    let actual = screen[edge_index(tile,x,y)+1] as i64;
                    measured += abs(actual-target);
                    baseline += abs(center-target);
                }
            }
        }
        assert(measured < baseline && baseline > 0);
        total += measured;
        unfiltered += baseline;
    }
    print("ok edge coverage pixels=16384 orientations=8 error=", total, " unfiltered=", unfiltered);
}

// Isolate the production edge filter with grayscale RGBA16F patches. Bright
// upper diagonals select the horizontal span, leaving both short taps at
// 0.03. Only the north texel varies within each pair. Its two half-float
// values straddle the contrast threshold or the wide-tap luma bound.
// The last patch must still resolve a full high-contrast edge to 0.10.
// Distinct RGB permutations cover every nonnegative binary16 input through
// one, including subnormals. Alternating distant values also exposes leakage
// from neighboring texels in the one-to-one diagnostic pass.
fn check_display_transfer(r: render3d::Renderer3D&) {
    let hdr = gfx::texture2d(320, 180, gfx::RGBA16F, gfx::SAMPLED);
    assert(hdr.id != 0);
    defer gfx::release(hdr);
    let id = render3d::create_subviewport(r, 320, 180, true);
    assert(id >= 0);
    defer render3d::release_subviewport(r, id);
    let fp = render3d::subviewport_texture(r, id);
    assert(gfx::texture_info(fp).format == gfx::RGBA16F);
    assert(render3d::post_unorm8_flag(fp) == 0.0 && render3d::post_unorm8_flag(gfx::screen()) == 1.0);
    var image: u16[>..] = [];
    var expected: f32[>..] = [];
    let power: f32 = 1.0 / 2.2;
    for i in 15361 {
        expected.push(pow(hdr_exr::half_to_f32(i as u16), power));
    }
    for i in 320 * 180 {
        image.push((i % 15361) as u16);
        image.push((15360 - i % 15361) as u16);
        image.push(((i * 8192) % 15361) as u16);
        image.push(15360);
    }
    for pass in 2 {
        assert(gfx::frame());
        if pass == 0 { assert(gfx::update_texture(hdr, bytes_of(image[..]))); }
        if pass == 0 {
            assert(gfx::begin_screen(float4 { 0, 0, 0, 1 }));
        } else {
            var target = gfx::PassDesc { .. };
            target.color[0] = fp;
            assert(gfx::begin_pass(target));
        }
        gfx::bind(r.tonemap_pipe);
        gfx::bind_texture(gfx::FRAGMENT, 0, hdr, r.linear_clamp);
        gfx::bind_texture(gfx::FRAGMENT, 1, r.hdr_direct, r.linear_clamp);
        gfx::bind_texture(gfx::FRAGMENT, 2, r.hdr_depth, r.nearest_clamp);
        gfx::bind_texture(gfx::FRAGMENT, 3, r.gbuf_vel_extra, r.nearest_clamp);
        gfx::uniforms(gfx::FRAGMENT, 0, render3d::PostUBO {
            params: float4 { 1, 0, 0, 1 },
            screen_info: float4 { 1.0/320.0, 1.0/180.0, 0, 0 },
            cam_up: float4 { 0, 1, 0, render3d::post_unorm8_flag(if pass == 0 { gfx::screen() } else { fp }) }, ..
        });
        gfx::draw(3);
        gfx::end_pass();
        var errors: i64 = 0;
        if pass == 0 {
            let pixels = gfx::read_pixels(gfx::screen());
            assert(pixels.len == image.len);
            for i in image.len {
                let code = (expected[image[i]] * 255.0 + 0.5) as u8;
                if pixels[i] != code {
                    if errors == 0 { print("transfer8 input=", image[i], " expected=", code, " got=", pixels[i]); }
                    errors += 1;
                }
            }
        } else {
            var pixels: u8[>..] = [];
            pixels.resize(image.len * 2, 0);
            assert(gfx::read_texture(fp, gfx::Region { .. }, pixels[..]));
            for i in image.len {
                // The exact gamma result must lie between the half codes
                // immediately below and above the actual stored value.
                let h = (pixels[i*2] as i64) + 256 * (pixels[i*2+1] as i64);
                let ref = expected[image[i]];
                if h > 15360 || (h > 0 && hdr_exr::half_to_f32((h-1) as u16) >= ref) ||
                   hdr_exr::half_to_f32((h+1) as u16) <= ref {
                    if errors == 0 { print("transfer16 input=", image[i], " expected=", ref, " got_half=", h); }
                    errors += 1;
                }
            }
        }
        print("display transfer pass=", pass, " half_inputs=15361 channels=", image.len, " errors=", errors);
        assert(errors == 0);
    }
}

fn check_edge_filter(r: const render3d::Renderer3D&) {
    let north: u16[5] = [11306, 11307, 12900, 12904, 12902];
    let outer: u16[5] = [11878, 11878, 14766, 14766, 13558];
    let hdr = gfx::texture2d(320, 180, gfx::RGBA16F, gfx::SAMPLED);
    assert(hdr.id != 0);
    var image: u16[>..] = [];
    image.resize(320 * 180 * 4, 10158);
    for i in 320 * 180 { image[4*i + 3] = 15360; }
    for i in 5 {
        let p = (90 * 320 + 148 + i*6) * 4;
        for channel in 3 {
            image[p - 320*4 + channel] = north[i];
            image[p - 321*4 + channel] = 12902;
            image[p - 319*4 + channel] = 12902;
            image[p - 8 + channel] = outer[i];
            image[p + 8 + channel] = outer[i];
        }
    }
    // One adjacent highlight defines a vertical or horizontal edge. The
    // diagonal texel changes by just 0.00125 in HDR. Neither sign of this
    // perturbation should rotate the sampling span into the highlight.
    let step: i64[4] = [-1, 1, -320, 320];
    let diagonal: u16[3] = [10158, 10076, 10240]; // 0.03, 0.02875, 0.03125
    let nearby: u16[3] = [10158, 9994, 10281]; // 0.03, 0.0275, 0.0325
    for i in 12 {
        let pos = 84 * 320 + 127 + i*6;
        // Exercise green because lens dispersion deliberately displaces
        // red and blue even with the optional cinematic settings disabled.
        image[(pos+step[i/3])*4 + 1] = 16384; // 2.0
        image[(pos-321)*4 + 1] = diagonal[i%3];
        // A single bright center has high contrast but no preferred
        // direction. Perturb one of its dark neighbors, in both directions.
        let peak = 96 * 320 + 127 + i*6;
        image[peak*4 + 1] = 13312; // 0.25
        image[(peak+step[i/3])*4 + 1] = nearby[i%3];
    }
    // Sixteen diagonal half-planes cover two slopes and both signs,
    // transposed across the axes and offset by +/- a quarter pixel.
    for tile in 16 {
        for y in 40 {
            for x in 40 {
                if edge_distance(tile,x,y) > 0 {
                    let p = edge_index(tile,x,y);
                    for channel in 3 { image[p+channel] = 14336; } // 0.5
                }
            }
        }
    }
    assert(gfx::frame());
    assert(gfx::update_texture(hdr, bytes_of(image[..])));
    assert(gfx::begin_screen(float4 { 0, 0, 0, 1 }));
    gfx::bind(r.tonemap_pipe);
    gfx::bind_texture(gfx::FRAGMENT, 0, hdr, r.linear_clamp);
    gfx::bind_texture(gfx::FRAGMENT, 1, r.hdr_direct, r.linear_clamp);
    gfx::bind_texture(gfx::FRAGMENT, 2, r.hdr_depth, r.nearest_clamp);
    gfx::bind_texture(gfx::FRAGMENT, 3, r.gbuf_vel_extra, r.nearest_clamp);
    gfx::uniforms(gfx::FRAGMENT, 0, render3d::PostUBO {
        params: float4 { 1, 0, 0, 0 },
        screen_info: float4 { 1.0/320.0, 1.0/180.0, 0, 0 },
        grade_cfg: float4 { render3d::TONE_ACES, 0, 0, 0 },
        cam_up: float4 { 0, 1, 0, render3d::post_unorm8_flag(gfx::screen()) }, ..
    });
    gfx::draw(3);
    gfx::end_pass();
    let screen = gfx::read_pixels(gfx::screen());
    assert(screen.len == 320 * 180 * 4);
    let first = (90*320 + 148)*4;
    print("edge filter ", screen[first], " ", screen[first+24], " ",
          screen[first+48], " ", screen[first+72], " ", screen[first+96]);
    for i in 5 {
        let p = first + i*24;
        assert(screen[p+3] == 255);
        for channel in 3 {
            let value = screen[p+channel] as i64;
            // ACES, gamma and sub-code dither of 0.03 and 0.10 respectively.
            if i < 4 { assert(value >= 42 && value <= 44); }
            else { assert(value >= 98 && value <= 101); }
        }
    }
    for i in 12 {
        let pos = (84*320 + 127 + i*6)*4;
        assert(screen[pos+3] == 255);
        for channel in 3 {
            let value = screen[pos+channel] as i64;
            // ACES + gamma maps the dark receiver to 42.84 before dither.
            assert(value >= 42 && value <= 44);
        }
    }
    for i in 12 {
        let peak = (96*320 + 127 + i*6)*4;
        let green = screen[peak+1] as i64;
        // The peak maps to 163.10 before dithering.
        if green < 162 || green > 164 { print("edge peak ", i, " value=", green); }
        assert(green >= 162 && green <= 164 && screen[peak+3] == 255);
    }
    print("ok edge isolation adjacent=12 centered=12");
    check_slanted_edges(screen[..]);
    gfx::release(hdr);
}

// Exercise the actual upload path after capturing the unmodified scene.
// Cover all 1,021 sums in each channel and reduce the whole image to 1x1.
fn check_material_mips(r: render3d::Renderer3D&) {
    var pixels: u8[>..] = [];
    var read: u8[>..] = [];
    var neighbor: u8[>..] = [];
    pixels.resize(1024 * 1024 * 4, 0);
    read.resize(pixels.len, 0);
    neighbor.resize(512 * 512 * 4, 0);
    let region = gfx::Region { mip: 1, layer: 10 };
    assert(gfx::read_texture(r.tex_array, region, neighbor[..]));
    for i in 512 * 512 {
        let base = ((i / 512) * 2048 + (i % 512) * 2) * 4;
        for c in 4 {
            let sum = (i + c * 257) % 1021;
            for tap in 4 {
                let offset = base + (tap / 2 * 1024 + tap % 2) * 4 + c;
                pixels[offset] = clamp(sum - 255 * tap, 0, 255) as u8;
            }
        }
    }
    let handles = render3d::live_handles(r);
    let vram = gfx::vram_bytes();
    assert(!render3d::upload_texture_layer(r, 24, pixels[..]));
    assert(!render3d::upload_texture_layer(r, 23, pixels[1..]));
    assert(render3d::upload_texture_layer(r, 23, pixels[..]));
    assert(render3d::live_handles(r) == handles);
    assert(gfx::vram_bytes() == vram);
    assert(gfx::read_texture(r.tex_array, region, read[0..neighbor.len]));
    assert(read[0..neighbor.len] == neighbor[..]);
    for mip in 0..11 {
        let edge = 1024 >> mip;
        let count = edge * edge * 4;
        if mip > 0 {
            let row = edge * 8;
            for y in edge {
                for x in edge {
                    let from = 2 * y * row + x * 8;
                    for c in 4 {
                        let p = from + c;
                        let sum: i64 = (pixels[p] as i64) + pixels[p+4] + pixels[p+row] + pixels[p+row+4];
                        pixels[(y * edge + x) * 4 + c] = shaders_texgen::mip_code(sum) as u8;
                    }
                }
            }
        }
        assert(gfx::read_texture(r.tex_array, gfx::Region { mip: mip as i32, layer: 23 }, read[0..count]));
        if read[0..count] != pixels[0..count] {
            for i in count {
                if read[i] != pixels[i] {
                    print("material mip=", mip, " byte=", i, " got=", read[i], " expected=", pixels[i]);
                    break;
                }
            }
        }
        assert(read[0..count] == pixels[0..count]);
    }
    print("ok material mip sums=1021 channels=4 levels=11 texels=1398101 neighbor=unchanged handles=", handles, " tracked_bytes=", vram);
}

// Optional independent readback of every baked RGBA8 subresource, in
// layer-major order. Keep the scene comparison and its byte layout unchanged.
fn capture_materials(r: const render3d::Renderer3D&, path: const u8[:]) {
    assert(render3d::TEX_ARRAY_LAYERS == 24 && render3d::TEX_ARRAY_SIZE == 1024);
    let driver = gfx::driver();
    assert(driver == "metal" || driver == "direct3d12" || driver == "vulkan");
    var blob: u8[>..] = [];
    blob.append("KXMATS1");
    blob.push(if driver == "metal" { 'M' } else if driver == "direct3d12" { 'D' } else { 'V' });
    // A complete power-of-two mip chain contains (4 * edge^2 - 1) / 3 texels.
    let stride = ((4 * 1024 * 1024 - 1) / 3) * 4;
    blob.resize(8 + 24 * stride, 0);
    var start = 8;
    for layer in 24 {
        for mip in 11 {
            let edge = 1024 >> mip;
            let end = start + edge * edge * 4;
            assert(gfx::read_texture(r.tex_array, gfx::Region { mip: mip as i32, layer: layer as i32 },
                                     blob[start..end]));
            start = end;
        }
        assert(start == 8 + (layer + 1) * stride);
    }
    assert(start == blob.len && write_file(path, blob[..]));
    print("ok ", driver, " material layers=24 levels=11 bytes=", blob.len);
}

// Exercise the other side of the constant-AO path with a real mesh.
// The visible face has a linear 1/3 to 2/3 vertex AO gradient.
fn check_vertex_ao(r: render3d::Renderer3D&, tf: terrain::Field&, pool: particles::Pool&) {
    var mesh = geometry::MeshData { .. };
    geometry::build_bevel_box(mesh, float3 { 1, 1, 1 }, 0.02, 1);
    geometry::compute_bounds(mesh);
    for i in mesh.verts.len {
        mesh.verts[i].color[3] = if mesh.verts[i].pos.x < 0 { 85 } else { 170 };
    }
    let id = render3d::register_mesh(r, mesh);
    assert(id >= 0);
    defer render3d::release_mesh(r, id);
    let one: render3d::MeshInstance[1] = [render3d::MeshInstance { mat_flags: float4 { 0, 0, 0, 0 }, .. }];
    let batch: render3d::MeshDrawBatch[1] = [render3d::MeshDrawBatch { mesh_id: id, count: 1, .. }];
    let cfg = render3d::RenderSettings { taa_enabled: false, quality_tier: 1, draw_terrain: false,
        draw_mountains: false, use_scene_probe: false, .. };
    assert(gfx::frame());
    render3d::render_frame(r, [], [], [], [], [], [], [], one[..], batch[..],
        tf, pool, float3 { 0, 0, 4 }, float3 { 0, 0, 0 }, 1.3, 0.016, [], cfg);
    assert(r.rt_int_w == 320 && r.rt_int_h == 180);
    var plane: u8[>..] = [];
    plane.resize(320 * 180 * 8, 0);
    assert(gfx::read_texture(r.gbuf_vel_extra, gfx::Region { .. }, plane[..]));
    var first: f32 = 0;
    var prev: f32 = 0;
    for i in 21 {
        let b = (90 * 320 + 150 + i) * 8;
        let ao = hdr_exr::half_to_f32(((plane[b+6] as i64) + 256 * (plane[b+7] as i64)) as u16);
        assert(ao > 1.0 / 3.0 && ao < 2.0 / 3.0);
        if i == 0 { first = ao; }
        else if first < 0.5 { assert(ao > prev); }
        else { assert(ao < prev); }
        prev = ao;
    }
    assert((first - 0.5) * (prev - 0.5) < 0);
    print("ok mesh AO gradient samples=21 first=", first, " last=", prev);
}

fn capture(reference: bool, result: u8[>..]&, material_path: const u8[:]) {
    var r = render3d::Renderer3D { .. };
    render3d::init(r);
    assert(r.ready && !r.rhi_native_frame_path);
    assert(r.pso_warm_ok && r.pso_artifact_validated && r.pso_warm_count == 29);
    let sky: gfx::Pipeline[1] = [r.sky_cube_pipe];
    var bad = gfx::PassDesc { depth: r.probe_depth };
    bad.color[0] = r.irrad_cube;
    assert(!render3d::warm_layout(r, "empty", bad, sky[0..0]));
    assert(!render3d::warm_layout(r, "size_mismatch", bad, sky[..]));
    bad.color[0] = r.env_cube;
    assert(render3d::warm_layout(r, "probe_retry", bad, sky[..]));
    assert(r.pso_warm_count == 29);
    let copy = gfx::compute_pipeline(embed_shader("comp", COPY_DEPTH));
    let depth = gfx::texture2d(320, 180, gfx::R32F, gfx::COMPUTE_WRITE | gfx::SAMPLED);
    assert(copy.id != 0 && depth.id != 0);
    let dst: gfx::Texture[1] = [depth];
    let empty: gfx::Buffer[>..] = [];
    var samples: u8[>..] = [];
    samples.resize(320 * 180 * 4, 0);
    var lib = materials::Library { .. };
    materials::init_defaults(lib);
    render3d::upload_materials(r, lib);
    var tf = terrain::Field { .. };
    terrain::init(tf);
    var pool = particles::Pool { .. };
    var boxes: render3d::BoxInstance[>..] = [];
    for i in 2049 {
        let x: f32 = (i % 64 - 32) * 1.25;
        let z: f32 = (i / 64 - 16) * 2.5;
        boxes.push(render3d::BoxInstance {
            position: float3 { x, 1, z }, half: float3 { 0.35, 0.55, 0.45 },
            rotation: float4 { 0, 0.6, 0, 0.8 }, color: [195, 40, 15, 0],
            material: float4 { 0, 0.6, 0, 0 },
        });
    }
    // Tail group and a caster whose center is outside the close cascade.
    boxes[2048].position = float3 { 0, 3, -6 };
    boxes[13].half.z = 38;
    var cfg = render3d::RenderSettings { taa_enabled: false, disable_box_groups: reference, .. };
    var face: u8[>..] = [];
    face.resize(256 * 256 * 8, 0);
    var plane: u8[>..] = [];
    plane.resize(320 * 180 * 8, 0);
    var neutral_frames: i64 = 0;
    assert(r.rhi_caps.has_indirect_draw);
    for frame in 12 {
        // Force a direct replay on one dirty frame and resume normally.
        r.rhi_caps.has_indirect_draw = frame != 7;
        if frame == 2 { boxes[2048].position.x += 1.0; }
        if frame == 3 { tf.heights[800] += 1.0; tf.dirty = true; }
        if frame == 4 { cfg.sun_azimuth += 0.1; }
        if frame == 5 { cfg.draw_terrain = false; }
        if frame == 7 {
            boxes[2048].color[3] = 144;
            render3d::invalidate_probe(r);
        }
        if frame == 9 { boxes[2048].color[3] = 0; }
        if frame == 10 { render3d::invalidate_probe(r); }
        let camera_x: f32 = if frame == 11 { -6.0 } else { 1.0 };
        assert(gfx::frame());
        render3d::render_frame(r, boxes[..], [], [], [], [], [], [], [], [],
            tf, pool, float3 { camera_x, 4, 11 }, float3 { 0, 1, 0 }, frame * 0.1, 0.016, [], cfg);
        // Caster motion, terrain edits, sun, terrain visibility and wind
        // update reflections. Camera movement alone cannot dirty the cube.
        assert(r.last_probe_refreshed == (frame != 1 && frame != 6 && frame != 11));
        assert(r.probe_scene.shared_far == (!reference && frame != 7 && frame != 8));
        if r.probe_scene.shared_far {
            assert(r.probe_boxes.len == 0 && r.far_boxes[..] == bytes_of(boxes));
        } else {
            assert(r.probe_boxes[..] == bytes_of(boxes));
        }
        if reference || frame == 7 || r.last_shadow_packed {
            assert(!r.box_indirect && r.last_box_multi_draws == 0 && r.last_box_multi_calls == 0);
        } else if frame == 0 || frame == 10 {
            assert(r.box_indirect && r.last_box_multi_calls > 0 && r.last_box_multi_calls <= 9);
            assert(r.last_box_multi_draws > r.last_box_multi_calls);
            assert(r.last_gpu_stats.indirect_draws == r.last_box_multi_draws);
            print("box view frame=", frame, " indirect draws=", r.last_box_multi_draws, " calls=", r.last_box_multi_calls);
        }
        assert(r.last_drawn > 0 && r.last_drawn + r.last_culled == boxes.len);
        assert(r.last_far_reused == (!reference && (frame == 1 || frame == 6 || frame >= 10)));
        assert(r.last_shadow_packed == (r.last_far_reused && frame != 10));
        assert((r.last_shadow_box_culled > 0) == !reference);
        assert(r.rt_int_w == 320 && r.rt_int_h == 180);
        assert(gfx::texture_info(gfx::screen()).format == gfx::RGBA8);
        assert(gfx::texture_info(r.env_cube).format == gfx::RGBA16F);
        assert(gfx::begin_compute(empty, dst[..]));
        gfx::bind(copy);
        gfx::bind_texture(gfx::COMPUTE, 0, r.hdr_depth, r.nearest_clamp);
        gfx::dispatch(40, 23, 1);
        gfx::end_compute();
        let px = gfx::read_pixels(gfx::screen());
        assert(px.len == 320 * 180 * 4);
        result.append(px);
        assert(gfx::read_texture(depth, gfx::Region { .. }, samples[..]));
        result.append(samples);
        // Record every frame. These attachments survive RDG aliasing.
        // render_frame flips the history index after writing the current targets.
        assert(r.has_history && r.taa_frame == frame + 1 && r.hist_flip == (frame % 2 == 0));
        let targets: gfx::Texture[7] = [
            r.gbuf_alb_metal, r.gbuf_norm_rough, r.gbuf_vel_extra, r.hdr_direct,
            if r.hist_flip { r.gi_hist_a } else { r.gi_hist_b },
            if r.hist_flip { r.ssr_hist_a } else { r.ssr_hist_b },
            if r.hist_flip { r.hdr_hist_a } else { r.hdr_hist_b },
        ];
        for t in targets {
            let info = gfx::texture_info(t);
            assert(info.format == gfx::RGBA16F && info.width == 320 && info.height == 180);
            assert(gfx::read_texture(t, gfx::Region { .. }, plane[..]));
            // Undamaged boxes without terrain have no material occlusion.
            // Both these surfaces and the clear value must be exactly FP16 1.
            if t.id == r.gbuf_vel_extra.id && !cfg.draw_terrain && boxes[2048].color[3] == 0 {
                for i in 320 * 180 {
                    assert(plane[i*8+6] == 0 && plane[i*8+7] == 60);
                }
                neutral_frames += 1;
            }
            result.append(plane);
        }
        if frame == 0 || frame == 7 || frame == 10 {
            assert((r.last_probe_box_culled > 0) == !reference);
            for index in 6 {
                assert(gfx::read_texture(r.env_cube, gfx::Region { layer: index as i32, .. }, face[..]));
                result.append(face);
            }
            // Retain both sides of the diffuse convolution, including the
            // actual source mip used by the shader.
            var input_mip: u8[>..] = [];
            var diffuse: u8[>..] = [];
            input_mip.resize(64 * 64 * 8, 0);
            diffuse.resize(32 * 32 * 8, 0);
            for index in 6 {
                assert(gfx::read_texture(r.env_cube, gfx::Region { mip: 2, layer: index as i32 }, input_mip[..]));
                result.append(input_mip);
                assert(gfx::read_texture(r.irrad_cube, gfx::Region { layer: index as i32 }, diffuse[..]));
                result.append(diffuse);
            }
        }
    }
    assert(neutral_frames == 5);
    print("ok neutral AO pixels=", neutral_frames * 320 * 180);
    if !reference { check_display_transfer(r); }
    check_edge_filter(r);
    check_diffuse_energy(r);
    if material_path.len > 0 { capture_materials(r, material_path); }
    if !reference {
        check_vertex_ao(r, tf, pool);
        check_material_mips(r);
    }
    gfx::release(copy);
    gfx::release(depth);
    render3d::shutdown(r);
    assert(!r.last_probe_refreshed && !r.probe_scene.shared_far && r.probe_boxes.len == 0);
    assert(!r.pso_warm_ok && r.pso_warm_count == 0 && r.pso_warm_us == 0);
    assert(render3d::live_handles(r) == 0);
}

fn check_cube() {
    var mesh = geometry::MeshData { .. };
    geometry::build_bevel_box(mesh, float3 { 1, 1, 1 }, 0.045, 1);
    var verts: render3d::Vertex[>..] = [];
    var ids: u16[>..] = [];
    render3d::build_cube(verts, ids);
    assert(ids.len == mesh.indices.len && ids.len == 324 && verts.len < mesh.verts.len);
    for i in ids.len {
        let v = mesh.verts[mesh.indices[i]];
        let raw: render3d::Vertex[1] = [render3d::Vertex { pos: v.pos, normal: v.normal }];
        let j = ids[i] as i64;
        assert(bytes_of(raw) == bytes_of(verts[j..j + 1]));
    }
    print("cube vertices ", mesh.verts.len, " -> ", verts.len, " indices=", ids.len);
}

fn check_view_capacity() {
    var r = render3d::Renderer3D { .. };
    var boxes: render3d::BoxInstance[>..] = [];
    let n = render3d::MAX_INSTANCES;
    boxes.resize(n, default<render3d::BoxInstance>());
    boxes[n - 1].position.z = 0.75;
    let _ = render3d::build_box_groups(r, boxes[..], 0);
    let a, b, c = render3d::pack_box_views(r, boxes[..], gfx::mat4_identity, gfx::mat4_identity);
    assert(a == n && b == 0 && c == n && r.cull_boxes.len == n);
    assert(bytes_of(r.cull_boxes) == bytes_of(boxes));

    // Alternate fully visible and invisible groups to maximize fragmentation.
    for i in n { boxes[i].position.x = if (i / 16) % 2 == 0 { 0.0 } else { 3.0 }; }
    let _ = render3d::build_box_groups(r, boxes[..], 0);
    for slot in 3 {
        let plan = render3d::box_view_runs(r, gfx::mat4_identity, n);
        assert(plan.first == slot * 3125 && plan.runs == 3125 && plan.culled == 50000);
        for j in plan.runs {
            let cmd = r.box_commands[plan.first + j];
            assert(cmd.first_instance == (32 * j) as u32 && cmd.num_instances == 16);
        }
    }
    assert(r.box_commands.len * 5 > render3d::INDIRECT_WORDS);
    r.rhi_caps.has_indirect_draw = true;
    assert(!render3d::upload_box_runs(r));
    // Deliberately shuffled groups: middle only, invisible, near only, shared tail.
    for i in 49 {
        boxes[i].position.x = if i < 16 { 1.5 } else if i < 32 { 3.0 } else if i < 48 { -0.5 } else { 0.5 };
    }
    var middle = gfx::mat4_identity;
    middle.c3.x = -1;
    let _ = render3d::build_box_groups(r, boxes[..49], 0);
    let x, y, z = render3d::pack_box_views(r, boxes[..49], gfx::mat4_identity, middle);
    assert(x == 17 && y == 16 && z == 17 && r.cull_boxes.len == 49);
    assert(bytes_of(r.cull_boxes[..17]) == bytes_of(boxes[32..49]));
    assert(bytes_of(r.cull_boxes[17..]) == bytes_of(boxes[..32]));
    let _ = render3d::build_box_groups(r, boxes[16..32], 0);
    let u, v, w = render3d::pack_box_views(r, boxes[16..32], gfx::mat4_identity, middle);
    assert(u == 0 && v == 0 && w == 0 && r.cull_boxes.len == 16);

    // Four classes interleaved inside a group, with a partial final group.
    // Verify the exact stable permutation and both overlapping draw intervals.
    let places: f32[4] = [1.5, 4.0, -0.5, 0.5];
    for i in 35 {
        boxes[i].position = float3 { places[i%4], 0, 0.5 };
        boxes[i].material.x = i as f32;
    }
    let _ = render3d::build_box_groups(r, boxes[..35], 0);
    let near, mid_start, mid = render3d::pack_box_views(r, boxes[..35], gfx::mat4_identity, middle);
    assert(near == 17 && mid_start == 9 && mid == 17 && r.cull_boxes.len == 35);
    let order: i64[4] = [2,3,0,1];
    var at: i64 = 0;
    for kind in order {
        for i in 35 {
            if i%4 == kind {
                assert(bytes_of(r.cull_boxes[at..at+1]) == bytes_of(boxes[i..i+1]));
                at += 1;
            }
        }
    }
    assert(at == 35);
    // Non-unit rotations and wind can reach into the view from outside.
    for i in 16 { boxes[i].position = float3 { 4, 0, 0.5 }; }
    boxes[0].position.x = 1.5;
    boxes[0].half = float3 { 0.1, 0.1, 0.1 };
    boxes[0].rotation = float4 { 0, 2, 0, 0 };
    boxes[1].position.x = 1.25;
    boxes[1].color[3] = 144;
    assert(render3d::build_box_groups(r, boxes[..16], 1));
    let sway, begin, other = render3d::pack_box_views(r, boxes[..16], gfx::mat4_identity, gfx::mat4_identity);
    assert(sway == 2 && begin == 0 && other == 2 && r.cull_boxes.len == 16);
    assert(bytes_of(r.cull_boxes) == bytes_of(boxes[..16]));
}

fn check_work(a: i64, b: i64, c: i64, d: i64, distinct: i64) {
    var r = render3d::Renderer3D { .. };
    let sum, ranges = render3d::work_range_checksum(r, a, b, c, d);
    assert(!r.last_work_reused);
    let repeat, same_ranges = render3d::work_range_checksum(r, a, b, c, d);
    assert(r.last_work_reused && repeat == sum && same_ranges == ranges);
    let expected = task_graph::hash_chunk_range(0, a) ^ task_graph::hash_chunk_range(0, b) ^
                   task_graph::hash_chunk_range(0, c) ^ task_graph::hash_chunk_range(0, d);
    assert(sum == expected && ranges == distinct);
    for i in 4 {
        var counts: i64[4] = [a, b, c, d];
        let old = counts[i];
        counts[i] = if old == 100000 { 99999 } else { old + 1 };
        let changed, _ = render3d::work_range_checksum(r, counts[0], counts[1], counts[2], counts[3]);
        assert(!r.last_work_reused);
        assert(changed == (expected ^ task_graph::hash_chunk_range(0, old) ^ task_graph::hash_chunk_range(0, counts[i])));
        let restored, _ = render3d::work_range_checksum(r, a, b, c, d);
        assert(!r.last_work_reused && restored == sum);
    }
}

fn main() {
    let argv = args();
    assert(argv.len == 1 || ((argv.len == 3 || argv.len == 5) && argv[1] == "--capture" && argv[2].len > 0));
    if argv.len == 5 {
        assert(argv[3] == "--materials" && argv[4].len > 0 && argv[2] != argv[4]);
    }
    check_work(0, 0, 0, 0, 1);
    check_work(100000, 100000, 100000, 100000, 1);
    check_work(101, 103, 101, 101, 2);
    check_work(101, 103, 107, 103, 3);
    check_work(11, 13, 17, 19, 4);
    for extent in 1..1026 {
        let half_size = max(1, extent / 2);
        for i in half_size {
            assert(shaders_post::half_source_pixel(i, extent) == ((2 * i + 1) * extent) / (2 * half_size));
        }
    }
    check_cube();
    check_shadow_indices();
    check_front_order();
    check_view_capacity();
    assert(gfx::open_headless(320, 180));
    defer gfx::close();
    check_cells();
    check_contact_shadow();
    check_surface_gradients();
    check_shadow_depth();
    var baseline: u8[>..] = [];
    var grouped: u8[>..] = [];
    capture(true, baseline, "");
    capture(false, grouped, if argv.len == 5 { argv[4] } else { "" });
    assert(baseline.len == grouped.len && baseline.len > 0);
    assert(baseline[..] == grouped[..]);
    assert(grouped.len == 12 * (1 + 7) * 320 * 180 * 8 + 18 * (256 * 256 + 64 * 64 + 32 * 32) * 8);
    if argv.len >= 3 {
        let driver = gfx::driver();
        assert(driver == "metal" || driver == "direct3d12" || driver == "vulkan");
        var blob: u8[>..] = [];
        blob.append("KXVIEW4");
        blob.push(if driver == "metal" { 'M' } else if driver == "direct3d12" { 'D' } else { 'V' });
        blob.append(grouped);
        assert(write_file(argv[2], blob[..]));
    }
    print("ok ", gfx::driver(), " grouped box views frames=12 probe_faces=18 bytes=", grouped.len, " handles=0");
}
