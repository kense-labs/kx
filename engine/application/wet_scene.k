// Static scene resources are rebuilt for each shot. The point light shadow
// atlas is shared across frames and views. Each draw uses the current camera.
namespace wet_scene;

import std;
import vec;
import gfx;
import engine.application.shaders_wet;

struct WetShot {
    width: i32,
    height: i32,
    wetness: f32 = 1.0,
    exposure: f32 = 1.0,
    focal: f32 = 1.8,
    show: bool = false,
    record: bool = false,
    diagnostics: bool = false,
}

struct WetUniforms {
    eye: float4,
    last: float4,
    lens: float4,
    weather: float4,
}

fn wet_shadows(dst: gfx::Texture, size: i32, vertex: gfx::Buffer, count: i64,
               lights: gfx::Buffer, rows: i64) -> bool {
    let pipe = gfx::pipeline(embed_shader("vert",shaders_wet::SHADOW_VS),
                              embed_shader("frag",shaders_wet::SHADOW_FS),
                              gfx::PipelineDesc { depth_test: true, depth_write: true, .. });
    if pipe.id == 0 { return false; }
    defer gfx::release(pipe);
    let depth = gfx::texture2d(size*6,size*rows,gfx::DEPTH32F,gfx::DEPTH_TARGET);
    if depth.id == 0 { return false; }
    defer gfx::release(depth);
    if !gfx::begin_pass(dst,depth,float4 { 128.0,0.0,0.0,1.0 }) { return false; }
    gfx::bind(pipe);
    gfx::bind_storage_buffer(gfx::VERTEX,0,vertex);
    gfx::bind_storage_buffer(gfx::VERTEX,1,lights);
    for row in rows {
        for face in 6 {
            gfx::viewport(size*face,size*row,size,size);
            gfx::scissor(size*face,size*row,size,size);
            gfx::uniforms(gfx::VERTEX,0,float4 { face,row,rows-1,0.0 });
            gfx::draw(count);
        }
    }
    gfx::end_pass();
    gfx::flush();
    true
}

fn visible_surfaces(prepass: gfx::Pipeline, target: gfx::Texture, depth: gfx::Texture, sky: float4,
                    vertex: gfx::Buffer, count: i64, uniforms: WetUniforms) -> bool {
    if !gfx::begin_pass(gfx::PassDesc { depth: depth, .. }) { return false; }
    gfx::bind(prepass);
    gfx::bind_vertex_buffer(vertex);
    gfx::uniforms(gfx::VERTEX,0,uniforms);
    gfx::draw(count);
    gfx::end_pass();
    var paint = gfx::PassDesc { depth: depth, clear_depth: false, color_value: sky, .. };
    paint.color[0] = target;
    gfx::begin_pass(paint)
}

fn wet_geometry(pipe: gfx::Pipeline, vertex: gfx::Buffer, count: i64, light: gfx::Buffer,
                detail: gfx::Texture, atlas: gfx::Texture, mirror: gfx::Texture,
                tile: gfx::Sampler, edge: gfx::Sampler, shadow: gfx::Texture,
                point: gfx::Sampler, uniforms: WetUniforms) {
    gfx::bind(pipe);
    gfx::bind_vertex_buffer(vertex);
    gfx::uniforms(gfx::VERTEX, 0, uniforms);
    gfx::uniforms(gfx::FRAGMENT, 0, uniforms);
    gfx::bind_texture(gfx::FRAGMENT, 0, detail, tile);
    gfx::bind_texture(gfx::FRAGMENT, 1, atlas, edge);
    gfx::bind_texture(gfx::FRAGMENT, 2, mirror, edge);
    gfx::bind_texture(gfx::FRAGMENT, 3, shadow, point);
    gfx::bind_storage_buffer(gfx::FRAGMENT, 0, light);
    gfx::draw(count);
    gfx::end_pass();
}

