// KX public package entry. The caller supplies RGBA8 data, never native handles.
// The material viewer exercises the same indexed, depth and post passes as a
// native scene. It is a calibration surface, not the managed PBR renderer.
namespace kx;

import std;
import math;
import vec;
import gfx;
import engine.domain.geometry;
import engine.domain.pcg_graph;
import engine.domain.terrain;
import engine.application.render3d;
import engine.application.render_telemetry;
import engine.application.wet_scene;

let SDK_API_VERSION: i32 = 2;

struct SdkInfo {
    api_version:        i32 = SDK_API_VERSION,
    max_frame_contexts: i64 = 3,
    supports_kps3_pso:  bool = true,
    supports_usdc:      bool = true,
}

struct FrameBudget {
    target_fps: i32 = 120,
    budget_us:  i64 = 8333,
}

type TelemetrySnapshot = render_telemetry::FrameTelemetrySnapshot;

fn sdk_info() -> SdkInfo {
    SdkInfo { .. }
}

fn native_4k_120_budget() -> FrameBudget {
    FrameBudget { target_fps: 120, budget_us: 8333 }
}

struct Preview {
    width:  i32 = 1280,
    height: i32 = 720,
    frames: i64 = 1,
    hidden: bool = true,
    check:  bool = true,
}

struct Frame {
    serial:     i64,
    width:      i32,
    height:     i32,
    elapsed_us: i64,
}

struct Result {
    backend: i32 = 0,
    handles: i64 = 0,
    ok: bool = false,
}

fn noise_2d(x: f32, y: f32, seed: u32) -> f32 {
    pcg_graph::value_noise_2d(x, y, seed)
}

// CPU reference for a static, front-facing material preview. Elevation is in
// texel units. Bake one directional light and a dielectric highlight into a
// separate sRGB texture so the authored channels stay untouched.
fn bake_relief(w: i32, h: i32, elevation: const f32[:], albedo: const u8[:],
               orm: const u8[:], lit: u8[>..]&) -> bool {
    lit.clear();
    if w < 1 || h < 1 || w > 4096 || h > 4096 || elevation.len != (w as i64) * h ||
       albedo.len != elevation.len * 4 || orm.len != albedo.len { return false; }
    for y in h {
        for x in w {
            let i = y * w + x;
            let dx = (elevation[max(0, x - 1) + y * w] - elevation[min(w - 1, x + 1) + y * w]) * 0.5;
            let dy = (elevation[x + max(0, y - 1) * w] - elevation[x + min(h - 1, y + 1) * w]) * 0.5;
            let inv = 1.0 / sqrt(1.0 + dx * dx + dy * dy);
            let diffuse = max(0.0, (-0.48 * dx - 0.64 * dy + 0.60) * inv);
            let half_dot: f32 = clamp((-0.48 * dx - 0.64 * dy + 1.60) * inv / sqrt(3.2 as f32), 0.0, 1.0);
            let roughness: f32 = orm[i * 4 + 1] / 255.0;
            let power: f32 = 18.0 + 96.0 * (1.0 - roughness);
            let highlight = pow(half_dot, power) * (1.0 - roughness) * 0.65;
            for c in 3 {
                let base: f32 = albedo[i * 4 + c] / 255.0;
                let normalized: f32 = (base + 0.055) / 1.055;
                let linear: f32 = if base <= 0.04045 { base / 12.92 } else { pow(normalized, 2.4 as f32) };
                let light: f32 = linear * (0.32 + 1.1 * diffuse) + highlight;
                let value = if light <= 0.0031308 { 12.92 * light } else { 1.055 * pow(light, 0.41666667 as f32) - 0.055 };
                lit.push((clamp(value, 0.0, 1.0) * 255.0 + 0.5) as u8);
            }
            lit.push(albedo[i * 4 + 3]);
        }
    }
    true
}

// Replace the initial 1x1 array in a fresh renderer only after upload succeeds.
// No frame has been submitted yet. shutdown() owns the replacement on success.
fn upload(r: render3d::Renderer3D&, data: const u8[:], w: i32, h: i32,
          srgb: bool) -> bool {
    let device = gfx::native_rhi_device(r.rhi_caps, r.rhi_backend_kind);
    let owner = r.native_scene_owner;
    let tex = gfx::native_texture_array_create_ex(device, w, h, 1, 1, srgb, owner);
    if tex == 0 { return false; }
    let old = if srgb { r.native_scene_texture } else { r.native_scene_linear_texture };
    if gfx::native_texture_array_upload(device, tex, 0, data, owner) != 1 ||
       gfx::native_resource_info(device, tex, gfx::NATIVE_RESOURCE_INFO_WIDTH) != w ||
       gfx::native_resource_info(device, tex, gfx::NATIVE_RESOURCE_INFO_HEIGHT) != h ||
       gfx::native_resource_info(device, tex, gfx::NATIVE_RESOURCE_INFO_SRGB) != (if srgb { 1 } else { 0 }) ||
       !gfx::native_resource_release(device, old, owner) {
        let _ = gfx::native_resource_release(device, tex, owner);
        return false;
    }
    if srgb {
        r.native_scene_texture = tex;
        r.native_scene_texture_width = w;
        r.native_scene_texture_height = h;
    } else {
        r.native_scene_linear_texture = tex;
        r.native_scene_linear_texture_width = w;
        r.native_scene_linear_texture_height = h;
    }
    true
}

