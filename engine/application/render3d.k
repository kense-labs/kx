// Voyager-Grade First-Principles Multi-Pass 3D GPU Renderer on K's SDL3 GPU (`gfx`):
//   Pass 0 (Lazy):  256^2 Split-Sum GGX BRDF LUT + Physical Sky Env Cubemap (128^2x6)
//                   + Diffuse Irradiance Cubemap (32^2x6) + 5-Mip PMREM Specular Cubemap
//   Compute Pass:   16,384 velocity-stretched GPU compute sparks + 96x54x48 3D Froxel Volumetric Fog
//   Pass 1a/b/c/d:  3-Cascade Texel-Snapped CSM (2048^2, +-11m/+-34m/+-110m) + 1024^2 Spot Shadow Map
//   Pass 2 (4-MRT): Physical Sky + 4-Target Hybrid G-Buffer (Direct HDR + World Normal/Rough
//                   + Linear Albedo/Metal + Per-Pixel Velocity/Clearcoat/AO) for Arbitrary MeshVertex
//                   glTF/OBJ/Procedural Meshes, Beveled Primitives, GPU-Skinned Arms & Terrain
//                   with Principled BSDF (PCSS Soft Shadows, POM, Clearcoat, SSS, Sheen, 256 Mats)
//   Pass 3a/b/c:    Half-Res Horizon GTAO + Universal 1-Bounce SSGI + Universal Roughness/Clearcoat SSR
//                   + Joint Normal/Depth Bilateral Temporal Denoiser
//   Pass 4 (3D):    3D Froxel Volumetric Fog & True 3D CSM-Shadowed God-Rays (TEXTURE_3D Compute)
//   Pass 5 + 5.5:   Deferred Multi-Scattering PMREM IBL + Clearcoat IBL + SSGI + SSR + Contact Shadows
//                   + 3D Froxel Fog + Refractive Water/Glass Pass + Volumetric Particles/Sparks
//   Pass 6a/b/c/d:  Motion-Vector Catmull-Rom TAA + Physical Bokeh DoF + 5-Mip Karis Pyramid Bloom
//                   + AgX Punchy / Khronos PBR Neutral / ACES Filmic Grading + 12 AOV Debug Views
namespace render3d;

import std;
import vec;
import math;
import gfx;
import engine.domain.particles;
import engine.domain.terrain;
import engine.domain.mesh_obj;
import engine.domain.gltf;
import engine.domain.materials;
import engine.domain.skeleton;
import engine.domain.culling;
import engine.domain.geometry;
import engine.domain.geometry_kit;
import engine.application.shaders_env;
import engine.application.shaders_pbr;
import engine.application.shaders_post;
import engine.application.shaders_texgen;
import engine.domain.render_server;
import engine.domain.material_graph;
import engine.domain.meshlet;
import engine.domain.morph_target;
import engine.domain.sdf_scene;
import engine.domain.niagara_fx;
import engine.domain.bvh_gpu;
import engine.application.shaders_cluster;
import engine.application.shaders_hiz;
import engine.application.ue5_gpu;
import engine.application.rdg_runtime;
import engine.domain.rdg_graph;
import engine.domain.frame_pipeline;
import engine.domain.pso_cache;
import engine.domain.patch_manifest;
import engine.infrastructure.task_graph;
import engine.infrastructure.asset_io;
import engine.domain.pak_archive;
import engine.infrastructure.pso_manifest;

// 12 AOV Diagnostic Debug Views (for artists AND multimodal LLM visual self-critique!)
let DEBUG_PBR:             i32 = 0;
let DEBUG_ALBEDO:          i32 = 1;
let DEBUG_NORMAL:          i32 = 2;
let DEBUG_SHADOW:          i32 = 3;
let DEBUG_WIREFRAME:       i32 = 4;
let DEBUG_SSAO:            i32 = 5;
let DEBUG_GI:              i32 = 6;
let DEBUG_DECALS:          i32 = 7;
let DEBUG_ROUGH_METAL:     i32 = 8;
let DEBUG_SSR:             i32 = 9;
let DEBUG_VOLUMETRIC:      i32 = 10;
let DEBUG_DEPTH:           i32 = 11;
let DEBUG_OBJECT_ID:       i32 = 12; // AI-Native semantic/object ID segmentation AOV
let DEBUG_DEPTH_METERS:    i32 = 13; // AI-Native linear metric depth AOV
let DEBUG_LUMEN_GI:        i32 = 14; // Software Lumen Multi-Bounce Diffuse GI AOV
let DEBUG_LUMEN_DFAO:      i32 = 15; // Software Lumen Distance Field AO AOV
let DEBUG_NANITE_CLUSTERS: i32 = 16; // Nanite Multi-Instance Cluster Color AOV
let DEBUG_VSM_PAGES:       i32 = 17; // Virtual Shadow Map Page Cache Hit (Green) vs Dirty (Red) AOV
let DEBUG_NANITE_SPLIT:    i32 = 18; // Nanite HW Macro (Cyan) vs SW Micro VisBuffer (Magenta) AOV
let MAX_DEFORM_SLOTS:      i64 = 8;  // Live GPU Compute Skin+Morph character slots inside render3d

let MAX_LIGHTS:        i64 = 1024; // Clustered Forward+ 16x9x24 compute light grid capacity
let MAX_DECALS:        i64 = 512;
let MAX_SUBVIEWPORTS:  i64 = 8;
let MAX_CUSTOM_MESHES: i64 = 192;
let MAX_MESH_INST:     i64 = 8192;
let MAX_MESH_PACKED:   i64 = 32768; // Single-upload per-frame packed arena across CSM0/1/2 + Spot + Main
let MAX_BONE_PALETTE:  i64 = 4096;  // Up to 128 x 32-bone instanced skinned rigs in one SSBO

// Encoded into BoxInstance.color[3] (mat_id * 16) for backwards-compatible Breach dispatch.
let MAT_TAG_CONCRETE:   u8 = 0;
let MAT_TAG_BRICK:      u8 = 16;
let MAT_TAG_STEEL:      u8 = 32;
let MAT_TAG_WOOD:       u8 = 48;
let MAT_TAG_EXPLOSIVE:  u8 = 64;
let MAT_TAG_ARMOR:      u8 = 80;
let MAT_TAG_TIRE:       u8 = 96;
let MAT_TAG_GLASS:      u8 = 112;
let MAT_TAG_FABRIC:     u8 = 128;
let MAT_TAG_FOLIAGE:    u8 = 144;
let MAT_TAG_GUNWOOD:    u8 = 160;
let MAT_TAG_CORRUGATED: u8 = 176;
let MAT_TAG_ROCK:       u8 = 192;
let MAT_TAG_PBR:        u8 = 208; // Explicit factors and mesh normals, no procedural surface.
let MAT_TAG_IMPORTED:   u8 = MAT_TAG_PBR;
let MAT_TAG_GRID:       u8 = 240; // Half-metre grid in the local XZ plane.

let WEATHER_GOLDEN:     i32 = 0;
let WEATHER_STORM:      i32 = 1;
let WEATHER_DUSK:       i32 = 2;
let WEATHER_WET_FOREST: i32 = 3;
let WEATHER_SUNNY_TOWN: i32 = 4;
let WEATHER_STUDIO:     i32 = 5;

let TONE_AGX:         i32 = 0;
let TONE_PBR_NEUTRAL: i32 = 1;
let TONE_ACES:        i32 = 2;

let SHADOW_SIZE:      i64 = 2048;
let SPOT_SHADOW_SIZE: i64 = 1024;
// First vertical-slice capacity. Existing callers remain source-compatible,
// while the live renderer can upload and cull the fixed 100k acceptance scene.
let MAX_INSTANCES:      i64 = 100000;
let NATIVE_SCENE_MAX_VERTICES: i64 = 450000;
let NATIVE_SCENE_MAX_INDICES:  i64 = 1350000;
let NATIVE_SCENE_MAX_MATERIALS: i64 = 256;
let NATIVE_SCENE_TEXTURE_LAYERS: i32 = 8;
let NATIVE_COOKED_VERTEX_BYTES: i64 = 52;
let MAX_CYLINDERS:      i64 = 1024;
let MAX_SPHERES:        i64 = 256;
let MAX_MODELS:         i64 = 16;
let DEFAULT_NEAR:       f32 = 0.12;
let MAX_PART_INST:      i64 = 4096;
let GPU_PARTICLES:      i64 = 16384;
let FROXEL_X:           i32 = 96;
let FROXEL_Y:           i32 = 54;
let FROXEL_Z:           i32 = 48;
let TEX_ARRAY_SIZE:     i32 = 1024;
let TEX_ARRAY_LAYERS:   i32 = 24;
let DECAL_ARRAY_SIZE:   i32 = 512;
let DECAL_ARRAY_LAYERS: i32 = 32;
let PROBE_SIZE:         i64 = 256;

struct Vertex {
    pos:    float3,
    normal: float3,
}

struct SkinnedVertex {
    pos:     float3,
    normal:  float3,
    color:   u8[4],
    joints:  u8[4],
    weights: float4,
}

struct TerrainVertex {
    pos:    float3,
    normal: float3,
    scorch: float2,
}

struct BoxInstance {
    position: float3,
    half:     float3,
    rotation: float4,
    color:    u8[4],
    material: float4,
}

struct NativeSceneVertex {
    position: float4,
    color:    float4,
    uv:       float2,
    padding:  float2,
}

struct NativeSceneMaterial {
    base_color: float4,
    params:     float4,
    texture_layers0: float4,
    texture_layers1: float4,
}

struct NativeSceneRange {
    index_start: i64 = 0,
    index_count: i64 = 0,
    material_slot: i64 = 0,
}

// Per-instance record for arbitrary glTF / OBJ / Procedural geometry::MeshVertex meshes!
struct MeshInstance {
    position:  float3 = float3 { 0.0, 0.0, 0.0 },
    scale:     float3 = float3 { 1.0, 1.0, 1.0 },
    rotation:  float4 = float4 { 0.0, 0.0, 0.0, 1.0 },
    color:     u8[4]  = [255, 255, 255, 255],
    mat_flags: float4 = float4 { 31.0, 0.0, 0.0, 0.0 }, // x: mat_id, y: damage, z: wind_flag, w: emissive
    prev_pos:  float3 = float3 { 0.0, 0.0, 0.0 },
    prev_rot:  float4 = float4 { 0.0, 0.0, 0.0, 1.0 },
}

struct MeshDrawBatch {
    mesh_id:      i64  = -1,
    material_id:  i64  = -1,
    start:        i64  = 0,
    count:        i64  = 0,
    cast_shadow:  bool = true,
    transparent:  bool = false,
    cutout:       bool = false,
    vis_begin:    f32  = 0.0,
    vis_end:      f32  = 0.0, // >0 enables Godot VisibilityRange distance fade/cull
    lod_max_tier: i64  = 3,   // 0..3 using CBMC R8 culling::select_lod!
}

struct CustomMesh {
    vb:          gfx::Buffer = gfx::Buffer { 0 },
    ib:          gfx::Buffer = gfx::Buffer { 0 },
    // Native Metal staging keeps an offset into Renderer3D's cooked byte
    // arena beside the SDL_GPU buffers. The mesh pool remains fixed-size.
    native_geometry_offset: i64 = 0,
    native_geometry_bytes:  i64 = 0,
    native_vertex_count:    i64 = 0,
    native_index_count:     i64 = 0,
    index_count: i64         = 0,
    aabb_min:    float3      = float3 { -1.0, -1.0, -1.0 },
    aabb_max:    float3      = float3 { 1.0, 1.0, 1.0 },
    used:        bool        = false,
    borrowed:    bool        = false, // true when owned by a live DeformSlot (prevents double-free!)
}

struct DeformSlot {
    pipe:    ue5_gpu::DeformGpuPipe = ue5_gpu::DeformGpuPipe { .. },
    mesh_id: i64                    = -1,
    used:    bool                   = false,
}

// Live UE5 Insights GPU/CPU Pass Timing & Frame Telemetry (`gfx::ticks_us()` + `gfx::frame_stats()`)
struct PassTimings {
    nanite_us:    i64 = 0,
    vsm_us:       i64 = 0,
    svt_us:       i64 = 0,
    lumen_us:     i64 = 0,
    deferred_us:  i64 = 0,
    niagara_us:   i64 = 0,
    tsr_us:       i64 = 0,
    total_us:     i64 = 0,
    gpu_draws:    i64 = 0,
    gpu_computes: i64 = 0,
}

struct GpuLight {
    pos_rad:    float4 = float4 { 0.0, 0.0, 0.0, 1.0 },
    color_kind: float4 = float4 { 0.0, 0.0, 0.0, 0.0 }, // w: 0=off, 1=point, 2=spot
    dir_cone:   float4 = float4 { 0.0, -1.0, 0.0, 0.5 },
}

struct GpuDecal {
    pos_rad:     float4 = float4 { 0.0, 0.0, 0.0, 0.0 },
    normal_kind: float4 = float4 { 0.0, 1.0, 0.0, 0.0 },
}

struct PartVertex { corner: float2 }

struct PartInstance {
    pos_size: float4,
    color:    float4,
    extra:    float4,
}

struct GpuParticle {
    pos_life:   float4,
    vel_max:    float4,
    color_size: float4,
}

// Preserve source order on unmeasured drivers. Front-to-back sorting saves
// fragment work on Metal but costs more CPU time than it saves on D3D12.
let BOX_ORDER_AUTO: i32 = 0;
let BOX_ORDER_SOURCE: i32 = 1;
let BOX_ORDER_FRONT: i32 = 2;

// High-level Voyager scene rendering parameters (used by both Breach & World Runtime!)
struct RenderSettings {
    fov_deg:                 f32    = 55.0,
    near_plane:              f32    = DEFAULT_NEAR,
    camera_up:               float3 = float3 { 0.0, 1.0, 0.0 },
    hidden_model:            i64    = -1,
    sun_elevation:           f32    = 0.42,
    sun_azimuth:             f32    = -1.58,
    sun_intensity:           f32    = 1.0,
    cloud_coverage:          f32    = 0.48,
    fog_density:             f32    = 0.0020,
    fog_height:              f32    = 0.075,
    volumetric_str:          f32    = 0.55,
    wetness:                 f32    = 0.14,
    wind:                    f32    = 0.35,
    exposure_ev:             f32    = 0.0,
    tonemapper:              i32    = TONE_AGX,
    gi_strength:             f32    = 1.0,
    ssr_strength:            f32    = 1.0,
    bloom_strength:          f32    = 0.32,
    ambient_tint:            float3 = float3 { 1.0, 1.0, 1.0 },
    focal_dist:              f32    = 14.0,
    f_stop:                  f32    = 8.0,
    dof_enabled:             bool   = false,
    weather:                 i32    = WEATHER_GOLDEN,
    lightning:               f32    = 0.0,
    debug_mode:              i32    = DEBUG_PBR,
    taa_enabled:             bool   = true,
    quality_tier:            i32    = 3,
    draw_terrain:            bool   = true,
    draw_mountains:          bool   = true,
    spot_shadow_idx:         i32    = -1,
    use_scene_probe:         bool   = true,
    probe_pos:               float3 = float3 { 0.0, 1.45, 0.0 },
    probe_exclude_r:         f32    = 2.65,
    near_z:                  f32    = 0.12,
    far_z:                   f32    = 280.0,
    csm_c2_interval:         i32    = 1,     // 1 = every frame; 4 = amortized far-cascade update for +30% shadow perf
    box_order:               i32    = BOX_ORDER_AUTO,
    disable_box_groups:      bool   = false, // full submission for image comparisons
    full_shadow_indices:     bool   = false, // isolate facing culling with group and cascade caches active
    disable_cluster_cull:    bool   = false, // true = brute-force light/decal loop (reference verification mode)
    target_subviewport:      i64    = -1,    // >=0 redirects final tonemapped frame into SubViewport slot (PiP/sensor)
    gpu_driven_cull:         bool   = false, // true = GPU compute Frustum+Hi-Z culling -> draw_indexed_indirect (zero CPU readback!)
    use_nanite:              bool   = false, // true = Multi-Instance 2-Pass Hi-Z Nanite HW+SW VisBuffer -> 4-MRT G-Buffer
    nanite_px_error:         f32    = 1.0,   // Screen-space geometric error threshold (px) for Nanite DAG cut
    nanite_sw_px_thresh:     f32    = 24.0,  // Projected cluster diameter (px) below which SW compute VisBuffer rasterizes
    use_lumen:               bool   = false, // true = Screen-Space First + 2-Clipmap Cascaded Lumen + Bilateral Denoise
    use_vsm:                 bool   = false, // true = End-to-End GPU VSM Page-Marking + Sub-Frustum Tile Render + 16-Tap Shadow
    use_svt:                 bool   = false, // true = Closed-Loop Streaming Virtual Texturing GPU Feedback + 3D Mesh Sampling
    use_niagara:             bool   = false, // true = GPU Compute Niagara Particles colliding with Lumen SDF -> Indirect Draw
    niagara_ribbon:          bool   = false, // true = Kinetic Ribbon / Velocity-Trail particle stretch mode
    use_fluid_smoke:         bool   = false, // true = GPU Compute 64x64 Eulerian Smoke/Fire Fluid Plume Solver
    fluid_origin:            float3 = float3 { 0.0, 0.2, -2.5 },
    fluid_scale:             f32    = 1.6,
    render_scale:            f32    = 1.0,   // 0.50..1.0 internal resolution scale for True Sub-Native TSR
    tsr_sharpness:           f32    = 0.0,   // 0.0..1.0 FidelityFX RCAS contrast-adaptive sharpening in TSR pass
    water_enabled:           bool   = false, // true = UE5 Single-Layer Physical Water (Gerstner + Beer-Lambert + Caustics)
    water_level:             f32    = 0.0,
    water_half_extent:       f32    = 28.0,
    auto_exposure:           bool   = false, // true = GPU 64-Bin Log-Luminance Histogram + Exponential Eye Adaptation
    motion_blur_strength:    f32    = 0.0,   // 0.0 = off; >0.0 = 8-tap velocity-buffer per-object motion blur
    use_groom_hair:          bool   = false, // true = UE5 Groom Strand Ribbon Expander + Marschner Specular
    use_ssss:                bool   = false, // true = Separable Screen-Space Burley Subsurface Scattering
    use_landscape:           bool   = false, // true = UE5 CDLOD Terrain + 4-Layer Height-Blended PBR Splatting
    use_landscape_grass:     bool   = false, // true = 4,096 GPU-instanced heightfield-conforming grass blades
    landscape_amp:           f32    = 1.8,
    use_decals_area:         bool   = false, // true = Deferred Screen-Space Decals + Physical RectLight Area Lights
    use_oit:                 bool   = false, // true = Weighted Blended Order-Independent Transparency (McGuire-Bavoil)
    use_path_tracer:         bool   = false, // true = GPU Compute SAH-BVH 3-Bounce Monte Carlo Reference Path Tracer (S1)
    pt_bounces:              i64    = 3,     // 1..6 Monte Carlo bounces for GPU Path Tracer
    chromatic_aberration:    f32    = 0.0,   // 0.0 = off; >0.0 = CineCamera lateral RGB dispersion (Wave 9 T2)
    lens_distortion:         f32    = 0.0,   // 0.0 = off; -0.5..0.5 Brown-Conrady barrel/pincushion warp (Wave 9 T2)
    film_grain:              f32    = 0.0,   // 0.0 = off; 0..1 CineCamera temporal film grain (Wave 9 T2)
    lens_flare_strength:     f32    = 0.0,   // 0.0 = off; 0..2 GPU cinematic ghost lens flare & anamorphic streaks (Wave 12 X1)
    color_grade_enabled:     bool   = false, // false = bit-identical off; true = GPU Filmic Color Grading (Wave 13 Y1)
    grade_temperature:       f32    = 0.0,   // -1.0 cool .. +1.0 warm
    grade_tint:              f32    = 0.0,   // -1.0 green .. +1.0 magenta
    grade_saturation:        f32    = 1.0,   // 0.0..2.0
    grade_contrast:          f32    = 1.0,   // 0.5..2.0 around 0.18 pivot
    grade_gain:              float3 = float3 { 1.0, 1.0, 1.0 },
    cloud_shadow_strength:   f32    = 0.0, // 0.0 = off; 0..1 GPU volumetric cloud shadow projection (Wave 11 V1)
    cloud_shadow_offset:     float2 = float2 { 0.0, 0.0 },
    het_vol_pos:             float3 = float3 { 0.0, 2.0, -2.5 },
    het_vol_radius:          f32    = 0.0,   // 0.0 = off; >0 GPU heterogeneous smoke/fire volume raymarch (Wave 15 AA1)
    het_vol_density:         f32    = 1.2,
    het_vol_fire_temp:       f32    = 1.0,
    substrate_irid_strength: f32    = 0.0,   // 0.0 = off; 0..1 GPU Substrate Thin-Film Iridescence (Wave 17 AC1)
    substrate_film_nm:       f32    = 420.0, // 100..1200 nm optical film thickness
    local_fog_density:       f32    = 0.0,   // 0.0 = off; >0 GPU LocalFogVolume ground-hugging band (Wave 17 AC1)
    local_fog_height:        f32    = 2.5,   // meters above y=0
    cvd_mode:                i32    = 0,     // 0=off, 1=Deuteranopia, 2=Protanopia, 3=Tritanopia (Wave 18 AD1)
    cvd_strength:            f32    = 0.0,   // 0.0 = off; 0..1 CVD colorblind matrix blend
    outline_strength:        f32    = 0.0,   // 0.0 = off; 0..1 post-process depth-edge outline overlay
    outline_depth_thresh:    f32    = 0.015, // depth gradient threshold for silhouette outline
    aurora_strength:         f32    = 0.0,   // 0.0 = off; >0 GPU Celestial Starfield + Moon + Aurora curtains (Wave 19 AE1)
}

struct TransDrawItem {
    mesh_id:  i64 = -1,
    inst_idx: i64 = 0,
    dist_sq:  f32 = 0.0,
}

struct ProbeUBO {
    sun_dir:      float4,
    probe_pos:    float4,
    weather_info: float4,
}

// --- std140-Aligned Uniform Blocks ---

struct ShadowPassUBO {
    shadow_vp: gfx::mat4,
    env_time:  float4,
}

struct SceneUBO {
    view_proj:      gfx::mat4,
    prev_view_proj: gfx::mat4,
    env_time:       float4,
    jitter_cur:     float4,
}

struct SkyUBO {
    cam_fwd:   float4,
    cam_right: float4,
    cam_up:    float4,
    sun_dir:   float4,
    eye_pos:   float4,
    atm_extra: float4,
}

struct CubeBakeUBO {
    sun_dir:  float4,
    env_info: float4,
}

struct LightUBO {
    light_vp0:    gfx::mat4,
    light_vp1:    gfx::mat4,
    light_vp2:    gfx::mat4,
    spot_vp:      gfx::mat4,
    sun_dir:      float4,
    eye_pos:      float4,
    weather_info: float4,
    decal_info:   float4,
    jitter_info:  float4,
    cam_fwd_z:    float4,
    cluster_cfg:  float4,
}

struct ClusterUBO {
    eye_pos:   float4,
    cam_fwd:   float4,
    cam_right: float4,
    cam_up:    float4,
    params:    float4,
}

struct HizUBO {
    info: float4,
}

struct GpuCullUBO {
    hiz_vp:     gfx::mat4,
    planes:     float4[6],
    batch_info: float4,
    cull_info:  float4,
    aabb_min:   float4,
    aabb_max:   float4,
    scratch:    float4,
}

struct SubViewportSlot {
    used:  bool         = false,
    w:     i64          = 0,
    h:     i64          = 0,
    color: gfx::Texture = gfx::Texture { 0 },
    depth: gfx::Texture = gfx::Texture { 0 },
}

struct TransUBO {
    eye_pos:   float4,
    sun_dir:   float4,
    screen_sz: float4,
}

struct PartUBO {
    view_proj: gfx::mat4,
    cam_right: float4,
    cam_up:    float4,
    sun_dir:   float4,
}

struct PartFragUBO {
    screen_sz: float4,
    sun_cfg:   float4,
}

struct ComputeUBO {
    burst_pos:  float4,
    burst_info: float4,
}

struct FroxelUBO {
    light_vp0:  gfx::mat4,
    light_vp1:  gfx::mat4,
    light_vp2:  gfx::mat4,
    spot_vp:    gfx::mat4,
    prev_vp:    gfx::mat4,
    cam_fwd:    float4,
    cam_right:  float4,
    cam_up:     float4,
    eye_pos:    float4,
    sun_dir:    float4,
    fog_params: float4,
    light_info: float4,
    temp_cfg:   float4,
}

struct AccumUBO { z_params: float4 }

struct GtaoUBO {
    cam_fwd:   float4,
    cam_right: float4,
    cam_up:    float4,
    eye_pos:   float4,
    screen_px: float4,
}

struct GiSsrUBO {
    view_proj: gfx::mat4,
    cam_fwd:   float4,
    cam_right: float4,
    cam_up:    float4,
    eye_pos:   float4,
    params:    float4,
}

struct DenoiseUBO {
    step_dir: float4,
    params:   float4,
}

struct DefUBO {
    view_proj:        gfx::mat4,
    cam_fwd:          float4,
    cam_right:        float4,
    cam_up:           float4,
    eye_pos:          float4,
    sun_dir:          float4,
    env_params:       float4,
    fog_params:       float4,
    ambient_cfg:      float4,
    cloud_shadow_cfg: float4,
    het_vol_pos:      float4,
    het_vol_cfg:      float4,
    substrate_cfg:    float4,
}

struct TaaUBO { screen_px: float4, tsr_cfg: float4 }

struct DofUBO {
    screen_px: float4,
    dof_cfg:   float4,
}

struct BloomUBO { info: float4 }

struct TexGenUBO { info: float4 }

struct PostUBO {
    params:       float4,
    screen_info:  float4,
    grade_cfg:    float4,
    cine_cfg:     float4,
    grade_bal:    float4,
    grade_gain:   float4,
    cam_fwd:      float4,
    cam_right:    float4,
    cam_up:       float4,
    eye_pos:      float4,
    glass_origin: float4,
    glass_x:      float4,
    glass_y:      float4,
    access_cfg:   float4,
    beads:        float4[64],
}

// --- Renderer State ---

// A slot owns its geometry. All rigid models share a packed instance stream
// so moving an articulated robot takes a single upload per frame.
struct ModelSlot {
    vb:     gfx::Buffer = gfx::Buffer { 0 },
    ib:     gfx::Buffer = gfx::Buffer { 0 },
    first:  i64         = 0,
    count:  i64         = 0,
    radius: f32         = 0,
}

root struct Renderer3D {
    glass_origin:    float4               = float4 { 0.0, 0.0, 0.0, 0.0 },
    glass_x:         float4               = float4 { 1.0, 0.0, 0.0, 0.0 },
    glass_y:         float4               = float4 { 0.0, 1.0, 0.0, 0.0 },
    asset_vb:        gfx::Buffer          = gfx::Buffer { 0 },
    asset_ib:        gfx::Buffer          = gfx::Buffer { 0 },
    asset_instances: gfx::Buffer          = gfx::Buffer { 0 },
    asset_draws:     gltf::DrawRange[>..] = [],
    asset_parts:     BoxInstance[>..]     = [],
    models:          ModelSlot[>..]       = [],
    model_instances: gfx::Buffer          = gfx::Buffer { 0 },
    model_draws:     gltf::DrawRange[>..] = [],
    model_parts:     BoxInstance[>..]     = [],
    models_dirty:    bool                 = false,
    // Built-in upgraded beveled & organic primitive meshes
    cube_vb:              gfx::Buffer = gfx::Buffer { 0 },
    cube_ib:              gfx::Buffer = gfx::Buffer { 0 },
    cube_indices:         i64         = 0,
    cyl_vb:               gfx::Buffer = gfx::Buffer { 0 },
    cyl_ib:               gfx::Buffer = gfx::Buffer { 0 },
    cyl_indices:          i64         = 0,
    sphere_indices:       i64         = 0,
    sphere_inst_offset:   i64         = 0,
    bevel_indices:        i64         = 0,
    cone_vb:              gfx::Buffer = gfx::Buffer { 0 },
    cone_ib:              gfx::Buffer = gfx::Buffer { 0 },
    cone_indices:         i64         = 0,
    shard_vb:             gfx::Buffer = gfx::Buffer { 0 },
    shard_ib:             gfx::Buffer = gfx::Buffer { 0 },
    shard_indices:        i64         = 0,
    pine_vb:              gfx::Buffer = gfx::Buffer { 0 },
    pine_ib:              gfx::Buffer = gfx::Buffer { 0 },
    pine_indices:         i64         = 0,
    grass_vb:             gfx::Buffer = gfx::Buffer { 0 },
    grass_ib:             gfx::Buffer = gfx::Buffer { 0 },
    grass_indices:        i64         = 0,
    rock_vb:              gfx::Buffer = gfx::Buffer { 0 },
    rock_ib:              gfx::Buffer = gfx::Buffer { 0 },
    rock_indices:         i64         = 0,
    inst_vb:              gfx::Buffer = gfx::Buffer { 0 },
    cyl_inst_vb:          gfx::Buffer = gfx::Buffer { 0 },
    cone_inst_vb:         gfx::Buffer = gfx::Buffer { 0 },
    shard_inst_vb:        gfx::Buffer = gfx::Buffer { 0 },
    pine_inst_vb:         gfx::Buffer = gfx::Buffer { 0 },
    grass_inst_vb:        gfx::Buffer = gfx::Buffer { 0 },
    rock_inst_vb:         gfx::Buffer = gfx::Buffer { 0 },
    mesh_inst_vb:         gfx::Buffer = gfx::Buffer { 0 },
    terrain_vb:           gfx::Buffer = gfx::Buffer { 0 },
    terrain_ib:           gfx::Buffer = gfx::Buffer { 0 },
    terrain_indices:      i64         = 0,
    outer_vb:             gfx::Buffer = gfx::Buffer { 0 },
    outer_ib:             gfx::Buffer = gfx::Buffer { 0 },
    outer_indices:        i64         = 0,
    part_vb:              gfx::Buffer = gfx::Buffer { 0 },
    part_ib:              gfx::Buffer = gfx::Buffer { 0 },
    part_inst_vb:         gfx::Buffer = gfx::Buffer { 0 },
    gpu_part_buf:         gfx::Buffer = gfx::Buffer { 0 },
    mat_buf:              gfx::Buffer = gfx::Buffer { 0 },
    light_buf:            gfx::Buffer = gfx::Buffer { 0 },
    decal_buf:            gfx::Buffer = gfx::Buffer { 0 },
    bone_buf:             gfx::Buffer = gfx::Buffer { 0 },
    cluster_buf:          gfx::Buffer = gfx::Buffer { 0 },
    gpu_cull_src_buf:     gfx::Buffer = gfx::Buffer { 0 },
    gpu_cull_dst_vb:      gfx::Buffer = gfx::Buffer { 0 },
    gpu_indirect_cmd_buf: gfx::Buffer = gfx::Buffer { 0 },
    skin_vb:              gfx::Buffer = gfx::Buffer { 0 },
    skin_ib:              gfx::Buffer = gfx::Buffer { 0 },
    skin_indices:         i64         = 0,

    // Arbitrary Custom glTF / OBJ / Parametric Mesh Pool
    custom_meshes: CustomMesh[192] = [CustomMesh { .. }; 192],
    native_mesh_geometry: u8[>..] = [],

    // Graphics & Compute Pipelines
    texgen_pipe:          gfx::Pipeline        = gfx::Pipeline { 0 },
    brdf_pipe:            gfx::Pipeline        = gfx::Pipeline { 0 },
    sky_cube_pipe:        gfx::Pipeline        = gfx::Pipeline { 0 },
    irrad_pipe:           gfx::Pipeline        = gfx::Pipeline { 0 },
    pmrem_pipe:           gfx::Pipeline        = gfx::Pipeline { 0 },
    sky_pipe:             gfx::Pipeline        = gfx::Pipeline { 0 },
    box_shadow_p:         gfx::Pipeline        = gfx::Pipeline { 0 },
    mesh_shadow_p:        gfx::Pipeline        = gfx::Pipeline { 0 },
    mesh_cutout_shadow_p: gfx::Pipeline        = gfx::Pipeline { 0 },
    terr_shadow_p:        gfx::Pipeline        = gfx::Pipeline { 0 },
    pbr_pipe:             gfx::Pipeline        = gfx::Pipeline { 0 },
    wire_pipe:            gfx::Pipeline        = gfx::Pipeline { 0 },
    mesh_pbr_pipe:        gfx::Pipeline        = gfx::Pipeline { 0 },
    mesh_cutout_pipe:     gfx::Pipeline        = gfx::Pipeline { 0 },
    mesh_wire_pipe:       gfx::Pipeline        = gfx::Pipeline { 0 },
    mesh_trans_pipe:      gfx::Pipeline        = gfx::Pipeline { 0 },
    probe_mesh_pipe:      gfx::Pipeline        = gfx::Pipeline { 0 },
    probe_box_pipe:       gfx::Pipeline        = gfx::Pipeline { 0 },
    probe_terr_pipe:      gfx::Pipeline        = gfx::Pipeline { 0 },
    skin_pipe:            gfx::Pipeline        = gfx::Pipeline { 0 },
    terrain_pipe:         gfx::Pipeline        = gfx::Pipeline { 0 },
    terrain_wire:         gfx::Pipeline        = gfx::Pipeline { 0 },
    part_alpha:           gfx::Pipeline        = gfx::Pipeline { 0 },
    part_add:             gfx::Pipeline        = gfx::Pipeline { 0 },
    gpu_part_pipe:        gfx::Pipeline        = gfx::Pipeline { 0 },
    gpu_part_comp:        gfx::ComputePipeline = gfx::ComputePipeline { 0 },
    froxel_inj_comp:      gfx::ComputePipeline = gfx::ComputePipeline { 0 },
    froxel_acc_comp:      gfx::ComputePipeline = gfx::ComputePipeline { 0 },
    cluster_comp:         gfx::ComputePipeline = gfx::ComputePipeline { 0 },
    hiz_copy_comp:        gfx::ComputePipeline = gfx::ComputePipeline { 0 },
    hiz_down_comp:        gfx::ComputePipeline = gfx::ComputePipeline { 0 },
    gpu_cull_comp:        gfx::ComputePipeline = gfx::ComputePipeline { 0 },
    subviewports:         SubViewportSlot[8]   = [SubViewportSlot { .. }; 8],
    gtao_pipe:            gfx::Pipeline        = gfx::Pipeline { 0 },
    gi_ssr_pipe:          gfx::Pipeline        = gfx::Pipeline { 0 },
    denoise_pipe:         gfx::Pipeline        = gfx::Pipeline { 0 },
    deferred_pipe:        gfx::Pipeline        = gfx::Pipeline { 0 },
    taa_pipe:             gfx::Pipeline        = gfx::Pipeline { 0 },
    dof_pipe:             gfx::Pipeline        = gfx::Pipeline { 0 },
    bloom_down_pipe:      gfx::Pipeline        = gfx::Pipeline { 0 },
    bloom_up_pipe:        gfx::Pipeline        = gfx::Pipeline { 0 },
    tonemap_pipe:         gfx::Pipeline        = gfx::Pipeline { 0 },

    // Shadow Maps, Real IBL Cubemaps, 3D Froxel Volumes & PBR Texture Array
    csm_c0:         gfx::Texture = gfx::Texture { 0 },
    csm_c1:         gfx::Texture = gfx::Texture { 0 },
    csm_c2:         gfx::Texture = gfx::Texture { 0 },
    spot_shadow:    gfx::Texture = gfx::Texture { 0 },
    brdf_lut:       gfx::Texture = gfx::Texture { 0 },
    env_cube:       gfx::Texture = gfx::Texture { 0 },
    irrad_cube:     gfx::Texture = gfx::Texture { 0 },
    prefilter_cube: gfx::Texture = gfx::Texture { 0 },
    froxel_scatter: gfx::Texture = gfx::Texture { 0 },
    froxel_accum:   gfx::Texture = gfx::Texture { 0 },
    hiz_tex:        gfx::Texture = gfx::Texture { 0 },
    tex_array:      gfx::Texture = gfx::Texture { 0 },
    decal_array:    gfx::Texture = gfx::Texture { 0 },
    probe_depth:    gfx::Texture = gfx::Texture { 0 },
    linear_clamp:   gfx::Sampler = gfx::Sampler { 0 },
    nearest_clamp:  gfx::Sampler = gfx::Sampler { 0 },
    linear_repeat:  gfx::Sampler = gfx::Sampler { 0 },
    decal_sampler:  gfx::Sampler = gfx::Sampler { 0 },

    // Viewport-Sized 4-MRT G-Buffer, Screen-Space GI/SSR/GTAO, TAA, DoF & 5-Mip Pyramid Bloom
    hdr_direct:      gfx::Texture = gfx::Texture { 0 },
    gbuf_norm_rough: gfx::Texture = gfx::Texture { 0 },
    gbuf_alb_metal:  gfx::Texture = gfx::Texture { 0 },
    gbuf_vel_extra:  gfx::Texture = gfx::Texture { 0 },
    hdr_depth:       gfx::Texture = gfx::Texture { 0 },
    hdr_lit:         gfx::Texture = gfx::Texture { 0 },
    hdr_hist_a:      gfx::Texture = gfx::Texture { 0 },
    hdr_hist_b:      gfx::Texture = gfx::Texture { 0 },
    dof_tex:         gfx::Texture = gfx::Texture { 0 },
    gtao_tex:        gfx::Texture = gfx::Texture { 0 },
    gtao_tmp:        gfx::Texture = gfx::Texture { 0 },
    gi_raw:          gfx::Texture = gfx::Texture { 0 },
    ssr_raw:         gfx::Texture = gfx::Texture { 0 },
    gi_tmp:          gfx::Texture = gfx::Texture { 0 },
    ssr_tmp:         gfx::Texture = gfx::Texture { 0 },
    gi_hist_a:       gfx::Texture = gfx::Texture { 0 },
    gi_hist_b:       gfx::Texture = gfx::Texture { 0 },
    ssr_hist_a:      gfx::Texture = gfx::Texture { 0 },
    ssr_hist_b:      gfx::Texture = gfx::Texture { 0 },
    ssr_hdr_pyr:     gfx::Texture = gfx::Texture { 0 },
    bloom_0:         gfx::Texture = gfx::Texture { 0 },
    bloom_1:         gfx::Texture = gfx::Texture { 0 },
    bloom_2:         gfx::Texture = gfx::Texture { 0 },
    bloom_3:         gfx::Texture = gfx::Texture { 0 },
    bloom_4:         gfx::Texture = gfx::Texture { 0 },
    bloom_up_3:      gfx::Texture = gfx::Texture { 0 },
    bloom_up_2:      gfx::Texture = gfx::Texture { 0 },
    bloom_up_1:      gfx::Texture = gfx::Texture { 0 },
    bloom_up_0:      gfx::Texture = gfx::Texture { 0 },
    rt_w:            i64          = 0,
    rt_h:            i64          = 0,
    rt_int_w:        i64          = 0,
    rt_int_h:        i64          = 0,

    // Production Unified UE5 Subsystems (lazily allocated only when enabled -> 0 handles overhead when unused!)
    ue5_nanite:       ue5_gpu::NaniteScenePipe      = ue5_gpu::NaniteScenePipe { .. },
    ue5_lumen:        ue5_gpu::LumenMultiPipe       = ue5_gpu::LumenMultiPipe { .. },
    ue5_vsm:          ue5_gpu::VsmGpuPipe           = ue5_gpu::VsmGpuPipe { .. },
    ue5_svt:          ue5_gpu::SvtGpuPipe           = ue5_gpu::SvtGpuPipe { .. },
    ue5_niagara:      ue5_gpu::NiagaraGpuPipe       = ue5_gpu::NiagaraGpuPipe { .. },
    ue5_fluid:        ue5_gpu::NiagaraFluidPipe     = ue5_gpu::NiagaraFluidPipe { .. },
    ue5_water:        ue5_gpu::WaterPipe            = ue5_gpu::WaterPipe { .. },
    ue5_auto_exp:     ue5_gpu::AutoExposurePipe     = ue5_gpu::AutoExposurePipe { .. },
    ue5_groom:        ue5_gpu::GroomHairPipe        = ue5_gpu::GroomHairPipe { .. },
    ue5_ssss:         ue5_gpu::SsssPipe             = ue5_gpu::SsssPipe { .. },
    ue5_landscape:    ue5_gpu::LandscapePipe        = ue5_gpu::LandscapePipe { .. },
    ue5_decal_area:   ue5_gpu::DecalAreaPipe        = ue5_gpu::DecalAreaPipe { .. },
    ue5_oit:          ue5_gpu::OitPipe              = ue5_gpu::OitPipe { .. },
    ue5_pathtrace:    ue5_gpu::PathTracerPipe       = ue5_gpu::PathTracerPipe { .. },
    ue5_rdg:          rdg_runtime::RdgPool          = rdg_runtime::RdgPool { .. },
    live_rdg:         rdg_runtime::RdgPool          = rdg_runtime::RdgPool { .. },
    live_rdg_ids:     rdg_runtime::LiveRender3dIds  = rdg_runtime::LiveRender3dIds { .. },
    ue5_deforms:      DeformSlot[8]                 = [DeformSlot { .. }; 8],
    froxel_prev:      gfx::Texture                  = gfx::Texture { 0 },
    froxel_flip:      bool                          = false,
    froxel_has_hist:  bool                          = false,
    ue5_sdf_prims:    sdf_scene::SdfPrim[>..]       = [],
    ue5_sdf_origin:   float3                        = float3 { -32.0, -4.0, -32.0 },
    ue5_sdf_vs:       f32                           = 1.0,
    ue5_niagara_desc: niagara_fx::EmitterDesc       = niagara_fx::EmitterDesc { .. },
    pass_timings:     PassTimings                   = PassTimings { .. },
    frame_pipeline:   frame_pipeline::FramePipeline = frame_pipeline::FramePipeline { .. },
    pso_cache:        pso_cache::Cache              = pso_cache::Cache { .. },

    // Cached IBL key to skip re-baking cubemaps on steady frames!
    ibl_baked:       bool               = false,
    ibl_weather:     i32                = -1,
    ibl_sun_z:       f32                = -9.0,
    probe_boxes: u8[>..] = [],
    probe_cylinders: u8[>..] = [],
    probe_spheres: u8[>..] = [],
    probe_cones: u8[>..] = [],
    probe_pines: u8[>..] = [],
    probe_rocks: u8[>..] = [],
    probe_meshes: MeshInstance[>..] = [],
    probe_sources: i64[>..] = [],
    probe_ranges: ProbeRange[>..] = [],
    probe_scene:     ProbeScene         = ProbeScene { .. },
    last_probe_refreshed: bool = false,
    ibl_sun_y:       f32                = -9.0,
    ibl_sun_x:       f32                = -9.0,
    ibl_clouds:      f32                = -9.0,
    probe_captured:  bool               = false,
    probe_pos_cache: float3             = float3 { -999.0, -999.0, -999.0 },
    trans_sort:      TransDrawItem[>..] = [],

    // Per-frame CPU staging buffers & telemetry
    terrain_verts:             TerrainVertex[>..] = [],
    alpha_parts:               PartInstance[>..]  = [],
    add_parts:                 PartInstance[>..]  = [],
    part_upload:               PartInstance[>..]  = [],
    lights_cpu:                GpuLight[>..]      = [],
    decals_cpu:                GpuDecal[>..]      = [],
    decal_cursor:              i64                = 0,
    prev_vp:                   gfx::mat4          = gfx::mat4_identity,
    prev_jitter:               float2             = float2 { 0.0, 0.0 },
    taa_frame:                 i64                = 0,
    hist_flip:                 bool               = false,
    has_history:               bool               = false,
    breach_pine_id:            i64                = -1,
    skin_draw_ready:           bool               = false,
    skin_inst_count:           i64                = 1,
    skin_bones_each:           i64                = 32,
    last_draw_calls:           i64                = 0,
    last_lights:               i64                = 0,
    last_drawn:                i64                = 0,
    last_culled:               i64                = 0,
    last_shadow_culled:        i64                = 0,
    last_upload_count:         i64                = 0,
    last_gpu_indirect_batches: i64                = 0,
    last_gpu_stats:            gfx::FrameStats    = gfx::FrameStats { .. },
    // Startup PSO manifest and live frame telemetry. The manifest is loaded
    // through the same Renderer3D instance that owns the warmed G-buffer PSO.
    pso_manifest_loaded:       bool               = false,
    pso_manifest_rejected:     bool               = false,
    pso_manifest_entries:      i64                = 0,
    pso_manifest_hits:         i64                = 0,
    pso_manifest_misses:       i64                = 0,
    last_box_plan_us:          i64 = 0,
    last_work_plan_us:         i64 = 0,
    last_probe_encode_us:      i64 = 0,
    last_shadow_encode_us:     i64 = 0,
    work_counts:               i64[4] = [-1; 4],
    work_sum:                  u64 = 0,
    work_distinct:             i64 = 0,
    last_work_reused:          bool = false,
    last_work_ranges:          i64 = 0,
    last_frame_cpu_us:         i64                = 0,
    last_gpu_finish_us:        i64                = 0,
    last_vram_bytes:           i64                = 0,
    last_handle_count:         i64                = 0,
    svt_feedback_count:        i64                = 0,
    svt_uploaded_tiles:        i64                = 0,
    svt_upload_budget:         i64                = 0,
    svt_cache_hits:            i64                = 0,
    svt_cache_misses:          i64                = 0,
    svt_cache_evictions:       i64                = 0,
    // RHI capability truth captured from the live backend. Bits are queue
    // submit, fence wait, heap alias, bindless, command buffer, render
    // encoder, compute encoder, resource ownership, swapchain, indexed draw,
    // texture upload and post process in that order.
    rhi_backend_kind:          i32               = gfx::BACKEND_SDL_GPU,
    rhi_native_operation_mask: u32               = 0,
    rhi_native_probe_ok:       bool              = false,
    rhi_native_probe_failures: i64               = 0,
    rhi_native_swapchain_available: bool        = false,
    rhi_native_failure_code:   i32               = gfx::NATIVE_FAILURE_NONE,
    rhi_native_failure_count:  i64               = 0,
    rhi_native_frame_path:     bool              = false,
    native_scene_ready:        bool              = false,
    native_scene_owner:        i64               = 0,
    native_scene_pipeline:     u32               = 0,
    native_scene_compute_pipeline: u32           = 0,
    native_scene_mesh_pipeline: u32              = 0,
    native_scene_post_pipeline: u32              = 0,
    native_scene_buffer:       u32               = 0,
    native_scene_index_buffer: u32               = 0,
    native_scene_material_buffer: u32            = 0,
    native_scene_texture:      u32               = 0,
    native_scene_linear_texture: u32             = 0,
    native_scene_sampler:      u32               = 0,
    native_scene_target:       u32               = 0,
    native_scene_depth_target: u32               = 0,
    native_scene_texture_layers: i32             = 0,
    native_scene_texture_width: i32              = 0,
    native_scene_texture_height: i32             = 0,
    native_scene_texture_mips: i32               = 0,
    native_scene_linear_texture_width: i32       = 0,
    native_scene_linear_texture_height: i32      = 0,
    native_scene_linear_texture_mips: i32        = 0,
    native_scene_material_slots: i32             = 0,
    native_scene_cooked_index_count: i64         = 0,
    native_material_count: i32                  = 0,
    native_material_layers: i32[256]            = [-1; 256],
    native_material_normal_layers: i32[256]     = [-1; 256],
    native_material_roughness_layers: i32[256]  = [-1; 256],
    native_material_metallic_layers: i32[256]   = [-1; 256],
    native_material_ao_layers: i32[256]         = [-1; 256],
    native_material_emissive_layers: i32[256]   = [-1; 256],
    native_uploaded_image_layers: i32            = 0,
    native_scene_target_width: i32               = 0,
    native_scene_target_height: i32              = 0,
    native_scene_serial:       i64               = 0,
    native_scene_pass_mask:    u32               = 0,
    native_scene_pass_count:   i64               = 0,
    native_scene_vertex_count: i64               = 0,
    rhi_fallback_active:       bool              = true,
    rhi_caps:                  gfx::DeviceCaps   = gfx::DeviceCaps { .. },
    hiz_valid:                 bool               = false,
    hiz_vp:                    gfx::mat4          = gfx::mat4_identity,
    box_groups:                BoxGroup[>..] = [],
    box_commands:              gfx::IndexedIndirectDrawCmd[>..] = [],
    box_views:                 BoxView[9] = [BoxView { .. }; 9],
    box_indirect:              bool = false,
    last_box_multi_calls:      i64 = 0,
    last_box_multi_draws:      i64 = 0,
    far_groups:                BoxGroup[>..] = [],
    shadow_membership:         ShadowSpan[>..] = [],
    shadow_positions:          float3[>..] = [],
    shadow_faces:              ShadowFaces[64] = [ShadowFaces { .. }; 64],
    shadow_subsets:            ShadowSubset[2] = [ShadowSubset { .. }; 2],
    last_shadow_reduced:       i64 = 0,
    last_shadow_indices_saved: i64 = 0,
    last_shadow_extra_draws:   i64 = 0,
    far_boxes:                 u8[>..] = [],
    far_has_terrain:           bool = false,
    last_shadow_packed:        bool = false,
    last_far_reused:           bool = false,
    last_shadow_box_culled:    i64 = 0,
    last_probe_box_culled:     i64 = 0,
    csm_c2_frame:              i64                = -1,
    csm_c2_sun:                float3             = float3 { -9.0, -9.0, -9.0 },
    light_heap_idx:            i64[>..]           = [],
    light_heap_sc:             f32[>..]           = [],
    render_lights_scratch:     GpuLight[>..]      = [],
    render_pine_minst:         MeshInstance[>..]  = [],
    render_pine_batch:         MeshDrawBatch[>..] = [],
    render_empty_boxes:        BoxInstance[>..]   = [],
    empty_buf_scratch:         gfx::Buffer[>..]   = [],
    last_box_front_count:      i64                = 0,
    cull_boxes:                BoxInstance[>..]   = [],
    cull_cyls:                 BoxInstance[>..]   = [],
    cull_spheres:              BoxInstance[>..]   = [],
    cull_cones:                BoxInstance[>..]   = [],
    cull_shards:               BoxInstance[>..]   = [],
    cull_pines:                BoxInstance[>..]   = [],
    cull_grass:                BoxInstance[>..]   = [],
    cull_rocks:                BoxInstance[>..]   = [],
    cull_meshes:               MeshInstance[>..]  = [],
    cull_batches:              MeshDrawBatch[>..] = [],
    gpu_cursor:                i64                = 0,
    pending_burst:             bool               = false,
    burst_origin:              float3             = float3 { 0.0, 0.0, 0.0 },
    burst_speed:               f32                = 14.0,
    burst_count:               i64                = 0,
    ready:                     bool               = false,
    pso_warm_count:            i64                = 0,
    pso_warm_us:               i64                = 0,
    pso_warm_ok:               bool               = false,
    pso_artifact_validated:    bool               = false,
}

// --- Upgraded Built-In Primitive Meshes (Beveled Cubes, Smooth Cylinders, Organic Conifers!) ---

fn convert_mesh_to_simple(src: const geometry::MeshData&, verts: Vertex[>..]&, indices: u16[>..]&) {
    verts.clear();
    indices.clear();
    for v in src.verts {
        verts.push(Vertex { pos: v.pos, normal: v.normal });
    }
    for id in src.indices {
        indices.push(id as u16);
    }
}

fn build_cube(verts: Vertex[>..]&, indices: u16[>..]&) {
    // Subtle chamfered cube in [-1..1]^3: catches soft specular rim highlights on every architectural edge!
    var m = geometry::MeshData { .. };
    geometry::build_bevel_box(m, float3 { 1.0, 1.0, 1.0 }, 0.045, 1);
    // UV seams disappear in the simple layout. Share only byte-identical
    // position/normal pairs, preserving the index stream's triangle order.
    verts.clear();
    indices.clear();
    var remap: u16[>..] = [];
    for v in m.verts {
        let candidate: Vertex[1] = [Vertex { pos: v.pos, normal: v.normal }];
        var id = verts.len;
        for j in verts.len {
            if bytes_of(verts[j..j + 1]) == bytes_of(candidate) { id = j; break; }
        }
        if id == verts.len { verts.push(candidate[0]); }
        remap.push(id as u16);
    }
    for id in m.indices { indices.push(remap[id]); }
}

fn build_beveled_cylinder(verts: Vertex[>..]&, indices: u16[>..]&) {
    var m = geometry::MeshData { .. };
    geometry::build_cylinder(m, 1.0, 1.0, 1.0, 24, 0.045);
    convert_mesh_to_simple(m, verts, indices);
}

// Exact mechanical silhouettes for close-up robot views. World views
// retain the chamfered primitive meshes above.
fn build_exact_cube(verts: Vertex[>..]&, indices: u16[>..]&) {
    let axes: float3[3] = [
        float3 { 1.0, 0.0, 0.0 },
        float3 { 0.0, 1.0, 0.0 },
        float3 { 0.0, 0.0, 1.0 },
    ];
    for f in 6 {
        let sign: f32 = if f % 2 == 0 { 1.0 } else { -1.0 };
        let n = axes[f / 2] * float3 { sign, sign, sign };
        let u = axes[(f / 2 + 1) % 3] * float3 { sign, sign, sign };
        let v = cross(n, u);
        let base = verts.len as u16;
        let corners: float2[4] = [
            float2 { -1.0, -1.0 }, float2 { 1.0, -1.0 },
            float2 { 1.0, 1.0 }, float2 { -1.0, 1.0 },
        ];
        for c in corners {
            verts.push(Vertex {
                pos:    n + u * float3 { c.x, c.x, c.x } + v * float3 { c.y, c.y, c.y },
                normal: n,
            });
        }
        indices.append([base, base + 1, base + 2, base, base + 2, base + 3]);
    }
}

fn build_cylinder(verts: Vertex[>..]&, indices: u16[>..]&) {
    let segs:   i64 = 32; // Match the default physics cylinder hull.
    let two_pi: f32 = 6.2831853;
    for i in segs {
        let a0 = i * two_pi / segs;
        let a1 = (i + 1) * two_pi / segs;
        let c0 = cos(a0); let s0 = sin(a0);
        let c1 = cos(a1); let s1 = sin(a1);
        let base = verts.len as u16;
        verts.push(Vertex { pos: float3 { c0, -1.0, s0 }, normal: float3 { c0, 0.0, s0 } });
        verts.push(Vertex { pos: float3 { c1, -1.0, s1 }, normal: float3 { c1, 0.0, s1 } });
        verts.push(Vertex { pos: float3 { c1, 1.0, s1 }, normal: float3 { c1, 0.0, s1 } });
        verts.push(Vertex { pos: float3 { c0, 1.0, s0 }, normal: float3 { c0, 0.0, s0 } });
        indices.append([base, base + 2, base + 1, base, base + 3, base + 2]);
    }
    let top_c = verts.len as u16;
    verts.push(Vertex { pos: float3 { 0.0, 1.0, 0.0 }, normal: float3 { 0.0, 1.0, 0.0 } });
    for i in segs {
        let a = i * two_pi / segs;
        verts.push(Vertex { pos: float3 { cos(a), 1.0, sin(a) }, normal: float3 { 0.0, 1.0, 0.0 } });
    }
    for i in segs {
        let v1 = top_c + 1 + i as u16;
        let v2 = top_c + 1 + ((i + 1) % segs) as u16;
        indices.append([top_c, v2, v1]);
    }
    let bot_c = verts.len as u16;
    verts.push(Vertex { pos: float3 { 0.0, -1.0, 0.0 }, normal: float3 { 0.0, -1.0, 0.0 } });
    for i in segs {
        let a = i * two_pi / segs;
        verts.push(Vertex { pos: float3 { cos(a), -1.0, sin(a) }, normal: float3 { 0.0, -1.0, 0.0 } });
    }
    for i in segs {
        let v1 = bot_c + 1 + i as u16;
        let v2 = bot_c + 1 + ((i + 1) % segs) as u16;
        indices.append([bot_c, v1, v2]);
    }
}

// Unit UV sphere, with one vertex per pole and a shared meridian seam.
// Indices are absolute so this mesh can follow the cylinder in the same buffers.
fn build_sphere(verts: Vertex[>..]&, indices: u16[>..]&) {
    let segments: i64 = 32;
    let stacks:   i64 = 16;
    let pi:       f32 = 3.14159265;
    let top = verts.len as u16;
    let up = float3 { 0, 1, 0 };
    verts.push(Vertex { pos: up, normal: up });
    for j in 1..stacks {
        let phi = j * pi / stacks;
        let r = sin(phi);
        let y = cos(phi);
        for i in segments {
            let theta = i * (2.0 * pi) / segments;
            let n = float3 { r * cos(theta), y, r * sin(theta) };
            verts.push(Vertex { pos: n, normal: n });
        }
    }
    let bottom = verts.len as u16;
    verts.push(Vertex { pos: -up, normal: -up });
    let stride = segments as u16;
    for i in segments {
        let current = i as u16;
        let next = ((i + 1) % segments) as u16;
        indices.append([top, top + 1 + next, top + 1 + current]);
        for j in 0..(stacks - 2) {
            let ring = top + 1 + (j * segments) as u16;
            let a = ring + current;
            let b = ring + next;
            indices.append([a, b, a + stride, b, b + stride, a + stride]);
        }
        indices.append([bottom, bottom - stride + current, bottom - stride + next]);
    }
}

fn build_cone(verts: Vertex[>..]&, indices: u16[>..]&) {
    let segs:   i64 = 18;
    let tau:    f32 = 6.2831853;
    let five_f: f32 = 5.0;
    let sl:     f32 = 1.0 / sqrt(five_f);
    for i in segs {
        let a0 = (i as f32 / segs) * tau;
        let a1 = ((i + 1) as f32 / segs) * tau;
        let am = 0.5 * (a0 + a1);
        let c0 = cos(a0); let s0 = sin(a0);
        let c1 = cos(a1); let s1 = sin(a1);
        let cm = cos(am); let sm = sin(am);
        let b = verts.len as u16;
        verts.push(Vertex { pos: float3 { c0, -1.0, s0 }, normal: float3 { c0 * 2.0 * sl, sl, s0 * 2.0 * sl } });
        verts.push(Vertex { pos: float3 { c1, -1.0, s1 }, normal: float3 { c1 * 2.0 * sl, sl, s1 * 2.0 * sl } });
        verts.push(Vertex { pos: float3 { 0.0, 1.0, 0.0 }, normal: float3 { cm * 2.0 * sl, sl, sm * 2.0 * sl } });
        indices.append([b, b + 2, b + 1]);
    }
    let bot_c = verts.len as u16;
    verts.push(Vertex { pos: float3 { 0.0, -1.0, 0.0 }, normal: float3 { 0.0, -1.0, 0.0 } });
    for i in segs {
        let a0 = (i as f32 / segs) * tau;
        let a1 = ((i + 1) as f32 / segs) * tau;
        let b = verts.len as u16;
        verts.push(Vertex { pos: float3 { cos(a0), -1.0, sin(a0) }, normal: float3 { 0.0, -1.0, 0.0 } });
        verts.push(Vertex { pos: float3 { cos(a1), -1.0, sin(a1) }, normal: float3 { 0.0, -1.0, 0.0 } });
        indices.append([bot_c, b, b + 1]);
    }
}

fn build_shard_mesh(verts: Vertex[>..]&, indices: u16[>..]&) {
    // High-craft jagged 20-face fractured reinforced-concrete slab & masonry rubble chunk
    let shard_obj = """
v  0.08  1.06  0.14
v  0.98  0.42  0.52
v  1.04 -0.18  0.12
v  0.66 -0.78  0.84
v -0.18 -1.04  0.62
v -0.94 -0.52  0.34
v -1.06  0.16 -0.18
v -0.58  0.74 -0.72
v  0.32  0.62 -0.94
v  0.78 -0.26 -0.76
v -0.14 -0.88 -0.68
v -0.64 -0.18 -0.88
f 1 2 3
f 1 3 4
f 1 4 5
f 1 5 6
f 1 6 7
f 1 7 8
f 1 8 9
f 1 9 2
f 2 9 10
f 2 10 3
f 3 10 4
f 4 10 11
f 4 11 5
f 5 11 6
f 6 11 12
f 6 12 7
f 7 12 8
f 8 12 9
f 9 12 10
f 10 12 11
""";
    var md = mesh_obj::MeshData { .. };
    let ok = mesh_obj::parse_obj(shard_obj, md);
    assert(ok && md.positions.len > 0);
    for i in md.positions.len {
        verts.push(Vertex { pos: md.positions[i], normal: md.normals[i] });
    }
    for id in md.indices {
        indices.push(id as u16);
    }
}

fn build_pine_crown(verts: Vertex[>..]&, indices: u16[>..]&) {
    // Organic multi-cluster spruce/pine canopy mapped into [-1..1] box extents (replaces stacked cones!)
    var m = geometry::MeshData { .. };
    geometry::build_organic_foliage(m, 1.0, 2.0, true, 77);
    verts.clear();
    indices.clear();
    for v in m.verts {
        verts.push(Vertex { pos: float3 { v.pos.x, v.pos.y - 1.0, v.pos.z }, normal: v.normal });
    }
    for id in m.indices { indices.push(id as u16); }
}

fn build_boulder(verts: Vertex[>..]&, indices: u16[>..]&) {
    var m = geometry::MeshData { .. };
    geometry::build_sculpted_rock(m, float3 { 1.0, 0.92, 1.0 }, 29);
    convert_mesh_to_simple(m, verts, indices);
}

fn build_grass_tuft(verts: Vertex[>..]&, indices: u16[>..]&) {
    // 16-blade multi-height organic curving wild grass & dry meadow clump
    let blades: i64 = 16;
    let tau:    f32 = 6.2831853;
    for i in blades {
        let ang = (i as f32 / blades) * tau + ((i * 17) % 10) * 0.04;
        let rad = 0.08 + ((i * 23) % 10) * 0.032;
        let ox = cos(ang * 1.7) * rad;
        let oz = sin(ang * 1.7) * rad;
        let tx = cos(ang) * (0.10 + ((i * 13) % 5) * 0.015);
        let tz = sin(ang) * (0.10 + ((i * 13) % 5) * 0.015);
        let lean = 0.24 + ((i * 29) % 10) * 0.055;
        let bx = -sin(ang) * lean;
        let bz = cos(ang) * lean;
        let h_top = 0.36 + ((i * 37) % 10) * 0.082;
        let nrm = normalize(float3 { -sin(ang) * 0.38, 0.90, cos(ang) * 0.38 });
        let b = verts.len as u16;
        verts.push(Vertex { pos: float3 { ox - tx, -1.0, oz - tz }, normal: nrm });
        verts.push(Vertex { pos: float3 { ox + tx, -1.0, oz + tz }, normal: nrm });
        verts.push(Vertex { pos: float3 { ox + bx * 0.42 + tx * 0.55, -0.18 + h_top * 0.28, oz + bz * 0.42 + tz * 0.55 }, normal: nrm });
        verts.push(Vertex { pos: float3 { ox + bx * 0.42 - tx * 0.55, -0.18 + h_top * 0.28, oz + bz * 0.42 - tz * 0.55 }, normal: nrm });
        verts.push(Vertex { pos: float3 { ox + bx, h_top, oz + bz }, normal: float3 { 0.0, 1.0, 0.0 } });
        indices.append([b, b + 1, b + 2, b, b + 2, b + 3, b + 3, b + 2, b + 4]);
        indices.append([b, b + 2, b + 1, b, b + 3, b + 2, b + 3, b + 4, b + 2]);
    }
}

fn push_skinned_tube(verts: SkinnedVertex[>..]&, indices: u16[>..]&,
                     bone0: u8, bone1: u8, r0: f32, r1: f32, y0: f32, y1: f32,
                     col0: u8[4], col1: u8[4]) {
    let segs:  i64 = 12;
    let rings: i64 = 4;
    let tau:   f32 = 6.2831853;
    let base = verts.len as u16;
    for ri in rings + 1 {
        let t = ri as f32 / rings;
        let y = y0 + (y1 - y0) * t;
        let r = r0 + (r1 - r0) * t;
        let w1 = clamp((t - 0.15) / 0.70, 0.0, 1.0);
        let w0 = 1.0 - w1;
        let col = if t < 0.65 { col0 } else { col1 };
        for si in segs {
            let a = (si as f32 / segs) * tau;
            let ca = cos(a); let sa = sin(a);
            verts.push(SkinnedVertex {
                pos:     float3 { ca * r, y, sa * r },
                normal:  float3 { ca, 0.0, sa },
                color:   col,
                joints:  [bone0, bone1, 0, 0],
                weights: float4 { w0, w1, 0.0, 0.0 },
            });
        }
    }
    for ri in rings {
        let r_a = base + (ri * segs) as u16;
        let r_b = base + ((ri + 1) * segs) as u16;
        for si in segs {
            let sn = (si + 1) % segs;
            let a = r_a + si as u16;
            let b = r_a + sn as u16;
            let c = r_b + si as u16;
            let d = r_b + sn as u16;
            indices.append([a, c, b, b, c, d]);
        }
    }
}

fn push_skinned_capsule(verts: SkinnedVertex[>..]&, indices: u16[>..]&,
                        bone: u8, p0: float3, p1: float3, r0: f32, r1: f32, col: u8[4]) {
    let diff = p1 - p0;
    let dlen = max(0.001, length(diff));
    let axis = diff / float3 { dlen, dlen, dlen };
    let up_ref = if abs(axis.y) < 0.9 { float3 { 0.0, 1.0, 0.0 } } else { float3 { 1.0, 0.0, 0.0 } };
    let u = normalize(cross(up_ref, axis));
    let v = cross(axis, u);
    let segs: i64 = 10;
    let tau:  f32 = 6.2831853;
    let base = verts.len as u16;
    for ri in 2 {
        let ctr = if ri == 0 { p0 } else { p1 };
        let r = if ri == 0 { r0 } else { r1 };
        for si in segs {
            let a = (si as f32 / segs) * tau;
            let nrm = normalize(u * float3 { cos(a), cos(a), cos(a) } + v * float3 { sin(a), sin(a), sin(a) });
            verts.push(SkinnedVertex {
                pos:    ctr + nrm * float3 { r, r, r },
                normal: nrm, color: col,
                joints: [bone, 0, 0, 0], weights: float4 { 1.0, 0.0, 0.0, 0.0 },
            });
        }
    }
    let tip0 = verts.len as u16;
    verts.push(SkinnedVertex {
        pos:    p0 - axis * float3 { r0 * 0.75, r0 * 0.75, r0 * 0.75 },
        normal: float3 { -axis.x, -axis.y, -axis.z }, color: col,
        joints: [bone, 0, 0, 0], weights: float4 { 1.0, 0.0, 0.0, 0.0 },
    });
    let tip1 = verts.len as u16;
    verts.push(SkinnedVertex {
        pos:    p1 + axis * float3 { r1 * 0.85, r1 * 0.85, r1 * 0.85 },
        normal: axis, color: col,
        joints: [bone, 0, 0, 0], weights: float4 { 1.0, 0.0, 0.0, 0.0 },
    });
    let r_b = base + segs as u16;
    for si in segs {
        let sn = (si + 1) % segs;
        let a = base + si as u16; let b = base + sn as u16;
        let c = r_b + si as u16; let d = r_b + sn as u16;
        indices.append([a, c, b, b, c, d, tip0, a, b, tip1, d, c]);
    }
}

fn push_gloved_hand(verts: SkinnedVertex[>..]&, indices: u16[>..]&, bone: u8, thumb_sign: f32) {
    let glove: u8[4] = [44, 46, 48, MAT_TAG_FABRIC];
    let knuck: u8[4] = [32, 34, 38, MAT_TAG_STEEL];
    push_skinned_capsule(verts, indices, bone, float3 { 0.0, 0.00, 0.00 }, float3 { 0.0, 0.088, 0.008 }, 0.044, 0.040, glove);
    push_skinned_capsule(verts, indices, bone, float3 { -0.026, 0.078, 0.026 }, float3 { 0.026, 0.078, 0.026 }, 0.014, 0.014, knuck);
    for fi in 4 {
        let fx = -0.027 + fi * 0.018;
        let flen = if fi == 1 || fi == 2 { 0.052 } else { 0.044 };
        let k0 = float3 { fx, 0.082, 0.012 };
        let k1 = float3 { fx, 0.082 + flen * 0.52, -0.022 };
        let k2 = float3 { fx, 0.082 + flen * 0.16, -0.048 };
        push_skinned_capsule(verts, indices, bone, k0, k1, 0.010, 0.0088, glove);
        push_skinned_capsule(verts, indices, bone, k1, k2, 0.0088, 0.0072, glove);
    }
    let t0 = float3 { thumb_sign * 0.036, 0.030, 0.004 };
    let t1 = float3 { thumb_sign * 0.044, 0.068, -0.024 };
    let t2 = float3 { thumb_sign * 0.016, 0.086, -0.036 };
    push_skinned_capsule(verts, indices, bone, t0, t1, 0.012, 0.010, glove);
    push_skinned_capsule(verts, indices, bone, t1, t2, 0.010, 0.0085, glove);
}

fn build_fps_arms(verts: SkinnedVertex[>..]&, indices: u16[>..]&) {
    let sleeve: u8[4] = [66, 76, 56, MAT_TAG_FABRIC];
    let cuff:   u8[4] = [44, 48, 42, MAT_TAG_FABRIC];
    push_skinned_tube(verts, indices, 0, 1, 0.064, 0.056, 0.0, 0.28, sleeve, sleeve);
    push_skinned_tube(verts, indices, 1, 2, 0.054, 0.044, 0.0, 0.27, sleeve, cuff);
    push_gloved_hand(verts, indices, 2, -1.0);
    push_skinned_tube(verts, indices, 3, 4, 0.064, 0.056, 0.0, 0.28, sleeve, sleeve);
    push_skinned_tube(verts, indices, 4, 5, 0.054, 0.044, 0.0, 0.27, sleeve, cuff);
    push_gloved_hand(verts, indices, 5, 1.0);
}

// --- Arbitrary Custom Mesh Pool & PBR Texture Array Helpers ---

fn register_mesh(r: Renderer3D&, mesh: const geometry::MeshData&) -> i64 {
    if !r.ready || mesh.verts.len == 0 || mesh.indices.len == 0 { return -1; }
    for i in MAX_CUSTOM_MESHES {
        if !r.custom_meshes[i].used {
            // Native backends upload the cooked ranges into its own frame buffers.
            let direct = r.rhi_native_frame_path;
            let vb = if direct { gfx::Buffer { 0 } } else { gfx::vertex_buffer(bytes_of(mesh.verts)) };
            let ib = if direct { gfx::Buffer { 0 } } else { gfx::index_buffer(bytes_of(mesh.indices)) };
            if !direct && (vb.id == 0 || ib.id == 0) {
                if vb.id != 0 { gfx::release(vb); }
                if ib.id != 0 { gfx::release(ib); }
                return -1;
            }
            let geometry_offset = r.native_mesh_geometry.len;
            let vertex_bytes = bytes_of(mesh.verts);
            let index_bytes = bytes_of(mesh.indices);
            r.native_mesh_geometry.append(vertex_bytes);
            r.native_mesh_geometry.append(index_bytes);
            r.custom_meshes[i] = CustomMesh {
                vb:                  vb,
                ib:                  ib,
                native_geometry_offset: geometry_offset,
                native_geometry_bytes:  vertex_bytes.len + index_bytes.len,
                native_vertex_count:    mesh.verts.len,
                native_index_count:     mesh.indices.len,
                index_count:         mesh.indices.len,
                aabb_min:            mesh.aabb_min,
                aabb_max:            mesh.aabb_max,
                used:                true,
            };
            return i;
        }
    }
    return -1;
}

fn release_mesh(r: Renderer3D&, id: i64) {
    if id < 0 || id >= MAX_CUSTOM_MESHES || !r.custom_meshes[id].used { return; }
    invalidate_probe_mesh(r, id);
    if r.custom_meshes[id].borrowed {
        // The deformation slot owns both buffers. Retire the owner before
        // this mesh ID can be reused for another allocation.
        for si in MAX_DEFORM_SLOTS {
            if r.ue5_deforms[si].used && r.ue5_deforms[si].mesh_id == id &&
               r.ue5_deforms[si].pipe.dst_vb.id == r.custom_meshes[id].vb.id {
                ue5_gpu::deform_gpu_shutdown(r.ue5_deforms[si].pipe);
                r.ue5_deforms[si] = DeformSlot { .. };
                break;
            }
        }
    } else {
        if r.custom_meshes[id].vb.id != 0 { gfx::release(r.custom_meshes[id].vb); }
        if r.custom_meshes[id].ib.id != 0 { gfx::release(r.custom_meshes[id].ib); }
    }
    r.custom_meshes[id] = CustomMesh { .. };
}

fn clear_custom_meshes(r: Renderer3D&) {
    for i in MAX_CUSTOM_MESHES {
        if r.custom_meshes[i].used { release_mesh(r, i); }
    }
    r.native_mesh_geometry.clear();
    r.breach_pine_id = -1;
}

fn material_mip_error(r: const Renderer3D&, code: const u8[:], layer: i64, mip: i64) -> bool {
    print("backend=", r.rhi_backend_kind, " operation=material_mips code=", code,
          " layer=", layer, " mip=", mip,
          " quality=renderer_unavailable performance=stopped resource_correctness=shutdown");
    return false;
}

// Render four layers at a time through a separate RGBA8 scratch image.
// The packed 2x2 layout bounds transient storage at 4 MiB. Each copy pass
// completes in command order before the next dispatch reads that mip.
fn build_material_mips(r: const Renderer3D&, first: i64, count: i64) -> bool {
    if !managed_operation_allowed(r, "material_mips") { return false; }
    if count < 1 || count > TEX_ARRAY_LAYERS || first < 0 || first > TEX_ARRAY_LAYERS - count ||
       r.tex_array.id == 0 || r.nearest_clamp.id == 0 {
        return material_mip_error(r, "invalid_source", first, 0);
    }
    let pipeline = gfx::compute_pipeline(embed_shader("comp", shaders_texgen::MATERIAL_MIP_CS));
    if pipeline.id == 0 { return material_mip_error(r, "pipeline", first, 0); }
    defer gfx::release(pipeline);
    let columns: i64 = min(2, count);
    let rows: i64 = min(2, (count + 1) / 2);
    let scratch = gfx::texture2d(columns * (TEX_ARRAY_SIZE / 2), rows * (TEX_ARRAY_SIZE / 2),
                                 gfx::RGBA8, gfx::COMPUTE_WRITE | gfx::SAMPLED);
    if scratch.id == 0 { return material_mip_error(r, "scratch", first, 0); }
    defer gfx::release(scratch);
    let empty: gfx::Buffer[>..] = [];
    let dst: gfx::ComputeTexTarget[1] = [gfx::ComputeTexTarget { tex: scratch, cycle: false }];
    for batch in (count + 3) / 4 {
        let base = first + batch * 4;
        let layers = min(4, count - batch * 4);
        var mip: i64 = 1;
        var edge: i64 = TEX_ARRAY_SIZE / 2;
        while edge > 0 {
            if !gfx::begin_compute_targets(empty, dst[..]) {
                return material_mip_error(r, "compute", base, mip);
            }
            gfx::bind(pipeline);
            gfx::bind_texture(gfx::COMPUTE, 0, r.tex_array, r.nearest_clamp);
            gfx::uniforms(gfx::COMPUTE, 0, TexGenUBO { info: float4 { edge, mip - 1, base, columns } });
            gfx::dispatch((edge + 7) / 8, (edge + 7) / 8, layers);
            gfx::end_compute();
            if !gfx::begin_copy_batch() { return material_mip_error(r, "batch", base, mip); }
            for i in layers {
                let src = gfx::Region { x: (i % columns * edge) as i32, y: (i / columns * edge) as i32,
                                        w: edge as i32, h: edge as i32, d: 1 };
                let target = gfx::Region { mip: mip as i32, layer: (base + i) as i32 };
                if !gfx::copy_texture(scratch, src, r.tex_array, target) {
                    gfx::end_copy_batch();
                    return material_mip_error(r, "copy", base + i, mip);
                }
            }
            gfx::end_copy_batch();
            mip += 1;
            edge /= 2;
        }
    }
    return true;
}

// Upload a 1024x1024 RGBA8 image into one slice of `r.tex_array` and rebuild mipmaps.
fn upload_texture_layer(r: Renderer3D&, layer: i32, rgba_pixels: const u8[:]) -> bool {
    if !r.ready || r.tex_array.id == 0 || layer < 0 || layer >= TEX_ARRAY_LAYERS { return false; }
    let expect: i64 = (TEX_ARRAY_SIZE as i64) * TEX_ARRAY_SIZE * 4;
    if rgba_pixels.len != expect { return false; }
    if !managed_operation_allowed(r, "upload_texture_layer") { return false; }
    if !gfx::update_texture(r.tex_array, gfx::Region { mip: 0, layer: layer }, rgba_pixels) { return false; }
    if !build_material_mips(r, layer, 1) {
        // The base has changed. Never draw using a partly rebuilt chain.
        shutdown(r);
        return false;
    }
    invalidate_probe(r);
    return true;
}

// Upload a 512x512 RGBA8 typography/signage/livery canvas into `r.decal_array` slot (0..31) with full mipmaps!
fn upload_decal_layer(r: Renderer3D&, slot: i32, rgba_pixels: const u8[:]) -> bool {
    if !r.ready || r.decal_array.id == 0 || slot < 0 || slot >= DECAL_ARRAY_LAYERS { return false; }
    let expect: i64 = (DECAL_ARRAY_SIZE as i64) * DECAL_ARRAY_SIZE * 4;
    if rgba_pixels.len != expect { return false; }
    let ok = gfx::update_texture(r.decal_array, gfx::Region { mip: 0, layer: slot }, rgba_pixels);
    if ok { gfx::generate_mips(r.decal_array); invalidate_probe(r); }
    return ok;
}

// Mark the local 6-face 3D reflection probe dirty so the next frame recaptures the live 3D scene into env_cube/PMREM!
fn invalidate_probe(r: Renderer3D&) {
    r.ibl_baked = false;
    r.probe_captured = false;
}

// Exact cubemap face view-projection matching Vulkan/Metal/OpenGL hardware cubemap lookup (`SKY_CUBE_FS::cube_dir`).
fn cube_face_vp(eye: float3, face: i64, near_z: f32, far_z: f32) -> gfx::mat4 {
    var fwd = float3 { 1.0, 0.0, 0.0 };
    var right = float3 { 0.0, 0.0, -1.0 };
    var up = float3 { 0.0, 1.0, 0.0 };
    if face == 1 {
        fwd = float3 { -1.0, 0.0, 0.0 }; right = float3 { 0.0, 0.0, 1.0 }; up = float3 { 0.0, 1.0, 0.0 };
    } else if face == 2 {
        fwd = float3 { 0.0, 1.0, 0.0 }; right = float3 { 1.0, 0.0, 0.0 }; up = float3 { 0.0, 0.0, -1.0 };
    } else if face == 3 {
        fwd = float3 { 0.0, -1.0, 0.0 }; right = float3 { 1.0, 0.0, 0.0 }; up = float3 { 0.0, 0.0, 1.0 };
    } else if face == 4 {
        fwd = float3 { 0.0, 0.0, 1.0 }; right = float3 { 1.0, 0.0, 0.0 }; up = float3 { 0.0, 1.0, 0.0 };
    } else if face == 5 {
        fwd = float3 { 0.0, 0.0, -1.0 }; right = float3 { -1.0, 0.0, 0.0 }; up = float3 { 0.0, 1.0, 0.0 };
    }
    let a = far_z / (far_z - near_z);
    let b = -(near_z * far_z) / (far_z - near_z);
    return gfx::mat4 {
        c0: float4 { right.x, up.x, fwd.x * a, fwd.x },
        c1: float4 { right.y, up.y, fwd.y * a, fwd.y },
        c2: float4 { right.z, up.z, fwd.z * a, fwd.z },
        c3: float4 { -dot(right, eye), -dot(up, eye), -dot(fwd, eye) * a + b, -dot(fwd, eye) },
    };
}

// --- Render Targets & Lifecycle Management (100% Zero-Leak Accounting!) ---

fn release_buf(b: gfx::Buffer&) {
    if b.id != 0 { gfx::release(b); b = gfx::Buffer { 0 }; }
}
fn release_tex(t: gfx::Texture&) {
    if t.id != 0 { gfx::release(t); t = gfx::Texture { 0 }; }
}
fn release_samp(s: gfx::Sampler&) {
    if s.id != 0 { gfx::release(s); s = gfx::Sampler { 0 }; }
}
fn release_pipe(p: gfx::Pipeline&) {
    if p.id != 0 { gfx::release(p); p = gfx::Pipeline { 0 }; }
}
fn release_cpipe(p: gfx::ComputePipeline&) {
    if p.id != 0 { gfx::release(p); p = gfx::ComputePipeline { 0 }; }
}

fn mk_rt(w: i32, h: i32) -> gfx::Texture {
    return gfx::texture(gfx::TextureDesc {
        format: gfx::RGBA16F, usage: gfx::SAMPLED | gfx::COLOR_TARGET,
        width:  max(1, w), height: max(1, h),
    });
}

// Build the bounded identity used by k-gfx's validated shader and PSO path.
// The embedded source remains the backend input for SDL_GPU compatibility, but
// no pipeline is created unless its stage, byte hash, SHA-256 digest and active
// backend format all agree with this record.
fn shader_artifact_for(code: const u8[:], stage: i32) -> gfx::ShaderArtifact {
    gfx::ShaderArtifact {
        format: gfx::shader_format_active(),
        stage: stage,
        entry_hash: gfx::artifact_hash("main"),
        byte_len: code.len,
        byte_hash: gfx::artifact_hash(code),
        byte_digest: gfx::artifact_digest256(code),
        ..
    }
}

fn safe_normalize(v: float3, fallback: float3) -> float3 {
    let l2 = dot(v, v);
    if !is_finite(l2) || l2 <= 1.0e-12 { return fallback; }
    let inv = 1.0 / sqrt(l2);
    return float3 { v.x * inv, v.y * inv, v.z * inv };
}

fn rt_handles_valid(r: const Renderer3D&) -> bool {
    return r.hdr_direct.id != 0 && r.gbuf_norm_rough.id != 0 && r.gbuf_alb_metal.id != 0
        && r.gbuf_vel_extra.id != 0 && r.hdr_depth.id != 0 && r.hdr_lit.id != 0
        && r.hdr_hist_a.id != 0 && r.hdr_hist_b.id != 0 && r.dof_tex.id != 0
        && r.gtao_tex.id != 0 && r.gtao_tmp.id != 0 && r.gi_raw.id != 0 && r.ssr_raw.id != 0
        && r.gi_tmp.id != 0 && r.ssr_tmp.id != 0 && r.gi_hist_a.id != 0 && r.gi_hist_b.id != 0
        && r.ssr_hist_a.id != 0 && r.ssr_hist_b.id != 0 && r.ssr_hdr_pyr.id != 0
        && r.bloom_0.id != 0 && r.bloom_1.id != 0 && r.bloom_2.id != 0
        && r.bloom_3.id != 0 && r.bloom_4.id != 0 && r.bloom_up_3.id != 0
        && r.bloom_up_2.id != 0 && r.bloom_up_1.id != 0 && r.bloom_up_0.id != 0;
}

fn core_handles_valid(r: const Renderer3D&) -> bool {
    return r.cube_vb.id != 0 && r.cube_ib.id != 0 && r.cyl_vb.id != 0 && r.cyl_ib.id != 0
        && r.cone_vb.id != 0 && r.cone_ib.id != 0 && r.shard_vb.id != 0 && r.shard_ib.id != 0
        && r.pine_vb.id != 0 && r.pine_ib.id != 0 && r.grass_vb.id != 0 && r.grass_ib.id != 0
        && r.rock_vb.id != 0 && r.rock_ib.id != 0 && r.inst_vb.id != 0 && r.cyl_inst_vb.id != 0
        && r.cone_inst_vb.id != 0 && r.shard_inst_vb.id != 0 && r.pine_inst_vb.id != 0
        && r.grass_inst_vb.id != 0 && r.rock_inst_vb.id != 0 && r.mesh_inst_vb.id != 0
        && r.terrain_vb.id != 0 && r.terrain_ib.id != 0 && r.outer_vb.id != 0 && r.outer_ib.id != 0
        && r.part_vb.id != 0 && r.part_ib.id != 0 && r.part_inst_vb.id != 0 && r.gpu_part_buf.id != 0
        && r.mat_buf.id != 0 && r.light_buf.id != 0 && r.decal_buf.id != 0 && r.bone_buf.id != 0
        && r.cluster_buf.id != 0 && r.gpu_cull_src_buf.id != 0 && r.gpu_cull_dst_vb.id != 0
        && r.gpu_indirect_cmd_buf.id != 0 && r.skin_vb.id != 0 && r.skin_ib.id != 0
        && r.texgen_pipe.id != 0 && r.brdf_pipe.id != 0 && r.sky_cube_pipe.id != 0
        && r.irrad_pipe.id != 0 && r.pmrem_pipe.id != 0 && r.sky_pipe.id != 0
        && r.box_shadow_p.id != 0 && r.mesh_shadow_p.id != 0 && r.mesh_cutout_shadow_p.id != 0
        && r.terr_shadow_p.id != 0 && r.pbr_pipe.id != 0 && r.wire_pipe.id != 0
        && r.mesh_pbr_pipe.id != 0 && r.mesh_cutout_pipe.id != 0 && r.mesh_wire_pipe.id != 0
        && r.mesh_trans_pipe.id != 0 && r.probe_mesh_pipe.id != 0 && r.probe_box_pipe.id != 0
        && r.probe_terr_pipe.id != 0 && r.skin_pipe.id != 0 && r.terrain_pipe.id != 0
        && r.terrain_wire.id != 0 && r.part_alpha.id != 0 && r.part_add.id != 0
        && r.gpu_part_pipe.id != 0 && r.gpu_part_comp.id != 0 && r.froxel_inj_comp.id != 0
        && r.froxel_acc_comp.id != 0 && r.cluster_comp.id != 0 && r.hiz_copy_comp.id != 0
        && r.hiz_down_comp.id != 0 && r.gpu_cull_comp.id != 0 && r.gtao_pipe.id != 0
        && r.gi_ssr_pipe.id != 0 && r.denoise_pipe.id != 0 && r.deferred_pipe.id != 0
        && r.taa_pipe.id != 0 && r.dof_pipe.id != 0 && r.bloom_down_pipe.id != 0
        && r.bloom_up_pipe.id != 0 && r.tonemap_pipe.id != 0
        && r.csm_c0.id != 0 && r.csm_c1.id != 0 && r.csm_c2.id != 0 && r.spot_shadow.id != 0
        && r.brdf_lut.id != 0 && r.env_cube.id != 0 && r.irrad_cube.id != 0 && r.prefilter_cube.id != 0
        && r.froxel_scatter.id != 0 && r.froxel_accum.id != 0 && r.hiz_tex.id != 0
        && r.tex_array.id != 0 && r.decal_array.id != 0 && r.probe_depth.id != 0
        && r.linear_clamp.id != 0 && r.nearest_clamp.id != 0 && r.linear_repeat.id != 0
        && r.decal_sampler.id != 0;
}

fn release_targets(r: Renderer3D&) {
    release_tex(r.hdr_direct);
    release_tex(r.gbuf_norm_rough);
    release_tex(r.gbuf_alb_metal);
    release_tex(r.gbuf_vel_extra);
    release_tex(r.hdr_depth);
    release_tex(r.hdr_hist_a);
    release_tex(r.hdr_hist_b);
    release_tex(r.gi_hist_a);
    release_tex(r.gi_hist_b);
    release_tex(r.ssr_hist_a);
    release_tex(r.ssr_hist_b);
    release_tex(r.ssr_hdr_pyr);
    // Transient frame RTs are owned and aliased inside `r.live_rdg` — release pool once & clear borrowed handles!
    rdg_runtime::shutdown(r.live_rdg);
    r.hdr_lit = gfx::Texture { 0 };
    r.dof_tex = gfx::Texture { 0 };
    r.gtao_tex = gfx::Texture { 0 };
    r.gtao_tmp = gfx::Texture { 0 };
    r.gi_raw = gfx::Texture { 0 };
    r.ssr_raw = gfx::Texture { 0 };
    r.gi_tmp = gfx::Texture { 0 };
    r.ssr_tmp = gfx::Texture { 0 };
    r.bloom_0 = gfx::Texture { 0 };
    r.bloom_1 = gfx::Texture { 0 };
    r.bloom_2 = gfx::Texture { 0 };
    r.bloom_3 = gfx::Texture { 0 };
    r.bloom_4 = gfx::Texture { 0 };
    r.bloom_up_3 = gfx::Texture { 0 };
    r.bloom_up_2 = gfx::Texture { 0 };
    r.bloom_up_1 = gfx::Texture { 0 };
    r.bloom_up_0 = gfx::Texture { 0 };
    r.rt_w = 0;
    r.rt_h = 0;
    r.rt_int_w = 0;
    r.rt_int_h = 0;
    r.has_history = false;
}

fn ensure_targets(r: Renderer3D&, w: i64, h: i64, scale: f32 = 1.0) {
    if w < 1 || h < 1 { return; }
    let sc = clamp(scale, 0.5, 1.0);
    let iw_i64 = if sc >= 0.99 { w } else { max(64, round(w * sc) as i64) };
    let ih_i64 = if sc >= 0.99 { h } else { max(64, round(h * sc) as i64) };
    if r.rt_w == w && r.rt_h == h && r.rt_int_w == iw_i64 && r.rt_int_h == ih_i64 && rt_handles_valid(r) { return; }

    release_targets(r);

    r.rt_w = w;
    r.rt_h = h;
    r.rt_int_w = iw_i64;
    r.rt_int_h = ih_i64;
    r.has_history = false;

    let wi = w as i32;
    let hi = h as i32;
    let iwi = iw_i64 as i32;
    let ihi = ih_i64 as i32;
    let ihw = max(1, iwi / 2);
    let ihh = max(1, ihi / 2);

    // Persistent cross-frame / G-Buffer textures
    r.hdr_direct = mk_rt(iwi, ihi);
    r.gbuf_norm_rough = mk_rt(iwi, ihi);
    r.gbuf_alb_metal = mk_rt(iwi, ihi);
    r.gbuf_vel_extra = mk_rt(iwi, ihi);
    r.hdr_depth = gfx::depth_target(iw_i64, ih_i64);
    r.hdr_hist_a = mk_rt(wi, hi);
    r.hdr_hist_b = mk_rt(wi, hi);
    r.gi_hist_a = mk_rt(iwi, ihi);
    r.gi_hist_b = mk_rt(iwi, ihi);
    r.ssr_hist_a = mk_rt(iwi, ihi);
    r.ssr_hist_b = mk_rt(iwi, ihi);
    r.ssr_hdr_pyr = gfx::texture(gfx::TextureDesc {
        format: gfx::RGBA16F, usage: gfx::SAMPLED | gfx::COLOR_TARGET,
        width:  max(1, ihw), height: max(1, ihh), mips: 5,
    });

    // Live Single-Source-of-Truth RDG Transient Pool: aliases 17 logical RTs onto minimal physical GPU slots!
    if rdg_runtime::compile_live_render3d_pool(r.live_rdg, wi, hi, iwi, ihi, r.live_rdg_ids, rdg_graph::QUALITY_DESKTOP) {
        r.gtao_tex = rdg_runtime::get_texture(r.live_rdg, r.live_rdg_ids.gtao_tex);
        r.gtao_tmp = rdg_runtime::get_texture(r.live_rdg, r.live_rdg_ids.gtao_tmp);
        r.gi_raw = rdg_runtime::get_texture(r.live_rdg, r.live_rdg_ids.gi_raw);
        r.ssr_raw = rdg_runtime::get_texture(r.live_rdg, r.live_rdg_ids.ssr_raw);
        r.gi_tmp = rdg_runtime::get_texture(r.live_rdg, r.live_rdg_ids.gi_tmp);
        r.ssr_tmp = rdg_runtime::get_texture(r.live_rdg, r.live_rdg_ids.ssr_tmp);
        r.hdr_lit = rdg_runtime::get_texture(r.live_rdg, r.live_rdg_ids.hdr_lit);
        r.dof_tex = rdg_runtime::get_texture(r.live_rdg, r.live_rdg_ids.dof_tex);
        r.bloom_0 = rdg_runtime::get_texture(r.live_rdg, r.live_rdg_ids.bloom_0);
        r.bloom_1 = rdg_runtime::get_texture(r.live_rdg, r.live_rdg_ids.bloom_1);
        r.bloom_2 = rdg_runtime::get_texture(r.live_rdg, r.live_rdg_ids.bloom_2);
        r.bloom_3 = rdg_runtime::get_texture(r.live_rdg, r.live_rdg_ids.bloom_3);
        r.bloom_4 = rdg_runtime::get_texture(r.live_rdg, r.live_rdg_ids.bloom_4);
        r.bloom_up_3 = rdg_runtime::get_texture(r.live_rdg, r.live_rdg_ids.bloom_up_3);
        r.bloom_up_2 = rdg_runtime::get_texture(r.live_rdg, r.live_rdg_ids.bloom_up_2);
        r.bloom_up_1 = rdg_runtime::get_texture(r.live_rdg, r.live_rdg_ids.bloom_up_1);
        r.bloom_up_0 = rdg_runtime::get_texture(r.live_rdg, r.live_rdg_ids.bloom_up_0);
    }
    if !rt_handles_valid(r) {
        release_targets(r);
    }
}

// Optional managed passes must never allocate or submit into a native frame.
fn managed_operation_allowed(r: const Renderer3D&, operation: const u8[:]) -> bool {
    if !r.rhi_native_frame_path && !r.native_scene_ready { return true; }
    print("backend=", r.rhi_backend_kind, " operation=", operation, " code=", gfx::NATIVE_FAILURE_OWNER_CONFLICT,
          " location=render3d quality=operation_unavailable performance=skipped resource_correctness=protected");
    return false;
}

fn upload_terrain(r: Renderer3D&, tf: terrain::Field&) {
    if !managed_operation_allowed(r, "upload_terrain") { return; }
    if !r.ready { return; }
    if tf.heights.len != terrain::CELLS || tf.scorch.len != terrain::CELLS {
        tf.dirty = true;
        invalidate_probe(r);
        print("backend=", r.rhi_backend_kind, " operation=terrain_upload code=invalid_field",
              " quality=frame_unavailable performance=skipped resource_correctness=cache_invalidated");
        return;
    }
    if !tf.dirty && r.terrain_verts.len == terrain::CELLS { return; }
    invalidate_probe(r);
    r.far_boxes.clear();
    r.csm_c2_frame = -1;
    r.terrain_verts.clear();
    for gz in terrain::GRID {
        let wz = terrain::grid_z_world(gz);
        for gx in terrain::GRID {
            let wx = terrain::grid_x_world(gx);
            let idx = terrain::cell_index(gx, gz);
            let h = tf.heights[idx];
            let sc = tf.scorch[idx];
            let n = terrain::sample_normal(tf, gx, gz);
            r.terrain_verts.push(TerrainVertex {
                pos:    float3 { wx, h, wz },
                normal: n,
                scorch: float2 { sc, 0.0 },
            });
        }
    }
    if !gfx::update_buffer(r.terrain_vb, bytes_of(r.terrain_verts)) {
        tf.dirty = true;
        print("backend=", r.rhi_backend_kind, " operation=terrain_upload code=upload_failed error=", gfx::error(),
              " quality=terrain_pending performance=retry resource_correctness=cache_invalidated");
        return;
    }
    tf.dirty = false;
}

fn outer_terrain_h(x: f32, z: f32) -> f32 {
    let d = max(0.0, max(abs(x), abs(z)) - terrain::HALF_SPAN);
    if d <= 0.01 { return 0.0; }
    let t = clamp(d / 30.0, 0.0, 1.0);
    let blend = t * t * (3.0 - 2.0 * t);
    let rise = clamp((d - 16.0) / 165.0, 0.0, 1.0);
    let hills = 5.8 * sin(x * 0.023 + 0.7) * cos(z * 0.021 - 0.5)
              + 8.2 * sin((x * 0.014 - z * 0.012) + 1.2)
              + 2.8 * sin(x * 0.058) * sin(z * 0.054);
    let ridge = (1.0 - abs(sin(x * 0.018 + z * 0.014 + 0.4))) * 6.5 * clamp((d - 14.0) / 55.0, 0.0, 1.0);
    return blend * (hills + ridge + rise * rise * 34.0 + 1.1);
}

fn build_outer_terrain(verts: TerrainVertex[>..]&, indices: u16[>..]&) {
    let rings:      f32[12] = [37.6, 43.0, 50.0, 60.0, 74.0, 92.0, 114.0, 138.0, 166.0, 196.0, 228.0, 260.0];
    let segs:       i64     = 56;
    let ring_verts: i64     = segs * 4;
    for ri in 12 {
        let rad = rings[ri];
        for side in 4 {
            for s in segs {
                let u = -1.0 + (2.0 * s) / segs;
                var x: f32 = 0.0;
                var z: f32 = 0.0;
                if side == 0 { x = u * rad; z = -rad; }
                else if side == 1 { x = rad; z = u * rad; }
                else if side == 2 { x = -u * rad; z = rad; }
                else { x = -rad; z = -u * rad; }
                let h = outer_terrain_h(x, z);
                let hx = outer_terrain_h(x + 1.2, z) - outer_terrain_h(x - 1.2, z);
                let hz = outer_terrain_h(x, z + 1.2) - outer_terrain_h(x, z - 1.2);
                let n = normalize(float3 { -hx, 2.4, -hz });
                verts.push(TerrainVertex { pos: float3 { x, h, z }, normal: n, scorch: float2 { 0.0, 1.0 } });
            }
        }
    }
    for ri in 11 {
        let base0 = (ri * ring_verts) as u16;
        let base1 = ((ri + 1) * ring_verts) as u16;
        for k in ring_verts {
            let kn = (k + 1) % ring_verts;
            let a = base0 + k as u16;
            let b = base0 + kn as u16;
            let c = base1 + k as u16;
            let d = base1 + kn as u16;
            indices.append([a, b, c, b, d, c]);
        }
    }
}

fn queue_gpu_burst(r: Renderer3D&, origin: float3, power: f32) {
    r.pending_burst = true;
    r.burst_origin = origin;
    r.burst_speed = clamp(power * 0.10, 6.5, 16.0);
    r.burst_count = trunc(clamp(power * 1.7, 70.0, 210.0)) as i64;
}

fn add_decal(r: Renderer3D&, pos: float3, normal: float3, radius: f32, kind: i32) {
    if r.decals_cpu.len < MAX_DECALS { r.decals_cpu.resize(MAX_DECALS, GpuDecal { .. }); }
    let idx = r.decal_cursor % MAX_DECALS;
    r.decal_cursor += 1;
    let n = if length(normal) > 0.001 { normalize(normal) } else { float3 { 0.0, 1.0, 0.0 } };
    r.decals_cpu[idx] = GpuDecal {
        pos_rad:     float4 { pos.x, pos.y, pos.z, max(0.08, radius) },
        normal_kind: float4 { n.x, n.y, n.z, kind },
    };
    if r.ready && r.decal_buf.id != 0 {
        gfx::update_buffer(r.decal_buf, bytes_of(r.decals_cpu));
    }
}

fn clear_decals(r: Renderer3D&) {
    r.decals_cpu.clear();
    r.decals_cpu.resize(MAX_DECALS, GpuDecal { .. });
    r.decal_cursor = 0;
    if r.ready && r.decal_buf.id != 0 {
        gfx::update_buffer(r.decal_buf, bytes_of(r.decals_cpu));
    }
}

fn upload_materials(r: Renderer3D&, lib: const materials::Library&) {
    if r.ready && r.mat_buf.id != 0 {
        if gfx::update_buffer(r.mat_buf, 0, bytes_of(lib.entries)) { invalidate_probe(r); }
    }
}

// Instant zero-stall (<0.05ms) Material Graph Bytecode VM live hot-reload into GPU mat_buf slot (0..31)!
// Activate on any material by setting `mat.proc_id = 100.0 + vm_slot`.
fn upload_material_vm(r: Renderer3D&, vm_slot: i64, prog: const material_graph::CompiledProgram&) -> bool {
    if !r.ready || r.mat_buf.id == 0 || !prog.valid || vm_slot < 0 || vm_slot >= material_graph::MAX_VM_SLOTS {
        return false;
    }
    let byte_off = 1536 * 16 + vm_slot * material_graph::MAX_OPS * 32;
    let ok = gfx::update_buffer(r.mat_buf, byte_off, bytes_of(prog.ops));
    if ok { invalidate_probe(r); }
    return ok;
}

// Configure Multi-Instance Nanite Cluster DAG scene directly inside Renderer3D!
fn set_nanite_scene(r: Renderer3D&, pool: const meshlet::ClusterDagPool&,
                    insts: const meshlet::NaniteInstance[:]) -> bool {
    if !managed_operation_allowed(r, "set_nanite_scene") { return false; }
    if !r.ready { return false; }
    ue5_gpu::nanite_scene_shutdown(r.ue5_nanite);
    return ue5_gpu::nanite_scene_init(r.ue5_nanite, pool, insts);
}

// Update Software Lumen Global SDF scene primitives (auto-copied into Renderer3D for live Multi-Bounce GI!).
fn compile_rdg_pool(r: Renderer3D&, w: i32, h: i32,
                    quality_bit:       i32  = rdg_graph::QUALITY_DESKTOP,
                    enable_volumetric: bool = true,
                    enable_dof: bool = true) -> bool {
    if !managed_operation_allowed(r, "compile_rdg_pool") { return false; }
    var g = rdg_graph::RdgGraph { .. };
    let root = rdg_runtime::build_standard_frame_graph(g, w, h, enable_volumetric, enable_dof);
    return rdg_runtime::compile_and_allocate(r.ue5_rdg, g, root, w, h, quality_bit);
}

fn set_lumen_sdf(r: Renderer3D&, scene: const sdf_scene::Scene&) {
    r.ue5_sdf_origin = scene.origin;
    r.ue5_sdf_vs = scene.voxel_size;
    r.ue5_sdf_prims.clear();
    r.ue5_sdf_prims.append(scene.prims[..]);
}

// Configure GPU Compute Niagara Emitter colliding with Software Lumen Global SDF!
fn set_niagara_emitter(r: Renderer3D&, desc: niagara_fx::EmitterDesc, count: i64 = 4096) {
    if !managed_operation_allowed(r, "set_niagara_emitter") { return; }
    r.ue5_niagara_desc = desc;
    if r.ready && (!r.ue5_niagara.ready || r.ue5_niagara.count != clamp(count, 64, shaders_niagara::MAX_GPU_PARTICLES)) {
        ue5_gpu::niagara_gpu_shutdown(r.ue5_niagara);
        let _ = ue5_gpu::niagara_gpu_init(r.ue5_niagara, count);
    }
}

// Register a live GPU-Deformed Skinned + Morph-Target mesh directly inside Renderer3D!
// Returns `(deform_slot, mesh_id)` where `mesh_id` draws seamlessly in standard G-Buffer, CSM, and VSM passes!
fn register_skinned_mesh(r: Renderer3D&, rest_mesh: const geometry::MeshData&,
                         mset: const morph_target::MorphSet&, bone_count: i64) -> i64, i64 {
    if !managed_operation_allowed(r, "register_skinned_mesh") { return -1, -1; }
    if !r.ready || rest_mesh.verts.len == 0 || rest_mesh.indices.len == 0 { return -1, -1; }
    var dslot: i64 = -1;
    for si in MAX_DEFORM_SLOTS {
        if !r.ue5_deforms[si].used { dslot = si; break; }
    }
    var mslot: i64 = -1;
    for mi in MAX_CUSTOM_MESHES {
        if !r.custom_meshes[mi].used { mslot = mi; break; }
    }
    if dslot < 0 || mslot < 0 { return -1, -1; }
    if !ue5_gpu::deform_gpu_init(r.ue5_deforms[dslot].pipe, rest_mesh, mset, bone_count) {
        return -1, -1;
    }
    r.ue5_deforms[dslot].mesh_id = mslot;
    r.ue5_deforms[dslot].used = true;
    r.custom_meshes[mslot] = CustomMesh {
        vb:          r.ue5_deforms[dslot].pipe.dst_vb,
        ib:          r.ue5_deforms[dslot].pipe.ib,
        index_count: rest_mesh.indices.len,
        aabb_min:    rest_mesh.aabb_min,
        aabb_max:    rest_mesh.aabb_max,
        used:        true,
        borrowed:    true,
    };
    return dslot, mslot;
}

// Dispatch live GPU Compute 4-Bone LBS Skinning + 16-Channel Morph Targets directly into `custom_meshes[mesh_id].vb`!
fn update_skinned_pose(r: Renderer3D&, deform_slot: i64, bones: const skeleton::Mat4[:],
                       morph_weights: const f32[:], use_skin: bool = true) {
    if !r.ready || deform_slot < 0 || deform_slot >= MAX_DEFORM_SLOTS || !r.ue5_deforms[deform_slot].used { return; }
    invalidate_probe_mesh(r, r.ue5_deforms[deform_slot].mesh_id);
    ue5_gpu::deform_gpu_dispatch(r.ue5_deforms[deform_slot].pipe, bones, morph_weights, use_skin);
}

// Stream updated vertices directly into an existing CustomMesh GPU vertex buffer (for live Verlet cloth!).
fn update_custom_mesh_verts(r: Renderer3D&, mesh_id: i64, verts: const geometry::MeshVertex[:]) -> bool {
    if !managed_operation_allowed(r, "update_custom_mesh_verts") { return false; }
    if !r.ready || mesh_id < 0 || mesh_id >= MAX_CUSTOM_MESHES || !r.custom_meshes[mesh_id].used || verts.len == 0 {
        return false;
    }
    if !gfx::update_buffer(r.custom_meshes[mesh_id].vb, 0, bytes_of(verts)) { return false; }
    invalidate_probe_mesh(r, mesh_id);
    return true;
}

fn upload_path_trace_scene(r: Renderer3D&, sc: const bvh_gpu::BvhScene&) -> bool {
    if !managed_operation_allowed(r, "upload_path_trace_scene") { return false; }
    if !r.ready { return false; }
    return ue5_gpu::path_tracer_upload_scene(r.ue5_pathtrace, sc);
}

fn upload_path_trace_tlas(r: Renderer3D&, ts: const bvh_gpu::TlasScene&) -> bool {
    if !managed_operation_allowed(r, "upload_path_trace_tlas") { return false; }
    if !r.ready { return false; }
    return ue5_gpu::path_tracer_upload_tlas(r.ue5_pathtrace, ts);
}

fn upload_niagara_vortex_field(r: Renderer3D&, center: float3, size: float3,
                               swirl_speed: f32, updraft: f32,
                               strength: f32 = 4.5, tightness: f32 = 0.55) -> bool {
    if !managed_operation_allowed(r, "upload_niagara_vortex_field") { return false; }
    if !r.ready { return false; }
    if !r.ue5_niagara.ready && !ue5_gpu::niagara_gpu_init(r.ue5_niagara, 4096) { return false; }
    return ue5_gpu::niagara_gpu_upload_vector_field_vortex(
        r.ue5_niagara, center, size, swirl_speed, updraft, strength, tightness);
}

fn clear_skinned_meshes(r: Renderer3D&) {
    for si in MAX_DEFORM_SLOTS {
        if r.ue5_deforms[si].used {
            let mid = r.ue5_deforms[si].mesh_id;
            if mid >= 0 && mid < MAX_CUSTOM_MESHES && r.custom_meshes[mid].borrowed &&
               r.custom_meshes[mid].vb.id == r.ue5_deforms[si].pipe.dst_vb.id {
                invalidate_probe_mesh(r, mid);
                r.custom_meshes[mid] = CustomMesh { .. };
            }
            ue5_gpu::deform_gpu_shutdown(r.ue5_deforms[si].pipe);
            r.ue5_deforms[si] = DeformSlot { .. };
        }
    }
}

fn upload_bones(r: Renderer3D&, mats: const skeleton::Mat4[:]) {
    if !r.ready || r.bone_buf.id == 0 || mats.len == 0 {
        r.skin_draw_ready = false;
        return;
    }
    var padded: skeleton::Mat4[32] = [skeleton::mat4_identity(); 32];
    let n = min(mats.len, 32);
    for i in n { padded[i] = mats[i]; }
    gfx::update_buffer(r.bone_buf, bytes_of(padded));
    r.skin_inst_count = 1;
    r.skin_bones_each = 32;
    r.skin_draw_ready = true;
}

// Upload a multi-instance bone matrix palette (up to MAX_BONE_PALETTE = 4096 matrices) for GPU instanced skinning.
fn upload_bone_palette(r: Renderer3D&, mats: const skeleton::Mat4[:], bones_per_inst: i64, inst_count: i64) {
    if !r.ready || r.bone_buf.id == 0 || mats.len == 0 || bones_per_inst <= 0 || inst_count <= 0 {
        r.skin_draw_ready = false;
        return;
    }
    let n = min(mats.len, MAX_BONE_PALETTE);
    gfx::update_buffer(r.bone_buf, bytes_of(mats[..n]));
    r.skin_bones_each = clamp(bones_per_inst, 1, 64);
    r.skin_inst_count = max(1, min(inst_count, n / r.skin_bones_each));
    r.skin_draw_ready = true;
}

// Godot-style SubViewport Offscreen Render-to-Texture Pool (minimap, scope PIP, AI sensor views).
fn create_subviewport(r: Renderer3D&, w: i64, h: i64, hdr: bool = false) -> i64 {
    if !managed_operation_allowed(r, "create_subviewport") { return -1; }
    if !r.ready || w < 16 || h < 16 { return -1; }
    let cw = clamp(w, 16, 2048);
    let ch = clamp(h, 16, 2048);
    for i in MAX_SUBVIEWPORTS {
        if !r.subviewports[i].used {
            let fmt = if hdr { gfx::RGBA16F } else { gfx::RGBA8 };
            let col = gfx::render_target(cw, ch, fmt);
            let dep = gfx::depth_target(cw, ch);
            if col.id == 0 || dep.id == 0 {
                if col.id != 0 { gfx::release(col); }
                if dep.id != 0 { gfx::release(dep); }
                return -1;
            }
            r.subviewports[i] = SubViewportSlot { used: true, w: cw, h: ch, color: col, depth: dep };
            return i;
        }
    }
    return -1;
}

fn release_subviewport(r: Renderer3D&, id: i64) {
    if id < 0 || id >= MAX_SUBVIEWPORTS || !r.subviewports[id].used { return; }
    release_tex(r.subviewports[id].color);
    release_tex(r.subviewports[id].depth);
    r.subviewports[id] = SubViewportSlot { .. };
}

fn clear_subviewports(r: Renderer3D&) {
    for i in MAX_SUBVIEWPORTS { release_subviewport(r, i); }
}

// The screen and subviews can have different attachment formats in one
// renderer. Keep the format decision local to each presentation pass.
fn post_unorm8_flag(target: gfx::Texture) -> f32 {
    let fmt = gfx::texture_info(target).format;
    if fmt == gfx::RGBA8 || fmt == gfx::BGRA8 { return 1.0; }
    return 0.0;
}

fn read_subviewport_pixels(r: const Renderer3D&, id: i64) -> u8[>..] {
    var empty: u8[>..] = [];
    if id < 0 || id >= MAX_SUBVIEWPORTS || !r.subviewports[id].used { return empty; }
    return gfx::read_pixels(r.subviewports[id].color);
}

fn subviewport_texture(r: const Renderer3D&, id: i64) -> gfx::Texture {
    if id < 0 || id >= MAX_SUBVIEWPORTS || !r.subviewports[id].used { return gfx::Texture { 0 }; }
    return r.subviewports[id].color;
}

// Convert all live Godot-style MultiMesh RID entries into GPU MeshInstance + MeshDrawBatch arrays.
fn submit_multimesh_pool(pool: const render_server::MultiMeshPool&,
                         out_insts: MeshInstance[>..]&,
                         out_batches: MeshDrawBatch[>..]&) -> i64 {
    var total: i64 = 0;
    for e in pool.entries {
        if !e.alive || e.mesh_id < 0 || e.visible_cnt <= 0 { continue; }
        let start = out_insts.len;
        let cnt = min(e.visible_cnt, e.capacity);
        var pushed: i64 = 0;
        for i in cnt {
            let flat = render_server::instance_flat_index(e.start, e.capacity, i, pool.instances.len);
            if flat < 0 || out_insts.len >= MAX_MESH_PACKED { break; }
            let mi = pool.instances[flat];
            out_insts.push(MeshInstance {
                position:  mi.position,
                scale:     mi.scale,
                rotation:  mi.rotation,
                color:     mi.color,
                mat_flags: float4 { mi.mat_id, mi.custom_data.x, mi.custom_data.y, mi.custom_data.z },
                prev_pos:  mi.position,
                prev_rot:  mi.rotation,
            });
            pushed += 1;
        }
        if pushed > 0 {
            out_batches.push(MeshDrawBatch {
                mesh_id:     e.mesh_id,
                material_id: if pushed > 0 { round(out_insts[start].mat_flags.x) as i64 } else { -1 },
                start:       start,
                count:       pushed,
                cast_shadow: e.cast_shadow,
                ..
            });
            total += pushed;
        }
    }
    return total;
}

fn unload_asset(r: Renderer3D&) {
    invalidate_probe(r);
    release_buf(r.asset_vb);
    release_buf(r.asset_ib);
    release_buf(r.asset_instances);
    r.asset_draws.clear();
    r.asset_parts.clear();
}

// The existing instance stream expects gamma-encoded RGB bytes. glTF supplies linear RGB.
fn tint_byte(x: f32) -> u8 {
    let gamma: f32 = 1.0 / 2.2;
    return round(pow(x, gamma) * 255.0) as u8;
}

struct MeshUpload {
    vb:        gfx::Buffer = gfx::Buffer { 0 },
    ib:        gfx::Buffer = gfx::Buffer { 0 },
    instances: gfx::Buffer = gfx::Buffer { 0 },
    radius:    f32         = 0,
}

// The shared primitive and shadow pipelines read two packed float3 fields.
// SurfaceVertex also stores UVs for the textured MeshInstance path.
fn bake_positions(asset: const gltf::Asset&, verts: Vertex[>..]&, indices: u32[>..]&,
                  ranges: gltf::DrawRange[>..]&) -> bool {
    var surface: gltf::SurfaceVertex[>..] = [];
    if !gltf::bake(asset, surface, indices, ranges) { return false; }
    for v in surface { verts.push(Vertex { pos: v.pos, normal: v.normal }); }
    return true;
}

// Bake one mesh and append its material records to an instance stream. Commit
// only after allocating all three buffers, leaving any live mesh intact on error.
fn prepare_mesh(asset: const gltf::Asset&, origin: float3, scale: f32,
                ranges: gltf::DrawRange[>..]&, instances: BoxInstance[>..]&, out: MeshUpload&) -> bool {
    if !gltf::finite3(origin) || !gltf::finite(scale) || scale <= 0.0 { return false; }
    var verts: Vertex[>..] = [];
    var idx:   u32[>..]    = [];
    if !bake_positions(asset, verts, idx, ranges) { return false; }
    var extent2: f32 = 0;
    for v in verts { extent2 = max(extent2, dot(v.pos, v.pos)); }
    out.radius = sqrt(extent2) * scale;
    if !gltf::finite(out.radius) { return false; }
    for part in ranges {
        let m = if part.material >= 0 { asset.materials[part.material] } else { gltf::MaterialInfo { .. } };
        let c = m.base_color;
        instances.push(BoxInstance {
            position: origin, half: float3 { scale, scale, scale },
            rotation: float4 { 0.0, 0.0, 0.0, 1.0 },
            color:    [tint_byte(c.x), tint_byte(c.y), tint_byte(c.z), MAT_TAG_IMPORTED],
            material: float4 { m.roughness, m.metallic, 0.0, 0.0 },
        });
    }
    out.vb = gfx::vertex_buffer(bytes_of(verts));
    out.ib = gfx::index_buffer(bytes_of(idx));
    out.instances = gfx::vertex_buffer(bytes_of(instances));
    if out.vb.id == 0 || out.ib.id == 0 || out.instances.id == 0 {
        release_buf(out.vb); release_buf(out.ib); release_buf(out.instances);
        return false;
    }
    return true;
}

// Some platform decoders return a partial image for truncated glTF data.
// Check the container terminator before replacing or uploading any layer.
fn native_scene_image_bounds(offset: i64, length: i64, total: i64) -> bool
    requires valid_size: total >= 0
    ensures valid_range: result == (offset >= 0 && length > 0 && length <= total && offset <= total - length)
{
    offset >= 0 && length > 0 && length <= total && offset <= total - length
}

fn native_scene_image_complete(payload: const u8[:]) -> bool {
    let n = payload.len;
    if n >= 4 && payload[0] == 255 && payload[1] == 216 {
        return payload[n - 2] == 255 && payload[n - 1] == 217;
    }
    if n < 45 { return false; }
    let signature: u8[8] = [137, 80, 78, 71, 13, 10, 26, 10];
    let end_chunk: u8[12] = [0, 0, 0, 0, 73, 69, 78, 68, 174, 66, 96, 130];
    for i in 8 { if payload[i] != signature[i] { return false; } }
    for i in 12 { if payload[n - 12 + i] != end_chunk[i] { return false; } }
    true
}

fn native_scene_image_payload(asset: const gltf::Asset&, texture_id: i64) -> const u8[:], bool {
    if texture_id < 0 || texture_id >= asset.texture_sources.len { return asset.image_bytes[0..0], false; }
    let image_id = asset.texture_sources[texture_id];
    if image_id < 0 || image_id >= asset.images.len || image_id >= 256 { return asset.image_bytes[0..0], false; }
    let image = asset.images[image_id];
    if !native_scene_image_bounds(image.byte_offset, image.byte_length, asset.image_bytes.len) {
        return asset.image_bytes[0..0], false;
    }
    let payload = asset.image_bytes[image.byte_offset..image.byte_offset + image.byte_length];
    return payload, native_scene_image_complete(payload);
}

fn native_scene_prepare_texture_array(r: Renderer3D&, native: const gfx::NativeRhiDevice&,
                                      payload: const u8[:], srgb: bool,
                                      resource: u32&, width: i32&, height: i32&, mips: i32&) -> bool {
    if payload.len <= 0 || r.native_scene_owner <= 0 { return false; }
    let candidate = gfx::native_texture_array_create_image(native, payload, NATIVE_SCENE_TEXTURE_LAYERS,
                                                           0, srgb, r.native_scene_owner);
    if candidate == 0 { return false; }
    let candidate_width = gfx::native_resource_info(native, candidate, gfx::NATIVE_RESOURCE_INFO_WIDTH);
    let candidate_height = gfx::native_resource_info(native, candidate, gfx::NATIVE_RESOURCE_INFO_HEIGHT);
    let candidate_mips = gfx::native_resource_info(native, candidate, gfx::NATIVE_RESOURCE_INFO_MIPS);
    let candidate_srgb = gfx::native_resource_info(native, candidate, gfx::NATIVE_RESOURCE_INFO_SRGB);
    let expected_srgb = if srgb { 1 } else { 0 };
    if candidate_width <= 0 || candidate_height <= 0 || candidate_mips <= 0 ||
       candidate_srgb != expected_srgb {
        let _ = gfx::native_resource_release(native, candidate, r.native_scene_owner);
        return false;
    }
    if resource != 0 && width == candidate_width && height == candidate_height &&
       mips == candidate_mips && gfx::native_resource_info(native, resource, gfx::NATIVE_RESOURCE_INFO_SRGB) == candidate_srgb {
        let _ = gfx::native_resource_release(native, candidate, r.native_scene_owner);
        return true;
    }
    if resource != 0 && !gfx::native_resource_release(native, resource, r.native_scene_owner) {
        let _ = gfx::native_resource_release(native, candidate, r.native_scene_owner);
        return false;
    }
    resource = candidate;
    width = candidate_width;
    height = candidate_height;
    mips = candidate_mips;
    true
}

fn native_scene_texture_layer(r: const Renderer3D&, asset: const gltf::Asset&,
                              image_layers: i32[256]&, next_layer: i32&,
                              texture: u32, srgb: bool, texture_id: i64) -> i32, bool {
    if texture_id < 0 { return -1, true; }
    if texture_id >= asset.texture_sources.len { return -1, false; }
    let image_id = asset.texture_sources[texture_id];
    if image_id < 0 || image_id >= asset.images.len || image_id >= 256 { return -1, false; }
    if image_layers[image_id] >= 0 { return image_layers[image_id], true; }
    if next_layer >= NATIVE_SCENE_TEXTURE_LAYERS { return -1, false; }
    let payload, valid = native_scene_image_payload(asset, texture_id);
    if !valid { return -1, false; }
    let native = gfx::native_rhi_device(r.rhi_caps, r.rhi_backend_kind);
    let expected_srgb = if srgb { 1 } else { 0 };
    if texture == 0 || gfx::native_resource_info(native, texture, gfx::NATIVE_RESOURCE_INFO_SRGB) != expected_srgb {
        return -1, false;
    }
    // Keep cooked image IDs stable across the two colour spaces where
    // possible. Sparse source IDs use the first free slot in this array.
    var occupied: bool[NATIVE_SCENE_TEXTURE_LAYERS] = [false; NATIVE_SCENE_TEXTURE_LAYERS];
    for assigned in image_layers {
        if assigned >= 0 && assigned < NATIVE_SCENE_TEXTURE_LAYERS { occupied[assigned] = true; }
    }
    var layer = image_id as i32;
    if layer >= NATIVE_SCENE_TEXTURE_LAYERS || occupied[layer] {
        layer = 0;
        while layer < NATIVE_SCENE_TEXTURE_LAYERS && occupied[layer] { layer += 1; }
    }
    if layer >= NATIVE_SCENE_TEXTURE_LAYERS { return -1, false; }
    if gfx::native_texture_array_upload_image_ex(native, texture, layer, payload, true,
                                                 r.native_scene_owner) != 1 { return -1, false; }
    image_layers[image_id] = layer;
    next_layer += 1;
    return layer, true;
}

fn native_scene_upload_asset_textures(r: Renderer3D&, asset: const gltf::Asset&) -> bool {
    if !r.native_scene_ready { return true; }
    if asset.materials.len > 256 { return false; }
    let native = gfx::native_rhi_device(r.rhi_caps, r.rhi_backend_kind);
    if r.native_scene_serial > 0 &&
       gfx::native_fence_wait(native, gfx::QUEUE_GRAPHICS, r.native_scene_serial) != 1 { return false; }
    var srgb_image_layers: i32[256] = [-1; 256];
    var linear_image_layers: i32[256] = [-1; 256];
    r.native_material_layers = [-1; 256];
    r.native_material_normal_layers = [-1; 256];
    r.native_material_roughness_layers = [-1; 256];
    r.native_material_metallic_layers = [-1; 256];
    r.native_material_ao_layers = [-1; 256];
    r.native_material_emissive_layers = [-1; 256];
    var next_srgb_layer: i32 = 0;
    var next_linear_layer: i32 = 0;
    var first_srgb_texture: i64 = -1;
    var first_linear_texture: i64 = -1;
    for material in asset.materials {
        if first_srgb_texture < 0 && material.base_color_texture >= 0 { first_srgb_texture = material.base_color_texture; }
        if first_srgb_texture < 0 && material.emissive_texture >= 0 { first_srgb_texture = material.emissive_texture; }
        if first_linear_texture < 0 && material.normal_texture >= 0 { first_linear_texture = material.normal_texture; }
        if first_linear_texture < 0 && material.roughness_texture >= 0 { first_linear_texture = material.roughness_texture; }
        if first_linear_texture < 0 && material.metallic_texture >= 0 { first_linear_texture = material.metallic_texture; }
        if first_linear_texture < 0 && material.occlusion_texture >= 0 { first_linear_texture = material.occlusion_texture; }
    }
    if first_srgb_texture >= 0 {
        let payload, payload_ok = native_scene_image_payload(asset, first_srgb_texture);
        if !payload_ok || !native_scene_prepare_texture_array(r, native, payload, true,
                                                              r.native_scene_texture,
                                                              r.native_scene_texture_width,
                                                              r.native_scene_texture_height,
                                                              r.native_scene_texture_mips) { return false; }
    }
    if first_linear_texture >= 0 {
        let payload, payload_ok = native_scene_image_payload(asset, first_linear_texture);
        if !payload_ok || !native_scene_prepare_texture_array(r, native, payload, false,
                                                              r.native_scene_linear_texture,
                                                              r.native_scene_linear_texture_width,
                                                              r.native_scene_linear_texture_height,
                                                              r.native_scene_linear_texture_mips) { return false; }
    }
    for mi in asset.materials.len {
        let material = asset.materials[mi];
        let base_layer, base_ok = native_scene_texture_layer(r, asset, srgb_image_layers, next_srgb_layer,
                                                             r.native_scene_texture, true, material.base_color_texture);
        if !base_ok { return false; }
        let normal_layer, normal_ok = native_scene_texture_layer(r, asset, linear_image_layers, next_linear_layer,
                                                                 r.native_scene_linear_texture, false, material.normal_texture);
        if !normal_ok { return false; }
        let roughness_layer, roughness_ok = native_scene_texture_layer(r, asset, linear_image_layers, next_linear_layer,
                                                                       r.native_scene_linear_texture, false, material.roughness_texture);
        if !roughness_ok { return false; }
        let metallic_layer, metallic_ok = native_scene_texture_layer(r, asset, linear_image_layers, next_linear_layer,
                                                                     r.native_scene_linear_texture, false, material.metallic_texture);
        if !metallic_ok { return false; }
        let ao_layer, ao_ok = native_scene_texture_layer(r, asset, linear_image_layers, next_linear_layer,
                                                         r.native_scene_linear_texture, false, material.occlusion_texture);
        if !ao_ok { return false; }
        let emissive_layer, emissive_ok = native_scene_texture_layer(r, asset, srgb_image_layers, next_srgb_layer,
                                                                     r.native_scene_texture, true, material.emissive_texture);
        if !emissive_ok { return false; }
        r.native_material_layers[mi] = if base_layer >= 0 { base_layer } else { 0 };
        r.native_material_normal_layers[mi] = normal_layer;
        r.native_material_roughness_layers[mi] = roughness_layer;
        r.native_material_metallic_layers[mi] = metallic_layer;
        r.native_material_ao_layers[mi] = ao_layer;
        r.native_material_emissive_layers[mi] = emissive_layer;
    }
    r.native_material_count = asset.materials.len as i32;
    r.native_uploaded_image_layers = next_srgb_layer + next_linear_layer;
    true
}

// The Vulkan frame profile requires every operation through descriptor tables
// except bindless. The headless interleave profile cannot authorize a window.
fn vulkan_frame_supported(mask: u32, swapchain: bool, bindless: bool) -> bool
    ensures exact_profile: result == (mask == 131063 && swapchain && !bindless)
{
    swapchain && !bindless && mask == 131071 - 8
}

fn native_scene_disable(r: Renderer3D&) {
    // An exclusive WSI window has no SDL_GPU swapchain to fall back to.
    if r.rhi_native_frame_path { r.ready = false; }
    r.rhi_native_frame_path = false;
    r.rhi_fallback_active = true;
    r.rhi_native_probe_ok = false;
    r.rhi_native_swapchain_available = false;
    r.rhi_native_operation_mask = 0;
    r.rhi_caps.has_async_compute = false;
    r.rhi_caps.has_heap_aliasing = false;
    r.rhi_caps.has_bindless = false;
    r.rhi_caps.has_mesh_shader = false;
    r.rhi_caps.has_ray_query = false;
}

fn native_scene_asset_failure(r: Renderer3D&) {
    if !r.native_scene_ready { return; }
    let failure = gfx::native_failure_code();
    r.rhi_native_failure_code = if failure == gfx::NATIVE_FAILURE_NONE { gfx::NATIVE_FAILURE_INVALID } else { failure };
    print("backend=", r.rhi_backend_kind, " operation=asset_upload code=", r.rhi_native_failure_code,
          " location=render3d.native_scene_asset_failure quality=unavailable performance=unavailable resource_correctness=protected");
    native_scene_disable(r);
    r.rhi_native_probe_failures += 1;
    r.rhi_native_failure_count = gfx::native_failure_count();
}

fn upload_asset(r: Renderer3D&, asset: const gltf::Asset&, origin: float3, scale: f32) -> bool {
    if !managed_operation_allowed(r, "upload_asset") { return false; }
    var ranges:    gltf::DrawRange[>..] = [];
    var instances: BoxInstance[>..]     = [];
    var mesh = MeshUpload { .. };
    if !r.ready { return false; }
    if !prepare_mesh(asset, origin, scale, ranges, instances, mesh) { return false; }
    unload_asset(r);
    r.asset_vb = mesh.vb; r.asset_ib = mesh.ib; r.asset_instances = mesh.instances;
    r.asset_draws.append(ranges[..]);
    r.asset_parts.append(instances[..]);
    return true;
}

fn load_asset(r: Renderer3D&, bytes: const u8[:], origin: float3, scale: f32) -> bool {
    var a = gltf::Asset { .. };
    return gltf::parse_asset(bytes, a) && upload_asset(r, a, origin, scale);
}

fn set_mesh_pose(parts: BoxInstance[:], origin: float3, rotation: float4) -> bool {
    if parts.len == 0 || !gltf::finite3(origin) { return false; }
    let q = rotation;
    let norm = sqrt(q.x * q.x + q.y * q.y + q.z * q.z + q.w * q.w);
    if !gltf::finite(norm) || norm < 0.00001 { return false; }
    let unit = float4 { q.x / norm, q.y / norm, q.z / norm, q.w / norm };
    for i in parts.len {
        parts[i].position = origin;
        parts[i].rotation = unit;
    }
    return true;
}

// Absolute world pose of the imported scene. Keep each draw's scale and material,
// and update only the instance stream shared by the color and shadow passes.
fn pose_asset(r: Renderer3D&, origin: float3, rotation: float4) -> bool {
    if !r.ready || !set_mesh_pose(r.asset_parts, origin, rotation) { return false; }
    invalidate_probe(r);
    return gfx::update_buffer(r.asset_instances, bytes_of(r.asset_parts));
}

fn unload_models(r: Renderer3D&) {
    for i in r.models.len {
        release_buf(r.models[i].vb);
        release_buf(r.models[i].ib);
    }
    invalidate_probe(r);
    release_buf(r.model_instances);
    r.models.clear();
    r.model_draws.clear();
    r.model_parts.clear();
    r.models_dirty = false;
}

// Slot IDs never move. Only compact the streams that are indexed by draw.
fn unload_model(r: Renderer3D&, slot: i64) {
    if slot < 0 || slot >= r.models.len || r.models[slot].count == 0 { return; }
    invalidate_probe(r);
    let old = r.models[slot];
    if old.count == r.model_parts.len { unload_models(r); return; }
    release_buf(r.models[slot].vb);
    release_buf(r.models[slot].ib);
    r.models[slot] = ModelSlot { .. };
    let keep = r.model_parts.len - old.count;
    for i in old.first..keep {
        r.model_draws[i] = r.model_draws[i + old.count];
        r.model_parts[i] = r.model_parts[i + old.count];
    }
    r.model_draws.resize(keep, default<gltf::DrawRange>());
    r.model_parts.resize(keep, default<BoxInstance>());
    for i in r.models.len {
        if r.models[i].first > old.first { r.models[i].first -= old.count; }
    }
    r.models_dirty = true;
}

// Build the replacement completely before touching the live slot. A structural
// change only copies the small material/pose records of the other models.
fn load_model(r: Renderer3D&, slot: i64, bytes: const u8[:], origin: float3, scale: f32 = 1.0) -> bool {
    if !managed_operation_allowed(r, "load_model") { return false; }
    if !r.ready || slot < 0 || slot >= MAX_MODELS { return false; }
    var asset = gltf::Asset { .. };
    if !gltf::parse_asset(bytes, asset) { return false; }
    let old = if slot < r.models.len { r.models[slot] } else { ModelSlot { .. } };
    var instances: BoxInstance[>..] = [];
    instances.append(r.model_parts[..old.first]);
    instances.append(r.model_parts[old.first + old.count..]);
    var ranges: gltf::DrawRange[>..] = [];
    var mesh = MeshUpload { .. };
    if !prepare_mesh(asset, origin, scale, ranges, instances, mesh) { return false; }
    invalidate_probe(r);
    unload_model(r, slot);
    release_buf(r.model_instances);
    r.model_instances = mesh.instances;
    if r.models.len == 0 { r.models.resize(MAX_MODELS, ModelSlot { .. }); }
    r.models[slot] = ModelSlot {
        vb: mesh.vb, ib: mesh.ib, first: r.model_draws.len, count: ranges.len, radius: mesh.radius,
    };
    r.model_draws.append(ranges[..]);
    r.model_parts.clear();
    r.model_parts.append(instances[..]);
    r.models_dirty = false;
    return true;
}

// Stage an absolute rigid pose. render() flushes all staged slots together
// before the first shadow cascade, including changes made by unload_model().
fn pose_model(r: Renderer3D&, slot: i64, origin: float3, rotation: float4) -> bool {
    if !r.ready || slot < 0 || slot >= r.models.len { return false; }
    let model = r.models[slot];
    if !set_mesh_pose(r.model_parts[model.first..model.first + model.count], origin, rotation) { return false; }
    r.models_dirty = true;
    return true;
}

fn flush_models(r: Renderer3D&) -> bool {
    if !r.models_dirty { return true; }
    invalidate_probe(r);
    if !gfx::update_buffer(r.model_instances, bytes_of(r.model_parts)) { return false; }
    r.models_dirty = false;
    return true;
}

// Call after upload_asset for that same asset. Preserve buffer handles, including
// the material/placement stream. Animated scale can reverse triangle winding.
fn animate_asset(r: Renderer3D&, a: gltf::Asset&, clip: i64, seconds: f32, looping: bool = true) -> bool {
    if !r.ready || r.asset_draws.len == 0 || !gltf::sample_animation(a, clip, seconds, looping) { return false; }
    var verts:  Vertex[>..]          = [];
    var idx:    u32[>..]             = [];
    var ranges: gltf::DrawRange[>..] = [];
    if !bake_positions(a, verts, idx, ranges) || ranges.len != r.asset_draws.len { return false; }
    if gfx::buffer_size(r.asset_vb) != bytes_of(verts).len || gfx::buffer_size(r.asset_ib) != bytes_of(idx).len { return false; }
    for part, i in ranges {
        let old = r.asset_draws[i];
        if old.start != part.start || old.count != part.count || old.material != part.material { return false; }
    }
    invalidate_probe(r);
    return gfx::update_buffer(r.asset_vb, bytes_of(verts)) && gfx::update_buffer(r.asset_ib, bytes_of(idx));
}

fn draw_asset(r: const Renderer3D&) {
    if r.asset_draws.len == 0 { return; }
    gfx::bind_vertex_buffer(0, r.asset_vb, 0);
    gfx::bind_vertex_buffer(1, r.asset_instances, 0);
    gfx::bind_index_buffer(r.asset_ib, 4);
    for part, i in r.asset_draws {
        gfx::draw_indexed(part.count, 1, part.start, 0, i);
    }
}

fn draw_models(r: const Renderer3D&, frust: const culling::Frustum&, shadow: bool, hidden: i64 = -1) -> i64 {
    if r.model_draws.len == 0 { return 0; }
    var draws: i64 = 0;
    gfx::bind_vertex_buffer(1, r.model_instances, 0);
    for model, slot in r.models {
        if model.count == 0 || slot == hidden { continue; }
        let center = r.model_parts[model.first].position;
        if !shadow && !culling::sphere_visible(frust, center, model.radius) { continue; }
        gfx::bind_vertex_buffer(0, model.vb, 0);
        gfx::bind_index_buffer(model.ib, 4);
        // All opaque parts share one rigid transform. Draw the contiguous
        // index buffer once per shadow cascade, including off-camera casters.
        if shadow {
            let last = r.model_draws[model.first + model.count - 1];
            gfx::draw_indexed(last.start + last.count, 1, 0, 0, model.first);
            draws += 1;
            continue;
        }
        for i in model.first..(model.first + model.count) {
            let part = r.model_draws[i];
            gfx::draw_indexed(part.count, 1, part.start, 0, i);
        }
        draws += model.count;
    }
    return draws;
}

fn shutdown(r: Renderer3D&) {
    if r.native_scene_ready && r.native_scene_owner > 0 {
        let native = gfx::native_rhi_device(r.rhi_caps, r.rhi_backend_kind);
        if r.native_scene_serial > 0 {
            let _ = gfx::native_fence_wait(native, gfx::QUEUE_GRAPHICS, r.native_scene_serial);
        }
        if r.native_scene_pipeline != 0 {
            let _ = gfx::native_pipeline_release(native, r.native_scene_pipeline, r.native_scene_owner);
        }
        if r.native_scene_compute_pipeline != 0 {
            let _ = gfx::native_pipeline_release(native, r.native_scene_compute_pipeline, r.native_scene_owner);
        }
        if r.native_scene_mesh_pipeline != 0 {
            let _ = gfx::native_pipeline_release(native, r.native_scene_mesh_pipeline, r.native_scene_owner);
        }
        if r.native_scene_post_pipeline != 0 {
            let _ = gfx::native_pipeline_release(native, r.native_scene_post_pipeline, r.native_scene_owner);
        }
        if r.native_scene_buffer != 0 {
            let _ = gfx::native_resource_release(native, r.native_scene_buffer, r.native_scene_owner);
        }
        if r.native_scene_index_buffer != 0 {
            let _ = gfx::native_resource_release(native, r.native_scene_index_buffer, r.native_scene_owner);
        }
        if r.native_scene_material_buffer != 0 {
            let _ = gfx::native_resource_release(native, r.native_scene_material_buffer, r.native_scene_owner);
        }
        if r.native_scene_texture != 0 {
            let _ = gfx::native_resource_release(native, r.native_scene_texture, r.native_scene_owner);
        }
        if r.native_scene_linear_texture != 0 {
            let _ = gfx::native_resource_release(native, r.native_scene_linear_texture, r.native_scene_owner);
        }
        if r.native_scene_sampler != 0 {
            let _ = gfx::native_sampler_release(native, r.native_scene_sampler, r.native_scene_owner);
        }
        if r.native_scene_target != 0 {
            let _ = gfx::native_resource_release(native, r.native_scene_target, r.native_scene_owner);
        }
        if r.native_scene_depth_target != 0 {
            let _ = gfx::native_resource_release(native, r.native_scene_depth_target, r.native_scene_owner);
        }
        let _ = gfx::native_owner_release(native, r.native_scene_owner);
    }
    clear_skinned_meshes(r);
    clear_custom_meshes(r);
    clear_subviewports(r);
    unload_asset(r);
    unload_models(r);
    ue5_gpu::nanite_scene_shutdown(r.ue5_nanite);
    ue5_gpu::lumen_multi_shutdown(r.ue5_lumen);
    ue5_gpu::vsm_gpu_shutdown(r.ue5_vsm);
    ue5_gpu::svt_gpu_shutdown(r.ue5_svt);
    ue5_gpu::niagara_gpu_shutdown(r.ue5_niagara);
    ue5_gpu::niagara_fluid_shutdown(r.ue5_fluid);
    ue5_gpu::water_pipe_shutdown(r.ue5_water);
    ue5_gpu::auto_exposure_shutdown(r.ue5_auto_exp);
    ue5_gpu::groom_hair_shutdown(r.ue5_groom);
    ue5_gpu::ssss_shutdown(r.ue5_ssss);
    ue5_gpu::landscape_pipe_shutdown(r.ue5_landscape);
    ue5_gpu::decal_area_shutdown(r.ue5_decal_area);
    ue5_gpu::oit_shutdown(r.ue5_oit);
    ue5_gpu::path_tracer_shutdown(r.ue5_pathtrace);
    rdg_runtime::shutdown(r.ue5_rdg);
    release_tex(r.froxel_prev);
    r.froxel_flip = false;
    r.froxel_has_hist = false;

    release_buf(r.cube_vb);       release_buf(r.cube_ib);
    release_buf(r.cyl_vb);        release_buf(r.cyl_ib);
    release_buf(r.cone_vb);       release_buf(r.cone_ib);
    release_buf(r.shard_vb);      release_buf(r.shard_ib);
    release_buf(r.pine_vb);       release_buf(r.pine_ib);
    release_buf(r.grass_vb);      release_buf(r.grass_ib);
    release_buf(r.rock_vb);       release_buf(r.rock_ib);
    release_buf(r.inst_vb);       release_buf(r.cyl_inst_vb);
    release_buf(r.cone_inst_vb);  release_buf(r.shard_inst_vb);
    release_buf(r.pine_inst_vb);  release_buf(r.grass_inst_vb);
    release_buf(r.rock_inst_vb);  release_buf(r.mesh_inst_vb);
    release_buf(r.terrain_vb);    release_buf(r.terrain_ib);
    release_buf(r.outer_vb);      release_buf(r.outer_ib);
    release_buf(r.part_vb);       release_buf(r.part_ib);
    release_buf(r.part_inst_vb);  release_buf(r.gpu_part_buf);
    release_buf(r.mat_buf);       release_buf(r.light_buf);
    release_buf(r.decal_buf);     release_buf(r.bone_buf);
    release_buf(r.cluster_buf);
    release_buf(r.gpu_cull_src_buf);
    release_buf(r.gpu_cull_dst_vb);
    release_buf(r.gpu_indirect_cmd_buf);
    release_buf(r.skin_vb);       release_buf(r.skin_ib);

    release_pipe(r.texgen_pipe);
    release_pipe(r.brdf_pipe);       release_pipe(r.sky_cube_pipe);
    release_pipe(r.irrad_pipe);      release_pipe(r.pmrem_pipe);
    release_pipe(r.sky_pipe);
    release_pipe(r.box_shadow_p);    release_pipe(r.mesh_shadow_p);
    release_pipe(r.mesh_cutout_shadow_p);
    release_pipe(r.terr_shadow_p);
    release_pipe(r.pbr_pipe);        release_pipe(r.wire_pipe);
    release_pipe(r.mesh_pbr_pipe);   release_pipe(r.mesh_cutout_pipe);
    release_pipe(r.mesh_wire_pipe);
    release_pipe(r.mesh_trans_pipe); release_pipe(r.skin_pipe);
    release_pipe(r.probe_mesh_pipe); release_pipe(r.probe_box_pipe);
    release_pipe(r.probe_terr_pipe);
    release_pipe(r.terrain_pipe);    release_pipe(r.terrain_wire);
    release_pipe(r.part_alpha);      release_pipe(r.part_add);
    release_pipe(r.gpu_part_pipe);
    release_cpipe(r.gpu_part_comp);
    release_cpipe(r.froxel_inj_comp);
    release_cpipe(r.froxel_acc_comp);
    release_cpipe(r.cluster_comp);
    release_cpipe(r.hiz_copy_comp);
    release_cpipe(r.hiz_down_comp);
    release_cpipe(r.gpu_cull_comp);
    release_pipe(r.gtao_pipe);       release_pipe(r.gi_ssr_pipe);
    release_pipe(r.denoise_pipe);    release_pipe(r.deferred_pipe);
    release_pipe(r.taa_pipe);        release_pipe(r.dof_pipe);
    release_pipe(r.bloom_down_pipe); release_pipe(r.bloom_up_pipe);
    release_pipe(r.tonemap_pipe);

    release_tex(r.csm_c0);          release_tex(r.csm_c1);
    release_tex(r.csm_c2);          release_tex(r.spot_shadow);
    release_tex(r.brdf_lut);        release_tex(r.env_cube);
    release_tex(r.irrad_cube);      release_tex(r.prefilter_cube);
    release_tex(r.froxel_scatter);  release_tex(r.froxel_accum);
    release_tex(r.hiz_tex);
    release_tex(r.tex_array);
    release_tex(r.decal_array);     release_tex(r.probe_depth);
    release_targets(r);

    release_samp(r.linear_clamp);
    release_samp(r.nearest_clamp);
    release_samp(r.linear_repeat);
    release_samp(r.decal_sampler);

    r.terrain_verts.clear();
    r.trans_sort.clear();
    r.alpha_parts.clear();
    r.add_parts.clear();
    r.part_upload.clear();
    r.lights_cpu.clear();
    r.decals_cpu.clear();
    r.cull_meshes.clear();
    r.cull_batches.clear();
    r.light_heap_idx.clear();
    r.light_heap_sc.clear();
    r.render_lights_scratch.clear();
    r.render_pine_minst.clear();
    r.render_pine_batch.clear();
    r.render_empty_boxes.clear();
    r.empty_buf_scratch.clear();
    // Scene-local data must not survive a shutdown followed by a new init.
    r.decal_cursor = 0;
    r.gpu_cursor = 0;
    r.pending_burst = false;
    r.burst_count = 0;
    r.prev_vp = gfx::mat4_identity;
    r.prev_jitter = float2 { 0.0, 0.0 };
    r.taa_frame = 0;
    r.hist_flip = false;
    r.has_history = false;
    r.hiz_valid = false;
    r.last_gpu_indirect_batches = 0;
    r.pso_manifest_loaded = false;
    r.pso_manifest_rejected = false;
    r.pso_manifest_entries = 0;
    r.pso_manifest_hits = 0;
    r.pso_manifest_misses = 0;
    r.box_commands.clear();
    r.box_indirect = false;
    r.last_box_front_count = 0;
    r.last_box_multi_calls = 0;
    r.last_box_multi_draws = 0;
    r.last_box_plan_us = 0;
    r.last_work_plan_us = 0;
    r.last_probe_refreshed = false;
    r.last_probe_encode_us = 0;
    r.last_shadow_encode_us = 0;
    r.last_work_reused = false;
    r.last_work_ranges = 0;
    r.work_counts = [-1; 4];
    r.work_distinct = 0;
    r.work_sum = 0;
    r.last_frame_cpu_us = 0;
    r.last_gpu_finish_us = 0;
    r.last_vram_bytes = 0;
    r.last_handle_count = 0;
    r.svt_feedback_count = 0;
    r.svt_uploaded_tiles = 0;
    r.svt_upload_budget = 0;
    r.svt_cache_hits = 0;
    r.svt_cache_misses = 0;
    r.svt_cache_evictions = 0;
    r.rhi_backend_kind = gfx::BACKEND_SDL_GPU;
    r.rhi_native_operation_mask = 0;
    r.rhi_native_probe_ok = false;
    r.rhi_native_probe_failures = 0;
    r.rhi_native_swapchain_available = false;
    r.rhi_native_failure_code = gfx::NATIVE_FAILURE_NONE;
    r.rhi_native_failure_count = 0;
    r.rhi_native_frame_path = false;
    r.native_scene_ready = false;
    r.native_scene_owner = 0;
    r.native_scene_pipeline = 0;
    r.native_scene_compute_pipeline = 0;
    r.native_scene_mesh_pipeline = 0;
    r.native_scene_post_pipeline = 0;
    r.native_scene_buffer = 0;
    r.native_scene_index_buffer = 0;
    r.native_scene_material_buffer = 0;
    r.native_scene_texture = 0;
    r.native_scene_linear_texture = 0;
    r.native_scene_sampler = 0;
    r.native_scene_target = 0;
    r.native_scene_depth_target = 0;
    r.native_scene_texture_layers = 0;
    r.native_scene_texture_width = 0;
    r.native_scene_texture_height = 0;
    r.native_scene_texture_mips = 0;
    r.native_scene_linear_texture_width = 0;
    r.native_scene_linear_texture_height = 0;
    r.native_scene_linear_texture_mips = 0;
    r.native_scene_material_slots = 0;
    r.native_scene_cooked_index_count = 0;
    r.native_material_count = 0;
    r.native_material_layers = [-1; 256];
    r.native_material_normal_layers = [-1; 256];
    r.native_material_roughness_layers = [-1; 256];
    r.native_material_metallic_layers = [-1; 256];
    r.native_material_ao_layers = [-1; 256];
    r.native_material_emissive_layers = [-1; 256];
    r.native_uploaded_image_layers = 0;
    r.native_scene_target_width = 0;
    r.native_scene_target_height = 0;
    r.native_scene_serial = 0;
    r.native_scene_pass_mask = 0;
    r.native_scene_pass_count = 0;
    r.native_scene_vertex_count = 0;
    r.rhi_fallback_active = true;
    r.rhi_caps = gfx::DeviceCaps { .. };
    r.last_draw_calls = 0;
    r.last_lights = 0;
    r.last_drawn = 0;
    r.last_culled = 0;
    r.box_groups.clear();
    r.far_groups.clear();
    r.shadow_membership.clear();
    r.shadow_positions.clear();
    r.shadow_subsets = [ShadowSubset { .. }; 2];
    r.last_shadow_reduced = 0;
    r.last_shadow_indices_saved = 0;
    r.last_shadow_extra_draws = 0;
    clear_probe_scene(r);
    r.far_boxes.clear();
    r.csm_c2_frame = -1;
    r.last_shadow_packed = false;
    r.last_far_reused = false;
    r.last_shadow_box_culled = 0;
    r.last_probe_box_culled = 0;
    r.last_shadow_culled = 0;
    r.cull_boxes.clear();  r.cull_cyls.clear();   r.cull_spheres.clear();
    r.cull_cones.clear();  r.cull_shards.clear(); r.cull_pines.clear();
    r.cull_grass.clear();  r.cull_rocks.clear();
    r.sphere_indices = 0;
    r.sphere_inst_offset = 0;
    r.bevel_indices = 0;
    r.glass_origin.w = 0.0;
    r.glass_x.w = 0.0;
    r.breach_pine_id = -1;
    r.ibl_baked = false;
    r.probe_captured = false;
    r.skin_draw_ready = false;
    frame_pipeline::reset(r.frame_pipeline);
    r.pso_cache = pso_cache::Cache { .. };
    r.pso_warm_count = 0;
    r.pso_warm_us = 0;
    r.pso_warm_ok = false;
    r.pso_artifact_validated = false;
    r.rt_w = 0;
    r.rt_h = 0;
    r.rt_int_w = 0;
    r.rt_int_h = 0;
    r.ready = false;
}

fn live_handles(r: const Renderer3D&) -> i64 {
    var n: i64 = 0;
    if r.native_scene_pipeline != 0 { n += 1; }
    if r.native_scene_compute_pipeline != 0 { n += 1; }
    if r.native_scene_mesh_pipeline != 0 { n += 1; }
    if r.native_scene_post_pipeline != 0 { n += 1; }
    if r.native_scene_buffer != 0 { n += 1; }
    if r.native_scene_index_buffer != 0 { n += 1; }
    if r.native_scene_material_buffer != 0 { n += 1; }
    if r.native_scene_texture != 0 { n += 1; }
    if r.native_scene_linear_texture != 0 { n += 1; }
    if r.native_scene_sampler != 0 { n += 1; }
    if r.native_scene_target != 0 { n += 1; }
    if r.native_scene_depth_target != 0 { n += 1; }
    n += ue5_gpu::nanite_scene_live_handles(r.ue5_nanite);
    n += ue5_gpu::lumen_multi_live_handles(r.ue5_lumen);
    n += ue5_gpu::vsm_gpu_live_handles(r.ue5_vsm);
    n += ue5_gpu::svt_gpu_live_handles(r.ue5_svt);
    n += ue5_gpu::niagara_gpu_live_handles(r.ue5_niagara);
    n += ue5_gpu::niagara_fluid_live_handles(r.ue5_fluid);
    n += ue5_gpu::water_pipe_live_handles(r.ue5_water);
    n += ue5_gpu::auto_exposure_live_handles(r.ue5_auto_exp);
    n += ue5_gpu::groom_hair_live_handles(r.ue5_groom);
    n += ue5_gpu::ssss_live_handles(r.ue5_ssss);
    n += ue5_gpu::landscape_pipe_live_handles(r.ue5_landscape);
    n += ue5_gpu::decal_area_live_handles(r.ue5_decal_area);
    n += ue5_gpu::oit_live_handles(r.ue5_oit);
    n += ue5_gpu::path_tracer_live_handles(r.ue5_pathtrace);
    n += rdg_runtime::live_handles(r.ue5_rdg);
    n += rdg_runtime::live_handles(r.live_rdg);
    if r.froxel_prev.id != 0 { n += 1; }
    for si in MAX_DEFORM_SLOTS {
        n += ue5_gpu::deform_gpu_live_handles(r.ue5_deforms[si].pipe);
    }
    if r.asset_vb.id != 0 { n += 1; }
    if r.asset_ib.id != 0 { n += 1; }
    if r.asset_instances.id != 0 { n += 1; }
    if r.model_instances.id != 0 { n += 1; }
    for model in r.models {
        if model.vb.id != 0 { n += 1; }
        if model.ib.id != 0 { n += 1; }
    }
    for i in MAX_CUSTOM_MESHES {
        if !r.custom_meshes[i].borrowed {
            if r.custom_meshes[i].vb.id != 0 { n += 1; }
            if r.custom_meshes[i].ib.id != 0 { n += 1; }
        }
    }
    for i in MAX_SUBVIEWPORTS {
        if r.subviewports[i].color.id != 0 { n += 1; }
        if r.subviewports[i].depth.id != 0 { n += 1; }
    }
    if r.cube_vb.id != 0 { n += 1; } if r.cube_ib.id != 0 { n += 1; }
    if r.cyl_vb.id != 0 { n += 1; } if r.cyl_ib.id != 0 { n += 1; }
    if r.cone_vb.id != 0 { n += 1; } if r.cone_ib.id != 0 { n += 1; }
    if r.shard_vb.id != 0 { n += 1; } if r.shard_ib.id != 0 { n += 1; }
    if r.pine_vb.id != 0 { n += 1; } if r.pine_ib.id != 0 { n += 1; }
    if r.grass_vb.id != 0 { n += 1; } if r.grass_ib.id != 0 { n += 1; }
    if r.rock_vb.id != 0 { n += 1; } if r.rock_ib.id != 0 { n += 1; }
    if r.inst_vb.id != 0 { n += 1; } if r.cyl_inst_vb.id != 0 { n += 1; }
    if r.cone_inst_vb.id != 0 { n += 1; } if r.shard_inst_vb.id != 0 { n += 1; }
    if r.pine_inst_vb.id != 0 { n += 1; } if r.grass_inst_vb.id != 0 { n += 1; }
    if r.rock_inst_vb.id != 0 { n += 1; } if r.mesh_inst_vb.id != 0 { n += 1; }
    if r.terrain_vb.id != 0 { n += 1; } if r.terrain_ib.id != 0 { n += 1; }
    if r.outer_vb.id != 0 { n += 1; } if r.outer_ib.id != 0 { n += 1; }
    if r.part_vb.id != 0 { n += 1; } if r.part_ib.id != 0 { n += 1; }
    if r.part_inst_vb.id != 0 { n += 1; } if r.gpu_part_buf.id != 0 { n += 1; }
    if r.mat_buf.id != 0 { n += 1; } if r.light_buf.id != 0 { n += 1; }
    if r.decal_buf.id != 0 { n += 1; } if r.bone_buf.id != 0 { n += 1; }
    if r.cluster_buf.id != 0 { n += 1; }
    if r.gpu_cull_src_buf.id != 0 { n += 1; }
    if r.gpu_cull_dst_vb.id != 0 { n += 1; }
    if r.gpu_indirect_cmd_buf.id != 0 { n += 1; }
    if r.skin_vb.id != 0 { n += 1; } if r.skin_ib.id != 0 { n += 1; }

    if r.texgen_pipe.id != 0 { n += 1; }
    if r.brdf_pipe.id != 0 { n += 1; } if r.sky_cube_pipe.id != 0 { n += 1; }
    if r.irrad_pipe.id != 0 { n += 1; } if r.pmrem_pipe.id != 0 { n += 1; }
    if r.sky_pipe.id != 0 { n += 1; }
    if r.box_shadow_p.id != 0 { n += 1; } if r.mesh_shadow_p.id != 0 { n += 1; }
    if r.mesh_cutout_shadow_p.id != 0 { n += 1; }
    if r.terr_shadow_p.id != 0 { n += 1; }
    if r.pbr_pipe.id != 0 { n += 1; } if r.wire_pipe.id != 0 { n += 1; }
    if r.mesh_pbr_pipe.id != 0 { n += 1; } if r.mesh_cutout_pipe.id != 0 { n += 1; }
    if r.mesh_wire_pipe.id != 0 { n += 1; }
    if r.mesh_trans_pipe.id != 0 { n += 1; } if r.skin_pipe.id != 0 { n += 1; }
    if r.probe_mesh_pipe.id != 0 { n += 1; } if r.probe_box_pipe.id != 0 { n += 1; }
    if r.probe_terr_pipe.id != 0 { n += 1; }
    if r.terrain_pipe.id != 0 { n += 1; } if r.terrain_wire.id != 0 { n += 1; }
    if r.part_alpha.id != 0 { n += 1; } if r.part_add.id != 0 { n += 1; }
    if r.gpu_part_pipe.id != 0 { n += 1; } if r.gpu_part_comp.id != 0 { n += 1; }
    if r.froxel_inj_comp.id != 0 { n += 1; } if r.froxel_acc_comp.id != 0 { n += 1; }
    if r.cluster_comp.id != 0 { n += 1; }
    if r.hiz_copy_comp.id != 0 { n += 1; }
    if r.hiz_down_comp.id != 0 { n += 1; }
    if r.gpu_cull_comp.id != 0 { n += 1; }
    if r.gtao_pipe.id != 0 { n += 1; } if r.gi_ssr_pipe.id != 0 { n += 1; }
    if r.denoise_pipe.id != 0 { n += 1; } if r.deferred_pipe.id != 0 { n += 1; }
    if r.taa_pipe.id != 0 { n += 1; } if r.dof_pipe.id != 0 { n += 1; }
    if r.bloom_down_pipe.id != 0 { n += 1; } if r.bloom_up_pipe.id != 0 { n += 1; }
    if r.tonemap_pipe.id != 0 { n += 1; }

    if r.csm_c0.id != 0 { n += 1; } if r.csm_c1.id != 0 { n += 1; }
    if r.csm_c2.id != 0 { n += 1; } if r.spot_shadow.id != 0 { n += 1; }
    if r.brdf_lut.id != 0 { n += 1; } if r.env_cube.id != 0 { n += 1; }
    if r.irrad_cube.id != 0 { n += 1; } if r.prefilter_cube.id != 0 { n += 1; }
    if r.froxel_scatter.id != 0 { n += 1; } if r.froxel_accum.id != 0 { n += 1; }
    if r.hiz_tex.id != 0 { n += 1; }
    if r.tex_array.id != 0 { n += 1; }
    if r.decal_array.id != 0 { n += 1; } if r.probe_depth.id != 0 { n += 1; }
    if r.hdr_direct.id != 0 { n += 1; } if r.gbuf_norm_rough.id != 0 { n += 1; }
    if r.gbuf_alb_metal.id != 0 { n += 1; } if r.gbuf_vel_extra.id != 0 { n += 1; }
    if r.hdr_depth.id != 0 { n += 1; }
    if r.hdr_hist_a.id != 0 { n += 1; } if r.hdr_hist_b.id != 0 { n += 1; }
    if r.gi_hist_a.id != 0 { n += 1; } if r.gi_hist_b.id != 0 { n += 1; }
    if r.ssr_hist_a.id != 0 { n += 1; } if r.ssr_hist_b.id != 0 { n += 1; }
    if r.ssr_hdr_pyr.id != 0 { n += 1; }
    if r.linear_clamp.id != 0 { n += 1; }
    if r.nearest_clamp.id != 0 { n += 1; }
    if r.linear_repeat.id != 0 { n += 1; }
    if r.decal_sampler.id != 0 { n += 1; }
    return n;
}

// Bake Real 6-Face 3D Scene Reflection Probe (Sky + Live 3D Trees/Buildings/Props/Terrain -> env_cube)
// + Diffuse Irradiance Cubemap + 5-Mip GGX PMREM Specular Prefilter Cubemap!
// Conservative bounds for consecutive instance records. These runs address
// the original upload for probes and for any shadow set that cannot fit together.
let BOX_GROUP_SIZE: i64 = 16;

struct BoxGroup {
    center: float3,
    half: float3,
    wind: f32,
    common_shape: bool,
}

struct ShadowSpan {
    end: i64,
    kind: i32,
}

// Both the group bounds and the fine test must enclose the same vertex motion.
fn box_cast_radius(b: const BoxInstance&, wind: f32) -> f32 {
    // rotate_q has norm <= max(1, 2*|q|^2-1), even off the unit sphere.
    let stretch = max(1.0, 2.0 * dot(b.rotation, b.rotation) - 1.0);
    let sway = if b.color[3] >= 135 && b.color[3] <= 152 { 0.36 * abs(wind) } else { 0.0 };
    length(b.half) * stretch * 1.001 + 0.001 + sway
}

// Outside (-1), intersecting (0), inside (1). Only a straddling group
// needs per-instance tests, and the two cascades classify independently.
fn shadow_group_side(f: const culling::Frustum&, g: BoxGroup) -> i32 {
    var side: i32 = 1;
    for p in f.planes {
        let reach = abs(p.n.x)*g.half.x + abs(p.n.y)*g.half.y + abs(p.n.z)*g.half.z;
        let distance = dot(p.n, g.center) + p.d;
        if distance < -reach { return -1; }
        if distance <= reach { side = 0; }
    }
    side
}

fn shadow_class(near: bool, mid: bool, interior: bool) -> i32
    ensures near_range: near == (result >= 0 && result <= 2)
    ensures mid_range: mid == (result >= 1 && result <= 4)
    ensures compact_range: (mid && interior) == (result == 2 || result == 3)
{
    if near { if !mid { 0 } else if interior { 2 } else { 1 } }
    else { if !mid { 5 } else if interior { 3 } else { 4 } }
}

fn shadow_span(spans: ShadowSpan[>..]&, end: i64, kind: i32) {
    let last = spans.len - 1;
    if last >= 0 && spans[last].kind == kind {
        spans[last].end = end;
    } else {
        spans.push(ShadowSpan { end: end, kind: kind });
    }
}

// A directional shadow sees the same projected edge vectors for every
// translated copy of one shape. Keep a static index range for each possible
// facing mask, sharing the original vertex buffer and preserving triangle order.
struct ShadowFaces {
    first: i64 = 0,
    count: i64 = 0,
}

struct ShadowSubset {
    faces: ShadowFaces = ShadowFaces { .. },
    begin: i64 = 0,
    end: i64 = 0,
}

fn init_shadow_faces(r: Renderer3D&, vertices: const Vertex[:], ids: u16[>..]&) {
    r.shadow_positions.clear();
    r.shadow_faces = [ShadowFaces { .. }; 64];
    // Six 3x3 patches from build_cube. Other layouts keep the original draw.
    if ids.len != 324 { return; }
    var base: u16[>..] = [];
    base.append(ids[..]);
    for id in base { r.shadow_positions.push(vertices[id].pos); }
    for mask in 1..63 {
        // At least one patch of each opposite pair must remain.
        if (mask & 3) == 0 || (mask & 12) == 0 || (mask & 48) == 0 { continue; }
        let first = ids.len;
        for face in 6 {
            if (mask & (1 << face)) != 0 { ids.append(base[face*54..face*54+54]); }
        }
        r.shadow_faces[mask] = ShadowFaces { first, ids.len - first };
    }
}

fn shadow_pixel(v: float3, b: BoxInstance, vp: gfx::mat4) -> float2 {
    let d = geometry_kit::qrot(b.rotation, v * b.half);
    let clip = gfx::mul(vp, float4 { d.x, d.y, d.z, 0.0 });
    return float2 { clip.x, clip.y } * (SHADOW_SIZE as f32 * 0.5);
}

// Only fully contained, bounded, rigid groups reach this draw. A back
// face must stay clockwise even after rounding both projected edges.
// Allow 1/16 pixel per vertex component for FP32 and subpixel snapping.
fn shadow_backface(a: float2, b: float2, c: float2) -> bool {
    let u = b - a;
    let v = c - a;
    let error: f32 = 0.125;
    let bound = error * (abs(u.x)+abs(u.y)+abs(v.x)+abs(v.y)+2.0*error);
    return u.x*v.y - u.y*v.x < -bound;
}

fn shadow_face_range(r: const Renderer3D&, b: BoxInstance, vp: gfx::mat4) -> ShadowFaces {
    if r.shadow_positions.len != 324 || vp.c0.w != 0 || vp.c1.w != 0 || vp.c2.w != 0 || vp.c3.w != 1 {
        return ShadowFaces { .. };
    }
    var mask: i64 = 0;
    for face in 6 {
        for tri in 18 {
            let i = face * 54 + tri * 3;
            let a = shadow_pixel(r.shadow_positions[i], b, vp);
            let p = shadow_pixel(r.shadow_positions[i+1], b, vp);
            let q = shadow_pixel(r.shadow_positions[i+2], b, vp);
            if !shadow_backface(a, p, q) { mask |= 1 << face; break; }
        }
    }
    return r.shadow_faces[mask];
}

fn same_shadow_shape(b: BoxInstance, common: BoxInstance) -> bool {
    return b.half.x == common.half.x && b.half.y == common.half.y && b.half.z == common.half.z &&
        b.rotation.x == common.rotation.x && b.rotation.y == common.rotation.y &&
        b.rotation.z == common.rotation.z && b.rotation.w == common.rotation.w &&
        abs(b.position.x) <= 128 && abs(b.position.y) <= 128 && abs(b.position.z) <= 128 &&
        dot(b.half, b.half) <= 16 && dot(b.rotation, b.rotation) <= 1.001 &&
        (b.color[3] < 135 || b.color[3] > 152);
}

// The compact interval is a subset of the complete packed draw. Keep
// clipped and mixed-shape casters on the full index stream at both ends.
fn draw_shadow_boxes(r: Renderer3D&, view: i64, first: i64, count: i64) {
    gfx::bind_vertex_buffer(0, r.cube_vb, 0);
    gfx::bind_vertex_buffer(1, r.inst_vb, 0);
    gfx::bind_index_buffer(r.cube_ib, 2);
    let part = if view == 6 || view == 7 { r.shadow_subsets[view-6] } else { ShadowSubset { .. } };
    let n = part.end - part.begin;
    if part.faces.count == 0 || n <= 0 || part.begin < first || part.end > first+count {
        gfx::draw_indexed(r.cube_indices, count, 0, 0, first);
        return;
    }
    if part.begin > first {
        gfx::draw_indexed(r.cube_indices, part.begin-first, 0, 0, first);
        r.last_shadow_extra_draws += 1;
    }
    gfx::draw_indexed(part.faces.count, n, part.faces.first, 0, part.begin);
    r.last_shadow_reduced += n;
    r.last_shadow_indices_saved += n * (r.cube_indices - part.faces.count);
    if part.end < first+count {
        gfx::draw_indexed(r.cube_indices, first+count-part.end, 0, 0, part.end);
        r.last_shadow_extra_draws += 1;
    }
}

fn build_box_groups(r: Renderer3D&, src: const BoxInstance[:], wind: f32) -> bool {
    r.box_groups.clear();
    var animated = false;
    for group in (src.len + BOX_GROUP_SIZE - 1) / BOX_GROUP_SIZE {
        let start = group * BOX_GROUP_SIZE;
        var common = true;
        var lo = src[start].position;
        var hi = lo;
        for j in min(BOX_GROUP_SIZE, src.len - start) {
            let b = src[start + j];
            common = common && same_shadow_shape(b, src[0]);
            let radius = box_cast_radius(b, wind);
            if b.color[3] >= 135 && b.color[3] <= 152 { animated = true; }
            let p = b.position;
            lo = float3 { min(lo.x, p.x - radius), min(lo.y, p.y - radius), min(lo.z, p.z - radius) };
            hi = float3 { max(hi.x, p.x + radius), max(hi.y, p.y + radius), max(hi.z, p.z + radius) };
        }
        r.box_groups.push(BoxGroup { center: (hi + lo) * 0.5, half: (hi - lo) * 0.5, wind: wind, common_shape: common });
    }
    return animated;
}

// Depth-only draws can share an overlapping interval. Keep the full upload
// as a permutation, even when every group intersects both cascades.
// [near][both full][both interior][middle interior][middle full][neither].
// Interior runs meet at the overlap, without duplicating any instance.
fn pack_box_views(r: Renderer3D&, src: const BoxInstance[:], near_vp: gfx::mat4,
                  mid_vp: gfx::mat4, full_indices: bool = false) -> i64, i64, i64 {
    let f0 = culling::extract_frustum(near_vp.c0, near_vp.c1, near_vp.c2, near_vp.c3);
    let f1 = culling::extract_frustum(mid_vp.c0, mid_vp.c1, mid_vp.c2, mid_vp.c3);
    r.shadow_membership.clear();
    r.shadow_subsets = [ShadowSubset { .. }; 2];
    if !full_indices && src.len > 0 && r.shadow_positions.len > 0 {
        r.shadow_subsets[0].faces = shadow_face_range(r, src[0], near_vp);
        r.shadow_subsets[1].faces = shadow_face_range(r, src[0], mid_vp);
    }
    let compact = r.shadow_subsets[0].faces.count > 0 || r.shadow_subsets[1].faces.count > 0;
    var first: i64 = 0;
    for g in r.box_groups {
        let end = min(first + BOX_GROUP_SIZE, src.len);
        let a = shadow_group_side(f0, g);
        let b = shadow_group_side(f1, g);
        if a != 0 && b != 0 {
            shadow_span(r.shadow_membership, end, shadow_class(a > 0, b > 0, compact && g.common_shape));
        } else {
            for j in first..end {
                let radius = box_cast_radius(src[j], g.wind);
                let near = a > 0 || (a == 0 && culling::sphere_visible(f0, src[j].position, radius));
                let mid = b > 0 || (b == 0 && culling::sphere_visible(f1, src[j].position, radius));
                shadow_span(r.shadow_membership, j + 1, shadow_class(near, mid, false));
            }
        }
        first = end;
    }
    r.cull_boxes.clear();
    var ends: i64[6] = [0; 6];
    for kind in 6 {
        var start: i64 = 0;
        for span in r.shadow_membership {
            if span.kind == kind as i32 { r.cull_boxes.append(src[start..span.end]); }
            start = span.end;
        }
        ends[kind] = r.cull_boxes.len;
    }
    r.shadow_subsets[0].begin = ends[1];
    r.shadow_subsets[0].end = ends[2];
    r.shadow_subsets[1].begin = ends[1];
    r.shadow_subsets[1].end = ends[3];
    return ends[2], ends[0], ends[4] - ends[0];
}

// Faces 0..5, cascades 6..8. A local spotlight is selected later and
// uses the same run builder with direct calls. Preserve source instance order.
struct BoxView {
    first: i64 = 0,
    runs: i64 = 0,
    culled: i64 = 0,
}

let INDIRECT_WORDS: i64 = 5 * shaders_hiz::MAX_INDIRECT_BATCHES + MAX_MESH_PACKED +
                          MAX_MESH_PACKED / 64 + shaders_hiz::MAX_INDIRECT_BATCHES;

fn box_view_runs(r: Renderer3D&, vp: gfx::mat4, count: i64) -> BoxView {
    let first = r.box_commands.len;
    let f = culling::extract_frustum(vp.c0, vp.c1, vp.c2, vp.c3);
    var start: i64 = -1;
    var drawn: i64 = 0;
    for i in r.box_groups.len + 1 {
        let at = min(i * BOX_GROUP_SIZE, count);
        if i < r.box_groups.len && culling::aabb_visible(f, r.box_groups[i].center, r.box_groups[i].half) {
            if start < 0 { start = at; }
        } else if start >= 0 {
            r.box_commands.push(gfx::IndexedIndirectDrawCmd {
                num_indices: r.cube_indices as u32, num_instances: (at - start) as u32,
                first_instance: start as u32, ..
            });
            drawn += at - start;
            start = -1;
        }
    }
    return BoxView { first, r.box_commands.len - first, count - drawn };
}

// The subsequent Hi-Z pass overwrites this buffer only after all probe and
// shadow passes have ended. Never reuse its old data on an upload failure.
fn upload_box_runs(r: Renderer3D&) -> bool {
    let n = r.box_commands.len;
    if n == 0 { return false; }
    if !r.rhi_caps.has_indirect_draw || n > INDIRECT_WORDS / 5 {
        print("backend=", r.rhi_backend_kind, " operation=box_indirect code=",
              if n > INDIRECT_WORDS / 5 { "capacity" } else { "unsupported" },
              " quality=unchanged performance=direct_draws resource_correctness=protected");
        return false;
    }
    if !gfx::update_buffer(r.gpu_indirect_cmd_buf, bytes_of(r.box_commands)) {
        print("backend=", r.rhi_backend_kind, " operation=box_indirect code=upload_failed error=", gfx::error(),
              " quality=unchanged performance=direct_draws resource_correctness=protected");
        return false;
    }
    return true;
}

fn draw_box_groups(r: Renderer3D&, vp: gfx::mat4, count: i64, slot: i64) -> i64 {
    gfx::bind_vertex_buffer(0, r.cube_vb, 0);
    gfx::bind_index_buffer(r.cube_ib, 2);
    gfx::bind_vertex_buffer(1, r.inst_vb, 0);
    if r.box_groups.len == 0 {
        gfx::draw_indexed_instanced(r.cube_indices, count);
        return 0;
    }
    let view = if slot >= 0 { r.box_views[slot] } else { box_view_runs(r, vp, count) };
    if slot >= 0 && r.box_indirect && view.runs > 1 {
        gfx::draw_indexed_indirect(r.gpu_indirect_cmd_buf, view.first * 20, view.runs);
        r.last_box_multi_calls += 1;
        r.last_box_multi_draws += view.runs;
    } else {
        for i in view.runs {
            let cmd = r.box_commands[view.first + i];
            gfx::draw_indexed(r.cube_indices, cmd.num_instances as i64, 0, 0, cmd.first_instance as i64);
        }
    }
    return view.culled;
}

// Snapshot exactly the managed streams consumed by the local probe. A
// batch descriptor can select different records without changing the VB.
struct ProbeRange {
    mesh_id: i64,
    first: i64,
    count: i64,
    packed_first: i64,
}

struct ProbeScene {
    mesh_extent: i64 = 0,
    shared_far: bool = false,
    terrain: bool = false,
    hidden: i64 = -1,
    exclude_r: f32 = 0.0,
    intensity: f32 = 0.0,
    fog_density: f32 = 0.0,
    fog_height: f32 = 0.0,
    wind: f32 = 0.0,
    animated: bool = false,
    captured_at: f32 = 0.0,
}

fn probe_wind_boxes(src: const BoxInstance[:]) -> bool {
    for b in src {
        if b.color[3] >= 135 && b.color[3] <= 152 { return true; }
    }
    return false;
}

fn invalidate_probe_mesh(r: Renderer3D&, id: i64) {
    if !r.probe_captured { return; }
    for draw in r.probe_ranges {
        if draw.mesh_id == id { invalidate_probe(r); return; }
    }
}

fn probe_range_valid(first: i64, count: i64, limit: i64) -> bool
    ensures bounded: result == (first >= 0 && first <= limit && count > 0 && count <= limit - first)
{
    return first >= 0 && first <= limit && count > 0 && count <= limit - first;
}

fn probe_batch_drawn(r: const Renderer3D&, b: MeshDrawBatch) -> bool {
    return !b.transparent && b.count > 0 && b.mesh_id >= 0 && b.mesh_id < MAX_CUSTOM_MESHES &&
           r.custom_meshes[b.mesh_id].used;
}

fn probe_scene_matches(r: const Renderer3D&, cfg: RenderSettings, same_far: bool, time_sec: f32,
                       boxes: const BoxInstance[:], cylinders: const BoxInstance[:],
                       spheres: const BoxInstance[:], cones: const BoxInstance[:],
                       pines: const BoxInstance[:], rocks: const BoxInstance[:],
                       meshes: const MeshInstance[:], batches: const MeshDrawBatch[:]) -> bool {
    if r.probe_scene.animated && r.probe_scene.captured_at != time_sec { return false; }
    if r.probe_scene.terrain != cfg.draw_terrain || r.probe_scene.hidden != cfg.hidden_model ||
       r.probe_scene.exclude_r != cfg.probe_exclude_r || r.probe_scene.intensity != cfg.sun_intensity ||
       r.probe_scene.fog_density != cfg.fog_density || r.probe_scene.fog_height != cfg.fog_height || r.probe_scene.wind != cfg.wind { return false; }
    // Shared only for a static, box-only scene. A failed upload, changed
    // caster, terrain edit or loss of eligibility invalidates same_far.
    if r.probe_scene.shared_far { return same_far; }
    if r.probe_boxes[..] != bytes_of(boxes) || r.probe_cylinders[..] != bytes_of(cylinders) ||
       r.probe_spheres[..] != bytes_of(spheres) || r.probe_cones[..] != bytes_of(cones) ||
       r.probe_pines[..] != bytes_of(pines) || r.probe_rocks[..] != bytes_of(rocks) { return false; }
    var index: i64 = 0;
    for b in batches {
        if !probe_batch_drawn(r, b) { continue; }
        if index >= r.probe_ranges.len { return false; }
        let old = r.probe_ranges[index];
        if old.mesh_id != b.mesh_id || old.first != b.start || old.count != b.count { return false; }
        index += 1;
    }
    if index != r.probe_ranges.len { return false; }
    if index == 0 { return true; }
    if meshes.len != r.probe_scene.mesh_extent || r.probe_sources.len != r.probe_meshes.len { return false; }
    // The 88-byte mesh input ends in prev_pos and prev_rot. Only motion
    // vectors use those 28 bytes. PROBE_FS reads the current pose and material.
    let live = bytes_of(meshes);
    let saved = bytes_of(r.probe_meshes);
    let stride: i64 = 88;
    let current: i64 = 60;
    if live.len != meshes.len * stride { return false; }
    for src, i in r.probe_sources {
        let a = src * stride;
        let b = i * stride;
        if live[a..a+current] != saved[b..b+current] { return false; }
    }
    return true;
}

fn clear_probe_scene(r: Renderer3D&) {
    r.probe_scene = ProbeScene { .. };
    r.probe_boxes.clear();
    r.probe_cylinders.clear();
    r.probe_spheres.clear();
    r.probe_cones.clear();
    r.probe_pines.clear();
    r.probe_rocks.clear();
    r.probe_meshes.clear();
    r.probe_sources.clear();
    r.probe_ranges.clear();
}

// render_frame validates every nonempty opaque range before reaching
// this point. Compact their union once, retaining draw order and overlap.
// The per-source offsets are prefix counts, so each draw stays contiguous.
fn prepare_probe_meshes(r: Renderer3D&, meshes: const MeshInstance[:], batches: const MeshDrawBatch[:]) {
    invalidate_probe(r);
    clear_probe_scene(r);
    if batches.len == 0 { return; }
    var offsets: i64[>..] = [];
    offsets.resize(meshes.len + 1, 0);
    for b in batches {
        if !probe_batch_drawn(r, b) { continue; }
        offsets[b.start] += 1;
        offsets[b.start+b.count] -= 1;
        r.probe_ranges.push(ProbeRange { mesh_id: b.mesh_id, first: b.start, count: b.count, packed_first: 0 });
    }
    if r.probe_ranges.len == 0 { return; }
    r.probe_scene.mesh_extent = meshes.len;
    var coverage: i64 = 0;
    for i in meshes.len {
        coverage += offsets[i];
        offsets[i] = r.probe_meshes.len;
        if coverage > 0 {
            r.probe_sources.push(i);
            r.probe_meshes.push(meshes[i]);
        }
    }
    for i in r.probe_ranges.len {
        let src = r.probe_ranges[i].first;
        r.probe_ranges[i].packed_first = offsets[src];
    }
}

fn save_probe_scene(r: Renderer3D&, cfg: RenderSettings, share_far: bool, time_sec: f32,
                    boxes: const BoxInstance[:], cylinders: const BoxInstance[:],
                    spheres: const BoxInstance[:], cones: const BoxInstance[:],
                    pines: const BoxInstance[:], rocks: const BoxInstance[:]) {
    r.probe_scene.shared_far = share_far;
    r.probe_scene.terrain = cfg.draw_terrain;
    r.probe_scene.hidden = cfg.hidden_model;
    r.probe_scene.exclude_r = cfg.probe_exclude_r;
    r.probe_scene.intensity = cfg.sun_intensity;
    r.probe_scene.fog_density = cfg.fog_density;
    r.probe_scene.fog_height = cfg.fog_height;
    r.probe_scene.wind = cfg.wind;
    if share_far { return; }
    r.probe_scene.captured_at = time_sec;
    if cfg.wind != 0 {
        r.probe_scene.animated = probe_wind_boxes(boxes) || probe_wind_boxes(cylinders) ||
            probe_wind_boxes(spheres) || probe_wind_boxes(cones) || probe_wind_boxes(pines) ||
            probe_wind_boxes(rocks) || probe_wind_boxes(r.asset_parts[..]) || probe_wind_boxes(r.model_parts[..]);
        for m in r.probe_meshes {
            if m.mat_flags.z > 0.5 { r.probe_scene.animated = true; break; }
        }
    }
    r.probe_boxes.append(bytes_of(boxes));
    r.probe_cylinders.append(bytes_of(cylinders));
    r.probe_spheres.append(bytes_of(spheres));
    r.probe_cones.append(bytes_of(cones));
    r.probe_pines.append(bytes_of(pines));
    r.probe_rocks.append(bytes_of(rocks));
}

fn probe_dirty(r: const Renderer3D&, sun: float3, cfg: RenderSettings, want_probe: bool) -> bool {
    let probe_moved = length(cfg.probe_pos - r.probe_pos_cache) > 0.35;
    return !r.ibl_baked
               || r.probe_captured != want_probe || (want_probe && probe_moved)
               || r.ibl_weather != cfg.weather
               || abs(r.ibl_sun_y - sun.y) > 0.015
               || abs(r.ibl_sun_z - sun.z) > 0.025
               || abs(r.ibl_sun_x - sun.x) > 0.025
               || abs(r.ibl_clouds - cfg.cloud_coverage) > 0.03;
}

fn probe_failure(r: Renderer3D&, op: const u8[:]) {
    invalidate_probe(r);
    print("backend=", r.rhi_backend_kind, " operation=", op, " code=failed error=", gfx::error(),
          " quality=frame_unavailable performance=skipped resource_correctness=cache_invalidated");
}

fn upload_instances(r: Renderer3D&, buffer: gfx::Buffer, offset: i64, src: const BoxInstance[:],
                    op: const u8[:], uploads: i64&) -> bool {
    if src.len == 0 { return true; }
    if !gfx::update_buffer(buffer, offset, bytes_of(src)) {
        probe_failure(r, op);
        return false;
    }
    uploads += 1;
    return true;
}

fn bake_ibl_or_probe(r: Renderer3D&, sun: float3, cfg: RenderSettings, time_sec: f32,
                     box_n: i64, cyl_n: i64, sphere_n: i64, cone_n: i64, pine_n: i64, rock_n: i64,
                     want_probe: bool) -> bool {
    let env_t = float4 { time_sec, cfg.wind, cfg.weather, 0.0 };
    let pubo = ProbeUBO {
        sun_dir:      float4 { sun.x, sun.y, sun.z, cfg.sun_intensity },
        probe_pos:    float4 { cfg.probe_pos.x, cfg.probe_pos.y, cfg.probe_pos.z, cfg.probe_exclude_r },
        weather_info: float4 { cfg.weather, cfg.fog_density, cfg.fog_height, time_sec },
    };

    // 1. Render physical sky dome + REAL 3D scene geometry into all 6 faces of env_cube (mip 0)!
    // IMPORTANT: clear_color=true ONLY on face 0 — in k-gfx/SDL3 GPU, clear_color=true sets cycle=true!
    for face in 6 {
        var pd = gfx::PassDesc {
            depth:       r.probe_depth, layer: face as i32, mip: 0,
            clear_color: face == 0, clear_depth: true,
        };
        pd.color[0] = r.env_cube;
        if !gfx::begin_pass(pd) { return false; }
        gfx::bind(r.sky_cube_pipe);
        gfx::uniforms(gfx::FRAGMENT, 0, CubeBakeUBO {
            sun_dir:  float4 { sun.x, sun.y, sun.z, face },
            env_info: float4 { cfg.weather, cfg.cloud_coverage, 0.0, time_sec },
        });
        gfx::draw(3);

        if want_probe {
            let fvp = cube_face_vp(cfg.probe_pos, face, 0.15, 220.0);
            let subo = SceneUBO {
                view_proj: fvp, prev_view_proj: fvp, env_time: env_t, jitter_cur: float4 { 0.0, 0.0, 0.0, 0.0 },
            };
            if r.probe_ranges.len > 0 {
                gfx::bind(r.probe_mesh_pipe);
                gfx::bind_texture(gfx::FRAGMENT, 0, r.tex_array, r.linear_repeat);
                gfx::bind_texture(gfx::FRAGMENT, 1, r.decal_array, r.decal_sampler);
                gfx::bind_storage_buffer(gfx::FRAGMENT, 0, r.mat_buf);
                gfx::uniforms(gfx::VERTEX, 0, subo);
                gfx::uniforms(gfx::FRAGMENT, 0, pubo);
                gfx::bind_vertex_buffer(1, r.mesh_inst_vb, 0);
                for b in r.probe_ranges {
                    let cm = r.custom_meshes[b.mesh_id];
                    gfx::bind_vertex_buffer(0, cm.vb, 0);
                    gfx::bind_index_buffer(cm.ib, 4);
                    gfx::draw_indexed(cm.index_count, b.count, 0, 0, b.packed_first);
                }
            }
            if box_n > 0 || cyl_n > 0 || sphere_n > 0 || cone_n > 0 || pine_n > 0 || rock_n > 0
                || r.asset_draws.len > 0 || r.model_draws.len > 0 {
                gfx::bind(r.probe_box_pipe);
                gfx::bind_texture(gfx::FRAGMENT, 0, r.tex_array, r.linear_repeat);
                gfx::bind_texture(gfx::FRAGMENT, 1, r.decal_array, r.decal_sampler);
                gfx::bind_storage_buffer(gfx::FRAGMENT, 0, r.mat_buf);
                gfx::uniforms(gfx::VERTEX, 0, subo);
                gfx::uniforms(gfx::FRAGMENT, 0, pubo);
                if box_n > 0 {
                    r.last_probe_box_culled += draw_box_groups(r, fvp, box_n, face);
                }
                draw_asset(r);
                let face_frustum = culling::extract_frustum(fvp.c0, fvp.c1, fvp.c2, fvp.c3);
                let _ = draw_models(r, face_frustum, false, cfg.hidden_model);
                let _ = draw_round(r, cyl_n, sphere_n);
                if cone_n > 0 {
                    gfx::bind_vertex_buffer(0, r.cone_vb, 0); gfx::bind_vertex_buffer(1, r.cone_inst_vb, 0);
                    gfx::bind_index_buffer(r.cone_ib, 2); gfx::draw_indexed_instanced(r.cone_indices, cone_n);
                }
                if pine_n > 0 {
                    gfx::bind_vertex_buffer(0, r.pine_vb, 0); gfx::bind_vertex_buffer(1, r.pine_inst_vb, 0);
                    gfx::bind_index_buffer(r.pine_ib, 2); gfx::draw_indexed_instanced(r.pine_indices, pine_n);
                }
                if rock_n > 0 {
                    gfx::bind_vertex_buffer(0, r.rock_vb, 0); gfx::bind_vertex_buffer(1, r.rock_inst_vb, 0);
                    gfx::bind_index_buffer(r.rock_ib, 2); gfx::draw_indexed_instanced(r.rock_indices, rock_n);
                }
            }
            if cfg.draw_terrain && r.terrain_indices > 0 {
                gfx::bind(r.probe_terr_pipe);
                gfx::bind_texture(gfx::FRAGMENT, 0, r.tex_array, r.linear_repeat);
                gfx::bind_texture(gfx::FRAGMENT, 1, r.decal_array, r.decal_sampler);
                gfx::bind_storage_buffer(gfx::FRAGMENT, 0, r.mat_buf);
                gfx::uniforms(gfx::VERTEX, 0, subo);
                gfx::uniforms(gfx::FRAGMENT, 0, pubo);
                gfx::bind_vertex_buffer(0, r.terrain_vb, 0);
                gfx::bind_index_buffer(r.terrain_ib, 2);
                gfx::draw_indexed(r.terrain_indices);
            }
        }
        gfx::end_pass();
    }
    gfx::generate_mips(r.env_cube);

    // 2. Cosine-weighted hemisphere diffuse irradiance cubemap convolution (32x32x6)
    for face in 6 {
        var pd = gfx::PassDesc { layer: face as i32, mip: 0, clear_color: face == 0, clear_depth: false };
        pd.color[0] = r.irrad_cube;
        if !gfx::begin_pass(pd) { return false; }
        gfx::bind(r.irrad_pipe);
        gfx::bind_texture(gfx::FRAGMENT, 0, r.env_cube, r.linear_clamp);
        gfx::uniforms(gfx::FRAGMENT, 0, CubeBakeUBO {
            sun_dir:  float4 { sun.x, sun.y, sun.z, face },
            env_info: float4 { cfg.weather, cfg.cloud_coverage, 0.0, 0.0 },
        });
        gfx::draw(3);
        gfx::end_pass();
    }

    // 3. GGX importance-sampled 5-mip PMREM specular prefilter cubemap (roughness 0.0 .. 1.0)
    for mip in 5 {
        let rough = mip as f32 / 4.0;
        for face in 6 {
            var pd = gfx::PassDesc { layer: face as i32, mip: mip as i32, clear_color: mip == 0 && face == 0, clear_depth: false };
            pd.color[0] = r.prefilter_cube;
            if !gfx::begin_pass(pd) { return false; }
            gfx::bind(r.pmrem_pipe);
            gfx::bind_texture(gfx::FRAGMENT, 0, r.env_cube, r.linear_clamp);
            gfx::uniforms(gfx::FRAGMENT, 0, CubeBakeUBO {
                sun_dir:  float4 { sun.x, sun.y, sun.z, face },
                env_info: float4 { cfg.weather, cfg.cloud_coverage, rough, 0.0 },
            });
            gfx::draw(3);
            gfx::end_pass();
        }
    }

    if gfx::misuse_count() != 0 { return false; }
    r.ibl_baked = true;
    r.probe_captured = want_probe;
    r.last_probe_refreshed = true;
    r.probe_pos_cache = cfg.probe_pos;
    r.ibl_weather = cfg.weather;
    r.ibl_sun_z = sun.z;
    r.ibl_sun_y = sun.y;
    r.ibl_sun_x = sun.x;
    r.ibl_clouds = cfg.cloud_coverage;
    return true;
}

// One allocation for all the round meshes, with absolute indices.
// The physical cylinder follows the 32-sided hull and uses flat caps.
// The world renderer also appends the original chamfered mesh.
fn init_shapes(r: Renderer3D&, exact: bool) {
    var verts:   Vertex[>..] = [];
    var indices: u16[>..]    = [];
    if exact { build_exact_cube(verts, indices); }
    else { build_cube(verts, indices); }
    r.cube_vb = gfx::vertex_buffer(bytes_of(verts));
    r.cube_indices = indices.len;
    r.shadow_positions.clear();
    let driver = gfx::driver();
    if !exact && (driver == "metal" || driver == "direct3d12") {
        init_shadow_faces(r, verts[..], indices);
    }
    r.cube_ib = gfx::index_buffer(bytes_of(indices));

    verts.clear(); indices.clear();
    build_cylinder(verts, indices);
    r.cyl_indices = indices.len;
    build_sphere(verts, indices);
    r.sphere_indices = indices.len - r.cyl_indices;
    r.bevel_indices = 0;
    if !exact {
        var bevel: Vertex[>..] = [];
        var tris:  u16[>..]    = [];
        build_beveled_cylinder(bevel, tris);
        for i in tris { indices.push(i + verts.len as u16); }
        verts.append(bevel[..]);
        r.bevel_indices = tris.len;
    }
    r.cyl_vb = gfx::vertex_buffer(bytes_of(verts));
    r.cyl_ib = gfx::index_buffer(bytes_of(indices));
    let empty:   u8[>..]        = [];
    let one_box: BoxInstance[1] = [default<BoxInstance>()];
    let ibytes = bytes_of(one_box).len;
    r.inst_vb = gfx::buffer(gfx::BUFFER_VERTEX, MAX_INSTANCES * ibytes, empty);
    r.sphere_inst_offset = MAX_CYLINDERS * ibytes;
    r.cyl_inst_vb = gfx::buffer(gfx::BUFFER_VERTEX, (MAX_CYLINDERS + MAX_SPHERES) * ibytes, empty);
}

// One validated PBR artifact plus the managed, non-wireframe pass variants.
// The SDL cache key is the pipeline and attachment formats/sample count.
// Faces, mip levels and cascades with identical layouts share a variant.
let MANAGED_WARM_COUNT: i64 = 29;

fn warm_layout(r: const Renderer3D&, label: const u8[:], pass: gfx::PassDesc,
               pipes: const gfx::Pipeline[:]) -> bool {
    if pipes.len == 0 || !managed_operation_allowed(r, "warm_pipeline") { return false; }
    for p in pipes {
        if p.id == 0 || !gfx::warm_pipeline(p, pass) {
            print("backend=", r.rhi_backend_kind, " operation=warm_pipeline code=pso_failed pass=", label,
                  " pipeline=", p.id, " error=", gfx::error(),
                  " quality=variant_unavailable performance=warmup_stopped resource_correctness=protected");
            return false;
        }
    }
    true
}

fn warm_managed_layouts(r: const Renderer3D&, gbuffer: gfx::PassDesc) -> i64 {
    if !r.pso_artifact_validated || !managed_operation_allowed(r, "warm_managed_layouts") { return 0; }
    var count: i64 = 1;
    let opaque: gfx::Pipeline[5] = [r.sky_pipe, r.mesh_pbr_pipe, r.mesh_cutout_pipe, r.skin_pipe, r.terrain_pipe];
    if !warm_layout(r, "gbuffer", gbuffer, opaque[..]) { return 0; }
    count += opaque.len;
    let shadows: gfx::Pipeline[4] = [r.box_shadow_p, r.mesh_shadow_p, r.mesh_cutout_shadow_p, r.terr_shadow_p];
    let depth = gfx::PassDesc { depth: r.csm_c0 };
    if !warm_layout(r, "shadow", depth, shadows[..]) { return 0; }
    count += shadows.len;
    var cube = gfx::PassDesc { depth: r.probe_depth };
    cube.color[0] = r.env_cube;
    let probes: gfx::Pipeline[4] = [r.sky_cube_pipe, r.probe_mesh_pipe, r.probe_box_pipe, r.probe_terr_pipe];
    if !warm_layout(r, "probe", cube, probes[..]) { return 0; }
    count += probes.len;
    var forward = gfx::PassDesc { depth: r.hdr_depth };
    forward.color[0] = r.hdr_lit;
    let transparent: gfx::Pipeline[4] = [r.mesh_trans_pipe, r.part_alpha, r.part_add, r.gpu_part_pipe];
    if !warm_layout(r, "forward", forward, transparent[..]) { return 0; }
    count += transparent.len;
    var gi = gfx::PassDesc { clear_depth: false };
    gi.color[0] = r.gi_raw;
    gi.color[1] = r.ssr_raw;
    let indirect: gfx::Pipeline[1] = [r.gi_ssr_pipe];
    if !warm_layout(r, "gi_ssr", gi, indirect[..]) { return 0; }
    count += indirect.len;
    let post: gfx::Pipeline[9] = [r.irrad_pipe, r.pmrem_pipe, r.gtao_pipe, r.denoise_pipe,
        r.deferred_pipe, r.taa_pipe, r.dof_pipe, r.bloom_down_pipe, r.bloom_up_pipe];
    let targets: gfx::Texture[9] = [r.irrad_cube, r.prefilter_cube, r.gtao_tex, r.gtao_tmp,
        r.hdr_lit, r.hdr_hist_a, r.dof_tex, r.bloom_0, r.bloom_up_0];
    for i in post.len {
        var color = gfx::PassDesc { clear_depth: false };
        color.color[0] = targets[i];
        if !warm_layout(r, "single_color", color, post[i..i+1]) { return 0; }
        count += 1;
    }
    var screen = gfx::PassDesc { depth: gfx::screen_depth() };
    screen.color[0] = gfx::screen();
    let final_pass: gfx::Pipeline[1] = [r.tonemap_pipe];
    if screen.depth.id == 0 || !warm_layout(r, "screen", screen, final_pass[..]) { return 0; }
    count + final_pass.len
}

fn init(r: Renderer3D&) {
    if r.ready || r.native_scene_ready { shutdown(r); }
    // The gfx package clears the screen through an SDL_GPU command buffer
    // during open(). Complete that bootstrap submission before probing the
    // isolated native Metal stream, otherwise the ownership guard correctly
    // rejects the probe as a mixed submission.
    gfx::flush();
    r.rhi_backend_kind = gfx::backend_kind();
    r.rhi_caps = gfx::caps();
    r.rhi_native_probe_ok = false;
    r.rhi_native_probe_failures = 0;
    r.rhi_native_operation_mask = 0;
    if gfx::native_operation_supported(gfx::NATIVE_OP_QUEUE_SUBMIT) {
        r.rhi_native_operation_mask |= 1;
    }
    if gfx::native_operation_supported(gfx::NATIVE_OP_FENCE_WAIT) {
        r.rhi_native_operation_mask |= 2;
    }
    if gfx::native_operation_supported(gfx::NATIVE_OP_HEAP_ALIAS) {
        r.rhi_native_operation_mask |= 4;
    }
    if gfx::native_operation_supported(gfx::NATIVE_OP_DESCRIPTOR_TABLE) {
        // Operation 17 is a fixed table. Bit 3 remains reserved for bindless.
        r.rhi_native_operation_mask |= 65536;
    }
    if gfx::native_operation_supported(gfx::NATIVE_OP_COMMAND_BUFFER) {
        r.rhi_native_operation_mask |= 16;
    }
    if gfx::native_operation_supported(gfx::NATIVE_OP_RENDER_ENCODER) {
        r.rhi_native_operation_mask |= 32;
    }
    if gfx::native_operation_supported(gfx::NATIVE_OP_COMPUTE_ENCODER) {
        r.rhi_native_operation_mask |= 64;
    }
    if gfx::native_operation_supported(gfx::NATIVE_OP_RESOURCE_OWNERSHIP) {
        r.rhi_native_operation_mask |= 128;
    }
    if gfx::native_operation_supported(gfx::NATIVE_OP_INDEXED_DRAW) {
        r.rhi_native_operation_mask |= 512;
    }
    if gfx::native_operation_supported(gfx::NATIVE_OP_TEXTURE_UPLOAD) {
        r.rhi_native_operation_mask |= 1024;
    }
    if gfx::native_operation_supported(gfx::NATIVE_OP_POST_PROCESS) {
        r.rhi_native_operation_mask |= 2048;
    }
    if gfx::native_operation_supported(gfx::NATIVE_OP_TEXTURE_ARRAY) {
        r.rhi_native_operation_mask |= 4096;
    }
    if gfx::native_operation_supported(gfx::NATIVE_OP_DEPTH_ATTACHMENT) {
        r.rhi_native_operation_mask |= 8192;
    }
    if gfx::native_operation_supported(gfx::NATIVE_OP_TEXTURE_ARRAY_IMAGE) {
        r.rhi_native_operation_mask |= 16384;
    }
    if gfx::native_operation_supported(gfx::NATIVE_OP_SAMPLER) {
        r.rhi_native_operation_mask |= 32768;
    }
    let probe_native = gfx::native_rhi_device(r.rhi_caps, r.rhi_backend_kind);
    let has_native_swapchain = r.rhi_backend_kind != gfx::BACKEND_SDL_GPU &&
                               gfx::native_swapchain_available(probe_native);
    if has_native_swapchain { r.rhi_native_operation_mask |= 256; }
    // Probe the native adapter before advertising its operations. The native
    // frame path is enabled only after command, encoder, ownership, swapchain
    // and fence work all complete successfully.
    if r.rhi_backend_kind != gfx::BACKEND_SDL_GPU {
        let required_mask = if r.rhi_backend_kind == gfx::BACKEND_D3D12 {
            if has_native_swapchain { 131063 } else { 130807 }
        } else if has_native_swapchain { 65527 } else { 65271 };
        if r.rhi_backend_kind == gfx::BACKEND_VULKAN && !has_native_swapchain {
            r.rhi_native_swapchain_available = false;
            r.rhi_native_probe_ok = !has_native_swapchain && !r.rhi_caps.has_bindless &&
                rdg_runtime::vulkan_compute_mask_valid(r.rhi_native_operation_mask) &&
                rdg_runtime::probe_vulkan_compute(probe_native);
            if r.rhi_native_probe_ok {
                print("backend=Vulkan operation=swapchain code=unsupported location=render3d.init active_render_path=SDL_GPU quality=possible performance=possible resource_correctness=unaffected");
            }
        } else if (r.rhi_backend_kind == gfx::BACKEND_VULKAN &&
                   vulkan_frame_supported(r.rhi_native_operation_mask, has_native_swapchain, r.rhi_caps.has_bindless)) ||
                  (r.rhi_backend_kind != gfx::BACKEND_VULKAN && r.rhi_native_operation_mask == required_mask) {
            let native = probe_native;
            let heap = gfx::native_heap_create(native, 65536, 256);
            let descriptor_table = if gfx::native_operation_supported(gfx::NATIVE_OP_DESCRIPTOR_TABLE) {
                gfx::native_descriptor_table_create(native, 32)
            } else { gfx::NativeDescriptorTable {} };
            let start_serial = gfx::native_next_serial(native);
            let submit = gfx::native_queue_submit(native, gfx::QUEUE_GRAPHICS, start_serial - 1, start_serial);
            let waited = if submit == 1 {
                gfx::native_fence_wait(native, gfx::QUEUE_GRAPHICS, start_serial)
            } else { gfx::RHI_UNSUPPORTED };
            let owner: i64 = 0x4B585F524849;
            let owner_ok = gfx::native_owner_acquire(native, owner) == 1;
            let target = if owner_ok {
                gfx::native_texture_create(native, 4, 4, owner)
            } else { 0 };
            let depth = if target != 0 {
                gfx::native_depth_create(native, 4, 4, owner)
            } else { 0 };
            let srgb_texture_array = if depth != 0 {
                gfx::native_texture_array_create_ex(native, 1, 1, NATIVE_SCENE_TEXTURE_LAYERS, 1, true, owner)
            } else { 0 };
            let linear_texture_array = if srgb_texture_array != 0 {
                gfx::native_texture_array_create_ex(native, 1, 1, NATIVE_SCENE_TEXTURE_LAYERS, 1, false, owner)
            } else { 0 };
            let probe_texels: u8[4] = [255, 255, 255, 255];
            let probe_png: u8[70] = [137, 80, 78, 71, 13, 10, 26, 10, 0, 0, 0, 13, 73, 72, 68, 82,
                               0, 0, 0, 1, 0, 0, 0, 1, 8, 6, 0, 0, 0, 31, 21, 196, 137,
                               0, 0, 0, 13, 73, 68, 65, 84, 120, 156, 99, 248, 175, 224,
                               240, 31, 0, 5, 224, 2, 95, 120, 149, 254, 100, 0, 0, 0, 0,
                               73, 69, 78, 68, 174, 66, 96, 130];
            let texture_array_ok = if srgb_texture_array != 0 && linear_texture_array != 0 {
                gfx::native_texture_array_upload(native, srgb_texture_array, 0, probe_texels[..], owner) == 1 &&
                gfx::native_texture_array_upload(native, linear_texture_array, 0, probe_texels[..], owner) == 1
            } else { false };
            let texture_image_ok = if srgb_texture_array != 0 && linear_texture_array != 0 {
                gfx::native_texture_array_upload_image(native, srgb_texture_array, 1, probe_png[..], owner) == 1 &&
                gfx::native_texture_array_upload_image(native, linear_texture_array, 1, probe_png[..], owner) == 1
            } else { false };
            let sampler_desc = gfx::SamplerDesc { min_filter: gfx::LINEAR, mag_filter: gfx::LINEAR,
                                                   mip_filter: gfx::LINEAR, wrap_u: gfx::REPEAT,
                                                   wrap_v: gfx::REPEAT, max_anisotropy: 4.0, .. };
            let sampler = if linear_texture_array != 0 {
                gfx::native_sampler_create(native, sampler_desc, owner)
            } else { 0 };
            var render_ok = false;
            if owner_ok && target != 0 && depth != 0 && srgb_texture_array != 0 &&
               linear_texture_array != 0 && sampler != 0 && texture_array_ok && waited == 1 {
                if gfx::native_command_begin(native, gfx::QUEUE_GRAPHICS, start_serial, start_serial + 1, owner) == 1 {
                    if gfx::native_render_encoder_begin_depth(native, target, depth, owner) == 1 {
                        render_ok = gfx::native_encoder_end(native) == 1 &&
                                    gfx::native_command_end(native) == 1;
                    }
                    if !render_ok { gfx::native_command_abort(native); }
                }
            }
            let render_waited = if render_ok {
                gfx::native_fence_wait(native, gfx::QUEUE_GRAPHICS, start_serial + 1)
            } else { gfx::RHI_UNSUPPORTED };
            var compute_ok = false;
            if render_waited == 1 {
                if gfx::native_command_begin(native, gfx::QUEUE_GRAPHICS, start_serial + 1, start_serial + 2, owner) == 1 {
                    if gfx::native_compute_encoder_begin(native, owner) == 1 {
                        compute_ok = gfx::native_encoder_end(native) == 1 &&
                                     gfx::native_command_end(native) == 1;
                    }
                    if !compute_ok { gfx::native_command_abort(native); }
                }
            }
            let compute_waited = if compute_ok {
                gfx::native_fence_wait(native, gfx::QUEUE_GRAPHICS, start_serial + 2)
            } else { gfx::RHI_UNSUPPORTED };
            var swapchain_ok = !has_native_swapchain;
            if has_native_swapchain && compute_waited == 1 {
                let drawable = gfx::native_swapchain_acquire(native, 640, 360, owner);
                if drawable != 0 {
                    if gfx::native_command_begin(native, gfx::QUEUE_GRAPHICS, start_serial + 2, start_serial + 3, owner) == 1 {
                        if gfx::native_render_encoder_begin(native, drawable, owner) == 1 {
                            swapchain_ok = gfx::native_encoder_end(native) == 1 &&
                                            gfx::native_swapchain_present(native, drawable, owner) &&
                                            gfx::native_command_end(native) == 1;
                        }
                        if !swapchain_ok { gfx::native_command_abort(native); }
                    } else {
                        gfx::native_command_abort(native);
                    }
                    let swap_waited = if swapchain_ok {
                        gfx::native_fence_wait(native, gfx::QUEUE_GRAPHICS, start_serial + 3)
                    } else { gfx::RHI_UNSUPPORTED };
                    if swapchain_ok && swap_waited == 1 {
                        swapchain_ok = gfx::native_resource_release(native, drawable, owner);
                    } else {
                        swapchain_ok = false;
                        gfx::native_command_abort(native);
                    }
                }
            }
            let resource_released = if target != 0 && render_waited == 1 {
                gfx::native_resource_release(native, target, owner)
            } else { false };
            let depth_released = if depth != 0 && render_waited == 1 {
                gfx::native_resource_release(native, depth, owner)
            } else { false };
            let srgb_texture_released = if srgb_texture_array != 0 && render_waited == 1 {
                gfx::native_resource_release(native, srgb_texture_array, owner)
            } else { false };
            let linear_texture_released = if linear_texture_array != 0 && render_waited == 1 {
                gfx::native_resource_release(native, linear_texture_array, owner)
            } else { false };
            let sampler_released = if sampler != 0 && render_waited == 1 {
                gfx::native_sampler_release(native, sampler, owner)
            } else { false };
            let descriptor_table_released = if descriptor_table.id != 0 {
                gfx::native_descriptor_table_release(native, descriptor_table)
            } else { !gfx::native_operation_supported(gfx::NATIVE_OP_DESCRIPTOR_TABLE) };
            let heap_released = if heap.id != 0 {
                gfx::native_heap_release(native, heap)
            } else { false };
            let owner_released = if owner_ok {
                gfx::native_owner_release(native, owner) == 1
            } else { false };
            r.rhi_native_probe_ok = heap.id != 0 && submit == 1 && waited == 1 &&
                owner_ok && target != 0 && depth != 0 && srgb_texture_array != 0 && linear_texture_array != 0 &&
                sampler != 0 && texture_array_ok && texture_image_ok &&
                render_ok && render_waited == 1 && compute_ok && compute_waited == 1 &&
                resource_released && depth_released && srgb_texture_released && linear_texture_released && sampler_released &&
                owner_released && heap_released && descriptor_table_released && swapchain_ok;
            r.rhi_native_swapchain_available = r.rhi_native_probe_ok &&
                                              has_native_swapchain && swapchain_ok;
        }
        r.rhi_native_failure_code = gfx::native_failure_code();
        r.rhi_native_failure_count = gfx::native_failure_count();
        if !r.rhi_native_probe_ok {
            r.rhi_native_probe_failures += 1;
            // A capability bit is published only after the corresponding
            // object probe succeeds. Keep telemetry and the runtime contract
            // aligned when a device rejects the probe.
            r.rhi_native_operation_mask = 0;
            r.rhi_caps.has_async_compute = false;
            r.rhi_caps.has_heap_aliasing = false;
            r.rhi_caps.has_bindless = false;
            r.rhi_caps.has_mesh_shader = false;
            r.rhi_caps.has_ray_query = false;
        }
    }
    r.rhi_native_frame_path = false;
    r.rhi_fallback_active = true;
    if r.rhi_native_probe_ok && r.rhi_native_swapchain_available {
        let native = gfx::native_rhi_device(r.rhi_caps, r.rhi_backend_kind);
        let owner: i64 = 0x4B585F5343454E45;
        let acquired = gfx::native_owner_acquire(native, owner) == 1;
        let pipeline = if acquired {
            gfx::native_pipeline_create(native, gfx::NATIVE_PIPELINE_TRIANGLE, owner)
        } else { 0 };
        let compute_pipeline = if pipeline != 0 {
            gfx::native_pipeline_create(native, gfx::NATIVE_PIPELINE_COMPUTE_NOOP, owner)
        } else { 0 };
        let mesh_pipeline = if compute_pipeline != 0 {
            gfx::native_pipeline_create(native, gfx::NATIVE_PIPELINE_MESH_TEXTURED, owner)
        } else { 0 };
        let post_pipeline = if mesh_pipeline != 0 {
            gfx::native_pipeline_create(native, gfx::NATIVE_PIPELINE_POST, owner)
        } else { 0 };
        let buffer_bytes = native_scene_vertex_bytes(NATIVE_SCENE_MAX_VERTICES);
        let index_bytes = NATIVE_SCENE_MAX_INDICES * 4;
        let buffer = if pipeline != 0 && compute_pipeline != 0 && mesh_pipeline != 0 && post_pipeline != 0 {
            gfx::native_resource_create(native, gfx::NATIVE_RESOURCE_BUFFER,
                                        buffer_bytes, owner)
        } else { 0 };
        let index_buffer = if buffer != 0 {
            gfx::native_resource_create(native, gfx::NATIVE_RESOURCE_INDEX_BUFFER, index_bytes, owner)
        } else { 0 };
        let material_zero: NativeSceneMaterial[1] = [default<NativeSceneMaterial>()];
        let material = if index_buffer != 0 {
            gfx::native_resource_create(native, gfx::NATIVE_RESOURCE_MATERIAL_BUFFER,
                                        bytes_of(material_zero).len * NATIVE_SCENE_MAX_MATERIALS, owner)
        } else { 0 };
        let texture = if material != 0 {
            gfx::native_texture_array_create_ex(native, 1, 1, NATIVE_SCENE_TEXTURE_LAYERS, 1, true, owner)
        } else { 0 };
        let linear_texture = if texture != 0 {
            gfx::native_texture_array_create_ex(native, 1, 1, NATIVE_SCENE_TEXTURE_LAYERS, 1, false, owner)
        } else { 0 };
        let screen = gfx::screen_size();
        let sampler_desc = gfx::SamplerDesc { min_filter: gfx::LINEAR, mag_filter: gfx::LINEAR,
                                               mip_filter: gfx::LINEAR, wrap_u: gfx::REPEAT,
                                               wrap_v: gfx::REPEAT, max_anisotropy: 4.0, .. };
        let sampler = if linear_texture != 0 {
            gfx::native_sampler_create(native, sampler_desc, owner)
        } else { 0 };
        let target = if sampler != 0 {
            gfx::native_texture_create(native, max(1, screen.x), max(1, screen.y), owner)
        } else { 0 };
        let depth_target = if target != 0 {
            gfx::native_depth_create(native, max(1, screen.x), max(1, screen.y), owner)
        } else { 0 };
        let material_probe = if material != 0 {
            gfx::native_resource_upload(native, material, 0, bytes_of(material_zero), owner) == 1
        } else { false };
        let texture_probe_data: u8[4] = [255, 255, 255, 255];
        var texture_probe = texture != 0 && linear_texture != 0 && sampler != 0;
        for layer in NATIVE_SCENE_TEXTURE_LAYERS {
            if texture_probe && (gfx::native_texture_array_upload(native, texture, layer, texture_probe_data[..], owner) != 1 ||
                                 gfx::native_texture_array_upload(native, linear_texture, layer, texture_probe_data[..], owner) != 1) {
                texture_probe = false;
            }
        }
        if pipeline != 0 && compute_pipeline != 0 && mesh_pipeline != 0 && post_pipeline != 0 &&
           buffer != 0 && index_buffer != 0 && material != 0 && texture != 0 && linear_texture != 0 &&
           sampler != 0 && target != 0 && depth_target != 0 &&
           material_probe && texture_probe && acquired {
            r.native_scene_ready = true;
            r.native_scene_owner = owner;
            r.native_scene_pipeline = pipeline;
            r.native_scene_compute_pipeline = compute_pipeline;
            r.native_scene_mesh_pipeline = mesh_pipeline;
            r.native_scene_post_pipeline = post_pipeline;
            r.native_scene_buffer = buffer;
            r.native_scene_index_buffer = index_buffer;
            r.native_scene_material_buffer = material;
            r.native_scene_texture = texture;
            r.native_scene_linear_texture = linear_texture;
            r.native_scene_sampler = sampler;
            r.native_scene_target = target;
            r.native_scene_depth_target = depth_target;
            r.native_scene_texture_layers = NATIVE_SCENE_TEXTURE_LAYERS;
            r.native_scene_texture_width = gfx::native_resource_info(native, texture, gfx::NATIVE_RESOURCE_INFO_WIDTH);
            r.native_scene_texture_height = gfx::native_resource_info(native, texture, gfx::NATIVE_RESOURCE_INFO_HEIGHT);
            r.native_scene_texture_mips = gfx::native_resource_info(native, texture, gfx::NATIVE_RESOURCE_INFO_MIPS);
            r.native_scene_linear_texture_width = gfx::native_resource_info(native, linear_texture, gfx::NATIVE_RESOURCE_INFO_WIDTH);
            r.native_scene_linear_texture_height = gfx::native_resource_info(native, linear_texture, gfx::NATIVE_RESOURCE_INFO_HEIGHT);
            r.native_scene_linear_texture_mips = gfx::native_resource_info(native, linear_texture, gfx::NATIVE_RESOURCE_INFO_MIPS);
            r.native_scene_material_slots = 2;
            r.native_scene_cooked_index_count = 0;
            r.native_scene_target_width = max(1, screen.x);
            r.native_scene_target_height = max(1, screen.y);
            r.native_scene_serial = 0;
            r.rhi_native_frame_path = true;
            r.rhi_fallback_active = false;
        } else {
            if depth_target != 0 { let _ = gfx::native_resource_release(native, depth_target, owner); }
            if target != 0 { let _ = gfx::native_resource_release(native, target, owner); }
            if texture != 0 { let _ = gfx::native_resource_release(native, texture, owner); }
            if linear_texture != 0 { let _ = gfx::native_resource_release(native, linear_texture, owner); }
            if sampler != 0 { let _ = gfx::native_sampler_release(native, sampler, owner); }
            if material != 0 { let _ = gfx::native_resource_release(native, material, owner); }
            if index_buffer != 0 { let _ = gfx::native_resource_release(native, index_buffer, owner); }
            if buffer != 0 { let _ = gfx::native_resource_release(native, buffer, owner); }
            if post_pipeline != 0 { let _ = gfx::native_pipeline_release(native, post_pipeline, owner); }
            if mesh_pipeline != 0 { let _ = gfx::native_pipeline_release(native, mesh_pipeline, owner); }
            if compute_pipeline != 0 { let _ = gfx::native_pipeline_release(native, compute_pipeline, owner); }
            if pipeline != 0 { let _ = gfx::native_pipeline_release(native, pipeline, owner); }
            if acquired { let _ = gfx::native_owner_release(native, owner); }
            r.rhi_native_probe_failures += 1;
            r.rhi_native_failure_code = gfx::native_failure_code();
            r.rhi_native_failure_count = gfx::native_failure_count();
            native_scene_disable(r);
            // Probe failures may leave a drawable or partially created
            // resource table behind. Reinitialize the native adapter before
            // falling back so a later init cannot inherit stale ownership.
            let recover_size = gfx::screen_size();
            let _ = gfx::native_recover(native, max(1, recover_size.x), max(1, recover_size.y));
        }
    }
    if has_native_swapchain {
        // The native swapchain owns this window. Never bake SDL_GPU pipelines or submit a
        // managed frame to it, even after a partial native initialization.
        r.ready = r.rhi_native_frame_path && r.native_scene_ready;
        if !r.ready {
            print("backend=", r.rhi_backend_kind, " operation=scene_init code=", r.rhi_native_failure_code,
                  " location=render3d.init quality=unavailable performance=unavailable resource_correctness=protected");
        }
        return;
    }
    init_shapes(r, false);
    var verts:   Vertex[>..] = [];
    var indices: u16[>..]    = [];
    build_cone(verts, indices);
    r.cone_vb = gfx::vertex_buffer(bytes_of(verts));
    r.cone_ib = gfx::index_buffer(bytes_of(indices));
    r.cone_indices = indices.len;

    verts.clear(); indices.clear();
    build_shard_mesh(verts, indices);
    r.shard_vb = gfx::vertex_buffer(bytes_of(verts));
    r.shard_ib = gfx::index_buffer(bytes_of(indices));
    r.shard_indices = indices.len;

    verts.clear(); indices.clear();
    build_pine_crown(verts, indices);
    r.pine_vb = gfx::vertex_buffer(bytes_of(verts));
    r.pine_ib = gfx::index_buffer(bytes_of(indices));
    r.pine_indices = indices.len;

    verts.clear(); indices.clear();
    build_grass_tuft(verts, indices);
    r.grass_vb = gfx::vertex_buffer(bytes_of(verts));
    r.grass_ib = gfx::index_buffer(bytes_of(indices));
    r.grass_indices = indices.len;

    verts.clear(); indices.clear();
    build_boulder(verts, indices);
    r.rock_vb = gfx::vertex_buffer(bytes_of(verts));
    r.rock_ib = gfx::index_buffer(bytes_of(indices));
    r.rock_indices = indices.len;

    let one_box: BoxInstance[1] = [default<BoxInstance>()];
    let empty:   u8[>..]        = [];
    let ibytes = bytes_of(one_box).len;
    r.cone_inst_vb = gfx::buffer(gfx::BUFFER_VERTEX, 1024 * ibytes, empty);
    r.shard_inst_vb = gfx::buffer(gfx::BUFFER_VERTEX, 1024 * ibytes, empty);
    r.pine_inst_vb = gfx::buffer(gfx::BUFFER_VERTEX, 512 * ibytes, empty);
    r.grass_inst_vb = gfx::buffer(gfx::BUFFER_VERTEX, 1024 * ibytes, empty);
    r.rock_inst_vb = gfx::buffer(gfx::BUFFER_VERTEX, 256 * ibytes, empty);

    let one_minst: MeshInstance[1] = [default<MeshInstance>()];
    r.mesh_inst_vb = gfx::buffer(gfx::BUFFER_VERTEX, MAX_MESH_PACKED * bytes_of(one_minst).len, empty);

    let one_tv: TerrainVertex[1] = [default<TerrainVertex>()];
    r.terrain_vb = gfx::buffer(gfx::BUFFER_VERTEX, terrain::CELLS * bytes_of(one_tv).len, empty);
    var t_idx: u16[>..] = [];
    for gz in terrain::GRID - 1 {
        for gx in terrain::GRID - 1 {
            let i0 = (gz * terrain::GRID + gx) as u16;
            let i1 = i0 + 1;
            let i2 = i0 + terrain::GRID as u16;
            let i3 = i2 + 1;
            t_idx.append([i0, i2, i1, i1, i2, i3]);
        }
    }
    r.terrain_ib = gfx::index_buffer(bytes_of(t_idx));
    r.terrain_indices = t_idx.len;

    var o_verts: TerrainVertex[>..] = [];
    var o_idx:   u16[>..]           = [];
    build_outer_terrain(o_verts, o_idx);
    r.outer_vb = gfx::vertex_buffer(bytes_of(o_verts));
    r.outer_ib = gfx::index_buffer(bytes_of(o_idx));
    r.outer_indices = o_idx.len;

    let quad_v: PartVertex[4] = [
        PartVertex { corner: float2 { -1.0, -1.0 } },
        PartVertex { corner: float2 { 1.0, -1.0 } },
        PartVertex { corner: float2 { 1.0, 1.0 } },
        PartVertex { corner: float2 { -1.0, 1.0 } },
    ];
    let quad_i: u16[6] = [0, 1, 2, 0, 2, 3];
    r.part_vb = gfx::vertex_buffer(bytes_of(quad_v));
    r.part_ib = gfx::index_buffer(bytes_of(quad_i));
    let one_part: PartInstance[1] = [default<PartInstance>()];
    r.part_inst_vb = gfx::buffer(gfx::BUFFER_VERTEX, MAX_PART_INST * bytes_of(one_part).len, empty);

    var zero_gpu: GpuParticle[>..] = [];
    zero_gpu.resize(GPU_PARTICLES, default<GpuParticle>());
    r.gpu_part_buf = gfx::buffer(gfx::BUFFER_COMPUTE_WRITE | gfx::BUFFER_STORAGE, bytes_of(zero_gpu));

    // GPU Storage Buffers: 256 OpenPBR Materials (24,576B) + 32 Live Material Graph VM Programs (65,536B)
    var def_mats = materials::Library { .. };
    materials::init_defaults(def_mats);
    let mat_vm_bytes: i64 = 1536 * 16 + material_graph::MAX_VM_SLOTS * material_graph::MAX_OPS * 32;
    r.mat_buf = gfx::buffer(gfx::BUFFER_STORAGE, mat_vm_bytes, empty);
    let _ = gfx::update_buffer(r.mat_buf, 0, bytes_of(def_mats.entries));

    r.lights_cpu.clear();
    r.lights_cpu.resize(MAX_LIGHTS, GpuLight { .. });
    r.light_buf = gfx::buffer(gfx::BUFFER_STORAGE | gfx::BUFFER_COMPUTE_READ, bytes_of(r.lights_cpu));

    r.decals_cpu.clear();
    r.decals_cpu.resize(MAX_DECALS, GpuDecal { .. });
    r.decal_cursor = 0;
    r.decal_buf = gfx::buffer(gfx::BUFFER_STORAGE | gfx::BUFFER_COMPUTE_READ, bytes_of(r.decals_cpu));

    var id_bones: skeleton::Mat4[>..] = [];
    id_bones.resize(MAX_BONE_PALETTE, skeleton::mat4_identity());
    r.bone_buf = gfx::buffer(gfx::BUFFER_STORAGE, bytes_of(id_bones));

    var zero_cl: u32[>..] = [];
    zero_cl.resize(shaders_cluster::CLUSTER_UINTS, 0);
    r.cluster_buf = gfx::buffer(gfx::BUFFER_STORAGE | gfx::BUFFER_COMPUTE_WRITE, bytes_of(zero_cl));

    // GPU-Driven Compute Frustum+Hi-Z Culling & Multi-Draw Indirect Buffers (k-gfx v0.9.0)
    let minst_stride = bytes_of(one_minst).len;
    assert(minst_stride == shaders_hiz::MESH_INST_UINTS * 4);
    r.gpu_cull_src_buf = gfx::buffer(gfx::BUFFER_STORAGE | gfx::BUFFER_COMPUTE_READ, MAX_MESH_PACKED * minst_stride, empty);
    r.gpu_cull_dst_vb = gfx::buffer(gfx::BUFFER_VERTEX | gfx::BUFFER_COMPUTE_WRITE, MAX_MESH_PACKED * minst_stride, empty);
    // Draw commands, then ranks and tile counts. Each batch can have a partial tile.
    var zero_ind: u32[>..] = [];
    zero_ind.resize(INDIRECT_WORDS, 0);
    r.gpu_indirect_cmd_buf = gfx::buffer(gfx::BUFFER_INDIRECT | gfx::BUFFER_COMPUTE_WRITE | gfx::BUFFER_STORAGE, bytes_of(zero_ind));

    var sverts: SkinnedVertex[>..] = [];
    var sidx:   u16[>..]           = [];
    build_fps_arms(sverts, sidx);
    r.skin_vb = gfx::vertex_buffer(bytes_of(sverts));
    r.skin_ib = gfx::index_buffer(bytes_of(sidx));
    r.skin_indices = sidx.len;

    // --- Compile & Create All Voyager Shaders & Pipelines ---
    let fs_vs = embed_shader("vert", shaders_env::FULLSCREEN_VS);
    let post_desc = gfx::PipelineDesc { cull: gfx::CULL_NONE, depth_test: false, depth_write: false };

    r.texgen_pipe = gfx::pipeline(fs_vs, embed_shader("frag", shaders_env::LATTICE_LIB, shaders_texgen::BAKE_CELLS, shaders_texgen::UNORM8_LIB, shaders_texgen::TEXGEN_FS), post_desc);
    r.brdf_pipe = gfx::pipeline(fs_vs, embed_shader("frag", shaders_env::BRDF_LUT_FS), post_desc);
    r.sky_cube_pipe = gfx::pipeline(fs_vs, embed_shader("frag", shaders_env::LATTICE_LIB, shaders_env::ATMOSPHERE_LIB, shaders_env::SKY_CUBE_FS), post_desc);
    r.irrad_pipe = gfx::pipeline(fs_vs, embed_shader("frag", shaders_env::IRRADIANCE_FS), post_desc);
    r.pmrem_pipe = gfx::pipeline(fs_vs, embed_shader("frag", shaders_env::PMREM_FS), post_desc);
    r.sky_pipe = gfx::pipeline(fs_vs, embed_shader("frag", shaders_env::LATTICE_LIB, shaders_env::ATMOSPHERE_LIB, shaders_env::SKY_FS), post_desc);

    let pbr_fs = embed_shader("frag", shaders_env::LATTICE_LIB, shaders_pbr::MATERIAL_CELLS, shaders_pbr::SURFACE_GRADIENTS, shaders_pbr::PBR_FS);
    let box_vs = embed_shader("vert", shaders_pbr::BOX_PBR_VS);
    let pbr_vs_artifact = shader_artifact_for(box_vs, gfx::VERTEX);
    let pbr_fs_artifact = shader_artifact_for(pbr_fs, gfx::FRAGMENT);
    let mesh_vs = embed_shader("vert", shaders_pbr::MESH_PBR_VS);
    let skin_vs = embed_shader("vert", shaders_pbr::SKIN_PBR_VS);
    let terr_vs = embed_shader("vert", shaders_pbr::TERRAIN_PBR_VS);

    var pbr_desc = gfx::PipelineDesc {
        cull: gfx::CULL_BACK, depth_test: true, depth_write: true, instance_location: 2,
    };
    pbr_desc.formats[5] = gfx::VERTEX_UBYTE4_NORM;
    let _, _ = pso_cache::record_or_hit(r.pso_cache, pso_cache::PsoKey {
        vs_hash: patch_manifest::fnv1a_64(box_vs), fs_hash: patch_manifest::fnv1a_64(pbr_fs), mrt_mask: 15, ..
    });
    var wire_desc = pbr_desc; wire_desc.wireframe = true; wire_desc.cull = gfx::CULL_NONE;
    r.wire_pipe = gfx::pipeline(box_vs, pbr_fs, wire_desc);

    var mesh_desc = gfx::PipelineDesc {
        cull: gfx::CULL_BACK, depth_test: true, depth_write: true, instance_location: 5,
    };
    mesh_desc.formats[4] = gfx::VERTEX_UBYTE4_NORM;
    mesh_desc.formats[8] = gfx::VERTEX_UBYTE4_NORM;
    r.mesh_pbr_pipe = gfx::pipeline(mesh_vs, pbr_fs, mesh_desc);
    var mcut_desc = mesh_desc; mcut_desc.cull = gfx::CULL_NONE;
    r.mesh_cutout_pipe = gfx::pipeline(mesh_vs, pbr_fs, mcut_desc);
    var mwire_desc = mesh_desc; mwire_desc.wireframe = true; mwire_desc.cull = gfx::CULL_NONE;
    r.mesh_wire_pipe = gfx::pipeline(mesh_vs, pbr_fs, mwire_desc);
    var mtrans_desc = mesh_desc;
    mtrans_desc.cull = gfx::CULL_BACK;
    mtrans_desc.depth_write = false;
    mtrans_desc.blend = gfx::BLEND_ALPHA;
    r.mesh_trans_pipe = gfx::pipeline(mesh_vs, embed_shader("frag", shaders_pbr::TRANS_FS), mtrans_desc);

    let probe_fs = embed_shader("frag", shaders_pbr::PROBE_FS);
    var pr_mesh_desc = mesh_desc; pr_mesh_desc.cull = gfx::CULL_NONE;
    r.probe_mesh_pipe = gfx::pipeline(mesh_vs, probe_fs, pr_mesh_desc);
    var pr_box_desc = pbr_desc; pr_box_desc.cull = gfx::CULL_NONE;
    r.probe_box_pipe = gfx::pipeline(box_vs, probe_fs, pr_box_desc);
    let pr_terr_desc = gfx::PipelineDesc { cull: gfx::CULL_NONE, depth_test: true, depth_write: true };
    r.probe_terr_pipe = gfx::pipeline(terr_vs, probe_fs, pr_terr_desc);

    var skin_desc = gfx::PipelineDesc { cull: gfx::CULL_NONE, depth_test: true, depth_write: true };
    skin_desc.formats[2] = gfx::VERTEX_UBYTE4_NORM;
    skin_desc.formats[3] = gfx::VERTEX_UBYTE4;
    r.skin_pipe = gfx::pipeline(skin_vs, pbr_fs, skin_desc);

    let t_desc = gfx::PipelineDesc { cull: gfx::CULL_BACK, depth_test: true, depth_write: true };
    r.terrain_pipe = gfx::pipeline(terr_vs, pbr_fs, t_desc);
    var tw_desc = t_desc; tw_desc.wireframe = true; tw_desc.cull = gfx::CULL_NONE;
    r.terrain_wire = gfx::pipeline(terr_vs, pbr_fs, tw_desc);

    let empty_fs = embed_shader("frag", "void main() { }");
    var bsh_desc = gfx::PipelineDesc {
        cull:       gfx::CULL_BACK, depth_test: true, depth_write: true, instance_location: 2,
        depth_bias: 1.4, depth_bias_slope: 2.2,
    };
    bsh_desc.formats[5] = gfx::VERTEX_UBYTE4_NORM;
    r.box_shadow_p = gfx::pipeline(embed_shader("vert", shaders_pbr::BOX_SHADOW_VS), empty_fs, bsh_desc);

    var msh_desc = gfx::PipelineDesc {
        cull:       gfx::CULL_BACK, depth_test: true, depth_write: true, instance_location: 5,
        depth_bias: 1.4, depth_bias_slope: 2.2,
    };
    msh_desc.formats[4] = gfx::VERTEX_UBYTE4_NORM;
    msh_desc.formats[8] = gfx::VERTEX_UBYTE4_NORM;
    r.mesh_shadow_p = gfx::pipeline(embed_shader("vert", shaders_pbr::MESH_SHADOW_VS), empty_fs, msh_desc);
    var mcsh_desc = msh_desc; mcsh_desc.cull = gfx::CULL_NONE;
    r.mesh_cutout_shadow_p = gfx::pipeline(embed_shader("vert", shaders_pbr::MESH_SHADOW_CUTOUT_VS),
                                           embed_shader("frag", shaders_pbr::MESH_SHADOW_CUTOUT_FS), mcsh_desc);

    let tsh_desc = gfx::PipelineDesc {
        cull:       gfx::CULL_NONE, depth_test: true, depth_write: true,
        depth_bias: 1.25, depth_bias_slope: 1.9,
    };
    r.terr_shadow_p = gfx::pipeline(embed_shader("vert", shaders_pbr::TERRAIN_SHADOW_VS), empty_fs, tsh_desc);

    let pa_desc = gfx::PipelineDesc { cull: gfx::CULL_NONE, depth_test: true, depth_write: false, blend: gfx::BLEND_ALPHA, instance_location: 1 };
    let padd_desc = gfx::PipelineDesc { cull: gfx::CULL_NONE, depth_test: true, depth_write: false, blend: gfx::BLEND_ADD, instance_location: 1 };
    let part_vs = embed_shader("vert", shaders_pbr::PART_VS);
    let part_fs = embed_shader("frag", shaders_pbr::PART_FS);
    r.part_alpha = gfx::pipeline(part_vs, part_fs, pa_desc);
    r.part_add = gfx::pipeline(part_vs, part_fs, padd_desc);

    let gp_desc = gfx::PipelineDesc { cull: gfx::CULL_NONE, depth_test: true, depth_write: false, blend: gfx::BLEND_ADD };
    r.gpu_part_pipe = gfx::pipeline(embed_shader("vert", shaders_pbr::GPU_PART_VS), part_fs, gp_desc);
    r.gpu_part_comp = gfx::compute_pipeline(embed_shader("comp", shaders_pbr::GPU_PART_CS));
    r.froxel_inj_comp = gfx::compute_pipeline(embed_shader("comp", shaders_env::FROXEL_INJECT_CS));
    r.froxel_acc_comp = gfx::compute_pipeline(embed_shader("comp", shaders_env::FROXEL_ACCUM_CS));
    r.cluster_comp = gfx::compute_pipeline(embed_shader("comp", shaders_cluster::CLUSTER_LIGHTS_CS));
    r.hiz_copy_comp = gfx::compute_pipeline(embed_shader("comp", shaders_hiz::HIZ_COPY_DEPTH_CS));
    r.hiz_down_comp = gfx::compute_pipeline(embed_shader("comp", shaders_hiz::HIZ_DOWNSAMPLE_CS));
    r.gpu_cull_comp = gfx::compute_pipeline(embed_shader("comp", shaders_hiz::GPU_CULL_INDIRECT_CS));

    r.gtao_pipe = gfx::pipeline(fs_vs, embed_shader("frag", shaders_post::GTAO_FS), post_desc);
    r.gi_ssr_pipe = gfx::pipeline(fs_vs, embed_shader("frag", shaders_post::SSGI_SSR_FS), post_desc);
    r.denoise_pipe = gfx::pipeline(fs_vs, embed_shader("frag", shaders_post::BILATERAL_DENOISE_FS), post_desc);
    r.deferred_pipe = gfx::pipeline(fs_vs, embed_shader("frag", shaders_post::CONTACT_SHADOW_LIB, shaders_post::DEFERRED_LIT_FS), post_desc);
    r.taa_pipe = gfx::pipeline(fs_vs, embed_shader("frag", shaders_post::TAA_FS), post_desc);
    r.dof_pipe = gfx::pipeline(fs_vs, embed_shader("frag", shaders_post::DOF_FS), post_desc);
    r.bloom_down_pipe = gfx::pipeline(fs_vs, embed_shader("frag", shaders_post::BLOOM_DOWN_FS), post_desc);
    r.bloom_up_pipe = gfx::pipeline(fs_vs, embed_shader("frag", shaders_post::BLOOM_UP_FS), post_desc);
    r.tonemap_pipe = gfx::pipeline(fs_vs, embed_shader("frag", shaders_env::LATTICE_LIB, shaders_post::CAMERA_NOISE, shaders_texgen::UNORM8_LIB, shaders_post::TONEMAP_FS), post_desc);

    // --- Create Static Textures, Cubemaps, 3D Froxels, Texture Array & Samplers ---
    r.csm_c0 = gfx::depth_target(SHADOW_SIZE, SHADOW_SIZE);
    r.csm_c1 = gfx::depth_target(SHADOW_SIZE, SHADOW_SIZE);
    r.csm_c2 = gfx::depth_target(SHADOW_SIZE, SHADOW_SIZE);
    r.spot_shadow = gfx::depth_target(SPOT_SHADOW_SIZE, SPOT_SHADOW_SIZE);

    r.brdf_lut = gfx::texture(gfx::TextureDesc {
        format: gfx::RG16F, usage: gfx::SAMPLED | gfx::COLOR_TARGET, width: 256, height: 256,
    });
    r.env_cube = gfx::texture(gfx::TextureDesc {
        kind:  gfx::TEXTURE_CUBE, format: gfx::RGBA16F, usage: gfx::SAMPLED | gfx::COLOR_TARGET,
        width: 256, height: 256, mips: 7,
    });
    r.irrad_cube = gfx::texture(gfx::TextureDesc {
        kind:  gfx::TEXTURE_CUBE, format: gfx::RGBA16F, usage: gfx::SAMPLED | gfx::COLOR_TARGET,
        width: 32, height: 32, mips: 1,
    });
    r.prefilter_cube = gfx::texture(gfx::TextureDesc {
        kind:  gfx::TEXTURE_CUBE, format: gfx::RGBA16F, usage: gfx::SAMPLED | gfx::COLOR_TARGET,
        width: 256, height: 256, mips: 5,
    });
    r.froxel_scatter = gfx::texture(gfx::TextureDesc {
        kind:  gfx::TEXTURE_2D, format: gfx::RGBA16F, usage: gfx::SAMPLED | gfx::COMPUTE_WRITE,
        width: FROXEL_X * 8, height: FROXEL_Y * 6, mips: 1,
    });
    r.froxel_accum = gfx::texture(gfx::TextureDesc {
        kind:  gfx::TEXTURE_2D, format: gfx::RGBA16F, usage: gfx::SAMPLED | gfx::COMPUTE_WRITE,
        width: FROXEL_X * 8, height: FROXEL_Y * 6, mips: 1,
    });
    r.hiz_tex = gfx::texture(gfx::TextureDesc {
        kind:  gfx::TEXTURE_2D, format: gfx::R32F, usage: gfx::SAMPLED | gfx::COMPUTE_WRITE,
        width: shaders_hiz::HIZ_W as i32, height: shaders_hiz::HIZ_H as i32, mips: shaders_hiz::HIZ_MIPS as i32,
    });
    r.tex_array = gfx::texture(gfx::TextureDesc {
        kind:  gfx::TEXTURE_2D_ARRAY, format: gfx::RGBA8, usage: gfx::SAMPLED | gfx::COLOR_TARGET,
        width: TEX_ARRAY_SIZE, height: TEX_ARRAY_SIZE, depth: TEX_ARRAY_LAYERS, mips: 0,
    });
    r.decal_array = gfx::texture(gfx::TextureDesc {
        kind:  gfx::TEXTURE_2D_ARRAY, format: gfx::RGBA8, usage: gfx::SAMPLED | gfx::COLOR_TARGET,
        width: DECAL_ARRAY_SIZE, height: DECAL_ARRAY_SIZE, depth: DECAL_ARRAY_LAYERS, mips: 0,
    });
    r.probe_depth = gfx::depth_target(PROBE_SIZE, PROBE_SIZE);

    r.linear_clamp = gfx::sampler(gfx::LINEAR, gfx::CLAMP);
    r.nearest_clamp = gfx::sampler(gfx::NEAREST, gfx::CLAMP);
    r.linear_repeat = gfx::sampler(gfx::SamplerDesc {
        min_filter: gfx::LINEAR, mag_filter: gfx::LINEAR, mip_filter: gfx::LINEAR,
        wrap_u:     gfx::REPEAT, wrap_v: gfx::REPEAT, wrap_w: gfx::REPEAT, max_anisotropy: 16.0,
    });
    r.decal_sampler = gfx::sampler(gfx::SamplerDesc {
        min_filter: gfx::LINEAR, mag_filter: gfx::LINEAR, mip_filter: gfx::LINEAR,
        wrap_u:     gfx::CLAMP, wrap_v: gfx::CLAMP, wrap_w: gfx::CLAMP, max_anisotropy: 16.0,
    });

    // Bake Split-Sum GGX BRDF Integration LUT ONCE at startup!
    gfx::begin_pass(r.brdf_lut, gfx::Texture { 0 }, float4 { 0.0, 0.0, 0.0, 1.0 });
    gfx::bind(r.brdf_pipe);
    gfx::draw(3);
    gfx::end_pass();

    // Bake the array once and derive all smaller levels from stored RGBA8 values.
    // IMPORTANT: clear_color=true ONLY on layer 0 so SDL3 GPU does not cycle & wipe previous layers!
    let texel_sz: f32 = 1.0 / TEX_ARRAY_SIZE;
    for layer_i in TEX_ARRAY_LAYERS {
        var tpd = gfx::PassDesc { layer: layer_i, mip: 0, clear_color: layer_i == 0, clear_depth: false };
        tpd.color[0] = r.tex_array;
        if !gfx::begin_pass(tpd) {
            let _ = material_mip_error(r, "base_pass", layer_i, 0);
            shutdown(r);
            return;
        }
        gfx::bind(r.texgen_pipe);
        gfx::uniforms(gfx::FRAGMENT, 0, TexGenUBO { info: float4 { layer_i, texel_sz, 0.0, 0.0 } });
        gfx::draw(3);
        gfx::end_pass();
    }
    if !build_material_mips(r, 0, TEX_ARRAY_LAYERS) {
        shutdown(r);
        return;
    }
    var dpd = gfx::PassDesc { layer: 0, mip: 0, clear_color: true, clear_depth: false };
    dpd.color[0] = r.decal_array;
    gfx::begin_pass(dpd);
    gfx::end_pass();
    gfx::generate_mips(r.decal_array);

    let sz = gfx::screen_size();
    ensure_targets(r, sz.x, sz.y);
    if sz.x >= 1 && sz.y >= 1 && !rt_handles_valid(r) {
        shutdown(r);
        return;
    }
    // Validate the primary artifact before warming the other live layouts.
    let warm_start = gfx::ticks_us();
    var warm_pass = gfx::PassDesc { clear_color: false, clear_depth: false };
    warm_pass.color[0] = r.hdr_direct;
    warm_pass.color[1] = r.gbuf_norm_rough;
    warm_pass.color[2] = r.gbuf_alb_metal;
    warm_pass.color[3] = r.gbuf_vel_extra;
    warm_pass.depth = r.hdr_depth;

    // Materialize the PBR G-buffer pipeline only through the validated
    // ShaderArtifact + PsoArtifact path. The target descriptors are queried
    // from the live textures so a stale cook record cannot warm a mismatched
    // format, sample count or depth attachment.
    let hdr_info = gfx::texture_info(r.hdr_direct);
    let norm_info = gfx::texture_info(r.gbuf_norm_rough);
    let alb_info = gfx::texture_info(r.gbuf_alb_metal);
    let vel_info = gfx::texture_info(r.gbuf_vel_extra);
    let depth_info = gfx::texture_info(r.hdr_depth);
    var pbr_pso = gfx::PsoArtifact {
        vertex_hash: pbr_vs_artifact.byte_hash,
        fragment_hash: pbr_fs_artifact.byte_hash,
        color_count: 4,
        samples: hdr_info.samples,
        vertex_digest: pbr_vs_artifact.byte_digest,
        fragment_digest: pbr_fs_artifact.byte_digest,
        ..
    };
    pbr_pso.color_formats[0] = hdr_info.format;
    pbr_pso.color_formats[1] = norm_info.format;
    pbr_pso.color_formats[2] = alb_info.format;
    pbr_pso.color_formats[3] = vel_info.format;
    pbr_pso.depth_format = depth_info.format;
    r.pbr_pipe = gfx::pipeline_from_pso_artifact(
        box_vs, pbr_fs, pbr_vs_artifact, pbr_fs_artifact, pbr_pso, warm_pass, pbr_desc);
    r.pso_artifact_validated = r.pbr_pipe.id != 0;
    if !r.pso_artifact_validated || !core_handles_valid(r) {
        shutdown(r);
        return;
    }
    r.pso_warm_count = warm_managed_layouts(r, warm_pass);
    r.pso_warm_us = gfx::ticks_us() - warm_start;
    r.pso_warm_ok = r.pso_warm_count == MANAGED_WARM_COUNT;
    if !r.pso_warm_ok {
        print("backend=", r.rhi_backend_kind, " operation=warm_managed_layouts code=incomplete",
              " quality=renderer_unavailable performance=startup_stopped resource_correctness=shutdown");
        shutdown(r);
        return;
    }
    r.ibl_baked = false;
    r.probe_captured = false;
    r.ready = true;
}

// Load a cooked PSO manifest before the first live frame. The input may be a
// raw pso_manifest.bin or a .kxpak produced by kx_cook. A malformed, stale or
// otherwise unrecognised manifest is rejected without changing the live cache.
fn load_pso_manifest_file(r: Renderer3D&, path: const u8[:]) -> bool {
    if path.len == 0 || !r.ready { return false; }
    var raw: u8[>..] = [];
    if !asset_io::load_bytes(path, raw) { r.pso_manifest_rejected = true; return false; }
    var manifest: u8[>..] = [];
    if raw.len >= 4 && raw[0] == 'K' && raw[1] == 'X' && raw[2] == 'P' && raw[3] == 'K' {
        var arc = pak_archive::Archive { .. };
        if !pak_archive::mount(raw[..], arc) ||
           !pak_archive::extract(raw[..], arc, "cooked/pso_manifest.bin", manifest) {
            r.pso_manifest_rejected = true;
            return false;
        }
    } else {
        manifest.append(raw[..]);
    }
    var cooked = pso_cache::Cache { .. };
    if !pso_manifest::decode(manifest[..], cooked) || cooked.count <= 0 {
        r.pso_manifest_rejected = true;
        return false;
    }
    // Merge only validated records. The actual graphics PSO was warmed during
    // init, while this merge makes the cooked identity part of live telemetry.
    // Build in a temporary cache so a capacity failure cannot partially mutate
    // the live renderer state.
    var merged = r.pso_cache;
    var merged_hits: i64 = 0;
    var merged_misses: i64 = 0;
    for i in cooked.count {
        let slot, hit = pso_cache::record_or_hit(merged, cooked.entries[i]);
        if slot < 0 { r.pso_manifest_rejected = true; return false; }
        if hit { merged_hits += 1; }
        else { merged_misses += 1; }
    }
    r.pso_cache = merged;
    r.pso_manifest_hits += merged_hits;
    r.pso_manifest_misses += merged_misses;
    r.pso_manifest_entries = cooked.count;
    r.pso_manifest_loaded = true;
    r.pso_manifest_rejected = false;
    return true;
}

fn step_gpu_particles(r: Renderer3D&, dt: f32, time_sec: f32) {
    if !r.ready { return; }
    var start_i: f32 = -1.0;
    var count_f: f32 = 0.0;
    if r.pending_burst {
        start_i = r.gpu_cursor;
        count_f = r.burst_count;
        r.gpu_cursor = (r.gpu_cursor + r.burst_count) % GPU_PARTICLES;
        r.pending_burst = false;
    }
    let rw: gfx::Buffer[1] = [r.gpu_part_buf];
    if gfx::begin_compute(rw[..]) {
        gfx::bind(r.gpu_part_comp);
        gfx::uniforms(gfx::COMPUTE, 0, ComputeUBO {
            burst_pos:  float4 { r.burst_origin.x, r.burst_origin.y, r.burst_origin.z, start_i },
            burst_info: float4 { dt, count_f, r.burst_speed, time_sec },
        });
        gfx::dispatch(GPU_PARTICLES / 64, 1, 1);
        gfx::end_compute();
    }
}

fn halton(idx: i64, base: i64) -> f32 {
    var f: f32 = 1.0;
    var r: f32 = 0.0;
    var i = idx;
    while i > 0 {
        f = f / base;
        r = r + f * (i % base);
        i = i / base;
    }
    return r;
}

fn filter_frustum(f: const culling::Frustum&, src: const BoxInstance[:], cap: i64,
                  dst: BoxInstance[>..]&, culled: i64&, sphere: bool = false) -> i64 {
    dst.clear();
    let lim = min(src.len, cap);
    for i in lim {
        let inst = src[i];
        let h = inst.half;
        let rad = if sphere { max(abs(h.x), max(abs(h.y), abs(h.z))) } else { length(h) * 1.18 };
        if culling::sphere_visible(f, inst.position, rad) {
            dst.push(inst);
        } else {
            culled += 1;
        }
    }
    return dst.len;
}

// A stable front-to-back pass for spatially ordered rigid primitives.
// Only the visible G-buffer copy is reordered. Intersections, touching
// bounds and equal-depth authorship must retain the input draw order.
// Accept a stream of disjoint Z slabs with disjoint X intervals inside
// each slab. No assumptions about the spacing, material or row lengths.
fn box_front_enabled(mode: i32, driver: const u8[:]) -> bool {
    if mode == BOX_ORDER_AUTO { return driver == "metal"; }
    mode == BOX_ORDER_FRONT && (driver == "metal" || driver == "direct3d12")
}

fn box_front_bin(p: float3, eye: float3) -> i64 {
    let d = p - eye;
    let d2 = dot(d, d);
    if d2 >= 3844.0 { return 31; }
    return min(30, (sqrt(d2) * 0.5) as i64);
}

fn order_front_boxes(boxes: BoxInstance[>..]&, eye: float3) -> i64 {
    let n = boxes.len;
    if n < 2 || n > MAX_INSTANCES || !(dot(eye, eye) <= 65536.0) { return 0; }
    var counts: i64[32] = [0; 32];
    var row_z = boxes[0].position.z;
    var prev_end: f32 = -512.0;
    var row_end: f32 = -512.0;
    var right: f32 = -512.0;
    var high: i64 = 0;
    var sorted = true;
    for b in boxes {
        let p = b.position;
        let h = b.half;
        let q = b.rotation;
        if !(dot(p,p) <= 65536.0 && dot(h,h) <= 4.0 && q.w == 1.0 &&
             q.x == 0.0 && q.y == 0.0 && q.z == 0.0) ||
             (b.color[3] >= 135 && b.color[3] <= 152) { return 0; }
        if p.z != row_z {
            prev_end = row_end;
            row_z = p.z;
            right = -512.0;
        }
        if p.z - abs(h.z) < prev_end + 0.05 || p.x - abs(h.x) < right + 0.05 { return 0; }
        right = p.x + abs(h.x);
        row_end = max(row_end, p.z + abs(h.z));
        let bin = box_front_bin(p, eye);
        if bin < high { sorted = false; }
        high = max(high, bin);
        counts[bin] += 1;
    }
    if sorted { return 0; }

    // Sort only centers within 62 m (surface distance <= 64 m). Keep the
    // distant tail stable where perspective depth loses precision. With
    // near >= 0.1 and ray length per view-z <= 2, a 5 cm gap at 64 m
    // separates projected depths by over 6e-7, before raster rounding.
    let front = n - counts[31];
    for i in 1..31 { counts[i] += counts[i-1]; }
    // Stage the short prefix in spare CPU space. Compact the tail backwards
    // so no unread record is overwritten. No second upload or extra draw.
    boxes.resize(n + front, default<BoxInstance>());
    var tail = n;
    for k in n {
        let b = boxes[n-1-k];
        let bin = box_front_bin(b.position, eye);
        if bin == 31 {
            tail -= 1;
            boxes[tail] = b;
        } else {
            counts[bin] -= 1;
            boxes[n + counts[bin]] = b;
        }
    }
    for i in front { boxes[i] = boxes[n+i]; }
    boxes.resize(n, default<BoxInstance>());
    front
}

// Append frustum-culled mesh instances into the single-upload per-frame packed arena (`r.cull_meshes`).
// Returns (batch_start, batch_end, visible_count) without triggering a redundant GPU buffer upload!
fn cull_mesh_batches_append(r: Renderer3D&, frust: const culling::Frustum&, eye: float3,
                            mesh_insts:   const MeshInstance[:], minst_count: i64,
                            mesh_batches: const MeshDrawBatch[:], shadow_only: bool,
                            margin_extra: f32, culled_out: i64&) -> i64, i64, i64 {
    let batch_start = r.cull_batches.len;
    var vis_meshes: i64 = 0;
    if mesh_batches.len == 0 || minst_count <= 0 { return batch_start, batch_start, 0; }
    for b in mesh_batches {
        if b.count <= 0 || b.mesh_id < 0 || b.mesh_id >= MAX_CUSTOM_MESHES || !r.custom_meshes[b.mesh_id].used {
            continue;
        }
        if shadow_only && (!b.cast_shadow || b.transparent) { continue; }
        let cm = r.custom_meshes[b.mesh_id];
        let lc = (cm.aabb_min + cm.aabb_max) * float3 { 0.5, 0.5, 0.5 };
        let lr = length((cm.aabb_max - cm.aabb_min) * float3 { 0.5, 0.5, 0.5 });
        let b_start = r.cull_meshes.len;
        for k in b.count {
            let ii = b.start + k;
            if ii < 0 || ii >= minst_count { continue; }
            let inst = mesh_insts[ii];
            let sp = float3 { lc.x * inst.scale.x, lc.y * inst.scale.y, lc.z * inst.scale.z };
            let uq = float3 { inst.rotation.x, inst.rotation.y, inst.rotation.z };
            let qt = cross(uq, sp) * float3 { 2.0, 2.0, 2.0 };
            let wc = inst.position + sp + qt * float3 { inst.rotation.w, inst.rotation.w, inst.rotation.w } + cross(uq, qt);
            let smax = max(abs(inst.scale.x), max(abs(inst.scale.y), abs(inst.scale.z)));
            let wrad = lr * smax + margin_extra;
            var keep = culling::sphere_visible(frust, wc, wrad);
            if keep && !shadow_only {
                let dist_m = length(wc - eye);
                if b.vis_begin > 0.01 && (dist_m + wrad) < b.vis_begin { keep = false; }
                if b.vis_end > 0.01 && (dist_m - wrad) > b.vis_end { keep = false; }
                if keep && b.lod_max_tier < 3 {
                    let lod = culling::select_lod(round(dist_m * 1000.0) as i64, -1, 0);
                    if lod > b.lod_max_tier { keep = false; }
                }
            }
            if keep {
                if r.cull_meshes.len < MAX_MESH_PACKED { r.cull_meshes.push(inst); }
            } else {
                culled_out += 1;
            }
        }
        let b_cnt = r.cull_meshes.len - b_start;
        if b_cnt > 0 {
            r.cull_batches.push(MeshDrawBatch {
                mesh_id:     b.mesh_id, start: b_start, count: b_cnt,
                cast_shadow: b.cast_shadow, transparent: b.transparent, cutout: b.cutout,
                vis_begin:   b.vis_begin, vis_end: b.vis_end, lod_max_tier: b.lod_max_tier,
            });
            vis_meshes += b_cnt;
        }
    }
    return batch_start, r.cull_batches.len, vis_meshes;
}

// Compute a texel-snapped orthogonal shadow cascade VP matrix around `focus` (zero shadow swimming!)
fn make_snapped_cascade(sun: float3, focus: float3, extent: f32, z_half: f32) -> gfx::mat4 {
    let up = if abs(sun.y) > 0.96 { float3 { 0.0, 0.0, 1.0 } } else { float3 { 0.0, 1.0, 0.0 } };
    let lv0 = gfx::look_at(sun * float3 { z_half, z_half, z_half }, float3 { 0.0, 0.0, 0.0 }, up);
    let ls_f = gfx::mul(lv0, float4 { focus.x, focus.y, focus.z, 1.0 });
    let texel = (extent * 2.0) / SHADOW_SIZE;
    let sx = floor(ls_f.x / texel) * texel;
    let sy = floor(ls_f.y / texel) * texel;
    let ortho_m = gfx::ortho(sx - extent, sx + extent, sy - extent, sy + extent, 1.0, z_half * 2.2);
    return gfx::mul(ortho_m, lv0);
}

// Use identical mesh ranges for the shadow cascades and the color pass.
fn draw_round(r: const Renderer3D&, cylinders: i64, spheres: i64) -> i64 {
    if cylinders == 0 && spheres == 0 { return 0; }
    gfx::bind_vertex_buffer(0, r.cyl_vb, 0);
    gfx::bind_index_buffer(r.cyl_ib, 2);
    var calls: i64 = 0;
    if cylinders > 0 {
        gfx::bind_vertex_buffer(1, r.cyl_inst_vb, 0);
        if r.bevel_indices > 0 {
            gfx::draw_indexed(r.bevel_indices, cylinders, r.cyl_indices + r.sphere_indices, 0, 0);
        } else { gfx::draw_indexed_instanced(r.cyl_indices, cylinders); }
        calls += 1;
    }
    if spheres > 0 {
        gfx::bind_vertex_buffer(1, r.cyl_inst_vb, r.sphere_inst_offset);
        gfx::draw_indexed(r.sphere_indices, spheres, r.cyl_indices, 0, 0);
        calls += 1;
    }
    return calls;
}

fn draw_shadow_pass(r: Renderer3D&, target: gfx::Texture, vp: gfx::mat4, env_time: float4,
                    box_n: i64, cyl_n: i64, sphere_n: i64, cone_n: i64, shard_n: i64, pine_n: i64, rock_n: i64,
                    mesh_batches: const MeshDrawBatch[:], draw_terrain: bool,
                    box_view: i64 = -1, packed_start: i64 = 0, packed_count: i64 = -1) {
    gfx::begin_pass(gfx::PassDesc { depth: target });
    gfx::uniforms(gfx::VERTEX, 0, ShadowPassUBO { shadow_vp: vp, env_time: env_time });
    gfx::bind(r.box_shadow_p);
    if packed_count >= 0 {
        if packed_count > 0 {
            draw_shadow_boxes(r, box_view, packed_start, packed_count);
        }
        r.last_shadow_box_culled += box_n - packed_count;
    } else if box_n > 0 {
        r.last_shadow_box_culled += draw_box_groups(r, vp, box_n, box_view);
    }
    draw_asset(r);
    let _ = draw_models(r, default<culling::Frustum>(), true);
    let _ = draw_round(r, cyl_n, sphere_n);
    if cone_n > 0 {
        gfx::bind_vertex_buffer(0, r.cone_vb, 0); gfx::bind_vertex_buffer(1, r.cone_inst_vb, 0);
        gfx::bind_index_buffer(r.cone_ib, 2); gfx::draw_indexed_instanced(r.cone_indices, cone_n);
    }
    if shard_n > 0 {
        gfx::bind_vertex_buffer(0, r.shard_vb, 0); gfx::bind_vertex_buffer(1, r.shard_inst_vb, 0);
        gfx::bind_index_buffer(r.shard_ib, 2); gfx::draw_indexed_instanced(r.shard_indices, shard_n);
    }
    if pine_n > 0 {
        gfx::bind_vertex_buffer(0, r.pine_vb, 0); gfx::bind_vertex_buffer(1, r.pine_inst_vb, 0);
        gfx::bind_index_buffer(r.pine_ib, 2); gfx::draw_indexed_instanced(r.pine_indices, pine_n);
    }
    if rock_n > 0 {
        gfx::bind_vertex_buffer(0, r.rock_vb, 0); gfx::bind_vertex_buffer(1, r.rock_inst_vb, 0);
        gfx::bind_index_buffer(r.rock_ib, 2); gfx::draw_indexed_instanced(r.rock_indices, rock_n);
    }
    if mesh_batches.len > 0 {
        gfx::bind(r.mesh_shadow_p);
        gfx::bind_vertex_buffer(1, r.mesh_inst_vb, 0);
        var has_cutout_sh = false;
        for b in mesh_batches {
            if !b.cast_shadow || b.transparent || b.count <= 0 { continue; }
            if b.cutout { has_cutout_sh = true; continue; }
            if b.mesh_id < 0 || b.mesh_id >= MAX_CUSTOM_MESHES || !r.custom_meshes[b.mesh_id].used { continue; }
            let cm = r.custom_meshes[b.mesh_id];
            gfx::bind_vertex_buffer(0, cm.vb, 0);
            gfx::bind_index_buffer(cm.ib, 4);
            gfx::draw_indexed(cm.index_count, b.count, 0, 0, b.start);
        }
        if has_cutout_sh {
            gfx::bind(r.mesh_cutout_shadow_p);
            gfx::uniforms(gfx::VERTEX, 0, ShadowPassUBO { shadow_vp: vp, env_time: env_time });
            gfx::bind_texture(gfx::FRAGMENT, 0, r.tex_array, r.linear_clamp);
            gfx::bind_storage_buffer(gfx::FRAGMENT, 0, r.mat_buf);
            gfx::bind_vertex_buffer(1, r.mesh_inst_vb, 0);
            for b in mesh_batches {
                if !b.cast_shadow || b.transparent || !b.cutout || b.count <= 0 { continue; }
                if b.mesh_id < 0 || b.mesh_id >= MAX_CUSTOM_MESHES || !r.custom_meshes[b.mesh_id].used { continue; }
                let cm = r.custom_meshes[b.mesh_id];
                gfx::bind_vertex_buffer(0, cm.vb, 0);
                gfx::bind_index_buffer(cm.ib, 4);
                gfx::draw_indexed(cm.index_count, b.count, 0, 0, b.start);
            }
        }
    }
    if draw_terrain && r.terrain_indices > 0 {
        gfx::bind(r.terr_shadow_p);
        gfx::bind_vertex_buffer(0, r.terrain_vb, 0);
        gfx::bind_index_buffer(r.terrain_ib, 2);
        gfx::draw_indexed(r.terrain_indices);
    }
    gfx::end_pass();
}

// Build real 6-mip GPU R32F Hierarchical-Z (Hi-Z) Depth Pyramid from `r.hdr_depth` via `begin_compute_targets`.
fn build_gpu_hiz(r: Renderer3D&, view_proj: gfx::mat4) {
    r.empty_buf_scratch.clear();
    let t0: gfx::ComputeTexTarget[1] = [gfx::ComputeTexTarget { tex: r.hiz_tex, mip: 0, layer: 0, cycle: false }];
    if gfx::begin_compute_targets(r.empty_buf_scratch, t0[..]) {
        gfx::bind(r.hiz_copy_comp);
        gfx::bind_texture(gfx::COMPUTE, 0, r.hdr_depth, r.nearest_clamp);
        let w0 = shaders_hiz::HIZ_W as f32;
        let h0 = shaders_hiz::HIZ_H as f32;
        gfx::uniforms(gfx::COMPUTE, 0, HizUBO { info: float4 { w0, h0, 1.0 / w0, 1.0 / h0 } });
        gfx::dispatch((shaders_hiz::HIZ_W + 7) / 8, (shaders_hiz::HIZ_H + 7) / 8, 1);
        gfx::end_compute();
    }
    var mw: i64 = shaders_hiz::HIZ_W / 2;
    var mh: i64 = shaders_hiz::HIZ_H / 2;
    for m in 1..shaders_hiz::HIZ_MIPS {
        let tm: gfx::ComputeTexTarget[1] = [gfx::ComputeTexTarget { tex: r.hiz_tex, mip: m as i32, layer: 0, cycle: false }];
        if gfx::begin_compute_targets(r.empty_buf_scratch, tm[..]) {
            gfx::bind(r.hiz_down_comp);
            gfx::bind_texture(gfx::COMPUTE, 0, r.hiz_tex, r.nearest_clamp);
            gfx::uniforms(gfx::COMPUTE, 0, HizUBO { info: float4 { mw, mh, (m - 1), 0.0 } });
            gfx::dispatch((mw + 7) / 8, (mh + 7) / 8, 1);
            gfx::end_compute();
        }
        mw = max(1, mw / 2);
        mh = max(1, mh / 2);
    }
    r.hiz_vp = view_proj;
    r.hiz_valid = true;
}

// Unified Voyager Full-Pipeline Render Entry Point (supports BOTH Breach & Arbitrary `.kxworld` Scenes!)
struct CameraProjection { view: gfx::mat4, proj: gfx::mat4 }

fn camera_projection(eye: float3, target: float3, up: float3, fov: f32,
                     aspect: f32, near_z: f32, far_z: f32) -> CameraProjection {
    let fwd = safe_normalize(target - eye, float3 { 0.0, 0.0, -1.0 });
    let up_n = safe_normalize(up, float3 { 0.0, 1.0, 0.0 });
    let eff_up = if abs(dot(fwd, up_n)) > 0.999 {
        if abs(fwd.y) < 0.9 { float3 { 0.0, 1.0, 0.0 } } else { float3 { 0.0, 0.0, 1.0 } }
    } else { up_n };
    return CameraProjection {
        view: gfx::look_at(eye, eye + fwd, eff_up),
        proj: gfx::perspective(fov, aspect, near_z, far_z),
    };
}

fn native_scene_vertex_bytes(vertex_count: i64) -> i64
    requires bounded: vertex_count >= 0 && vertex_count <= NATIVE_SCENE_MAX_VERTICES
    ensures exact_stride: result == vertex_count * 48
    ensures non_negative_result: result >= 0
{
    return vertex_count * 48;
}

fn native_scene_index_bytes(index_count: i64) -> i64
    requires bounded: index_count >= 0 && index_count <= NATIVE_SCENE_MAX_INDICES
    ensures exact_stride: result == index_count * 4
    ensures non_negative_result: result >= 0
{
    return index_count * 4;
}

fn native_scene_push_vertex(vertices: NativeSceneVertex[>..]&, position: float3,
                            color: float4, uv: float2) -> bool {
    if vertices.len >= NATIVE_SCENE_MAX_VERTICES { return false; }
    vertices.push(NativeSceneVertex {
        position: float4 { position.x, position.y, position.z, 1.0 },
        color: color,
        uv: uv,
        padding: float2 { 0.0, 0.0 },
    });
    true
}

fn native_scene_push_index(indices: u32[>..]&, index: i64) -> bool {
    if index < 0 || index >= NATIVE_SCENE_MAX_VERTICES || indices.len >= NATIVE_SCENE_MAX_INDICES {
        return false;
    }
    indices.push(index as u32);
    true
}

fn native_scene_push_triangle(vertices: NativeSceneVertex[>..]&, indices: u32[>..]&,
                              a: float3, b: float3, c: float3, color: float4) -> bool {
    if vertices.len + 3 > NATIVE_SCENE_MAX_VERTICES || indices.len + 3 > NATIVE_SCENE_MAX_INDICES {
        return false;
    }
    let base = vertices.len;
    if !native_scene_push_vertex(vertices, a, color, float2 { 0.0, 0.0 }) ||
       !native_scene_push_vertex(vertices, b, color, float2 { 1.0, 0.0 }) ||
       !native_scene_push_vertex(vertices, c, color, float2 { 0.5, 1.0 }) {
        return false;
    }
    native_scene_push_index(indices, base) &&
    native_scene_push_index(indices, base + 1) &&
    native_scene_push_index(indices, base + 2)
}

fn native_scene_color(bytes: u8[4], tint: float4) -> float4 {
    float4 {
        clamp((bytes[0] as f32) / 255.0 * tint.x, 0.0, 1.0),
        clamp((bytes[1] as f32) / 255.0 * tint.y, 0.0, 1.0),
        clamp((bytes[2] as f32) / 255.0 * tint.z, 0.0, 1.0),
        clamp((bytes[3] as f32) / 255.0 * tint.w, 0.0, 1.0),
    }
}

fn native_scene_emit_box(vertices: NativeSceneVertex[>..]&, indices: u32[>..]&,
                         b: const BoxInstance&, tint: float4) -> bool {
    let cx = clamp(b.position.x * 0.04, -0.9, 0.9);
    let cy = clamp(-b.position.z * 0.04 + b.position.y * 0.025, -0.9, 0.9);
    let sx = clamp(max(0.025, b.half.x * 0.015), 0.025, 0.18);
    let sy = clamp(max(0.025, b.half.z * 0.015), 0.025, 0.18);
    let color = native_scene_color(b.color, tint);
    native_scene_push_triangle(vertices, indices,
        float3 { cx - sx, cy - sy, 0.0 },
        float3 { cx + sx, cy - sy, 0.0 },
        float3 { cx, cy + sy, 0.0 }, color)
}

fn native_scene_emit_terrain(vertices: NativeSceneVertex[>..]&, indices: u32[>..]&,
                             tf: const terrain::Field&) -> i64 {
    if tf.heights.len != terrain::CELLS { return 0; }
    let stride = max(1, terrain::GRID / 8);
    var emitted: i64 = 0;
    var gz0: i64 = 0;
    while gz0 < terrain::GRID - 1 {
        let gz1 = min(terrain::GRID - 1, gz0 + stride);
        var gx0: i64 = 0;
        while gx0 < terrain::GRID - 1 {
            let gx1 = min(terrain::GRID - 1, gx0 + stride);
            let h00 = terrain::height_at_grid(tf, gx0, gz0);
            let h10 = terrain::height_at_grid(tf, gx1, gz0);
            let h01 = terrain::height_at_grid(tf, gx0, gz1);
            let h11 = terrain::height_at_grid(tf, gx1, gz1);
            let p00 = float3 { terrain::grid_x_world(gx0) * 0.04, h00 * 0.025 - 0.15, -terrain::grid_z_world(gz0) * 0.04 };
            let p10 = float3 { terrain::grid_x_world(gx1) * 0.04, h10 * 0.025 - 0.15, -terrain::grid_z_world(gz0) * 0.04 };
            let p01 = float3 { terrain::grid_x_world(gx0) * 0.04, h01 * 0.025 - 0.15, -terrain::grid_z_world(gz1) * 0.04 };
            let p11 = float3 { terrain::grid_x_world(gx1) * 0.04, h11 * 0.025 - 0.15, -terrain::grid_z_world(gz1) * 0.04 };
            let shade = clamp(0.28 + ((h00 + h10 + h01 + h11) * 0.0625), 0.08, 0.72);
            let color = float4 { shade * 0.62, shade * 0.78, shade * 0.48, 1.0 };
            let base = vertices.len;
            if vertices.len + 4 > NATIVE_SCENE_MAX_VERTICES || indices.len + 6 > NATIVE_SCENE_MAX_INDICES { return emitted; }
            if !native_scene_push_vertex(vertices, p00, color, float2 { 0.0, 0.0 }) ||
               !native_scene_push_vertex(vertices, p10, color, float2 { 1.0, 0.0 }) ||
               !native_scene_push_vertex(vertices, p11, color, float2 { 1.0, 1.0 }) ||
               !native_scene_push_vertex(vertices, p01, color, float2 { 0.0, 1.0 }) {
                return emitted;
            }
            if !native_scene_push_index(indices, base) || !native_scene_push_index(indices, base + 1) ||
               !native_scene_push_index(indices, base + 2) || !native_scene_push_index(indices, base) ||
               !native_scene_push_index(indices, base + 2) || !native_scene_push_index(indices, base + 3) {
                return emitted;
            }
            emitted += 6;
            gx0 += stride;
        }
        gz0 += stride;
    }
    emitted
}

fn native_scene_emit_indexed_instance(vertices: NativeSceneVertex[>..]&, indices: u32[>..]&,
                                      source_vertices: const Vertex[:], source_indices: const u16[:],
                                      position: float3, scale: float3, color: float4) -> bool {
    if vertices.len + source_vertices.len > NATIVE_SCENE_MAX_VERTICES ||
       indices.len + source_indices.len > NATIVE_SCENE_MAX_INDICES { return false; }
    let base = vertices.len;
    for v in source_vertices {
        let px = clamp(position.x * 0.04, -0.9, 0.9) + v.pos.x * scale.x * 0.04;
        let py = clamp(-position.z * 0.04 + position.y * 0.025, -0.9, 0.9) + v.pos.y * scale.y * 0.04;
        let pz = v.pos.z * scale.z * 0.04;
        if !native_scene_push_vertex(vertices, float3 { px, py, pz }, color,
                                     float2 { clamp(v.pos.x * 0.5 + 0.5, 0.0, 1.0), clamp(v.pos.z * 0.5 + 0.5, 0.0, 1.0) }) {
            return false;
        }
    }
    for id in source_indices {
        if !native_scene_push_index(indices, base + id) { return false; }
    }
    true
}

fn native_scene_read_u32(bytes: const u8[:], offset: i64) -> u32 {
    if offset < 0 || offset > bytes.len - 4 { return 0; }
    (bytes[offset] as u32) |
    ((bytes[offset + 1] as u32) << 8) |
    ((bytes[offset + 2] as u32) << 16) |
    ((bytes[offset + 3] as u32) << 24)
}

fn native_scene_read_f32(bytes: const u8[:], offset: i64) -> f32 {
    let value = binary::f32_of_bits(native_scene_read_u32(bytes, offset));
    if is_finite(value) { value } else { 0.0 }
}

// Copy cooked geometry into the native staging arena. Each instance gets its
// own draw range and material slot so the Metal encoder receives the original
// u32 index order and the texture-array layer selected by mat_flags.x.
fn native_scene_emit_cooked_meshes(r: const Renderer3D&, vertices: NativeSceneVertex[>..]&, indices: u32[>..]&,
                                   materials: NativeSceneMaterial[>..]&, ranges: NativeSceneRange[>..]&,
                                   mesh_insts: const MeshInstance[:], mesh_batches: const MeshDrawBatch[:]) -> i64 {
    if mesh_insts.len <= 0 { return 0; }
    if mesh_batches.len <= 0 { return -1; }
    let count = min(mesh_insts.len, MAX_MESH_INST);
    var emitted: i64 = 0;
    for b in mesh_batches {
        if b.count <= 0 || b.mesh_id < 0 || b.mesh_id >= MAX_CUSTOM_MESHES ||
           !r.custom_meshes[b.mesh_id].used { return -1; }
        let cm = r.custom_meshes[b.mesh_id];
        if cm.native_vertex_count <= 0 || cm.native_index_count <= 0 ||
           cm.native_geometry_offset < 0 || cm.native_geometry_bytes <= 0 { return -1; }
        let geometry_end = cm.native_geometry_offset + cm.native_geometry_bytes;
        if geometry_end > r.native_mesh_geometry.len { return -1; }
        let geometry = r.native_mesh_geometry[cm.native_geometry_offset..geometry_end];
        let vertex_bytes = cm.native_vertex_count * NATIVE_COOKED_VERTEX_BYTES;
        if vertex_bytes + cm.native_index_count * 4 > geometry.len { return -1; }
        for k in b.count {
            let ii = b.start + k;
            if ii < 0 || ii >= count { return -1; }
            if materials.len >= NATIVE_SCENE_MAX_MATERIALS { return -1; }
            let m = mesh_insts[ii];
            let start = indices.len;
            let tint = native_scene_color(m.color, float4 { 0.72, 0.86, 1.0, 1.0 });
            let base = vertices.len;
            if vertices.len + cm.native_vertex_count > NATIVE_SCENE_MAX_VERTICES ||
               indices.len + cm.native_index_count > NATIVE_SCENE_MAX_INDICES { return -1; }
            for v in cm.native_vertex_count {
                let off = v * NATIVE_COOKED_VERTEX_BYTES;
                let vertex_color: u8[4] = [geometry[off + 48], geometry[off + 49],
                                            geometry[off + 50], geometry[off + 51]];
                let px = clamp(m.position.x * 0.04, -0.9, 0.9) + native_scene_read_f32(geometry, off) * m.scale.x * 0.04;
                let py = clamp(-m.position.z * 0.04 + m.position.y * 0.025, -0.9, 0.9) + native_scene_read_f32(geometry, off + 4) * m.scale.y * 0.04;
                let pz = native_scene_read_f32(geometry, off + 8) * m.scale.z * 0.04;
                vertices.push(NativeSceneVertex {
                    position: float4 { px, py, pz, 1.0 },
                    color: native_scene_color(vertex_color, tint),
                    uv: float2 { native_scene_read_f32(geometry, off + 40),
                                  native_scene_read_f32(geometry, off + 44) },
                    padding: float2 { 0.0, 0.0 },
                });
            }
            for j in cm.native_index_count {
                let id = native_scene_read_u32(geometry, vertex_bytes + j * 4);
                if id >= cm.native_vertex_count { return -1; }
                indices.push(base as u32 + id);
            }
            let material_id = if b.material_id >= 0 { b.material_id } else { round(m.mat_flags.x) as i64 };
            let mapped_layer = if material_id >= 0 && material_id < r.native_material_count &&
                                  r.native_material_layers[material_id] >= 0 {
                r.native_material_layers[material_id]
            } else { -1 };
            let layer = if mapped_layer >= 0 { mapped_layer as i64 }
                        else { clamp(material_id, 0, NATIVE_SCENE_TEXTURE_LAYERS as i64 - 1) };
            let normal_layer = if material_id >= 0 && material_id < r.native_material_count
                                  { r.native_material_normal_layers[material_id] } else { -1 };
            let roughness_layer = if material_id >= 0 && material_id < r.native_material_count
                                     { r.native_material_roughness_layers[material_id] } else { -1 };
            let metallic_layer = if material_id >= 0 && material_id < r.native_material_count
                                    { r.native_material_metallic_layers[material_id] } else { -1 };
            let ao_layer = if material_id >= 0 && material_id < r.native_material_count
                              { r.native_material_ao_layers[material_id] } else { -1 };
            let emissive_layer = if material_id >= 0 && material_id < r.native_material_count
                                    { r.native_material_emissive_layers[material_id] } else { -1 };
            let slot = materials.len;
            materials.push(NativeSceneMaterial {
                base_color: tint,
                params: float4 { 0.0, 0.0, layer as f32, 0.0 },
                texture_layers0: float4 { normal_layer as f32, roughness_layer as f32,
                                         metallic_layer as f32, ao_layer as f32 },
                texture_layers1: float4 { emissive_layer as f32, 0.0, 0.0, 0.0 },
            });
            ranges.push(NativeSceneRange {
                index_start: start,
                index_count: indices.len - start,
                material_slot: slot,
            });
            emitted += indices.len - start;
        }
    }
    emitted
}

fn native_scene_emit_pines(vertices: NativeSceneVertex[>..]&, indices: u32[>..]&,
                           pines: const BoxInstance[:]) -> i64 {
    var source_vertices: Vertex[>..] = [];
    var source_indices: u16[>..] = [];
    build_pine_crown(source_vertices, source_indices);
    var emitted: i64 = 0;
    for b in pines {
        let color = native_scene_color(b.color, float4 { 0.18, 0.78, 0.28, 1.0 });
        if !native_scene_emit_indexed_instance(vertices, indices, source_vertices[..], source_indices[..],
                                               b.position, b.half, color) { return emitted; }
        emitted += source_indices.len;
    }
    emitted
}

fn native_scene_recreate_targets(r: Renderer3D&, native: const gfx::NativeRhiDevice&,
                                 width: i32, height: i32) -> bool {
    if width <= 0 || height <= 0 || r.native_scene_owner <= 0 ||
       r.native_scene_target == 0 || r.native_scene_depth_target == 0 { return false; }
    if width == r.native_scene_target_width && height == r.native_scene_target_height { return true; }
    if r.native_scene_serial > 0 &&
       gfx::native_fence_wait(native, gfx::QUEUE_GRAPHICS, r.native_scene_serial) != 1 { return false; }
    let new_target = gfx::native_texture_create(native, width, height, r.native_scene_owner);
    let new_depth = if new_target != 0 {
        gfx::native_depth_create(native, width, height, r.native_scene_owner)
    } else { 0 };
    if new_target == 0 || new_depth == 0 {
        if new_depth != 0 { let _ = gfx::native_resource_release(native, new_depth, r.native_scene_owner); }
        if new_target != 0 { let _ = gfx::native_resource_release(native, new_target, r.native_scene_owner); }
        return false;
    }
    let old_target = r.native_scene_target;
    let old_depth = r.native_scene_depth_target;
    if !gfx::native_resource_release(native, old_target, r.native_scene_owner) ||
       !gfx::native_resource_release(native, old_depth, r.native_scene_owner) {
        let _ = gfx::native_resource_release(native, new_depth, r.native_scene_owner);
        let _ = gfx::native_resource_release(native, new_target, r.native_scene_owner);
        return false;
    }
    r.native_scene_target = new_target;
    r.native_scene_depth_target = new_depth;
    r.native_scene_target_width = width;
    r.native_scene_target_height = height;
    r.native_scene_serial = 0;
    true
}

fn native_scene_frame(r: Renderer3D&, boxes: const BoxInstance[:], cylinders: const BoxInstance[:],
                      cones: const BoxInstance[:], shards: const BoxInstance[:], pines: const BoxInstance[:],
                      grass: const BoxInstance[:], rocks: const BoxInstance[:],
                      mesh_insts: const MeshInstance[:], mesh_batches: const MeshDrawBatch[:],
                      tf: const terrain::Field&, cfg: RenderSettings, width: i32, height: i32) -> bool
    requires positive_extent: width > 0 && height > 0
{
    let frame_cpu_t0 = gfx::ticks_us();
    if !r.rhi_native_frame_path || !r.native_scene_ready || r.native_scene_owner <= 0 ||
       r.native_scene_mesh_pipeline == 0 || r.native_scene_post_pipeline == 0 ||
       r.native_scene_compute_pipeline == 0 || r.native_scene_buffer == 0 ||
       r.native_scene_index_buffer == 0 || r.native_scene_material_buffer == 0 ||
       r.native_scene_texture == 0 || r.native_scene_linear_texture == 0 ||
       r.native_scene_sampler == 0 || r.native_scene_target == 0 ||
       r.native_scene_depth_target == 0 { return false; }
    let native = gfx::native_rhi_device(r.rhi_caps, r.rhi_backend_kind);
    if !native_scene_recreate_targets(r, native, width, height) { return false; }
    if r.native_scene_serial > 0 &&
       gfx::native_fence_wait(native, gfx::QUEUE_GRAPHICS, r.native_scene_serial) != 1 { return false; }

    var vertices: NativeSceneVertex[>..] = [];
    var indices: u32[>..] = [];
    var materials: NativeSceneMaterial[>..] = [];
    materials.push(NativeSceneMaterial {
        base_color: float4 { 1.0, 1.0, 1.0, 1.0 },
        params: float4 { 0.0, 0.0, 0.0, 0.0 },
        texture_layers0: float4 { -1.0, -1.0, -1.0, -1.0 },
        texture_layers1: float4 { -1.0, 0.0, 0.0, 0.0 },
    });
    materials.push(NativeSceneMaterial {
        base_color: float4 { 1.0, 1.0, 1.0, 1.0 },
        params: float4 { 0.7, 0.0, 0.0, 0.0 },
        texture_layers0: float4 { -1.0, -1.0, -1.0, -1.0 },
        texture_layers1: float4 { -1.0, 0.0, 0.0, 0.0 },
    });
    let scene_material_slot: i64 = 1;
    let terrain_start = indices.len;
    if cfg.draw_terrain { let _ = native_scene_emit_terrain(vertices, indices, tf); }
    let terrain_range = NativeSceneRange { index_start: terrain_start, index_count: indices.len - terrain_start, material_slot: scene_material_slot };
    let actor_start = indices.len;
    for b in boxes { if !native_scene_emit_box(vertices, indices, b, float4 { 1.0, 1.0, 1.0, 1.0 }) { break; } }
    for b in cylinders { if !native_scene_emit_box(vertices, indices, b, float4 { 0.95, 0.78, 0.52, 1.0 }) { break; } }
    for b in cones { if !native_scene_emit_box(vertices, indices, b, float4 { 0.95, 0.48, 0.26, 1.0 }) { break; } }
    for b in shards { if !native_scene_emit_box(vertices, indices, b, float4 { 0.62, 0.78, 1.0, 1.0 }) { break; } }
    for b in grass { if !native_scene_emit_box(vertices, indices, b, float4 { 0.34, 0.92, 0.38, 1.0 }) { break; } }
    for b in rocks { if !native_scene_emit_box(vertices, indices, b, float4 { 0.66, 0.62, 0.56, 1.0 }) { break; } }
    let actor_range = NativeSceneRange { index_start: actor_start, index_count: indices.len - actor_start, material_slot: scene_material_slot };
    var mesh_ranges: NativeSceneRange[>..] = [];
    let cooked_index_count = native_scene_emit_cooked_meshes(r, vertices, indices, materials, mesh_ranges,
                                                              mesh_insts, mesh_batches);
    if cooked_index_count < 0 { return false; }
    if mesh_insts.len > 0 && mesh_ranges.len <= 0 { return false; }
    if cooked_index_count > 0 && mesh_ranges.len <= 0 { return false; }
    if mesh_ranges.len > NATIVE_SCENE_MAX_MATERIALS - 2 { return false; }
    if mesh_ranges.len > 0 {
        for range in mesh_ranges {
            if range.material_slot < 2 || range.material_slot >= materials.len { return false; }
        }
    }
    let pine_start = indices.len;
    let _ = native_scene_emit_pines(vertices, indices, pines);
    let pine_range = NativeSceneRange { index_start: pine_start, index_count: indices.len - pine_start, material_slot: scene_material_slot };
    if vertices.len <= 0 || vertices.len > NATIVE_SCENE_MAX_VERTICES ||
       indices.len <= 0 || indices.len > NATIVE_SCENE_MAX_INDICES { return false; }

    let post_material = NativeSceneMaterial {
        base_color: float4 { 1.0, 1.0, 1.0, 1.0 },
        params: float4 { cfg.exposure_ev, cfg.bloom_strength, cfg.ambient_tint.z, 0.0 },
        texture_layers0: float4 { -1.0, -1.0, -1.0, -1.0 },
        texture_layers1: float4 { -1.0, 0.0, 0.0, 0.0 },
    };
    materials[0] = post_material;
    let material_bytes = materials[..];
    if gfx::native_resource_upload(native, r.native_scene_buffer, 0, bytes_of(vertices), r.native_scene_owner) != 1 ||
       gfx::native_resource_upload(native, r.native_scene_index_buffer, 0, bytes_of(indices), r.native_scene_owner) != 1 ||
       gfx::native_resource_upload(native, r.native_scene_material_buffer, 0, bytes_of(material_bytes), r.native_scene_owner) != 1 {
        return false;
    }
    if r.native_uploaded_image_layers <= 0 {
        let checker: u8[4] = [255, 255, 255, 255];
        if gfx::native_texture_array_upload(native, r.native_scene_texture, 0, checker[..], r.native_scene_owner) != 1 ||
           gfx::native_texture_array_upload(native, r.native_scene_linear_texture, 0, checker[..], r.native_scene_owner) != 1 { return false; }
    }
    let logical_count = frame_pipeline::clamp_instance_count(
        boxes.len + cylinders.len + cones.len + shards.len + pines.len + grass.len + rocks.len + mesh_insts.len);
    if !frame_pipeline::begin_frame(r.frame_pipeline, logical_count, 1024) { return false; }
    let signal = gfx::native_next_serial(native);
    if signal <= 0 { return false; }
    let target = gfx::native_swapchain_acquire(native, width, height, r.native_scene_owner);
    if target == 0 { return false; }
    if gfx::native_command_begin(native, gfx::QUEUE_GRAPHICS, signal - 1, signal, r.native_scene_owner) != 1 {
        gfx::native_command_abort(native);
        return false;
    }
    var ok = gfx::native_compute_encoder_begin(native, r.native_scene_owner) == 1;
    if ok { ok = gfx::native_dispatch(native, r.native_scene_compute_pipeline, 1, 1, 1, r.native_scene_owner) == 1; }
    if ok { ok = gfx::native_encoder_end(native) == 1; }
    if ok { ok = gfx::native_render_encoder_begin_depth(native, r.native_scene_target, r.native_scene_depth_target, r.native_scene_owner) == 1; }
    let bindings = rdg_runtime::MeshBindings {
        pipeline: r.native_scene_mesh_pipeline, vertices: r.native_scene_buffer,
        indices: r.native_scene_index_buffer, srgb: r.native_scene_texture,
        linear: r.native_scene_linear_texture, materials: r.native_scene_material_buffer,
        sampler: r.native_scene_sampler, owner: r.native_scene_owner,
    };
    if ok { ok = rdg_runtime::draw_indexed(native, bindings, terrain_range.index_start, terrain_range.index_count, terrain_range.material_slot); }
    if ok { ok = rdg_runtime::draw_indexed(native, bindings, actor_range.index_start, actor_range.index_count, actor_range.material_slot); }
    if ok {
        for mesh_range in mesh_ranges {
            if !rdg_runtime::draw_indexed(native, bindings, mesh_range.index_start, mesh_range.index_count, mesh_range.material_slot) {
                ok = false;
                break;
            }
        }
    }
    if ok { ok = rdg_runtime::draw_indexed(native, bindings, pine_range.index_start, pine_range.index_count, pine_range.material_slot); }
    if ok { ok = gfx::native_encoder_end(native) == 1; }
    if ok { ok = gfx::native_render_encoder_begin(native, target, r.native_scene_owner) == 1; }
    if ok { ok = gfx::native_draw_post(native, r.native_scene_post_pipeline, r.native_scene_target, r.native_scene_material_buffer, r.native_scene_owner) == 1; }
    if ok { ok = gfx::native_encoder_end(native) == 1; }
    if ok { ok = gfx::native_swapchain_present(native, target, r.native_scene_owner); }
    if ok { ok = gfx::native_command_end(native) == 1; }
    if !ok { gfx::native_command_abort(native); return false; }
    r.native_scene_serial = signal;
    let wait_start = gfx::ticks_us();
    if gfx::native_fence_wait(native, gfx::QUEUE_GRAPHICS, signal) != 1 {
        gfx::native_command_abort(native);
        return false;
    }
    let waited_us = max(0, gfx::ticks_us() - wait_start);
    if !gfx::native_resource_release(native, target, r.native_scene_owner) { return false; }
    var pass_mask: u32 = 0;
    var pass_count: i64 = 0;
    if terrain_range.index_count > 0 { pass_mask |= 1; pass_count += 1; }
    if actor_range.index_count > 0 { pass_mask |= 2; pass_count += 1; }
    if mesh_ranges.len > 0 { pass_mask |= 4; pass_count += 1; }
    if pine_range.index_count > 0 { pass_mask |= 8; pass_count += 1; }
    pass_mask |= 16;
    pass_count += 1;
    let draw_calls = pass_count + max(0, mesh_ranges.len - 1);
    r.native_scene_pass_mask = pass_mask;
    r.native_scene_pass_count = pass_count;
    r.native_scene_vertex_count = vertices.len;
    r.native_scene_material_slots = materials.len as i32;
    r.native_scene_cooked_index_count = cooked_index_count;
    r.last_draw_calls = draw_calls;
    r.last_drawn = logical_count;
    r.last_gpu_stats = gfx::FrameStats {
        draw_calls: draw_calls,
        compute_dispatches: 1,
        render_passes: 2,
        bytes_uploaded: bytes_of(vertices).len + bytes_of(indices).len + bytes_of(material_bytes).len + 16,
        ..
    };
    r.last_frame_cpu_us = max(0, gfx::ticks_us() - frame_cpu_t0);
    // The native graphics Fence already covers this frame. A managed timing
    // query would submit an unrelated SDL_GPU command buffer.
    r.last_gpu_finish_us = waited_us;
    r.last_vram_bytes = max(0, gfx::vram_bytes());
    r.last_handle_count = live_handles(r);
    let completed = frame_pipeline::submit_frame(r.frame_pipeline);
    completed > 0 && frame_pipeline::retire_completed(r.frame_pipeline, completed)
}

// The worker reduction is a pure function of [0, count). Keep all four
// logical contributions, but fork only once per distinct range this frame.
fn work_range_checksum(r: Renderer3D&, draw: i64, cull: i64, sort: i64, uniform: i64) -> u64, i64 {
    let counts: i64[4] = [draw, cull, sort, uniform];
    // This key covers only index-range hashing. No visibility, instance data
    // or GPU command may be reused on the strength of these counts.
    r.last_work_reused = r.work_distinct > 0 && r.work_counts[0] == draw &&
        r.work_counts[1] == cull && r.work_counts[2] == sort && r.work_counts[3] == uniform;
    if r.last_work_reused { return r.work_sum, r.work_distinct; }
    var hashes: u64[4] = [0; 4];
    var checksum: u64 = 0;
    var unique: i64 = 0;
    for i in 4 {
        var first = i;
        for j in i {
            if counts[j] == counts[i] { first = j; break; }
        }
        if first == i {
            hashes[i] = task_graph::parallel_hash_range(counts[i], 4);
            unique += 1;
        } else {
            hashes[i] = hashes[first];
        }
        checksum ^= hashes[i];
    }
    r.work_counts = counts;
    r.work_sum = checksum;
    r.work_distinct = unique;
    return checksum, unique;
}

fn render_frame(r: Renderer3D&,
                boxes:        const BoxInstance[:], cylinders: const BoxInstance[:],
                cones:        const BoxInstance[:], shards: const BoxInstance[:],
                pines:        const BoxInstance[:], grass: const BoxInstance[:], rocks: const BoxInstance[:],
                mesh_insts:   const MeshInstance[:], mesh_batches: const MeshDrawBatch[:],
                tf:           terrain::Field&, pool: const particles::Pool&,
                eye:          float3, target: float3, time_sec: f32, dt: f32,
                extra_lights: const GpuLight[:], cfg: RenderSettings,
                spheres: const BoxInstance[:] = []) {
    r.box_commands.clear();
    r.box_indirect = false;
    r.last_box_front_count = 0;
    r.last_box_multi_calls = 0;
    r.last_box_multi_draws = 0;
    r.last_box_plan_us = 0;
    r.last_work_plan_us = 0;
    r.last_probe_refreshed = false;
    r.last_probe_encode_us = 0;
    r.last_shadow_encode_us = 0;
    r.last_work_reused = false;
    r.last_work_ranges = 0;
    let frame_cpu_t0 = gfx::ticks_us();
    let sz = gfx::screen_size();
    if sz.x < 1 || sz.y < 1 || !r.ready { return; }
    if r.rhi_native_frame_path {
        if native_scene_frame(r, boxes, cylinders, cones, shards, pines, grass, rocks,
                             mesh_insts, mesh_batches, tf, cfg, sz.x, sz.y) { return; }
        print("backend=", r.rhi_backend_kind, " operation=frame code=", gfx::native_failure_code(),
              " location=render3d.render_frame quality=unavailable performance=unavailable resource_correctness=protected");
        native_scene_disable(r);
        r.rhi_native_probe_failures += 1;
        frame_pipeline::reset(r.frame_pipeline);
        r.rhi_native_failure_code = gfx::native_failure_code();
        r.rhi_native_failure_count = gfx::native_failure_count();
        if r.rhi_native_failure_code != gfx::NATIVE_FAILURE_NONE {
            let native = gfx::native_rhi_device(r.rhi_caps, r.rhi_backend_kind);
            let _ = gfx::native_recover(native, sz.x, sz.y);
            r.native_scene_ready = false;
            r.native_scene_owner = 0;
            r.native_scene_pipeline = 0;
            r.native_scene_compute_pipeline = 0;
            r.native_scene_mesh_pipeline = 0;
            r.native_scene_post_pipeline = 0;
            r.native_scene_buffer = 0;
            r.native_scene_index_buffer = 0;
            r.native_scene_material_buffer = 0;
            r.native_scene_texture = 0;
            r.native_scene_linear_texture = 0;
            r.native_scene_sampler = 0;
            r.native_scene_target = 0;
            r.native_scene_depth_target = 0;
            r.native_scene_texture_layers = 0;
            r.native_scene_texture_width = 0;
            r.native_scene_texture_height = 0;
            r.native_scene_texture_mips = 0;
            r.native_scene_linear_texture_width = 0;
            r.native_scene_linear_texture_height = 0;
            r.native_scene_linear_texture_mips = 0;
            r.native_material_count = 0;
            r.native_material_layers = [-1; 256];
            r.native_material_normal_layers = [-1; 256];
            r.native_material_roughness_layers = [-1; 256];
            r.native_material_metallic_layers = [-1; 256];
            r.native_material_ao_layers = [-1; 256];
            r.native_material_emissive_layers = [-1; 256];
            r.native_uploaded_image_layers = 0;
            r.native_scene_target_width = 0;
            r.native_scene_target_height = 0;
            r.native_scene_serial = 0;
            r.rhi_native_probe_ok = false;
            r.rhi_native_swapchain_available = false;
            r.rhi_native_operation_mask = 0;
        }
        return;
    }
    // With locked SDL Metal, consecutive SubmitAndAcquireFence calls can
    // recycle a fence before SDL sweeps its previous command buffer. Let
    // gfx.frame submit the draw normally. Wait at the next frame boundary,
    // before reusing the context. This measures the previous frame's wait.
    let boundary_wait = gfx::shader_format_active() == gfx::SHADER_FMT_MSL;
    if boundary_wait {
        r.last_gpu_finish_us = if r.frame_pipeline.next_serial > 1 { max(0, gfx::gpu_finish_us()) } else { 0 };
    }
    if !flush_models(r) { return; }
    let r_scale = clamp(cfg.render_scale, 0.5, 1.0);
    ensure_targets(r, sz.x, sz.y, r_scale);
    if !rt_handles_valid(r) { return; }
    // Keep the live RDG queue/state plan on the main render path. This guards
    // resize/rebuild races before any pass can consume aliased transient RTs.
    if !rdg_runtime::validate_sync_plan(r.live_rdg) { return; }
    let int_w = max(1, r.rt_int_w);
    let int_h = max(1, r.rt_int_h);
    if cfg.draw_terrain {
        upload_terrain(r, tf);
        if tf.dirty { invalidate_probe(r); return; }
    }
    step_gpu_particles(r, dt, time_sec);

    let box_count = min(boxes.len, MAX_INSTANCES);
    let cyl_count = min(cylinders.len, MAX_CYLINDERS);
    let sphere_count = min(spheres.len, MAX_SPHERES);
    let cone_count = min(cones.len, 1024);
    let shard_count = min(shards.len, 1024);
    let pine_count = min(pines.len, 512);
    let grass_count = min(grass.len, 1024);
    let rock_count = min(rocks.len, 256);
    let minst_count = min(mesh_insts.len, MAX_MESH_INST);

    // SDL_GPU has no portable fence, so its frame boundary remains the
    // fallback completion signal. Native frames retire through their Metal
    // shared-event wait in native_scene_frame before returning.
    if r.frame_pipeline.next_serial > 1 {
        let _ = frame_pipeline::retire_completed(r.frame_pipeline,
                                                  r.frame_pipeline.next_serial - 1);
    }

    // First vertical slice of the multi-core frame pipeline.  The logical
    // input count is retained before backend-specific draw caps so a 100k
    // instance scene exercises the same double-buffered CPU submission path
    // as the live renderer.  The commutative reduction is bit-exact for any
    // worker count and falls back synchronously when threads are unavailable.
    let raw_instance_count = boxes.len + cylinders.len + spheres.len + cones.len
        + shards.len + pines.len + grass.len + rocks.len + mesh_insts.len;
    let frame_instance_count = frame_pipeline::clamp_instance_count(raw_instance_count);
    let plan_start = gfx::ticks_us();
    let eff_elev: f32 = if cfg.weather == WEATHER_DUSK { min(cfg.sun_elevation, 0.16) } else { cfg.sun_elevation };
    let elev = clamp(eff_elev, 0.06, 1.45);
    let sun = normalize(float3 { cos(elev) * cos(cfg.sun_azimuth), sin(elev), cos(elev) * sin(cfg.sun_azimuth) });

    // Build 3 Texel-Snapped CSM Cascades centered near camera view frustum!
    let fwd = safe_normalize(target - eye, float3 { 0.0, 0.0, -1.0 });
    let up_n = safe_normalize(cfg.camera_up, float3 { 0.0, 1.0, 0.0 });
    let eff_up = if abs(dot(fwd, up_n)) > 0.999 {
        if abs(fwd.y) < 0.9 { float3 { 0.0, 1.0, 0.0 } } else { float3 { 0.0, 0.0, 1.0 } }
    } else { up_n };
    let focus_c0 = eye + fwd * float3 { 7.5, 7.5, 7.5 };
    let focus_c1 = eye + fwd * float3 { 24.0, 24.0, 24.0 };
    let vp0 = make_snapped_cascade(sun, focus_c0, 10.5, 90.0);
    let vp1 = make_snapped_cascade(sun, focus_c1, 34.0, 110.0);
    let vp2 = make_snapped_cascade(sun, float3 { 0.0, 0.0, 0.0 }, 110.0, 150.0);
    let env_t = float4 { time_sec, cfg.wind, cfg.weather, 0.0 };

    let grouped = !cfg.disable_box_groups && box_count >= 256;
    let c2_iv = max(1, cfg.csm_c2_interval);
    // The far cascade is world anchored. Cache only when every caster is
    // represented by the exact snapshot, and no wind deformation is possible.
    let eligible = grouped && (!cfg.draw_terrain || !tf.dirty) && cyl_count == 0 && sphere_count == 0 &&
        cone_count == 0 && shard_count == 0 && pine_count == 0 && rock_count == 0 &&
        mesh_batches.len == 0 && r.asset_draws.len == 0 && r.model_draws.len == 0;
    let had_snapshot = r.far_boxes.len > 0;
    let same_boxes = eligible && had_snapshot && r.far_boxes[..] == bytes_of(boxes[..box_count]);
    let unchanged = same_boxes && r.csm_c2_frame >= 0 &&
        r.far_has_terrain == cfg.draw_terrain && sun.x == r.csm_c2_sun.x &&
        sun.y == r.csm_c2_sun.y && sun.z == r.csm_c2_sun.z;
    r.box_groups.clear();
    var animated = false;
    if unchanged {
        r.box_groups.append(r.far_groups[..]);
    } else if grouped {
        animated = build_box_groups(r, boxes[..box_count], cfg.wind);
    }
    let static_far = eligible && !animated;
    r.last_far_reused = unchanged;
    let draw_c2 = !r.last_far_reused && (had_snapshot || (r.csm_c2_frame < 0) || ((r.taa_frame - r.csm_c2_frame) >= c2_iv)
        || length(sun - r.csm_c2_sun) > 0.004);

    r.last_shadow_reduced = 0;
    r.last_shadow_indices_saved = 0;
    r.last_shadow_extra_draws = 0;
    var packed0: i64 = -1;
    var packed1: i64 = -1;
    var offset1: i64 = 0;
    // Decide once, before any packed view can replace the original records.
    let want_probe = cfg.use_scene_probe && (mesh_batches.len > 0 || box_count > 0 ||
        cyl_count > 0 || sphere_count > 0 || cone_count > 0 || pine_count > 0 || rock_count > 0 ||
        r.asset_draws.len > 0 || r.model_draws.len > 0 || (cfg.draw_terrain && r.terrain_indices > 0));
    if want_probe {
        for b in mesh_batches {
            if b.transparent || b.count == 0 { continue; }
            if !probe_range_valid(b.start, b.count, minst_count) {
                invalidate_probe(r);
                print("backend=", r.rhi_backend_kind, " operation=probe_mesh_range code=invalid_range",
                      " quality=frame_unavailable performance=skipped resource_correctness=cache_invalidated");
                return;
            }
        }
    }
    let refresh_ibl = probe_dirty(r, sun, cfg, want_probe) ||
        (want_probe && !probe_scene_matches(r, cfg, same_boxes, time_sec,
            boxes[..box_count], cylinders[..cyl_count], spheres[..sphere_count],
            cones[..cone_count], pines[..pine_count], rocks[..rock_count],
            mesh_insts[..minst_count], mesh_batches));
    let pack_pair = unchanged && extra_lights.len == 0 && cfg.spot_shadow_idx < 0 &&
        !(refresh_ibl && want_probe);
    if pack_pair {
        let near_count, mid_offset, mid_count = pack_box_views(r, boxes[..box_count], vp0, vp1, cfg.full_shadow_indices);
        packed0 = near_count;
        packed1 = mid_count;
        offset1 = mid_offset;
    }
    // A failed transfer must never populate the shadow cache with metadata
    // for geometry the GPU did not receive. Leave the frame context free.
    var upload_ops: i64 = 0;
    r.last_shadow_packed = false;
    gfx::reset_stats();
    if box_count > 0 {
        let data = if pack_pair { bytes_of(r.cull_boxes) } else { bytes_of(boxes[..box_count]) };
        if !gfx::update_buffer(r.inst_vb, data) {
            invalidate_probe(r);
            r.far_boxes.clear();
            r.csm_c2_frame = -1;
            r.last_far_reused = false;
            print("backend=", r.rhi_backend_kind, " operation=box_upload code=upload_failed error=", gfx::error(),
                  " quality=frame_unavailable performance=skipped resource_correctness=cache_invalidated");
            return;
        }
        upload_ops += 1;
    }
    if refresh_ibl && want_probe {
        prepare_probe_meshes(r, mesh_insts[..minst_count], mesh_batches);
        if r.probe_meshes.len > 0 {
            if !gfx::update_buffer(r.mesh_inst_vb, bytes_of(r.probe_meshes)) {
                invalidate_probe(r);
                print("backend=", r.rhi_backend_kind, " operation=probe_mesh_upload code=upload_failed error=", gfx::error(),
                      " quality=frame_unavailable performance=skipped resource_correctness=cache_invalidated");
                return;
            }
            upload_ops += 1;
        }
    }
    if grouped && !pack_pair {
        if refresh_ibl && want_probe {
            for face in 6 {
                let fvp = cube_face_vp(cfg.probe_pos, face, 0.15, 220.0);
                let plan = box_view_runs(r, fvp, box_count);
                r.box_views[face] = plan;
            }
        }
        let near_view = box_view_runs(r, vp0, box_count);
        let mid_view = box_view_runs(r, vp1, box_count);
        r.box_views[6] = near_view;
        r.box_views[7] = mid_view;
        if draw_c2 {
            let far_view = box_view_runs(r, vp2, box_count);
            r.box_views[8] = far_view;
        }
        for slot in 9 {
            if slot < 6 && !(refresh_ibl && want_probe) { continue; }
            if slot == 8 && !draw_c2 { continue; }
            if r.box_views[slot].runs > 1 {
                r.box_indirect = upload_box_runs(r);
                if r.box_indirect { upload_ops += 1; }
                break;
            }
        }
    }
    r.last_shadow_packed = pack_pair;
    r.last_box_plan_us = gfx::ticks_us() - plan_start;
    if !upload_instances(r, r.cyl_inst_vb, 0, cylinders[..cyl_count], "cylinder_upload", upload_ops) ||
       !upload_instances(r, r.cyl_inst_vb, r.sphere_inst_offset, spheres[..sphere_count], "sphere_upload", upload_ops) ||
       !upload_instances(r, r.cone_inst_vb, 0, cones[..cone_count], "cone_upload", upload_ops) ||
       !upload_instances(r, r.shard_inst_vb, 0, shards[..shard_count], "shard_upload", upload_ops) ||
       !upload_instances(r, r.pine_inst_vb, 0, pines[..pine_count], "pine_upload", upload_ops) ||
       !upload_instances(r, r.grass_inst_vb, 0, grass[..grass_count], "grass_upload", upload_ops) ||
       !upload_instances(r, r.rock_inst_vb, 0, rocks[..rock_count], "rock_upload", upload_ops) { return; }

    // Precompute IBL before acquiring a main-view context. A failed face
    // or prefilter must never publish a partial cube or strand a context.
    r.last_shadow_box_culled = 0;
    r.last_probe_box_culled = 0;
    let probe_start = gfx::ticks_us();
    if refresh_ibl {
        if !bake_ibl_or_probe(r, sun, cfg, time_sec, box_count, cyl_count, sphere_count, cone_count,
                              pine_count, rock_count, want_probe) {
            probe_failure(r, "probe_bake");
            return;
        }
        if want_probe {
            let share = static_far && (unchanged || draw_c2);
            // The new far snapshot is committed after the shadow pass.
            // Do not let an older one validate this capture on early exit.
            if share && !unchanged { r.far_boxes.clear(); }
            save_probe_scene(r, cfg, share, time_sec,
                boxes[..box_count], cylinders[..cyl_count], spheres[..sphere_count],
                cones[..cone_count], pines[..pine_count], rocks[..rock_count]);
        } else {
            clear_probe_scene(r);
        }
    }
    r.last_probe_encode_us = gfx::ticks_us() - probe_start;
    if !frame_pipeline::begin_frame(r.frame_pipeline, frame_instance_count, 1024) { return; }
    let work_start = gfx::ticks_us();
    let draw_items = frame_instance_count;
    let cull_items = frame_pipeline::clamp_instance_count(frame_instance_count + minst_count);
    let sort_items = frame_pipeline::clamp_instance_count(frame_instance_count + mesh_batches.len);
    let uniform_items = frame_pipeline::clamp_instance_count(frame_instance_count + extra_lights.len);
    let work_checksum, distinct_ranges = work_range_checksum(r, draw_items, cull_items, sort_items, uniform_items);
    r.last_work_ranges = distinct_ranges;
    r.last_work_plan_us = gfx::ticks_us() - work_start;
    if !frame_pipeline::record_work_profile(r.frame_pipeline, draw_items, cull_items,
                                            sort_items, uniform_items, work_checksum) { return; }
    let frame_checksum = work_checksum;
    if !frame_pipeline::record_checksum(r.frame_pipeline, frame_checksum) { return; }

    let sv_id = if cfg.target_subviewport >= 0 && cfg.target_subviewport < MAX_SUBVIEWPORTS
                   && r.subviewports[cfg.target_subviewport].used { cfg.target_subviewport } else { -1 };
    let aspect = if sv_id >= 0 { (r.subviewports[sv_id].w as f32) / max(1, r.subviewports[sv_id].h) }
                 else { sz.x as f32 / sz.y };
    let up = cfg.camera_up;
    let fov = clamp(cfg.fov_deg, 18.0, 110.0) * 0.0174532925;
    let raw_near = if cfg.near_plane != DEFAULT_NEAR { cfg.near_plane } else { cfg.near_z };
    let near_z: f32 = clamp(raw_near, 0.001, 2.0);
    let far_z:  f32 = clamp(cfg.far_z, 50.0, 16000.0);
    let camera = camera_projection(eye, target, up, fov, aspect, near_z, far_z);
    let view = camera.view;
    let proj_raw = camera.proj;
    let view_proj_unjit = gfx::mul(proj_raw, view);
    var proj = proj_raw;
    let use_taa = sv_id < 0 && cfg.taa_enabled && cfg.debug_mode == DEBUG_PBR && cfg.quality_tier >= 2;
    var curr_jit = float2 { 0.0, 0.0 };
    if use_taa {
        let j_mod: i64 = if r_scale < 0.99 { 16 } else { 8 };
        let j_idx = (r.taa_frame % j_mod) + 1;
        curr_jit.x = (halton(j_idx, 2) - 0.5) * (1.25 / int_w);
        curr_jit.y = (halton(j_idx, 3) - 0.5) * (1.25 / int_h);
        proj.c2.x += curr_jit.x;
        proj.c2.y += curr_jit.y;
    }
    let view_proj = gfx::mul(proj, view);
    let prev_vp = if r.has_history { r.prev_vp } else { view_proj_unjit };

    // Populate 64-Light Dynamic SSBO & select strongest Spotlight for Local Shadow Map!
    if r.lights_cpu.len != MAX_LIGHTS { r.lights_cpu.resize(MAX_LIGHTS, GpuLight { .. }); }
    var lcount: i64 = 0;
    for i in 4 {
        let fl = pool.lights[i];
        let power = min(particles::light_intensity(fl), 140.0);
        if power > 0.01 && lcount < MAX_LIGHTS {
            r.lights_cpu[lcount] = GpuLight {
                pos_rad:    float4 { fl.pos.x, fl.pos.y, fl.pos.z, min(fl.radius, 28.0) },
                color_kind: float4 { fl.color.x * power, fl.color.y * power, fl.color.z * power, 1.0 },
                dir_cone:   float4 { 0.0, -1.0, 0.0, 0.0 },
            };
            lcount += 1;
        }
    }
    var best_spot_idx: i32 = -1;
    var best_spot_pwr: f32 = 0.0;
    let rem_slots = MAX_LIGHTS - lcount;
    if extra_lights.len <= rem_slots {
        for el in extra_lights {
            if lcount < MAX_LIGHTS && el.color_kind.w > 0.5 {
                if el.color_kind.w > 1.5 {
                    let pwr = el.color_kind.x + el.color_kind.y + el.color_kind.z;
                    if pwr > best_spot_pwr { best_spot_pwr = pwr; best_spot_idx = lcount as i32; }
                }
                r.lights_cpu[lcount] = el;
                lcount += 1;
            }
        }
    } else if rem_slots > 0 {
        // Zero-allocation O(N log K) binary min-heap top-K Light3D importance selection.
        r.light_heap_idx.clear();
        r.light_heap_sc.clear();
        for ei in extra_lights.len {
            let el = extra_lights[ei];
            if el.color_kind.w <= 0.5 { continue; }
            let d = float3 { el.pos_rad.x - eye.x, el.pos_rad.y - eye.y, el.pos_rad.z - eye.z };
            let d2 = max(1.0, dot(d, d));
            let pwr = el.color_kind.x + el.color_kind.y + el.color_kind.z;
            let spot_w: f32 = if el.color_kind.w > 1.5 { 2.0 } else { 1.0 };
            let sc = (pwr * max(1.0, el.pos_rad.w) * spot_w) / d2;
            if !is_finite(sc) || sc < 0.0 { continue; }
            if r.light_heap_idx.len < rem_slots {
                var cur = r.light_heap_idx.len;
                r.light_heap_idx.push(ei);
                r.light_heap_sc.push(sc);
                while cur > 0 {
                    let par = (cur - 1) / 2;
                    if r.light_heap_sc[cur] < r.light_heap_sc[par] {
                        let ti = r.light_heap_idx[cur]; r.light_heap_idx[cur] = r.light_heap_idx[par]; r.light_heap_idx[par] = ti;
                        let ts = r.light_heap_sc[cur];  r.light_heap_sc[cur] = r.light_heap_sc[par];   r.light_heap_sc[par] = ts;
                        cur = par;
                    } else { break; }
                }
            } else if sc > r.light_heap_sc[0] {
                r.light_heap_idx[0] = ei;
                r.light_heap_sc[0] = sc;
                var cur: i64 = 0;
                while true {
                    let lc = cur * 2 + 1;
                    if lc >= rem_slots { break; }
                    let rc = lc + 1;
                    let sm = if rc < rem_slots && r.light_heap_sc[rc] < r.light_heap_sc[lc] { rc } else { lc };
                    if r.light_heap_sc[sm] < r.light_heap_sc[cur] {
                        let ti = r.light_heap_idx[cur]; r.light_heap_idx[cur] = r.light_heap_idx[sm]; r.light_heap_idx[sm] = ti;
                        let ts = r.light_heap_sc[cur];  r.light_heap_sc[cur] = r.light_heap_sc[sm];   r.light_heap_sc[sm] = ts;
                        cur = sm;
                    } else { break; }
                }
            }
        }
        for hi in r.light_heap_idx.len {
            let el = extra_lights[r.light_heap_idx[hi]];
            if el.color_kind.w > 1.5 {
                let pwr = el.color_kind.x + el.color_kind.y + el.color_kind.z;
                if pwr > best_spot_pwr { best_spot_pwr = pwr; best_spot_idx = lcount as i32; }
            }
            r.lights_cpu[lcount] = el;
            lcount += 1;
        }
    }
    if cfg.spot_shadow_idx >= 0 && cfg.spot_shadow_idx < lcount {
        best_spot_idx = cfg.spot_shadow_idx;
    }
    for i in lcount..MAX_LIGHTS { r.lights_cpu[i] = GpuLight { .. }; }
    gfx::update_buffer(r.light_buf, bytes_of(r.lights_cpu));
    r.last_lights = lcount;

    // Single-Upload Packed Per-Frame Mesh Culling: pack CSM0, CSM1, CSM2, Spot, and Main into ONE GPU upload!
    let frust = culling::extract_frustum(view_proj_unjit.c0, view_proj_unjit.c1, view_proj_unjit.c2, view_proj_unjit.c3);
    var spot_vp = gfx::mat4_identity;
    if best_spot_idx >= 0 {
        let sl = r.lights_cpu[best_spot_idx];
        let sp = float3 { sl.pos_rad.x, sl.pos_rad.y, sl.pos_rad.z };
        let sd = safe_normalize(float3 { sl.dir_cone.x, sl.dir_cone.y, sl.dir_cone.z }, float3 { 0.0, -1.0, 0.0 });
        let s_up = if abs(sd.y) > 0.94 { float3 { 0.0, 0.0, 1.0 } } else { float3 { 0.0, 1.0, 0.0 } };
        let cone_ang = acos(clamp(sl.dir_cone.w, 0.15, 0.98)) * 2.15;
        let s_proj = gfx::perspective(clamp(cone_ang, 0.45, 2.2), 1.0, 0.35, max(8.0, sl.pos_rad.w));
        spot_vp = gfx::mul(s_proj, gfx::look_at(sp, sp + sd, s_up));
    }

    var sh_culled:  i64 = 0;
    var culled_n:   i64 = 0;
    var c0_s:       i64 = 0; var c0_e: i64 = 0;
    var c1_s:       i64 = 0; var c1_e: i64 = 0;
    var c2_s:       i64 = 0; var c2_e: i64 = 0;
    var sp_s:       i64 = 0; var sp_e: i64 = 0;
    var mn_s:       i64 = 0; var mn_e: i64 = 0;
    var vis_meshes: i64 = 0;

    r.cull_meshes.clear();
    r.cull_batches.clear();
    if mesh_batches.len > 0 && minst_count > 0 {
        let cf0 = culling::extract_frustum(vp0.c0, vp0.c1, vp0.c2, vp0.c3);
        let a0, b0, _ = cull_mesh_batches_append(r, cf0, eye, mesh_insts, minst_count, mesh_batches, true, 3.5, sh_culled);
        c0_s = a0; c0_e = b0;
        let cf1 = culling::extract_frustum(vp1.c0, vp1.c1, vp1.c2, vp1.c3);
        let a1, b1, _ = cull_mesh_batches_append(r, cf1, eye, mesh_insts, minst_count, mesh_batches, true, 3.5, sh_culled);
        c1_s = a1; c1_e = b1;
        if draw_c2 {
            let cf2 = culling::extract_frustum(vp2.c0, vp2.c1, vp2.c2, vp2.c3);
            let a2, b2, _ = cull_mesh_batches_append(r, cf2, eye, mesh_insts, minst_count, mesh_batches, true, 4.5, sh_culled);
            c2_s = a2; c2_e = b2;
        }
        if best_spot_idx >= 0 {
            let sf = culling::extract_frustum(spot_vp.c0, spot_vp.c1, spot_vp.c2, spot_vp.c3);
            let as0, bs0, _ = cull_mesh_batches_append(r, sf, eye, mesh_insts, minst_count, mesh_batches, true, 2.0, sh_culled);
            sp_s = as0; sp_e = bs0;
        }
        let am, bm, vm = cull_mesh_batches_append(r, frust, eye, mesh_insts, minst_count, mesh_batches, false, 0.35, culled_n);
        mn_s = am; mn_e = bm; vis_meshes = vm;
        if r.cull_meshes.len > 0 {
            gfx::update_buffer(r.mesh_inst_vb, bytes_of(r.cull_meshes));
            upload_ops += 1;
        }
    }

    let shadow_start = gfx::ticks_us();
    // Pass 1a/b/c: 3-Cascade Texel-Snapped CSM Shadows (2048^2 each) reading from single packed GPU upload!
    if mesh_batches.len > 0 && minst_count > 0 {
        draw_shadow_pass(r, r.csm_c0, vp0, env_t, box_count, cyl_count, sphere_count, cone_count, shard_count, pine_count, rock_count, r.cull_batches[c0_s..c0_e], cfg.draw_terrain, 6, 0, packed0);
        draw_shadow_pass(r, r.csm_c1, vp1, env_t, box_count, cyl_count, sphere_count, cone_count, shard_count, pine_count, rock_count, r.cull_batches[c1_s..c1_e], cfg.draw_terrain, 7, offset1, packed1);
        if draw_c2 {
            draw_shadow_pass(r, r.csm_c2, vp2, env_t, box_count, cyl_count, sphere_count, cone_count, shard_count, pine_count, rock_count, r.cull_batches[c2_s..c2_e], cfg.draw_terrain, 8);
            r.csm_c2_frame = r.taa_frame;
            r.csm_c2_sun = sun;
        }
    } else {
        draw_shadow_pass(r, r.csm_c0, vp0, env_t, box_count, cyl_count, sphere_count, cone_count, shard_count, pine_count, rock_count, mesh_batches, cfg.draw_terrain, 6, 0, packed0);
        draw_shadow_pass(r, r.csm_c1, vp1, env_t, box_count, cyl_count, sphere_count, cone_count, shard_count, pine_count, rock_count, mesh_batches, cfg.draw_terrain, 7, offset1, packed1);
        if draw_c2 {
            draw_shadow_pass(r, r.csm_c2, vp2, env_t, box_count, cyl_count, sphere_count, cone_count, shard_count, pine_count, rock_count, mesh_batches, cfg.draw_terrain, 8);
            r.csm_c2_frame = r.taa_frame;
            r.csm_c2_sun = sun;
        }
    }

    // Pass 1d: Primary Local Shadow-Casting Spotlight (1024^2 perspective shadow map!)
    if best_spot_idx >= 0 {
        if mesh_batches.len > 0 && minst_count > 0 {
            draw_shadow_pass(r, r.spot_shadow, spot_vp, env_t, box_count, cyl_count, sphere_count, cone_count, shard_count, pine_count, rock_count, r.cull_batches[sp_s..sp_e], cfg.draw_terrain);
        } else {
            draw_shadow_pass(r, r.spot_shadow, spot_vp, env_t, box_count, cyl_count, sphere_count, cone_count, shard_count, pine_count, rock_count, mesh_batches, cfg.draw_terrain);
        }
    }
    if draw_c2 {
        r.far_boxes.clear();
        r.far_groups.clear();
        if static_far {
            r.far_groups.append(r.box_groups[..]);
            r.far_boxes.append(bytes_of(boxes[..box_count]));
            r.far_has_terrain = cfg.draw_terrain;
        }
    }
    r.box_groups.clear();
    r.last_shadow_encode_us = gfx::ticks_us() - shadow_start;
    r.last_shadow_culled = sh_culled + r.last_shadow_box_culled;

    // Frustum culling for legacy Breach instances (keeps CSM complete above!)
    let vis_boxes = filter_frustum(frust, boxes, MAX_INSTANCES, r.cull_boxes, culled_n);
    if vis_boxes >= 256 && cfg.debug_mode == DEBUG_PBR && box_front_enabled(cfg.box_order, gfx::driver()) &&
       near_z >= 0.1 && fov <= 1.05 && aspect > 0 && aspect <= 2.0 && int_w >= 320 && int_h >= 180 {
        r.last_box_front_count = order_front_boxes(r.cull_boxes, eye);
    }
    let vis_cyls = filter_frustum(frust, cylinders, MAX_CYLINDERS, r.cull_cyls, culled_n);
    let vis_spheres = filter_frustum(frust, spheres, MAX_SPHERES, r.cull_spheres, culled_n, true);
    let vis_cones = filter_frustum(frust, cones, 1024, r.cull_cones, culled_n);
    let vis_shards = filter_frustum(frust, shards, 1024, r.cull_shards, culled_n);
    let vis_pines = filter_frustum(frust, pines, 512, r.cull_pines, culled_n);
    let vis_grass = filter_frustum(frust, grass, 1024, r.cull_grass, culled_n);
    let vis_rocks = filter_frustum(frust, rocks, 256, r.cull_rocks, culled_n);
    if vis_boxes > 0 { gfx::update_buffer(r.inst_vb, bytes_of(r.cull_boxes));          upload_ops += 1; }
    if vis_cyls > 0 { gfx::update_buffer(r.cyl_inst_vb, bytes_of(r.cull_cyls));        upload_ops += 1; }
    if vis_spheres > 0 { gfx::update_buffer(r.cyl_inst_vb, r.sphere_inst_offset, bytes_of(r.cull_spheres)); upload_ops += 1; }
    if vis_cones > 0 { gfx::update_buffer(r.cone_inst_vb, bytes_of(r.cull_cones));     upload_ops += 1; }
    if vis_shards > 0 { gfx::update_buffer(r.shard_inst_vb, bytes_of(r.cull_shards)); upload_ops += 1; }
    if vis_pines > 0 { gfx::update_buffer(r.pine_inst_vb, bytes_of(r.cull_pines));     upload_ops += 1; }
    if vis_grass > 0 { gfx::update_buffer(r.grass_inst_vb, bytes_of(r.cull_grass));    upload_ops += 1; }
    if vis_rocks > 0 { gfx::update_buffer(r.rock_inst_vb, bytes_of(r.cull_rocks));     upload_ops += 1; }

    r.last_upload_count = upload_ops;
    r.last_culled = culled_n;
    r.last_drawn = vis_boxes + vis_cyls + vis_spheres + vis_cones + vis_shards + vis_pines + vis_grass + vis_rocks + vis_meshes;

    let cam_r = safe_normalize(cross(fwd, eff_up), float3 { 1.0, 0.0, 0.0 });
    let cam_u = cross(cam_r, fwd);
    let tan_hf = tan(fov * 0.5);
    var draws: i64 = 0;

    let scene_ubo = SceneUBO {
        view_proj:      view_proj,
        prev_view_proj: prev_vp,
        env_time:       env_t,
        jitter_cur:     float4 { curr_jit.x, curr_jit.y, r.prev_jitter.x, r.prev_jitter.y },
    };
    let active_decals = min(r.decal_cursor, MAX_DECALS);
    // Pass 1.9: 3D Clustered Forward+ Light & Decal Assignment Compute Pass (16x9x24 = 3,456 clusters!)
    var cluster_active: f32 = 0.0;
    if !cfg.disable_cluster_cull && (lcount > 0 || active_decals > 0) && r.cluster_comp.id != 0 && r.cluster_buf.id != 0 {
        let cl_rw: gfx::Buffer[1] = [r.cluster_buf];
        if gfx::begin_compute(cl_rw[..]) {
            gfx::bind(r.cluster_comp);
            gfx::bind_storage_buffer(gfx::COMPUTE, 0, r.light_buf);
            gfx::bind_storage_buffer(gfx::COMPUTE, 1, r.decal_buf);
            gfx::uniforms(gfx::COMPUTE, 0, ClusterUBO {
                eye_pos:   float4 { eye.x, eye.y, eye.z, near_z },
                cam_fwd:   float4 { fwd.x, fwd.y, fwd.z, tan_hf },
                cam_right: float4 { cam_r.x, cam_r.y, cam_r.z, aspect },
                cam_up:    float4 { cam_u.x, cam_u.y, cam_u.z, far_z },
                params:    float4 { lcount, active_decals, 0.0, 0.0 },
            });
            gfx::dispatch(2, 2, 24);
            gfx::end_compute();
            cluster_active = 1.0;
        }
    }

    // Pass 1.95: GPU-Driven Compute Frustum + Previous-Frame Hi-Z Occlusion Culling -> `draw_indexed_indirect`!
    var gpu_batch_idx: i64[64] = [-1; 64];
    var gpu_nb:        i64     = 0;
    r.last_gpu_indirect_batches = 0;
    if cfg.gpu_driven_cull && mesh_batches.len > 0 && minst_count > 0 && r.gpu_cull_comp.id != 0 {
        var init_cmds: gfx::IndexedIndirectDrawCmd[64] = [gfx::IndexedIndirectDrawCmd { .. }; 64];
        var packed_count: i64 = 0;
        for bi in mesh_batches.len {
            let b = mesh_batches[bi];
            if b.transparent || b.count <= 0 || b.start < 0 || b.start >= minst_count { continue; }
            if b.mesh_id < 0 || b.mesh_id >= MAX_CUSTOM_MESHES || !r.custom_meshes[b.mesh_id].used { continue; }
            let count = min(b.count, minst_count - b.start);
            if gpu_nb >= shaders_hiz::MAX_INDIRECT_BATCHES || count > MAX_MESH_PACKED - packed_count {
                print("backend=", r.rhi_backend_kind, " operation=indirect_batch code=capacity quality=cpu_culling performance=extra_cpu resource_correctness=protected");
                gpu_nb = 0;
                break;
            }
            let cm = r.custom_meshes[b.mesh_id];
            gpu_batch_idx[gpu_nb] = bi;
            init_cmds[gpu_nb] = gfx::IndexedIndirectDrawCmd {
                num_indices:    cm.index_count as u32,
                num_instances:  0,
                first_index:    0,
                vertex_offset:  0,
                first_instance: packed_count as u32,
            };
            packed_count += count;
            gpu_nb += 1;
        }
        if gpu_nb > 0 {
            let uploaded = gfx::update_buffer(r.gpu_cull_src_buf, bytes_of(mesh_insts[..minst_count])) &&
                             gfx::update_buffer(r.gpu_indirect_cmd_buf, bytes_of(init_cmds[..gpu_nb]));
            let cull_rw: gfx::Buffer[2] = [r.gpu_cull_dst_vb, r.gpu_indirect_cmd_buf];
            if uploaded { upload_ops += 2; }
            // End the first pass before reading any other workgroup's counts.
            for phase in 2 {
                if !uploaded || !gfx::begin_compute(cull_rw[..]) {
                    print("backend=", r.rhi_backend_kind, " operation=indirect_cull code=", gfx::error(),
                          " phase=", phase, " quality=cpu_culling performance=extra_cpu resource_correctness=protected");
                    gpu_nb = 0;
                    break;
                }
                gfx::bind(r.gpu_cull_comp);
                gfx::bind_texture(gfx::COMPUTE, 0, r.hiz_tex, r.nearest_clamp);
                gfx::bind_storage_buffer(gfx::COMPUTE, 0, r.gpu_cull_src_buf);
                var fpl: float4[6] = [float4 { 0.0, 1.0, 0.0, 0.0 }; 6];
                for pi in 6 {
                    let pl = frust.planes[pi];
                    fpl[pi] = float4 { pl.n.x, pl.n.y, pl.n.z, pl.d };
                }
                let use_hiz: f32 = if r.hiz_valid && sv_id < 0 { 1.0 } else { 0.0 };
                var tile_base = 5 * shaders_hiz::MAX_INDIRECT_BATCHES + MAX_MESH_PACKED;
                for slot in gpu_nb {
                    let b = mesh_batches[gpu_batch_idx[slot]];
                    let cm = r.custom_meshes[b.mesh_id];
                    let cnt = min(b.count, minst_count - b.start);
                    let lcenter = (cm.aabb_min + cm.aabb_max) * 0.5;
                    let lhalf = (cm.aabb_max - cm.aabb_min) * 0.5;
                    let mrad = max(0.05, length(lhalf));
                    let dst = init_cmds[slot].first_instance as i64;
                    let groups = shaders_hiz::cull_groups(cnt);
                    gfx::uniforms(gfx::COMPUTE, 0, GpuCullUBO {
                        hiz_vp:     r.hiz_vp,
                        planes:     fpl,
                        batch_info: float4 { b.start, cnt, slot, dst },
                        cull_info:  float4 { mrad, use_hiz, shaders_hiz::HIZ_W, shaders_hiz::HIZ_H },
                        aabb_min:   float4 { lcenter.x, lcenter.y, lcenter.z, shaders_hiz::HIZ_MIPS - 1 },
                        aabb_max:   float4 { lhalf.x, lhalf.y, lhalf.z, near_z },
                        scratch:    float4 { 5 * shaders_hiz::MAX_INDIRECT_BATCHES + dst, tile_base, phase, 0 },
                    });
                    gfx::dispatch(groups, 1, 1);
                    tile_base += groups;
                }
                gfx::end_compute();
            }
            r.last_gpu_indirect_batches = gpu_nb;
        }
    }

    let light_ubo = LightUBO {
        light_vp0:    vp0, light_vp1: vp1, light_vp2: vp2, spot_vp: spot_vp,
        sun_dir:      float4 { sun.x, sun.y, sun.z, cfg.debug_mode },
        eye_pos:      float4 { eye.x, eye.y, eye.z, time_sec },
        weather_info: float4 { cfg.weather, cfg.wetness, cfg.lightning, lcount },
        decal_info:   float4 { active_decals, cfg.sun_intensity, cfg.quality_tier, best_spot_idx },
        jitter_info:  float4 { curr_jit.x, curr_jit.y, r.prev_jitter.x, r.prev_jitter.y },
        cam_fwd_z:    float4 { fwd.x, fwd.y, fwd.z, near_z },
        cluster_cfg:  float4 { far_z, cluster_active, 0.0, 0.0 },
    };

    let frame_t0 = gfx::ticks_us();
    var nanite_us:   i64 = 0;
    var vsm_us:      i64 = 0;
    var svt_us:      i64 = 0;
    var lumen_us:    i64 = 0;
    var deferred_us: i64 = 0;

    // Pass 1.98: Multi-Instance Nanite Pass 1 (Prev-Frame Hi-Z + Cluster DAG HW/SW Split + SW VisBuffer Raster!)
    if cfg.use_nanite && r.ue5_nanite.ready && sv_id < 0 {
        let tn0 = gfx::ticks_us();
        let hiz_ok = r.hiz_valid && r.hiz_tex.id != 0;
        ue5_gpu::nanite_scene_cull_pass(r.ue5_nanite, 0, view_proj_unjit, r.hiz_vp,
                                        if hiz_ok { r.hiz_tex } else { r.csm_c0 },
                                        shaders_hiz::HIZ_W, shaders_hiz::HIZ_H,
                                        eye, fov, int_h, cfg.nanite_px_error, hiz_ok, cfg.nanite_sw_px_thresh);
        ue5_gpu::nanite_scene_sw_rasterize(r.ue5_nanite, view_proj, int_w, int_h, true);
        nanite_us += gfx::ticks_us() - tn0;
    }

    // Pass 2: 4-Target MRT Hybrid G-Buffer + Direct Principled BSDF Pass!
    var gpass = gfx::PassDesc { depth: r.hdr_depth, clear_color: true, clear_depth: true };
    gpass.color[0] = r.hdr_direct;
    gpass.color[1] = r.gbuf_norm_rough;
    gpass.color[2] = r.gbuf_alb_metal;
    gpass.color[3] = r.gbuf_vel_extra;
    gfx::begin_pass(gpass);

    // 2a: Physical Rayleigh/Mie/Ozone Sky Dome + Raymarched Volumetric Clouds
    gfx::bind(r.sky_pipe);
    gfx::uniforms(gfx::FRAGMENT, 0, SkyUBO {
        cam_fwd:   float4 { fwd.x, fwd.y, fwd.z, tan_hf },
        cam_right: float4 { cam_r.x, cam_r.y, cam_r.z, aspect },
        cam_up:    float4 { cam_u.x, cam_u.y, cam_u.z, time_sec },
        sun_dir:   float4 { sun.x, sun.y, sun.z, cfg.debug_mode },
        eye_pos:   float4 { eye.x, eye.y, eye.z, cfg.weather },
        atm_extra: float4 { cfg.cloud_coverage, if cfg.draw_mountains { 1.0 } else { 0.0 }, cfg.sun_intensity, clamp(cfg.aurora_strength, 0.0, 2.0) },
    });
    gfx::draw(3);
    draws += 1;

    // Bind shared PBR fragment resources once for all geometry pipelines!
    let is_wire = cfg.debug_mode == DEBUG_WIREFRAME;
    gfx::bind(if is_wire { r.wire_pipe } else { r.pbr_pipe });
    gfx::bind_texture(gfx::FRAGMENT, 0, r.csm_c0, r.nearest_clamp);
    gfx::bind_texture(gfx::FRAGMENT, 1, r.csm_c1, r.nearest_clamp);
    gfx::bind_texture(gfx::FRAGMENT, 2, r.csm_c2, r.nearest_clamp);
    gfx::bind_texture(gfx::FRAGMENT, 3, r.spot_shadow, r.nearest_clamp);
    gfx::bind_texture(gfx::FRAGMENT, 4, r.tex_array, r.linear_repeat);
    gfx::bind_texture(gfx::FRAGMENT, 5, r.decal_array, r.decal_sampler);
    let svt_ind = if cfg.use_svt && r.ue5_svt.ready { r.ue5_svt.indirection_tex } else { r.gtao_tex };
    let svt_atl = if cfg.use_svt && r.ue5_svt.ready { r.ue5_svt.phys_atlas_tex } else { r.gtao_tex };
    gfx::bind_texture(gfx::FRAGMENT, 6, svt_ind, r.nearest_clamp);
    gfx::bind_texture(gfx::FRAGMENT, 7, svt_atl, r.linear_clamp);
    gfx::bind_storage_buffer(gfx::FRAGMENT, 0, r.mat_buf);
    gfx::bind_storage_buffer(gfx::FRAGMENT, 1, r.light_buf);
    gfx::bind_storage_buffer(gfx::FRAGMENT, 2, r.decal_buf);
    gfx::bind_storage_buffer(gfx::FRAGMENT, 3, r.cluster_buf);
    gfx::uniforms(gfx::VERTEX, 0, scene_ubo);
    gfx::uniforms(gfx::FRAGMENT, 0, light_ubo);

    if vis_boxes > 0 {
        gfx::bind_vertex_buffer(0, r.cube_vb, 0); gfx::bind_vertex_buffer(1, r.inst_vb, 0);
        gfx::bind_index_buffer(r.cube_ib, 2); gfx::draw_indexed_instanced(r.cube_indices, vis_boxes);
        draws += 1;
    }
    draw_asset(r);
    let model_draws = draw_models(r, frust, false, cfg.hidden_model);
    draws += r.asset_draws.len + model_draws + draw_round(r, vis_cyls, vis_spheres);
    r.last_drawn += r.asset_draws.len + model_draws;
    r.last_culled += r.model_draws.len - model_draws;
    if vis_cones > 0 {
        gfx::bind_vertex_buffer(0, r.cone_vb, 0); gfx::bind_vertex_buffer(1, r.cone_inst_vb, 0);
        gfx::bind_index_buffer(r.cone_ib, 2); gfx::draw_indexed_instanced(r.cone_indices, vis_cones);
        draws += 1;
    }
    if vis_shards > 0 {
        gfx::bind_vertex_buffer(0, r.shard_vb, 0); gfx::bind_vertex_buffer(1, r.shard_inst_vb, 0);
        gfx::bind_index_buffer(r.shard_ib, 2); gfx::draw_indexed_instanced(r.shard_indices, vis_shards);
        draws += 1;
    }
    if vis_pines > 0 {
        gfx::bind_vertex_buffer(0, r.pine_vb, 0); gfx::bind_vertex_buffer(1, r.pine_inst_vb, 0);
        gfx::bind_index_buffer(r.pine_ib, 2); gfx::draw_indexed_instanced(r.pine_indices, vis_pines);
        draws += 1;
    }
    if vis_grass > 0 {
        gfx::bind_vertex_buffer(0, r.grass_vb, 0); gfx::bind_vertex_buffer(1, r.grass_inst_vb, 0);
        gfx::bind_index_buffer(r.grass_ib, 2); gfx::draw_indexed_instanced(r.grass_indices, vis_grass);
        draws += 1;
    }
    if vis_rocks > 0 {
        gfx::bind_vertex_buffer(0, r.rock_vb, 0); gfx::bind_vertex_buffer(1, r.rock_inst_vb, 0);
        gfx::bind_index_buffer(r.rock_ib, 2); gfx::draw_indexed_instanced(r.rock_indices, vis_rocks);
        draws += 1;
    }

    // 2b: Arbitrary Custom glTF / OBJ / Parametric MeshVertex Batches (GPU-Driven Indirect OR CPU-Culled Opaque + Cutout)
    let main_batches = r.cull_batches[mn_s..mn_e];
    if gpu_nb > 0 {
        gfx::bind(if is_wire { r.mesh_wire_pipe } else { r.mesh_pbr_pipe });
        gfx::bind_vertex_buffer(1, r.gpu_cull_dst_vb, 0);
        var has_cutout_ind = false;
        for slot in gpu_nb {
            let b = mesh_batches[gpu_batch_idx[slot]];
            if b.cutout { has_cutout_ind = true; continue; }
            let cm = r.custom_meshes[b.mesh_id];
            gfx::bind_vertex_buffer(0, cm.vb, 0);
            gfx::bind_index_buffer(cm.ib, 4);
            gfx::draw_indexed_indirect(r.gpu_indirect_cmd_buf, slot * 20, 1);
            draws += 1;
        }
        if has_cutout_ind {
            gfx::bind(if is_wire { r.mesh_wire_pipe } else { r.mesh_cutout_pipe });
            gfx::bind_vertex_buffer(1, r.gpu_cull_dst_vb, 0);
            for slot in gpu_nb {
                let b = mesh_batches[gpu_batch_idx[slot]];
                if !b.cutout { continue; }
                let cm = r.custom_meshes[b.mesh_id];
                gfx::bind_vertex_buffer(0, cm.vb, 0);
                gfx::bind_index_buffer(cm.ib, 4);
                gfx::draw_indexed_indirect(r.gpu_indirect_cmd_buf, slot * 20, 1);
                draws += 1;
            }
        }
    } else if main_batches.len > 0 {
        gfx::bind(if is_wire { r.mesh_wire_pipe } else { r.mesh_pbr_pipe });
        gfx::bind_vertex_buffer(1, r.mesh_inst_vb, 0);
        var has_cutout = false;
        for b in main_batches {
            if b.transparent || b.count <= 0 { continue; }
            if b.cutout { has_cutout = true; continue; }
            if b.mesh_id < 0 || b.mesh_id >= MAX_CUSTOM_MESHES || !r.custom_meshes[b.mesh_id].used { continue; }
            let cm = r.custom_meshes[b.mesh_id];
            gfx::bind_vertex_buffer(0, cm.vb, 0);
            gfx::bind_index_buffer(cm.ib, 4);
            gfx::draw_indexed(cm.index_count, b.count, 0, 0, b.start);
            draws += 1;
        }
        if has_cutout {
            gfx::bind(if is_wire { r.mesh_wire_pipe } else { r.mesh_cutout_pipe });
            gfx::bind_vertex_buffer(1, r.mesh_inst_vb, 0);
            for b in main_batches {
                if b.transparent || !b.cutout || b.count <= 0 { continue; }
                if b.mesh_id < 0 || b.mesh_id >= MAX_CUSTOM_MESHES || !r.custom_meshes[b.mesh_id].used { continue; }
                let cm = r.custom_meshes[b.mesh_id];
                gfx::bind_vertex_buffer(0, cm.vb, 0);
                gfx::bind_index_buffer(cm.ib, 4);
                gfx::draw_indexed(cm.index_count, b.count, 0, 0, b.start);
                draws += 1;
            }
        }
    }

    // 2c: GPU-Skinned Instanced Meshes (supports 1..128 rigs via bone_buf palette)
    if r.skin_draw_ready && r.skin_indices > 0 {
        gfx::bind(r.skin_pipe);
        gfx::bind_storage_buffer(gfx::VERTEX, 0, r.bone_buf);
        gfx::bind_vertex_buffer(0, r.skin_vb, 0);
        gfx::bind_index_buffer(r.skin_ib, 2);
        gfx::draw_indexed_instanced(r.skin_indices, max(1, r.skin_inst_count));
        draws += 1;
    }

    // 2d: Battlefield Deformable Terrain + Outer Valley (when enabled)
    if cfg.draw_terrain {
        gfx::bind(if is_wire { r.terrain_wire } else { r.terrain_pipe });
        gfx::bind_vertex_buffer(0, r.terrain_vb, 0);
        gfx::bind_index_buffer(r.terrain_ib, 2);
        gfx::draw_indexed(r.terrain_indices);
        draws += 1;
        if r.outer_indices > 0 {
            gfx::bind_vertex_buffer(0, r.outer_vb, 0);
            gfx::bind_index_buffer(r.outer_ib, 2);
            gfx::draw_indexed(r.outer_indices);
            draws += 1;
        }
    }
    // 2e: Multi-Instance Nanite Pass 1 Hybrid HW Indirect + SW Micro-Triangle VisBuffer Resolve into 4-MRT G-Buffer!
    if cfg.use_nanite && r.ue5_nanite.ready && sv_id < 0 {
        let tn1 = gfx::ticks_us();
        let ndbg: f32 = if cfg.debug_mode == DEBUG_NANITE_SPLIT { 2.0 }
                        else if cfg.debug_mode == DEBUG_NANITE_CLUSTERS { 1.0 }
                        else { 0.0 };
        ue5_gpu::nanite_scene_draw_into_active_gbuf(r.ue5_nanite, r.mat_buf, view_proj, prev_vp, sun, eye, ndbg, r.light_buf, lcount, time_sec);
        ue5_gpu::nanite_scene_resolve_vis_into_active_gbuf(r.ue5_nanite, r.mat_buf, view_proj, prev_vp, sun, eye, ndbg, r.light_buf, lcount, time_sec);
        draws += 2;
        nanite_us += gfx::ticks_us() - tn1;
    }
    gfx::end_pass();
    r.last_draw_calls = draws;

    // Pass 2.5: Build Real 6-Mip GPU R32F Hi-Z Depth Pyramid for next-frame & Pass 2 Nanite occlusion culling!
    if sv_id < 0 && r.hiz_tex.id != 0 && r.hiz_copy_comp.id != 0 && r.hiz_down_comp.id != 0 {
        build_gpu_hiz(r, view_proj_unjit);
    }

    // Pass 2.6: Nanite Pass 2 Disocclusion Recovery (re-test Pass 1 occluded queue against CURRENT Hi-Z -> zero pop-in!)
    if cfg.use_nanite && r.ue5_nanite.ready && sv_id < 0 && r.hiz_valid && r.hiz_tex.id != 0 {
        let tn2 = gfx::ticks_us();
        ue5_gpu::nanite_scene_cull_pass(r.ue5_nanite, 1, view_proj_unjit, r.hiz_vp, r.hiz_tex,
                                        shaders_hiz::HIZ_W, shaders_hiz::HIZ_H,
                                        eye, fov, int_h, cfg.nanite_px_error, true, cfg.nanite_sw_px_thresh);
        ue5_gpu::nanite_scene_sw_rasterize(r.ue5_nanite, view_proj, int_w, int_h, false);
        var gp2 = gfx::PassDesc { depth: r.hdr_depth, clear_color: false, clear_depth: false };
        gp2.color[0] = r.hdr_direct;
        gp2.color[1] = r.gbuf_norm_rough;
        gp2.color[2] = r.gbuf_alb_metal;
        gp2.color[3] = r.gbuf_vel_extra;
        if gfx::begin_pass(gp2) {
            let ndbg: f32 = if cfg.debug_mode == DEBUG_NANITE_SPLIT { 2.0 }
                            else if cfg.debug_mode == DEBUG_NANITE_CLUSTERS { 1.0 }
                            else { 0.0 };
            ue5_gpu::nanite_scene_draw_into_active_gbuf(r.ue5_nanite, r.mat_buf, view_proj, prev_vp, sun, eye, ndbg, r.light_buf, lcount, time_sec);
            ue5_gpu::nanite_scene_resolve_vis_into_active_gbuf(r.ue5_nanite, r.mat_buf, view_proj, prev_vp, sun, eye, ndbg, r.light_buf, lcount, time_sec);
            gfx::end_pass();
        }
        nanite_us += gfx::ticks_us() - tn2;
    }

    // Pass 2.8: End-to-End Virtual Shadow Maps (GPU Page-Mark -> Cropped Multi-Batch Tile Render -> 16-Tap Shadow Mask!)
    if cfg.use_vsm && sv_id < 0 {
        let tv0 = gfx::ticks_us();
        if !r.ue5_vsm.ready { let _ = ue5_gpu::vsm_gpu_init(r.ue5_vsm); }
        if r.ue5_vsm.ready {
            var vsm_vps: gfx::mat4[>..] = [];
            vsm_vps.push(vp0);
            for li in min(lcount, 16) {
                let ll = r.lights_cpu[li];
                let lp = float3 { ll.pos_rad.x, ll.pos_rad.y, ll.pos_rad.z };
                let ld = safe_normalize(float3 { ll.dir_cone.x, ll.dir_cone.y, ll.dir_cone.z }, float3 { 0.0, -1.0, 0.0 });
                let lup = if abs(ld.y) > 0.94 { float3 { 0.0, 0.0, 1.0 } } else { float3 { 0.0, 1.0, 0.0 } };
                let lpr = gfx::perspective(1.4, 1.0, 0.25, max(8.0, ll.pos_rad.w));
                vsm_vps.push(gfx::mul(lpr, gfx::look_at(lp, lp + ld, lup)));
            }
            var vsm_batches: ue5_gpu::VsmBatchRef[>..] = [];
            for b in main_batches {
                if !b.transparent && b.cast_shadow && b.count > 0 && b.mesh_id >= 0 && b.mesh_id < MAX_CUSTOM_MESHES && r.custom_meshes[b.mesh_id].used {
                    vsm_batches.push(ue5_gpu::VsmBatchRef {
                        vb:          r.custom_meshes[b.mesh_id].vb,
                        ib:          r.custom_meshes[b.mesh_id].ib,
                        index_count: r.custom_meshes[b.mesh_id].index_count,
                        inst_start:  b.start,
                        inst_count:  b.count,
                    });
                }
            }
            let _, _ = ue5_gpu::vsm_gpu_mark_and_shade_with_nanite(
                r.ue5_vsm, r.hdr_depth, int_w, int_h, eye, fwd, cam_r, cam_u, tan_hf, aspect, near_z, far_z,
                vsm_vps[..], vsm_batches[..], r.mesh_inst_vb, time_sec,
                r.ue5_nanite, cfg.use_nanite && r.ue5_nanite.ready);
        }
        vsm_us += gfx::ticks_us() - tv0;
    }

    // Pass 2.9: Closed-Loop Streaming Virtual Texturing (GPU Feedback -> Budgeted copy_texture -> Indirection Atlas!)
    if cfg.use_svt && sv_id < 0 {
        let ts0 = gfx::ticks_us();
        if !r.ue5_svt.ready { let _ = ue5_gpu::svt_gpu_init(r.ue5_svt); }
        if r.ue5_svt.ready {
            let _, _ = ue5_gpu::svt_gpu_step(r.ue5_svt, r.hdr_depth, int_w, int_h,
                                             eye, fwd, cam_r, cam_u, tan_hf, aspect, near_z, far_z);
            r.svt_feedback_count = r.ue5_svt.last_fb_cnt;
            r.svt_uploaded_tiles = r.ue5_svt.last_uploaded;
            r.svt_upload_budget = r.ue5_svt.cache.uploads_budget;
            r.svt_cache_hits = r.ue5_svt.cache.hits;
            r.svt_cache_misses = r.ue5_svt.cache.misses;
            r.svt_cache_evictions = r.ue5_svt.cache.evictions;
        }
        svt_us += gfx::ticks_us() - ts0;
    }

    // Pass 3a: Half-Res Horizon-Based GTAO + Joint Bilateral Denoise
    let hw = max(1, int_w / 2) as f32;
    let hh = max(1, int_h / 2) as f32;
    gfx::begin_pass(r.gtao_tex, gfx::Texture { 0 }, float4 { 1.0, 1.0, 1.0, 1.0 });
    if cfg.quality_tier >= 1 {
        gfx::bind(r.gtao_pipe);
        gfx::bind_texture(gfx::FRAGMENT, 0, r.hdr_depth, r.nearest_clamp);
        gfx::bind_texture(gfx::FRAGMENT, 1, r.gbuf_norm_rough, r.nearest_clamp);
        gfx::uniforms(gfx::FRAGMENT, 0, GtaoUBO {
            cam_fwd:   float4 { fwd.x, fwd.y, fwd.z, tan_hf },
            cam_right: float4 { cam_r.x, cam_r.y, cam_r.z, aspect },
            cam_up:    float4 { cam_u.x, cam_u.y, cam_u.z, time_sec },
            eye_pos:   float4 { eye.x, eye.y, eye.z, near_z },
            screen_px: float4 { 1.0 / hw, 1.0 / hh, far_z, cfg.quality_tier },
        });
        gfx::draw(3);
    }
    gfx::end_pass();

    if cfg.quality_tier >= 1 {
        gfx::begin_pass(r.gtao_tmp, gfx::Texture { 0 }, float4 { 1.0, 1.0, 1.0, 1.0 });
        gfx::bind(r.denoise_pipe);
        gfx::bind_texture(gfx::FRAGMENT, 0, r.gtao_tex, r.linear_clamp);
        gfx::bind_texture(gfx::FRAGMENT, 1, r.gtao_tex, r.linear_clamp);
        gfx::bind_texture(gfx::FRAGMENT, 2, r.gbuf_norm_rough, r.nearest_clamp);
        gfx::bind_texture(gfx::FRAGMENT, 3, r.hdr_depth, r.nearest_clamp);
        gfx::bind_texture(gfx::FRAGMENT, 4, r.gbuf_vel_extra, r.nearest_clamp);
        gfx::uniforms(gfx::FRAGMENT, 0, DenoiseUBO {
            step_dir: float4 { 1.35 / hw, 0.0, 0.0, near_z },
            params:   float4 { far_z, 12.0, 0.05, -1.0 },
        });
        gfx::draw(3);
        gfx::end_pass();

        gfx::begin_pass(r.gtao_tex, gfx::Texture { 0 }, float4 { 1.0, 1.0, 1.0, 1.0 });
        gfx::bind(r.denoise_pipe);
        gfx::bind_texture(gfx::FRAGMENT, 0, r.gtao_tmp, r.linear_clamp);
        gfx::bind_texture(gfx::FRAGMENT, 1, r.gtao_tmp, r.linear_clamp);
        gfx::bind_texture(gfx::FRAGMENT, 2, r.gbuf_norm_rough, r.nearest_clamp);
        gfx::bind_texture(gfx::FRAGMENT, 3, r.hdr_depth, r.nearest_clamp);
        gfx::bind_texture(gfx::FRAGMENT, 4, r.gbuf_vel_extra, r.nearest_clamp);
        gfx::uniforms(gfx::FRAGMENT, 0, DenoiseUBO {
            step_dir: float4 { 0.0, 1.35 / hh, 0.0, near_z },
            params:   float4 { far_z, 12.0, 0.05, -1.0 },
        });
        gfx::draw(3);
        gfx::end_pass();
    }

    // Pass 3b: Build 5-Mip HDR Scene Pyramid for Roughness×Distance Cone-Traced SSR & Smooth Colored SSGI!
    let prev_hdr_src = if r.has_history {
        if r.hist_flip { r.hdr_hist_a } else { r.hdr_hist_b }
    } else {
        r.hdr_direct
    };
    gfx::begin_pass(r.ssr_hdr_pyr, gfx::Texture { 0 }, float4 { 0.0, 0.0, 0.0, 1.0 });
    gfx::bind(r.bloom_down_pipe);
    gfx::bind_texture(gfx::FRAGMENT, 0, prev_hdr_src, r.linear_clamp);
    gfx::uniforms(gfx::FRAGMENT, 0, BloomUBO { info: float4 { 1.0 / sz.x, 1.0 / sz.y, 0.0, 0.0 } });
    gfx::draw(3);
    gfx::end_pass();
    gfx::generate_mips(r.ssr_hdr_pyr);

    let use_lumen_now = cfg.use_lumen && sv_id < 0;
    if use_lumen_now {
        let tl0 = gfx::ticks_us();
        ue5_gpu::lumen_multi_ensure_size(r.ue5_lumen, max(64, int_w / 2), max(64, int_h / 2));
        let lumen_prev_hdr = if r.has_history && cfg.debug_mode == DEBUG_PBR { prev_hdr_src } else { r.hdr_direct };
        ue5_gpu::lumen_multi_update_and_trace_prims(
            r.ue5_lumen, r.ue5_sdf_prims[..], r.ue5_sdf_origin, r.ue5_sdf_vs, sun, r.hdr_depth, r.gbuf_norm_rough,
            eye, fwd, cam_r, cam_u, tan_hf, aspect, near_z, far_z, time_sec, max(0.5, cfg.gi_strength * 1.4),
            view_proj_unjit, lumen_prev_hdr, r.light_buf, lcount, r.prefilter_cube, r.gbuf_vel_extra);
        lumen_us += gfx::ticks_us() - tl0;
    } else {
        var gissr_pd = gfx::PassDesc { clear_color: true, clear_depth: false };
        gissr_pd.color[0] = r.gi_raw;
        gissr_pd.color[1] = r.ssr_raw;
        gfx::begin_pass(gissr_pd);
        gfx::bind(r.gi_ssr_pipe);
        gfx::bind_texture(gfx::FRAGMENT, 0, r.hdr_depth, r.nearest_clamp);
        gfx::bind_texture(gfx::FRAGMENT, 1, r.gbuf_norm_rough, r.nearest_clamp);
        gfx::bind_texture(gfx::FRAGMENT, 2, r.gbuf_vel_extra, r.nearest_clamp);
        gfx::bind_texture(gfx::FRAGMENT, 3, r.ssr_hdr_pyr, r.linear_clamp);
        gfx::bind_texture(gfx::FRAGMENT, 4, prev_hdr_src, r.linear_clamp);
        gfx::uniforms(gfx::FRAGMENT, 0, GiSsrUBO {
            view_proj: view_proj_unjit,
            cam_fwd:   float4 { fwd.x, fwd.y, fwd.z, tan_hf },
            cam_right: float4 { cam_r.x, cam_r.y, cam_r.z, aspect },
            cam_up:    float4 { cam_u.x, cam_u.y, cam_u.z, time_sec },
            eye_pos:   float4 { eye.x, eye.y, eye.z, near_z },
            params:    float4 { 1.0 / sz.x, 1.0 / sz.y, far_z, cfg.quality_tier },
        });
        gfx::draw(3);
        gfx::end_pass();
    }

    // Pass 3c: Full-Res Joint Normal/Depth Bilateral + Temporal Denoise (denoises BOTH SSGI/SSR AND Software Lumen!)
    let gi_in = if use_lumen_now { r.ue5_lumen.gi_tex } else { r.gi_raw };
    let ssr_in = if use_lumen_now { r.ue5_lumen.refl_tex } else { r.ssr_raw };
    let gi_dst = if r.hist_flip { r.gi_hist_b } else { r.gi_hist_a };
    let gi_src = if r.hist_flip { r.gi_hist_a } else { r.gi_hist_b };
    let ssr_dst = if r.hist_flip { r.ssr_hist_b } else { r.ssr_hist_a };
    let ssr_src = if r.hist_flip { r.ssr_hist_a } else { r.ssr_hist_b };
    let t_alpha_gi:  f32 = if r.has_history { 0.80 } else { 0.0 };
    let t_alpha_ssr: f32 = if r.has_history { 0.82 } else { 0.0 };

    // GI tight edge-stopping cross-bilateral spatial + temporal denoise (silky colored bounce with ZERO silhouette white haloing!)
    gfx::begin_pass(r.gi_tmp, gfx::Texture { 0 }, float4 { 0.0, 0.0, 0.0, 0.0 });
    gfx::bind(r.denoise_pipe);
    gfx::bind_texture(gfx::FRAGMENT, 0, gi_in, r.linear_clamp);
    gfx::bind_texture(gfx::FRAGMENT, 1, gi_src, r.linear_clamp);
    gfx::bind_texture(gfx::FRAGMENT, 2, r.gbuf_norm_rough, r.nearest_clamp);
    gfx::bind_texture(gfx::FRAGMENT, 3, r.hdr_depth, r.nearest_clamp);
    gfx::bind_texture(gfx::FRAGMENT, 4, r.gbuf_vel_extra, r.nearest_clamp);
    gfx::uniforms(gfx::FRAGMENT, 0, DenoiseUBO {
        step_dir: float4 { 1.65 / sz.x, 0.0, 0.0, near_z },
        params:   float4 { far_z, 28.0, 0.020, 0.0 },
    });
    gfx::draw(3);
    gfx::end_pass();

    gfx::begin_pass(gi_dst, gfx::Texture { 0 }, float4 { 0.0, 0.0, 0.0, 0.0 });
    gfx::bind(r.denoise_pipe);
    gfx::bind_texture(gfx::FRAGMENT, 0, r.gi_tmp, r.linear_clamp);
    gfx::bind_texture(gfx::FRAGMENT, 1, gi_src, r.linear_clamp);
    gfx::bind_texture(gfx::FRAGMENT, 2, r.gbuf_norm_rough, r.nearest_clamp);
    gfx::bind_texture(gfx::FRAGMENT, 3, r.hdr_depth, r.nearest_clamp);
    gfx::bind_texture(gfx::FRAGMENT, 4, r.gbuf_vel_extra, r.nearest_clamp);
    gfx::uniforms(gfx::FRAGMENT, 0, DenoiseUBO {
        step_dir: float4 { 0.0, 1.65 / sz.y, t_alpha_gi, near_z },
        params:   float4 { far_z, 28.0, 0.020, 0.0 },
    });
    gfx::draw(3);
    gfx::end_pass();

    // SSR full-res sharpness-preserving bilateral + temporal (params.w=1.0 locks mirror puddles to pixel-crisp reflections!)
    gfx::begin_pass(r.ssr_tmp, gfx::Texture { 0 }, float4 { 0.0, 0.0, 0.0, 0.0 });
    gfx::bind(r.denoise_pipe);
    gfx::bind_texture(gfx::FRAGMENT, 0, ssr_in, r.linear_clamp);
    gfx::bind_texture(gfx::FRAGMENT, 1, ssr_src, r.linear_clamp);
    gfx::bind_texture(gfx::FRAGMENT, 2, r.gbuf_norm_rough, r.nearest_clamp);
    gfx::bind_texture(gfx::FRAGMENT, 3, r.hdr_depth, r.nearest_clamp);
    gfx::bind_texture(gfx::FRAGMENT, 4, r.gbuf_vel_extra, r.nearest_clamp);
    gfx::uniforms(gfx::FRAGMENT, 0, DenoiseUBO {
        step_dir: float4 { 0.75 / sz.x, 0.0, 0.0, near_z },
        params:   float4 { far_z, 32.0, 0.022, 1.0 },
    });
    gfx::draw(3);
    gfx::end_pass();

    gfx::begin_pass(ssr_dst, gfx::Texture { 0 }, float4 { 0.0, 0.0, 0.0, 0.0 });
    gfx::bind(r.denoise_pipe);
    gfx::bind_texture(gfx::FRAGMENT, 0, r.ssr_tmp, r.linear_clamp);
    gfx::bind_texture(gfx::FRAGMENT, 1, ssr_src, r.linear_clamp);
    gfx::bind_texture(gfx::FRAGMENT, 2, r.gbuf_norm_rough, r.nearest_clamp);
    gfx::bind_texture(gfx::FRAGMENT, 3, r.hdr_depth, r.nearest_clamp);
    gfx::bind_texture(gfx::FRAGMENT, 4, r.gbuf_vel_extra, r.nearest_clamp);
    gfx::uniforms(gfx::FRAGMENT, 0, DenoiseUBO {
        step_dir: float4 { 0.0, 0.75 / sz.y, t_alpha_ssr, near_z },
        params:   float4 { far_z, 32.0, 0.022, 1.0 },
    });
    gfx::draw(3);
    gfx::end_pass();

    // Pass 4: 3D Temporal Reprojected Froxel Volumetric Fog & True 3D CSM-Shadowed God-Rays!
    let froxel_near: f32 = 0.25;
    let froxel_far:  f32 = 160.0;
    let want_temp_froxel = (cfg.use_lumen || cfg.use_vsm) && sv_id < 0;
    if want_temp_froxel && r.froxel_prev.id == 0 {
        r.froxel_prev = gfx::texture(gfx::TextureDesc {
            kind:  gfx::TEXTURE_2D, format: gfx::RGBA16F,
            usage: gfx::SAMPLED | gfx::COMPUTE_WRITE,
            width: FROXEL_X * 8, height: FROXEL_Y * 6, depth: 1, mips: 1, samples: 1,
        });
    }
    let froxel_dst = if want_temp_froxel && r.froxel_flip { r.froxel_prev } else { r.froxel_scatter };
    let froxel_src = if want_temp_froxel && r.froxel_has_hist {
        if r.froxel_flip { r.froxel_scatter } else { r.froxel_prev }
    } else {
        r.gtao_tex
    };
    let froxel_alpha: f32              = if want_temp_froxel && r.froxel_has_hist && r.has_history { 0.78 } else { 0.0 };
    let no_bufs:      gfx::Buffer[>..] = [];
    let inj_tex:      gfx::Texture[1]  = [froxel_dst];
    if gfx::begin_compute(no_bufs, inj_tex[..]) {
        gfx::bind(r.froxel_inj_comp);
        gfx::bind_texture(gfx::COMPUTE, 0, r.csm_c0, r.nearest_clamp);
        gfx::bind_texture(gfx::COMPUTE, 1, r.csm_c1, r.nearest_clamp);
        gfx::bind_texture(gfx::COMPUTE, 2, r.csm_c2, r.nearest_clamp);
        gfx::bind_texture(gfx::COMPUTE, 3, r.spot_shadow, r.nearest_clamp);
        gfx::bind_texture(gfx::COMPUTE, 4, r.irrad_cube, r.linear_clamp);
        gfx::bind_texture(gfx::COMPUTE, 5, froxel_src, r.linear_clamp);
        gfx::bind_storage_buffer(gfx::COMPUTE, 0, r.light_buf);
        gfx::uniforms(gfx::COMPUTE, 0, FroxelUBO {
            light_vp0:  vp0, light_vp1: vp1, light_vp2: vp2, spot_vp: spot_vp, prev_vp: prev_vp,
            cam_fwd:    float4 { fwd.x, fwd.y, fwd.z, tan_hf },
            cam_right:  float4 { cam_r.x, cam_r.y, cam_r.z, aspect },
            cam_up:     float4 { cam_u.x, cam_u.y, cam_u.z, time_sec },
            eye_pos:    float4 { eye.x, eye.y, eye.z, froxel_near },
            sun_dir:    float4 { sun.x, sun.y, sun.z, froxel_far },
            fog_params: float4 { cfg.fog_density, cfg.fog_height, cfg.volumetric_str, cfg.weather },
            light_info: float4 { lcount, best_spot_idx, cfg.sun_intensity, FROXEL_Z },
            temp_cfg:   float4 { froxel_alpha, 0.0, 0.0, 0.0 },
        });
        gfx::dispatch((FROXEL_X + 7) / 8, (FROXEL_Y + 7) / 8, (FROXEL_Z + 3) / 4);
        gfx::end_compute();
    }
    let acc_tex: gfx::Texture[1] = [r.froxel_accum];
    if gfx::begin_compute(no_bufs, acc_tex[..]) {
        gfx::bind(r.froxel_acc_comp);
        gfx::bind_texture(gfx::COMPUTE, 0, froxel_dst, r.linear_clamp);
        gfx::uniforms(gfx::COMPUTE, 0, AccumUBO { z_params: float4 { froxel_near, froxel_far, FROXEL_Z, 0.0 } });
        gfx::dispatch((FROXEL_X + 7) / 8, (FROXEL_Y + 7) / 8, 1);
        gfx::end_compute();
    }
    if want_temp_froxel {
        r.froxel_flip = !r.froxel_flip;
        r.froxel_has_hist = true;
    }

    // Pass 5: Deferred Physical PMREM IBL + Clearcoat IBL + Denoised Lumen/SSGI + VSM Shadow Mask + 3D Froxel Fog!
    let td0 = gfx::ticks_us();
    let use_vsm_now = cfg.use_vsm && r.ue5_vsm.ready && r.ue5_vsm.shadow_tex.id != 0 && sv_id < 0;
    let def_qual: f32 = cfg.quality_tier + (if use_lumen_now { 10.0 } else { 0.0 }) + (if use_vsm_now { 20.0 } else { 0.0 });
    let vsm_bind_tex = if use_vsm_now { r.ue5_vsm.shadow_tex } else { r.gtao_tex };
    gfx::begin_pass(r.hdr_lit, gfx::Texture { 0 }, float4 { 0.0, 0.0, 0.0, 0.0 });
    gfx::bind(r.deferred_pipe);
    gfx::bind_texture(gfx::FRAGMENT, 0, r.hdr_direct, r.nearest_clamp);
    gfx::bind_texture(gfx::FRAGMENT, 1, r.gbuf_norm_rough, r.nearest_clamp);
    gfx::bind_texture(gfx::FRAGMENT, 2, r.gbuf_alb_metal, r.nearest_clamp);
    gfx::bind_texture(gfx::FRAGMENT, 3, r.gbuf_vel_extra, r.nearest_clamp);
    gfx::bind_texture(gfx::FRAGMENT, 4, r.hdr_depth, r.nearest_clamp);
    gfx::bind_texture(gfx::FRAGMENT, 5, r.gtao_tex, r.linear_clamp);
    gfx::bind_texture(gfx::FRAGMENT, 6, gi_dst, r.linear_clamp);
    gfx::bind_texture(gfx::FRAGMENT, 7, ssr_dst, r.linear_clamp);
    gfx::bind_texture(gfx::FRAGMENT, 8, r.brdf_lut, r.linear_clamp);
    gfx::bind_texture(gfx::FRAGMENT, 9, r.irrad_cube, r.linear_clamp);
    gfx::bind_texture(gfx::FRAGMENT, 10, r.prefilter_cube, r.linear_clamp);
    gfx::bind_texture(gfx::FRAGMENT, 11, r.froxel_accum, r.linear_clamp);
    gfx::bind_texture(gfx::FRAGMENT, 12, vsm_bind_tex, r.nearest_clamp);
    gfx::uniforms(gfx::FRAGMENT, 0, DefUBO {
        view_proj:        view_proj_unjit,
        cam_fwd:          float4 { fwd.x, fwd.y, fwd.z, tan_hf },
        cam_right:        float4 { cam_r.x, cam_r.y, cam_r.z, aspect },
        cam_up:           float4 { cam_u.x, cam_u.y, cam_u.z, def_qual },
        eye_pos:          float4 { eye.x, eye.y, eye.z, near_z },
        sun_dir:          float4 { sun.x, sun.y, sun.z, cfg.debug_mode },
        env_params:       float4 { cfg.weather, cfg.gi_strength, cfg.ssr_strength, froxel_far },
        fog_params:       float4 { cfg.fog_density, cfg.fog_height, far_z, cfg.sun_intensity },
        ambient_cfg:      float4 { cfg.ambient_tint.x, cfg.ambient_tint.y, cfg.ambient_tint.z, froxel_near },
        cloud_shadow_cfg: float4 { clamp(cfg.cloud_shadow_strength, 0.0, 1.0), cfg.cloud_shadow_offset.x + time_sec * 0.8, cfg.cloud_shadow_offset.y + time_sec * 0.35, cfg.cloud_coverage },
        het_vol_pos:      float4 { cfg.het_vol_pos.x, cfg.het_vol_pos.y, cfg.het_vol_pos.z, max(0.0, cfg.het_vol_radius) },
        het_vol_cfg:      float4 { max(0.0, cfg.het_vol_density), max(0.0, cfg.het_vol_fire_temp), time_sec, 0.45 },
        substrate_cfg:    float4 { clamp(cfg.substrate_irid_strength, 0.0, 1.0), clamp(cfg.substrate_film_nm, 100.0, 1200.0), max(0.0, cfg.local_fog_density), max(0.1, cfg.local_fog_height) },
    });
    gfx::draw(3);
    gfx::end_pass();
    deferred_us += gfx::ticks_us() - td0;
    let fstats = gfx::frame_stats();
    r.pass_timings = PassTimings {
        nanite_us:  nanite_us, vsm_us: vsm_us, svt_us: svt_us,
        lumen_us:   lumen_us, deferred_us: deferred_us,
        niagara_us: r.pass_timings.niagara_us, tsr_us: r.pass_timings.tsr_us,
        total_us:   gfx::ticks_us() - frame_t0,
        gpu_draws:  fstats.draw_calls, gpu_computes: fstats.compute_dispatches,
    };

    // Pass 5.5: Refractive Water/Glass + Volumetric Particles & 16k GPU Compute Sparks!
    if cfg.debug_mode == DEBUG_PBR {
        var has_trans = false;
        for b in main_batches { if b.transparent && b.count > 0 { has_trans = true; break; } }

        let pubo = PartUBO {
            view_proj: view_proj,
            cam_right: float4 { cam_r.x, cam_r.y, cam_r.z, 0.0 },
            cam_up:    float4 { cam_u.x, cam_u.y, cam_u.z, 0.0 },
            sun_dir:   float4 { sun.x, sun.y, sun.z, time_sec },
        };
        r.alpha_parts.clear();
        r.add_parts.clear();
        var alpha_d2: f32[>..] = [];
        for i in pool.items.len {
            let pt = pool.items[i];
            let age_n = clamp(pt.age / max(0.01, pt.life), 0.0, 1.0);
            let fade = clamp(1.0 - age_n, 0.0, 1.0);
            let seed = ((i * 73 + 19) % 257) as f32 / 257.0;
            let inst = PartInstance {
                pos_size: float4 { pt.pos.x, pt.pos.y, pt.pos.z, pt.size },
                color:    float4 { pt.color.x, pt.color.y, pt.color.z, pt.color.w * fade },
                extra:    float4 { pt.kind, seed, age_n, time_sec },
            };
            if pt.kind == particles::KIND_SPARK {
                if r.add_parts.len < MAX_PART_INST { r.add_parts.push(inst); }
            } else {
                if r.alpha_parts.len < MAX_PART_INST {
                    let dp = pt.pos - eye;
                    // Bias incandescent fire tongues slightly closer so flames burst visibly through sunlit charcoal smoke!
                    let dist = length(dp) - (if pt.kind == particles::KIND_FIRE { 1.65 } else { 0.0 });
                    r.alpha_parts.push(inst);
                    alpha_d2.push(dist);
                }
            }
        }
        // Back-to-front particle sorting so billowing dark charcoal smoke naturally wraps around inner fire cores!
        for si in 1..r.alpha_parts.len {
            let key_p = r.alpha_parts[si];
            let key_d = alpha_d2[si];
            var sj = si - 1;
            while sj >= 0 && alpha_d2[sj] < key_d {
                r.alpha_parts[sj + 1] = r.alpha_parts[sj];
                alpha_d2[sj + 1] = alpha_d2[sj];
                sj -= 1;
            }
            r.alpha_parts[sj + 1] = key_p;
            alpha_d2[sj + 1] = key_d;
        }
        r.part_upload.clear();
        r.part_upload.append(r.alpha_parts);
        r.part_upload.append(r.add_parts);
        let cap = min(r.part_upload.len, MAX_PART_INST);
        if cap > 0 { gfx::update_buffer(r.part_inst_vb, bytes_of(r.part_upload[..cap])); }

        // Snapshot exact current-frame deferred-lit HDR scene into dof_tex so water & glass refract live geometry (even frame 0)!
        if has_trans {
            gfx::begin_pass(r.dof_tex, gfx::Texture { 0 }, float4 { 0.0, 0.0, 0.0, 1.0 });
            gfx::bind(r.taa_pipe);
            gfx::bind_texture(gfx::FRAGMENT, 0, r.hdr_lit, r.linear_clamp);
            gfx::bind_texture(gfx::FRAGMENT, 1, r.hdr_lit, r.linear_clamp);
            gfx::bind_texture(gfx::FRAGMENT, 2, r.gbuf_vel_extra, r.nearest_clamp);
            gfx::bind_texture(gfx::FRAGMENT, 3, r.hdr_depth, r.nearest_clamp);
            gfx::uniforms(gfx::FRAGMENT, 0, TaaUBO {
                screen_px: float4 { 1.0 / int_w, 1.0 / int_h, 0.0, 0.0 },
                tsr_cfg:   float4 { 1.0 / sz.x, 1.0 / sz.y, r_scale, 0.0 },
            });
            gfx::draw(3);
            gfx::end_pass();

            // Back-to-front world-distance sorting of frustum-culled transparent draw instances!
            r.trans_sort.clear();
            for b in main_batches {
                if !b.transparent || b.count <= 0 { continue; }
                if b.mesh_id < 0 || b.mesh_id >= MAX_CUSTOM_MESHES || !r.custom_meshes[b.mesh_id].used { continue; }
                for k in b.count {
                    let ii = b.start + k;
                    if ii >= 0 && ii < r.cull_meshes.len {
                        let d = r.cull_meshes[ii].position - eye;
                        r.trans_sort.push(TransDrawItem {
                            mesh_id: b.mesh_id, inst_idx: ii, dist_sq: dot(d, d),
                        });
                    }
                }
            }
            // Insertion sort descending by distance squared (farthest drawn first -> nearest drawn last!)
            for si in 1..r.trans_sort.len {
                let key = r.trans_sort[si];
                var j = si - 1;
                while j >= 0 && r.trans_sort[j].dist_sq < key.dist_sq {
                    r.trans_sort[j + 1] = r.trans_sort[j];
                    j -= 1;
                }
                r.trans_sort[j + 1] = key;
            }
        }

        var pdesc = gfx::PassDesc { depth: r.hdr_depth, clear_color: false, clear_depth: false };
        pdesc.color[0] = r.hdr_lit;
        gfx::begin_pass(pdesc);

        if has_trans {
            gfx::bind(r.mesh_trans_pipe);
            gfx::bind_texture(gfx::FRAGMENT, 0, r.dof_tex, r.linear_clamp);
            gfx::bind_texture(gfx::FRAGMENT, 1, r.hdr_depth, r.nearest_clamp);
            gfx::bind_texture(gfx::FRAGMENT, 2, r.prefilter_cube, r.linear_clamp);
            gfx::bind_texture(gfx::FRAGMENT, 3, r.decal_array, r.decal_sampler);
            gfx::bind_storage_buffer(gfx::FRAGMENT, 0, r.mat_buf);
            gfx::uniforms(gfx::VERTEX, 0, scene_ubo);
            gfx::uniforms(gfx::FRAGMENT, 0, TransUBO {
                eye_pos:   float4 { eye.x, eye.y, eye.z, time_sec },
                sun_dir:   float4 { sun.x, sun.y, sun.z, near_z },
                screen_sz: float4 { 1.0 / int_w, 1.0 / int_h, far_z, cfg.sun_intensity },
            });
            gfx::bind_vertex_buffer(1, r.mesh_inst_vb, 0);
            for item in r.trans_sort {
                let cm = r.custom_meshes[item.mesh_id];
                gfx::bind_vertex_buffer(0, cm.vb, 0);
                gfx::bind_index_buffer(cm.ib, 4);
                gfx::draw_indexed(cm.index_count, 1, 0, 0, item.inst_idx);
            }
        }

        let pfrag = PartFragUBO {
            screen_sz: float4 { 1.0 / int_w, 1.0 / int_h, near_z, far_z },
            sun_cfg:   float4 { sun.x, sun.y, sun.z, cfg.sun_intensity },
        };
        gfx::bind_vertex_buffer(0, r.part_vb, 0);
        gfx::bind_index_buffer(r.part_ib, 2);
        if cap > 0 {
            gfx::bind_vertex_buffer(1, r.part_inst_vb, 0);
            if r.alpha_parts.len > 0 {
                gfx::bind(r.part_alpha);
                gfx::bind_texture(gfx::FRAGMENT, 0, r.hdr_depth, r.nearest_clamp);
                gfx::uniforms(gfx::VERTEX, 0, pubo);
                gfx::uniforms(gfx::FRAGMENT, 0, pfrag);
                gfx::draw_indexed(6, r.alpha_parts.len, 0, 0, 0);
            }
            let add_n = min(r.add_parts.len, cap - r.alpha_parts.len);
            if add_n > 0 {
                gfx::bind(r.part_add);
                gfx::bind_texture(gfx::FRAGMENT, 0, r.hdr_depth, r.nearest_clamp);
                gfx::uniforms(gfx::VERTEX, 0, pubo);
                gfx::uniforms(gfx::FRAGMENT, 0, pfrag);
                gfx::draw_indexed(6, add_n, 0, 0, r.alpha_parts.len);
            }
        }
        gfx::bind(r.gpu_part_pipe);
        gfx::bind_texture(gfx::FRAGMENT, 0, r.hdr_depth, r.nearest_clamp);
        gfx::uniforms(gfx::VERTEX, 0, pubo);
        gfx::uniforms(gfx::FRAGMENT, 0, pfrag);
        gfx::bind_storage_buffer(gfx::VERTEX, 0, r.gpu_part_buf);
        gfx::draw_indexed_instanced(6, GPU_PARTICLES);
        // GPU Compute Niagara Particles (with Lumen SDF Collision + optional Ribbon stretch) & GPU Fluid Smoke Plume!
        if cfg.use_niagara && r.ue5_niagara.ready {
            let sz_end: f32 = if cfg.niagara_ribbon { -abs(r.ue5_niagara_desc.size_end) } else { r.ue5_niagara_desc.size_end };
            ue5_gpu::niagara_gpu_draw_active(r.ue5_niagara, view_proj, cam_r, cam_u,
                                             r.ue5_niagara_desc.size_start, sz_end);
        }
        if cfg.use_fluid_smoke && r.ue5_fluid.ready {
            ue5_gpu::niagara_fluid_draw_active(r.ue5_fluid, view_proj, cfg.fluid_origin, cfg.fluid_scale, cam_r, cam_u, 0.85);
        }
        // P2: UE5 Single-Layer Physical Water (Gerstner + Beer-Lambert Depth Absorption + Refraction + Caustics + Fresnel!)
        if cfg.water_enabled {
            if !r.ue5_water.ready { let _ = ue5_gpu::water_pipe_init(r.ue5_water); }
            if r.ue5_water.ready {
                ue5_gpu::water_pipe_draw_active(
                    r.ue5_water, view_proj, float3 { eye.x, cfg.water_level, eye.z }, cfg.water_half_extent,
                    time_sec, eye, sun, near_z, far_z, r.hdr_direct, r.hdr_depth, r.prefilter_cube);
            }
        }
        // Q1: UE5 Groom Hair Strand Ribbons (Marschner R + TRT Dual-Lobe Specular)
        if cfg.use_groom_hair && r.ue5_groom.ready && r.ue5_groom.seg_count > 0 {
            ue5_gpu::groom_hair_draw_active(r.ue5_groom, view_proj, eye, sun);
        }
        // Q3+R2: UE5 CDLOD Landscape Terrain + 4-Layer Height-Blended PBR Splatting + 4,096 GPU Grass Blades
        if cfg.use_landscape {
            if !r.ue5_landscape.ready { let _ = ue5_gpu::landscape_pipe_init(r.ue5_landscape); }
            if r.ue5_landscape.ready {
                ue5_gpu::landscape_pipe_draw_active(r.ue5_landscape, view_proj, float3 { 0.0, -1.2, -14.0 },
                                                    22.0, cfg.landscape_amp, eye, sun, time_sec, cfg.use_landscape_grass);
            }
        }
        gfx::end_pass();
    }

    // Step GPU Niagara Compute Simulator & GPU Eulerian Fluid Smoke Solver for next frame!
    if cfg.use_niagara && sv_id < 0 {
        if !r.ue5_niagara.ready { let _ = ue5_gpu::niagara_gpu_init(r.ue5_niagara, 4096); }
        if r.ue5_niagara.ready {
            let sdf_tex = if r.ue5_lumen.ready { r.ue5_lumen.sdf_atlas } else { r.csm_c0 };
            let sdf_vs: f32 = if r.ue5_lumen.ready { r.ue5_sdf_vs } else { 0.0 };
            ue5_gpu::niagara_gpu_step(r.ue5_niagara, r.ue5_niagara_desc, dt, time_sec,
                                      sdf_tex, r.ue5_sdf_origin, sdf_vs);
        }
    }
    if cfg.use_fluid_smoke && sv_id < 0 {
        if !r.ue5_fluid.ready { let _ = ue5_gpu::niagara_fluid_init(r.ue5_fluid); }
        if r.ue5_fluid.ready {
            ue5_gpu::niagara_fluid_step(r.ue5_fluid, dt, time_sec);
        }
    }

    // Pass 6a: True Sub-Native TSR / Motion-Vector Catmull-Rom TAA Resolve (int_w x int_h -> 100% native sz.x x sz.y!)
    var post_hdr = r.hdr_lit;
    if sv_id < 0 && (cfg.debug_mode == DEBUG_PBR || r_scale < 0.99) {
        let dst_hist = if r.hist_flip { r.hdr_hist_b } else { r.hdr_hist_a };
        let src_hist = if r.hist_flip { r.hdr_hist_a } else { r.hdr_hist_b };
        let taa_active: f32 = if use_taa && r.has_history && cfg.debug_mode == DEBUG_PBR { 1.0 } else { 0.0 };
        gfx::begin_pass(dst_hist, gfx::Texture { 0 }, float4 { 0.0, 0.0, 0.0, 1.0 });
        gfx::bind(r.taa_pipe);
        gfx::bind_texture(gfx::FRAGMENT, 0, r.hdr_lit, r.linear_clamp);
        gfx::bind_texture(gfx::FRAGMENT, 1, src_hist, r.linear_clamp);
        gfx::bind_texture(gfx::FRAGMENT, 2, r.gbuf_vel_extra, r.nearest_clamp);
        gfx::bind_texture(gfx::FRAGMENT, 3, r.hdr_depth, r.nearest_clamp);
        gfx::uniforms(gfx::FRAGMENT, 0, TaaUBO {
            screen_px: float4 { 1.0 / int_w, 1.0 / int_h, 0.85, taa_active },
            tsr_cfg:   float4 { 1.0 / sz.x, 1.0 / sz.y, r_scale, cfg.tsr_sharpness },
        });
        gfx::draw(3);
        gfx::end_pass();

        if cfg.debug_mode == DEBUG_PBR {
            r.prev_vp = view_proj_unjit;
            r.prev_jitter = curr_jit;
            r.has_history = true;
            r.hist_flip = !r.hist_flip;
            r.taa_frame += 1;
        }
        post_hdr = dst_hist;
    }

    // Pass 6b: Physical Bokeh Depth of Field (when enabled by camera aperture!)
    if cfg.dof_enabled && cfg.debug_mode == DEBUG_PBR && cfg.f_stop > 0.1 && cfg.f_stop < 6.0 {
        let ap_scale = clamp(7.5 / max(cfg.f_stop, 1.2), 0.8, 5.2);
        gfx::begin_pass(r.dof_tex, gfx::Texture { 0 }, float4 { 0.0, 0.0, 0.0, 1.0 });
        gfx::bind(r.dof_pipe);
        gfx::bind_texture(gfx::FRAGMENT, 0, post_hdr, r.linear_clamp);
        gfx::bind_texture(gfx::FRAGMENT, 1, r.hdr_depth, r.nearest_clamp);
        gfx::uniforms(gfx::FRAGMENT, 0, DofUBO {
            screen_px: float4 { 1.0 / sz.x, 1.0 / sz.y, near_z, far_z },
            dof_cfg:   float4 { cfg.focal_dist, ap_scale, 5.5, 1.0 },
        });
        gfx::draw(3);
        gfx::end_pass();
        post_hdr = r.dof_tex;
    }

    // Pass 6c: 5-Mip Energy-Conserving Jimenez Karis-Weighted Pyramid Bloom!
    let w0 = max(1, r.rt_w / 2) as f32; let h0 = max(1, r.rt_h / 2) as f32;
    let w1 = max(1, r.rt_w / 4) as f32; let h1 = max(1, r.rt_h / 4) as f32;
    let w2 = max(1, r.rt_w / 8) as f32; let h2 = max(1, r.rt_h / 8) as f32;
    let w3 = max(1, r.rt_w / 16) as f32; let h3 = max(1, r.rt_h / 16) as f32;
    let w4 = max(1, r.rt_w / 32) as f32; let h4 = max(1, r.rt_h / 32) as f32;

    // Downsample chain: post_hdr -> b0 -> b1 -> b2 -> b3 -> b4 (thresh=2.2 so ONLY true emissives/sun-glints bloom!)
    gfx::begin_pass(r.bloom_0, gfx::Texture { 0 }, float4 { 0.0, 0.0, 0.0, 1.0 });
    gfx::bind(r.bloom_down_pipe);
    gfx::bind_texture(gfx::FRAGMENT, 0, post_hdr, r.linear_clamp);
    gfx::uniforms(gfx::FRAGMENT, 0, BloomUBO { info: float4 { 1.0 / sz.x, 1.0 / sz.y, 2.20, 1.0 } });
    gfx::draw(3); gfx::end_pass();

    gfx::begin_pass(r.bloom_1, gfx::Texture { 0 }, float4 { 0.0, 0.0, 0.0, 1.0 });
    gfx::bind(r.bloom_down_pipe);
    gfx::bind_texture(gfx::FRAGMENT, 0, r.bloom_0, r.linear_clamp);
    gfx::uniforms(gfx::FRAGMENT, 0, BloomUBO { info: float4 { 1.0 / w0, 1.0 / h0, 0.0, 0.0 } });
    gfx::draw(3); gfx::end_pass();

    gfx::begin_pass(r.bloom_2, gfx::Texture { 0 }, float4 { 0.0, 0.0, 0.0, 1.0 });
    gfx::bind(r.bloom_down_pipe);
    gfx::bind_texture(gfx::FRAGMENT, 0, r.bloom_1, r.linear_clamp);
    gfx::uniforms(gfx::FRAGMENT, 0, BloomUBO { info: float4 { 1.0 / w1, 1.0 / h1, 0.0, 0.0 } });
    gfx::draw(3); gfx::end_pass();

    gfx::begin_pass(r.bloom_3, gfx::Texture { 0 }, float4 { 0.0, 0.0, 0.0, 1.0 });
    gfx::bind(r.bloom_down_pipe);
    gfx::bind_texture(gfx::FRAGMENT, 0, r.bloom_2, r.linear_clamp);
    gfx::uniforms(gfx::FRAGMENT, 0, BloomUBO { info: float4 { 1.0 / w2, 1.0 / h2, 0.0, 0.0 } });
    gfx::draw(3); gfx::end_pass();

    gfx::begin_pass(r.bloom_4, gfx::Texture { 0 }, float4 { 0.0, 0.0, 0.0, 1.0 });
    gfx::bind(r.bloom_down_pipe);
    gfx::bind_texture(gfx::FRAGMENT, 0, r.bloom_3, r.linear_clamp);
    gfx::uniforms(gfx::FRAGMENT, 0, BloomUBO { info: float4 { 1.0 / w3, 1.0 / h3, 0.0, 0.0 } });
    gfx::draw(3); gfx::end_pass();

    // Progressive Tent Upsample chain: b4+b3 -> up3 -> up2 -> up1 -> up0
    gfx::begin_pass(r.bloom_up_3, gfx::Texture { 0 }, float4 { 0.0, 0.0, 0.0, 1.0 });
    gfx::bind(r.bloom_up_pipe);
    gfx::bind_texture(gfx::FRAGMENT, 0, r.bloom_4, r.linear_clamp);
    gfx::bind_texture(gfx::FRAGMENT, 1, r.bloom_3, r.linear_clamp);
    gfx::uniforms(gfx::FRAGMENT, 0, BloomUBO { info: float4 { 1.25 / w4, 1.25 / h4, 0.72, 0.0 } });
    gfx::draw(3); gfx::end_pass();

    gfx::begin_pass(r.bloom_up_2, gfx::Texture { 0 }, float4 { 0.0, 0.0, 0.0, 1.0 });
    gfx::bind(r.bloom_up_pipe);
    gfx::bind_texture(gfx::FRAGMENT, 0, r.bloom_up_3, r.linear_clamp);
    gfx::bind_texture(gfx::FRAGMENT, 1, r.bloom_2, r.linear_clamp);
    gfx::uniforms(gfx::FRAGMENT, 0, BloomUBO { info: float4 { 1.25 / w3, 1.25 / h3, 0.72, 0.0 } });
    gfx::draw(3); gfx::end_pass();

    gfx::begin_pass(r.bloom_up_1, gfx::Texture { 0 }, float4 { 0.0, 0.0, 0.0, 1.0 });
    gfx::bind(r.bloom_up_pipe);
    gfx::bind_texture(gfx::FRAGMENT, 0, r.bloom_up_2, r.linear_clamp);
    gfx::bind_texture(gfx::FRAGMENT, 1, r.bloom_1, r.linear_clamp);
    gfx::uniforms(gfx::FRAGMENT, 0, BloomUBO { info: float4 { 1.25 / w2, 1.25 / h2, 0.68, 0.0 } });
    gfx::draw(3); gfx::end_pass();

    gfx::begin_pass(r.bloom_up_0, gfx::Texture { 0 }, float4 { 0.0, 0.0, 0.0, 1.0 });
    gfx::bind(r.bloom_up_pipe);
    gfx::bind_texture(gfx::FRAGMENT, 0, r.bloom_up_1, r.linear_clamp);
    gfx::bind_texture(gfx::FRAGMENT, 1, r.bloom_0, r.linear_clamp);
    gfx::uniforms(gfx::FRAGMENT, 0, BloomUBO { info: float4 { 1.25 / w1, 1.25 / h1, 0.64, 0.0 } });
    gfx::draw(3); gfx::end_pass();

    // R1: Deferred Screen-Space Decals + Physical Rectangular Area Lights (opt-in via cfg.use_decals_area)
    if cfg.use_decals_area && sv_id < 0 && cfg.debug_mode == DEBUG_PBR {
        post_hdr = ue5_gpu::decal_area_apply(r.ue5_decal_area, post_hdr, r.hdr_depth,
                                             r.gbuf_norm_rough, r.gbuf_alb_metal, r.rt_w, r.rt_h,
                                             eye, fwd, cam_r, cam_u, tan_hf, aspect, near_z, far_z);
    }
    // R2: Weighted Blended Order-Independent Transparency (opt-in via cfg.use_oit)
    if cfg.use_oit && sv_id < 0 && cfg.debug_mode == DEBUG_PBR {
        post_hdr = ue5_gpu::oit_render_and_resolve(r.ue5_oit, post_hdr, r.hdr_depth,
                                                   view_proj_unjit, cam_r, cam_u, int_w, int_h, r.rt_w, r.rt_h, time_sec);
    }
    // S1: GPU Compute SAH-BVH Monte Carlo Reference Path Tracer (opt-in via cfg.use_path_tracer)
    if cfg.use_path_tracer && sv_id < 0 && cfg.debug_mode == DEBUG_PBR && r.ue5_pathtrace.tri_count > 0 {
        post_hdr = ue5_gpu::path_tracer_step(r.ue5_pathtrace, r.rt_w, r.rt_h,
                                             eye, fwd, cam_r, cam_u, tan_hf, aspect,
                                             sun, max(1.0, cfg.sun_intensity), cfg.pt_bounces);
    }
    // Q1: Separable Screen-Space Burley Subsurface Scattering (opt-in via cfg.use_ssss)
    if cfg.use_ssss && sv_id < 0 && cfg.debug_mode == DEBUG_PBR {
        post_hdr = ue5_gpu::ssss_apply(r.ue5_ssss, post_hdr, r.hdr_depth, r.rt_w, r.rt_h);
    }

    // Pass 6d: GPU Auto-Exposure Histogram (opt-in) + AgX Punchy / Khronos PBR Neutral / ACES + Motion Blur -> Screen!
    var auto_exp_mult: f32 = 1.0;
    if cfg.auto_exposure && sv_id < 0 && cfg.debug_mode == DEBUG_PBR {
        if !r.ue5_auto_exp.ready { let _ = ue5_gpu::auto_exposure_init(r.ue5_auto_exp); }
        if r.ue5_auto_exp.ready {
            auto_exp_mult = ue5_gpu::auto_exposure_step(r.ue5_auto_exp, post_hdr, r.rt_w, r.rt_h, dt);
        }
    }
    let two_f:    f32 = 2.0;
    let base_exp: f32 = if cfg.weather == WEATHER_STORM { 1.15 }
                        else if cfg.weather == WEATHER_DUSK { 0.92 }
                        else if cfg.weather == WEATHER_WET_FOREST { 1.10 }
                        else { 1.02 };
    let exp_val = base_exp * pow(two_f, cfg.exposure_ev) * auto_exp_mult;
    let bloom_str: f32 = if cfg.debug_mode == DEBUG_PBR { cfg.bloom_strength } else { 0.0 };

    let out_inv_w = if sv_id >= 0 { 1.0 / max(1, r.subviewports[sv_id].w) } else { 1.0 / sz.x };
    let out_inv_h = if sv_id >= 0 { 1.0 / max(1, r.subviewports[sv_id].h) } else { 1.0 / sz.y };
    let output_tex = if sv_id >= 0 { r.subviewports[sv_id].color } else { gfx::screen() };
    let encode8 = post_unorm8_flag(output_tex);
    if sv_id >= 0 {
        gfx::begin_pass(output_tex, gfx::Texture { 0 }, float4 { 0.0, 0.0, 0.0, 1.0 });
    } else {
        gfx::begin_screen(float4 { 0.0, 0.0, 0.0, 1.0 });
    }
    gfx::bind(r.tonemap_pipe);
    gfx::bind_texture(gfx::FRAGMENT, 0, post_hdr, r.linear_clamp);
    gfx::bind_texture(gfx::FRAGMENT, 1, r.bloom_up_0, r.linear_clamp);
    gfx::bind_texture(gfx::FRAGMENT, 2, r.hdr_depth, r.nearest_clamp);
    gfx::bind_texture(gfx::FRAGMENT, 3, r.gbuf_vel_extra, r.nearest_clamp);
    gfx::uniforms(gfx::FRAGMENT, 0, PostUBO {
        params:       float4 { exp_val, bloom_str, pool.exposure_flash + cfg.lightning * 0.45, cfg.debug_mode },
        screen_info:  float4 { out_inv_w, out_inv_h, cfg.weather, time_sec },
        grade_cfg:    float4 { cfg.tonemapper, 0.14, 0.11, clamp(cfg.motion_blur_strength, 0.0, 2.0) },
        cine_cfg:     float4 { clamp(cfg.chromatic_aberration, 0.0, 2.0), clamp(cfg.lens_distortion, -0.5, 0.5), clamp(cfg.film_grain, 0.0, 1.0), clamp(cfg.lens_flare_strength, 0.0, 2.0) },
        grade_bal:    float4 { clamp(cfg.grade_temperature, -1.0, 1.0), clamp(cfg.grade_tint, -1.0, 1.0), clamp(cfg.grade_saturation, 0.0, 2.0), clamp(cfg.grade_contrast, 0.5, 2.0) },
        grade_gain:   float4 { clamp(cfg.grade_gain.x, 0.2, 2.0), clamp(cfg.grade_gain.y, 0.2, 2.0), clamp(cfg.grade_gain.z, 0.2, 2.0), if cfg.color_grade_enabled { 1.0 } else { 0.0 } },
        cam_fwd:      float4 { fwd.x, fwd.y, fwd.z, tan_hf },
        cam_right:    float4 { cam_r.x, cam_r.y, cam_r.z, aspect },
        cam_up:       float4 { cam_u.x, cam_u.y, cam_u.z, encode8 },
        eye_pos:      float4 { eye.x, eye.y, eye.z, near_z },
        glass_origin: r.glass_origin,
        glass_x:      r.glass_x,
        glass_y:      r.glass_y,
        access_cfg:   float4 { cfg.cvd_mode, clamp(cfg.cvd_strength, 0.0, 1.0), clamp(cfg.outline_strength, 0.0, 1.0), max(0.001, cfg.outline_depth_thresh) },
        beads:        pool.glass.beads,
    });
    gfx::draw(3);
    gfx::end_pass();
    r.last_gpu_stats = gfx::frame_stats();
    r.last_frame_cpu_us = gfx::ticks_us() - frame_cpu_t0;
    // CPU time waiting for completion, not a hardware timestamp.
    if !boundary_wait { r.last_gpu_finish_us = max(0, gfx::gpu_finish_us()); }
    // SDL_GPU v1 has no portable VRAM counter. Native adapters update this
    // field when their device telemetry is available.
    r.last_vram_bytes = max(0, gfx::vram_bytes());
    r.last_handle_count = live_handles(r);
    let _frame_serial = frame_pipeline::submit_frame(r.frame_pipeline);
}

// 100% Backwards-Compatible Entry Point for KX Breach (automatically inherits the full Voyager Pipeline!)
fn render(r: Renderer3D&, boxes: const BoxInstance[:],
          cylinders:    const BoxInstance[:], cones: const BoxInstance[:], shards: const BoxInstance[:],
          pines:        const BoxInstance[:], grass: const BoxInstance[:], rocks: const BoxInstance[:],
          tf:           terrain::Field&, pool: const particles::Pool&,
          eye:          float3, target: float3, sun_elevation: f32,
          debug_mode:   i32, time_sec: f32, dt: f32,
          weather:      i32                  = 0, lightning: f32 = 0.0,
          extra_lights: const GpuLight[:]    = [],
          taa_enabled:  bool                 = true, quality_tier: i32 = 3,
          camera_up:    float3               = float3 { 0, 1, 0 }, fov: f32 = 0.95993109,
          spheres:      const BoxInstance[:] = [], studio_backdrop: bool = false,
          near_plane: f32 = DEFAULT_NEAR, hidden_model: i64 = -1) {
    // Append corner floodlights for Storm / Dusk using pre-allocated scratch buffers (0 heap allocs/frame)
    r.render_lights_scratch.clear();
    for el in extra_lights { r.render_lights_scratch.push(el); }
    if weather == WEATHER_STORM || weather == WEATHER_DUSK {
        let fl_power: f32 = if weather == WEATHER_DUSK { 92.0 } else { 48.0 };
        let towers: float2[4] = [
            float2 { -24.0, -22.0 }, float2 { 24.0, -22.0 },
            float2 { -24.0, 22.0 }, float2 { 24.0, 22.0 },
        ];
        for ft in towers {
            let aim = normalize(float3 { -ft.x * 0.55, -15.2, -ft.y * 0.55 });
            r.render_lights_scratch.push(GpuLight {
                pos_rad:    float4 { ft.x, 15.2, ft.y, 54.0 },
                color_kind: float4 { 1.0 * fl_power, 0.84 * fl_power, 0.56 * fl_power, 2.0 },
                dir_cone:   float4 { aim.x, aim.y, aim.z, 0.52 },
            });
        }
    }

    let azim:    f32 = if studio_backdrop { 2.65 } else if weather == WEATHER_DUSK { -1.85 } else { -1.58 };
    let fog_d:   f32 = if weather == WEATHER_STORM { 0.0028 } else if weather == WEATHER_DUSK { 0.0020 } else { 0.0014 };
    let wet_v:   f32 = if weather == WEATHER_STORM { 0.85 } else if weather == WEATHER_DUSK { 0.25 } else { 0.0 };
    let wind_v:  f32 = if weather == WEATHER_STORM { 1.45 } else { 0.35 };
    let cloud_v: f32 = if weather == WEATHER_STORM { 0.82 } else if weather == WEATHER_DUSK { 0.55 } else { 0.44 };

    // Lazily upgrade Breach conifer canopies from solid pine_vb blobs to porous SpeedTree alpha-cutout foliage cards!
    r.render_pine_minst.clear();
    r.render_pine_batch.clear();
    r.render_empty_boxes.clear();
    if pines.len > 0 && r.ready {
        if r.breach_pine_id < 0 || r.breach_pine_id >= MAX_CUSTOM_MESHES || !r.custom_meshes[r.breach_pine_id].used {
            var pm = geometry::MeshData { .. };
            geometry_kit::build_pine_foliage_cards(pm, 1.0, 2.0, 42);
            for vi in pm.verts.len {
                pm.verts[vi].pos.y -= 1.0;
            }
            geometry::compute_bounds(pm);
            r.breach_pine_id = register_mesh(r, pm);
        }
        if r.breach_pine_id >= 0 {
            for p in pines {
                r.render_pine_minst.push(MeshInstance {
                    position:  p.position,
                    scale:     p.half,
                    rotation:  p.rotation,
                    color:     [p.color[0], p.color[1], p.color[2], 255],
                    mat_flags: float4 { 32.0, 0.0, 1.0, 0.0 },
                    prev_pos:  p.position,
                    prev_rot:  p.rotation,
                });
            }
            r.render_pine_batch.push(MeshDrawBatch {
                mesh_id:     r.breach_pine_id,
                start:       0,
                count:       r.render_pine_minst.len,
                cast_shadow: true,
                transparent: false,
                cutout:      true,
                ..
            });
        }
    }
    let use_cutout_pines = r.render_pine_batch.len > 0;
    let cfg = RenderSettings {
        fov_deg:         fov / 0.0174532925,
        near_plane:      near_plane,
        camera_up:       camera_up,
        hidden_model:    hidden_model,
        sun_elevation:   sun_elevation,
        sun_azimuth:     azim,
        sun_intensity:   1.0,
        cloud_coverage:  cloud_v,
        fog_density:     fog_d,
        fog_height:      0.075,
        volumetric_str:  if weather == WEATHER_DUSK { 0.72 } else { 0.48 },
        wetness:         wet_v,
        wind:            wind_v,
        exposure_ev:     0.0,
        tonemapper:      TONE_AGX,
        gi_strength:     1.0,
        ssr_strength:    1.0,
        bloom_strength:  0.24,
        weather:         if studio_backdrop { WEATHER_STUDIO } else { weather },
        lightning:       lightning,
        debug_mode:      debug_mode,
        taa_enabled:     taa_enabled,
        quality_tier:    quality_tier,
        draw_terrain:    !studio_backdrop,
        draw_mountains:  !studio_backdrop,
        use_scene_probe: !studio_backdrop,
        ..
    };
    render_frame(r, boxes, cylinders, cones, shards,
                 if use_cutout_pines { r.render_empty_boxes[..] } else { pines }, grass, rocks,
                 r.render_pine_minst[..], r.render_pine_batch[..], tf, pool, eye, target,
                 time_sec, dt, r.render_lights_scratch[..], cfg, spheres);
}