// Tightly packed triangles (xyz, normal, linear RGB, material ID, UV).
// The last six vertices are the horizontal receiver, omitted from the mirror.
// A light is two float4s (position/radius, linear intensity/softening).
fn render_wet(cfg: WetShot, views: const float4[:], triangles: const u8[:],
              lights: const u8[:], glyphs: const u8[:], prefix: const u8[:],
              timings: i64[>..]&, diagnostic: u8[>..]&, hdr_pixels: u8[>..]&) -> bool {
    timings.clear();
    diagnostic.clear();
    hdr_pixels.clear();
    let w = cfg.width;
    let h = cfg.height;
    if w < 128 || h < 128 || w > 8192 || h > 8192 || views.len == 0 ||
       triangles.len % 144 != 0 || triangles.len < 9 * 48 || triangles.len > 256*1024*1024 ||
       lights.len % 32 != 0 || lights.len < 32 || lights.len > 32*31 ||
       glyphs.len != 1024*1024 || cfg.wetness < 0 || cfg.wetness > 1 || cfg.focal <= 0 ||
       cfg.exposure <= 0 || (cfg.show && (cfg.record || cfg.diagnostics)) { return false; }
    let opened = if cfg.show { gfx::open("KX | Wet surfaces", w, h) } else { gfx::open_headless(w,h) };
    if !opened { print("KX open failed ", gfx::error()); return false; }
    defer gfx::close();
    print("kx_wet_begin driver=",gfx::driver()," width=",w," height=",h,
          " triangles=",triangles.len/144," lights=",lights.len/32);
    let initial_errors = gfx::misuse_count();
    let vb = gfx::buffer(gfx::BUFFER_STORAGE | gfx::BUFFER_VERTEX,triangles);
    if vb.id == 0 { return false; }
    defer gfx::release(vb);
    let lb = gfx::buffer(gfx::BUFFER_STORAGE, lights);
    if lb.id == 0 { return false; }
    defer gfx::release(lb);
    let detail = gfx::texture2d(256,256);
    if detail.id == 0 { return false; }
    defer gfx::release(detail);
    var random = rng { 0x57455431 };
    var noise: u8[>..] = [];
    for i in 256*256*4 { noise.push((rand_f32(random)*255.0) as u8); }
    if !gfx::update_texture(detail,noise[..]) { return false; }
    let atlas = gfx::texture(gfx::TextureDesc { format: gfx::R8, usage: gfx::SAMPLED | gfx::COLOR_TARGET,
                                               width: 1024, height: 1024, mips: 0, .. });
    if atlas.id == 0 { return false; }
    defer gfx::release(atlas);
    if !gfx::update_texture(atlas,glyphs) { return false; }
    gfx::generate_mips(atlas);
    let tile = gfx::sampler(gfx::LINEAR,gfx::REPEAT);
    if tile.id == 0 { return false; }
    defer gfx::release(tile);
    let edge = gfx::sampler(gfx::LINEAR,gfx::CLAMP);
    if edge.id == 0 { return false; }
    defer gfx::release(edge);
    let usage = gfx::COLOR_TARGET | gfx::SAMPLED;
    let point = gfx::sampler(gfx::NEAREST,gfx::CLAMP);
    if point.id == 0 { return false; }
    defer gfx::release(point);
    let rows = lights.len/32+1;
    let res: i32 = if rows <= 21 { 384 } else { 256 };
    let shadow = gfx::texture2d(res*6,res*rows,gfx::R32F,usage);
    if shadow.id == 0 { return false; }
    defer gfx::release(shadow);
    if !wet_shadows(shadow,res,vb,triangles.len/48-6,lb,rows) { return false; }
    let mirror = gfx::texture(gfx::TextureDesc { format: gfx::RGBA16F, usage: usage,
                                                width: w/2, height: h/2, mips: 0, .. });
    if mirror.id == 0 { return false; }
    defer gfx::release(mirror);
    let mirror_z = gfx::texture2d(w/2,h/2,gfx::DEPTH32F,gfx::DEPTH_TARGET);
    if mirror_z.id == 0 { return false; }
    defer gfx::release(mirror_z);
    let hdr = gfx::texture2d(w,h,gfx::RGBA16F,usage);
    if hdr.id == 0 { return false; }
    defer gfx::release(hdr);
    let depth = gfx::texture2d(w,h,gfx::DEPTH32F,gfx::DEPTH_TARGET);
    if depth.id == 0 { return false; }
    defer gfx::release(depth);
    let glow = gfx::texture(gfx::TextureDesc { format: gfx::RGBA16F, usage: usage,
                                              width: w/4, height: h/4, mips: 0, .. });
    if glow.id == 0 { return false; }
    defer gfx::release(glow);
    let prepass = gfx::pipeline(embed_shader("vert",shaders_wet::VIEW,shaders_wet::WORLD_VS),
                                 embed_shader("frag","void main() {}"),
                                 gfx::PipelineDesc { depth_test: true, depth_write: true, .. });
    if prepass.id == 0 { return false; }
    defer gfx::release(prepass);
    let world = gfx::pipeline(embed_shader("vert",shaders_wet::VIEW,shaders_wet::WORLD_VS),
                               embed_shader("frag",shaders_wet::VIEW,shaders_wet::WORLD_FS),
                               gfx::PipelineDesc { depth_test: true, depth_compare: gfx::COMPARE_EQUAL, .. });
    if world.id == 0 { return false; }
    defer gfx::release(world);
    let bloom = gfx::pipeline(embed_shader("vert",shaders_wet::FULL_VS),embed_shader("frag",shaders_wet::GLOW_FS));
    if bloom.id == 0 { return false; }
    defer gfx::release(bloom);
    let post = gfx::pipeline(embed_shader("vert",shaders_wet::FULL_VS),embed_shader("frag",shaders_wet::POST_FS));
    if post.id == 0 { return false; }
    defer gfx::release(post);
    let sky = float4 { 0.12,0.24,0.43,100.0 };
    let empty = gfx::Texture { 0 };
    var last = views[0];
    var playhead: f32 = 0.0;
    var clock = gfx::ticks_us();
    var paused = false;
    var rain = cfg.wetness;
    var i: i64 = 0;
    while i < views.len {
        if !gfx::frame() { return cfg.show && gfx::misuse_count() == initial_errors; }
        if cfg.show && gfx::key_pressed("Escape") { break; }
        let size = gfx::screen_size();
        if size.x != w || size.y != h { return false; }
        let start = gfx::ticks_us();
        var eye = views[i];
        if cfg.show {
            if gfx::key_pressed("Space") { paused = !paused; }
            if gfx::key_pressed("R") { rain = if rain > 0.0 { 0.0 } else { cfg.wetness }; }
            if !paused { playhead += min(start-clock,100000) * 0.000030; }
            clock = start;
            let next = min(i+1,views.len-1);
            let blend = clamp(playhead-i,0.0,1.0);
            eye = views[i]*(1.0-blend)+views[next]*blend;
        }
        let lens = float4 { (h as f32)/w,cfg.focal,0.0,-0.035 };
        let weather = float4 { rain,1.0,cfg.exposure,lights.len/32 };
        let u = WetUniforms { eye, last, lens, weather };
        var reflected = u;
        reflected.eye.y = -eye.y;
        reflected.weather.y = -1.0;
        if !visible_surfaces(prepass,mirror,mirror_z,sky,vb,triangles.len/48-6,reflected) { return false; }
        wet_geometry(world,vb,triangles.len/48-6,lb,detail,atlas,detail,tile,edge,shadow,point,reflected);
        gfx::generate_mips(mirror);
        if !visible_surfaces(prepass,hdr,depth,sky,vb,triangles.len/48,u) { return false; }
        wet_geometry(world,vb,triangles.len/48,lb,detail,atlas,mirror,tile,edge,shadow,point,u);
        if !gfx::begin_pass(glow,empty,sky) { return false; }
        gfx::bind(bloom);
        gfx::bind_texture(gfx::FRAGMENT,0,hdr,edge);
        gfx::draw(3);
        gfx::end_pass();
        gfx::generate_mips(glow);
        if !gfx::begin_pass(gfx::screen(),empty,sky) { return false; }
        gfx::bind(post);
        gfx::uniforms(gfx::FRAGMENT,0,u);
        gfx::bind_texture(gfx::FRAGMENT,0,hdr,edge);
        gfx::bind_texture(gfx::FRAGMENT,1,glow,edge);
        gfx::bind_texture(gfx::FRAGMENT,2,detail,tile);
        gfx::draw(3);
        gfx::end_pass();
        gfx::flush();
        if !cfg.show { timings.push(gfx::ticks_us()-start); }
        last = eye;
        if cfg.record && !gfx::screenshot(str(prefix,i,".png")) { return false; }
        if cfg.diagnostics && i+1 == views.len {
            let aux = gfx::pipeline(embed_shader("vert",shaders_wet::FULL_VS),
                                    embed_shader("frag",shaders_wet::VIEW,shaders_wet::AUX_FS));
            if aux.id == 0 { return false; }
            defer gfx::release(aux);
            let dst = gfx::texture2d(w,h,gfx::RGBA16F,usage);
            if dst.id == 0 { return false; }
            defer gfx::release(dst);
            if !gfx::begin_pass(dst,empty,sky) { return false; }
            gfx::bind(aux);
            gfx::uniforms(gfx::FRAGMENT,0,u);
            gfx::bind_texture(gfx::FRAGMENT,0,hdr,edge);
            gfx::draw(3);
            gfx::end_pass();
            if !gfx::read_texture(dst,diagnostic) || !gfx::read_texture(hdr,hdr_pixels) { return false; }
        }
        i = if cfg.show { playhead as i64 } else { i+1 };
    }
    return gfx::misuse_count() == initial_errors;
}