fn calibration_mesh(r: render3d::Renderer3D&) -> i64 {
    var mesh = geometry::MeshData { .. };
    // Current native mesh stream uses 25 world units per clip-space unit.
    // Map the full texture onto the viewport.
    for i in 4 {
        let x: f32 = i % 2;
        let y: f32 = i / 2;
        mesh.verts.push(geometry::MeshVertex {
            pos: float3 { (x - 0.5) * 50.0, (0.5 - y) * 50.0, 12.5 },
            normal: float3 { 0.0, 0.0, 1.0 }, uv: float2 { x, y }, ..
        });
    }
    let indices: u32[6] = [0, 2, 1, 1, 2, 3];
    mesh.indices.append(indices[..]);
    geometry::compute_bounds(mesh);
    render3d::register_mesh(r, mesh)
}

fn capture(r: render3d::Renderer3D&, cfg: Preview, w: i32, h: i32,
           albedo: const u8[:], orm: const u8[:], out: Frame[>..]&) -> bool {
    if !r.rhi_native_frame_path || !r.native_scene_ready || r.rhi_fallback_active { return false; }
    if !upload(r, albedo, w, h, true) || !upload(r, orm, w, h, false) { return false; }
    r.native_scene_texture_layers = 1;
    r.native_material_count = 1;
    r.native_material_layers[0] = 0;
    r.native_material_ao_layers[0] = 0;
    r.native_material_roughness_layers[0] = 0;
    r.native_material_metallic_layers[0] = 0;
    r.native_uploaded_image_layers = 2;
    let id = calibration_mesh(r);
    if id < 0 { return false; }
    let instances: render3d::MeshInstance[1] = [render3d::MeshInstance { .. }];
    let batches: render3d::MeshDrawBatch[1] = [render3d::MeshDrawBatch {
        mesh_id: id, count: 1, material_id: 0, ..
    }];
    let settings = render3d::RenderSettings { draw_terrain: false, bloom_strength: 0.0,
                                             exposure_ev: 1.0, taa_enabled: false, .. };
    var ground = terrain::Field { .. };
    let device = gfx::native_rhi_device(r.rhi_caps, r.rhi_backend_kind);
    for i in cfg.frames {
        if !cfg.hidden && !gfx::frame() { return i > 0; }
        let screen = gfx::screen_size();
        if screen.x != cfg.width || screen.y != cfg.height { return false; }
        let previous = r.native_scene_serial;
        let start = gfx::ticks_us();
        if !render3d::native_scene_frame(r, [], [], [], [], [], [], [],
            instances[..], batches[..], ground, settings, cfg.width, cfg.height) { return false; }
        let elapsed = gfx::ticks_us() - start;
        if r.native_scene_serial <= previous || elapsed <= 0 ||
           r.native_scene_target_width != screen.x || r.native_scene_target_height != screen.y ||
           r.native_scene_pass_mask != 20 || r.native_scene_cooked_index_count != 6 { return false; }
        if cfg.check {
            for target in [r.native_scene_target, r.native_scene_depth_target] {
                if gfx::native_resource_info(device, target, gfx::NATIVE_RESOURCE_INFO_WIDTH) != screen.x ||
                   gfx::native_resource_info(device, target, gfx::NATIVE_RESOURCE_INFO_HEIGHT) != screen.y {
                    return false;
                }
            }
            if r.rhi_backend_kind == gfx::BACKEND_VULKAN {
                var bytes: u8[24] = [0; 24];
                let expected: u32[6] = [0, 2, 1, 1, 2, 3];
                if gfx::native_resource_readback(device, r.native_scene_index_buffer,
                    bytes[..], r.native_scene_owner) != 1 || bytes[..] != bytes_of(expected) { return false; }
            }
        }
        out.push(Frame { serial: r.native_scene_serial, width: screen.x, height: screen.y,
                         elapsed_us: elapsed });
    }
    true
}

// albedo is sRGB. ORM packs occlusion, roughness and metallic in linear RGB.
fn preview_material(cfg: Preview, w: i32, h: i32, albedo: const u8[:],
                    orm: const u8[:], out: Frame[>..]&) -> Result {
    out.clear();
    var result = Result { .. };
    if w < 1 || w > 4096 || h < 1 || h > 4096 || albedo.len != (w as i64) * h * 4 ||
       orm.len != albedo.len || cfg.width <= 0 || cfg.height <= 0 ||
       cfg.frames < 1 || cfg.frames > 1000000 { return result; }
    let flags = if cfg.hidden { gfx::WINDOW_HIDDEN } else { 0 };
    if !gfx::open("KX | Material preview", cfg.width, cfg.height, flags) {
        print("KX window failed: ", gfx::error());
        return result;
    }
    defer gfx::close();
    var r = render3d::Renderer3D { .. };
    render3d::init(r);
    result.backend = r.rhi_backend_kind;
    let complete = capture(r, cfg, w, h, albedo, orm, out);
    render3d::shutdown(r);
    result.handles = render3d::live_handles(r);
    result.ok = complete && result.handles == 0;
    if !result.ok { out.clear(); }
    return result;
}

// Programmable forward path. All geometry, lighting, text and camera samples
// belong to the client. A view is (x,y,z,seconds) in metres, looking down +Z.
type WetShot = wet_scene::WetShot;

// Tightly packed triangles (xyz, normal, linear RGB, material ID, UV).
// The last six vertices are the horizontal receiver, omitted from the mirror.
// A light is two float4s (position/radius, linear intensity/softening).
fn render_wet(cfg: WetShot, views: const float4[:], triangles: const u8[:],
              lights: const u8[:], glyphs: const u8[:], prefix: const u8[:],
              timings: i64[>..]&, diagnostic: u8[>..]&, hdr_pixels: u8[>..]&) -> bool {
    wet_scene::render_wet(cfg,views,triangles,lights,glyphs,prefix,timings,diagnostic,hdr_pixels)
}
