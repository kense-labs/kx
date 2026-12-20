// Frostbite-grade AAA Multi-Pass 3D GPU Renderer on K's SDL3 GPU (`gfx`):
//   Compute Pass: 16,384 velocity-stretched GPU sparks & cinders on GPU
//   Pass 1a/1b:   2-Cascade Shadow Maps (CSM Near +-22m + Far +-62m, 2048^2)
//   Pass 2a:      Physical Atmospheric Sky Dome (Rayleigh + Mie + FBM Clouds + Distant Mountains)
//   Pass 2b:      RGBA16F HDR Triplanar Procedural PBR + Analytical Micro-Bump Normals
//                 + 9-Tap Rotated Vogel PCF CSM + Procedural Sky/Horizon IBL
//                 + 4 Dynamic Blast Lights + Multi-Layer Battlefield Terrain & Scorch Craters
//   Pass 3:       Volumetric FBM Fireballs, Sun-Lit Smoke Plumes, Shockwaves & 16k GPU Streaks
//   Pass 4a/b/c:  Half-Res 16-Tap SSAO + 2-Pass Depth-Aware Bilateral Blur
//   Pass 4d/e/f:  Half-Res HDR Bloom Extract & Wide Separable Gaussian + Anamorphic Glow
//   Pass 5:       SSAO + Bloom + Frostbite Filmic ACES Grading + Subtle Lens Optics -> Screen
namespace render3d;

import std;
import vec;
import math;
import gfx;
import engine.domain.particles;
import engine.domain.terrain;
import engine.domain.mesh_obj;
import engine.domain.materials;
import engine.domain.skeleton;
import engine.domain.culling;

let DEBUG_PBR:       i32 = 0;
let DEBUG_ALBEDO:    i32 = 1;
let DEBUG_NORMAL:    i32 = 2;
let DEBUG_SHADOW:    i32 = 3;
let DEBUG_WIREFRAME: i32 = 4;
let DEBUG_SSAO:      i32 = 5;
let DEBUG_GI:        i32 = 6;
let DEBUG_DECALS:    i32 = 7;

let MAX_LIGHTS:  i64 = 64;
let MAX_DECALS:  i64 = 128;
let GI_NX:       i64 = 6;
let GI_NY:       i64 = 3;
let GI_NZ:       i64 = 6;
let GI_PROBES:   i64 = 108; // 6 x 3 x 6 3D irradiance probe grid (DDGI-lite)

// Encoded into BoxInstance.color[3] (mat_id * 16) for zero-overhead procedural PBR dispatch.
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

let WEATHER_GOLDEN: i32 = 0;
let WEATHER_STORM:  i32 = 1;
let WEATHER_DUSK:   i32 = 2;

let SHADOW_SIZE:   i64 = 2048;
let MAX_INSTANCES: i64 = 8192;
let MAX_PART_INST: i64 = 4096;
let GPU_PARTICLES: i64 = 16384;

struct Vertex {
    pos:    float3,
    normal: float3,
}

struct SkinnedVertex {
    pos:     float3,
    normal:  float3,
    color:   u8[4],   // rgb + MAT_TAG_*
    joints:  u8[4],   // 4 bone indices into bone_buf[32]
    weights: float4,  // normalized LBS blend weights
}

// 48-byte std430 dynamic light record (supports up to 64 point & spot lights in SSBO).
struct GpuLight {
    pos_rad:    float4 = float4 { 0.0, 0.0, 0.0, 1.0 },   // xyz: pos, w: radius
    color_kind: float4 = float4 { 0.0, 0.0, 0.0, 0.0 },   // rgb: HDR radiance, w: 0=off, 1=point, 2=spot
    dir_cone:   float4 = float4 { 0.0, -1.0, 0.0, 0.5 },  // xyz: spot dir, w: cos(outer_angle)
}

// 32-byte std430 persistent world-space decal (up to 128 bullet holes / scorch marks / oil).
struct GpuDecal {
    pos_rad:     float4 = float4 { 0.0, 0.0, 0.0, 0.0 },  // xyz: world pos, w: radius (<=0 unused)
    normal_kind: float4 = float4 { 0.0, 1.0, 0.0, 0.0 },  // xyz: surface normal, w: 0=bullet, 1=scorch, 2=oil
}

struct TaaUBO {
    prev_view_proj: gfx::mat4,
    cam_fwd:        float4, // xyz: fwd, w: tan(fov/2)
    cam_right:      float4, // xyz: right, w: aspect
    cam_up:         float4, // xyz: up, w: blend_alpha
    eye_pos:        float4, // xyz: eye, w: enable_flag (1=on, 0=bypass)
    screen_px:      float4, // x: 1/w, y: 1/h, z: near, w: far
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
    color:    u8[4],  // rgb: albedo tint, a: encoded MAT_TAG_* (255 defaults to concrete)
    material: float4, // x: roughness, y: metallic, z: damage, w: emissive
}

struct PartVertex {
    corner: float2,
}

struct PartInstance {
    pos_size: float4, // xyz: world pos, w: radius
    color:    float4, // rgb: HDR color, a: alpha
    extra:    float4, // x: kind (0=fire,1=spark,2=smoke,3=dust,4=ring), y: seed, z: age_norm, w: time
}

// 48-byte std430 GPU particle record (3 x float4).
struct GpuParticle {
    pos_life: float4, // xyz: pos, w: max_life
    vel_age:  float4, // xyz: vel, w: age (>= life means dead)
    color:    float4, // rgb: HDR color, a: radius
}

// std140 uniform blocks (strictly mat4 / float4).
struct SceneUBO {
    view_proj:     gfx::mat4,
    light_near_vp: gfx::mat4,
    light_far_vp:  gfx::mat4,
    env_time:      float4, // x: time_sec, y: wind_strength, z: weather, w: unused
}

struct SkyUBO {
    cam_fwd:   float4, // xyz: fwd, w: tan(fov/2)
    cam_right: float4, // xyz: right, w: aspect
    cam_up:    float4, // xyz: up, w: time_sec
    sun_dir:   float4, // xyz: toward sun, w: debug_mode
    eye_pos:   float4, // xyz: eye, w: weather (0=golden, 1=storm, 2=dusk)
}

struct LightUBO {
    sun_dir:      float4,       // xyz: toward sun, w: debug_mode
    eye_pos:      float4,       // xyz: eye, w: time_sec
    haze:         float4,       // rgb: fog color, w: density
    weather_info: float4,       // x: weather, y: wetness (0..1), z: lightning, w: active_light_count
    decal_info:   float4,       // x: active_decal_count, y: gi_strength, z: quality_tier, w: unused
}

struct PartUBO {
    view_proj: gfx::mat4,
    cam_right: float4,
    cam_up:    float4,
    sun_dir:   float4, // xyz: toward sun, w: time_sec
}

struct ComputeUBO {
    burst_pos:  float4, // xyz: blast origin, w: burst_start_idx (< 0 means no burst)
    burst_info: float4, // x: dt, y: burst_count, z: burst_speed, w: time_sec
}

struct SsaoUBO {
    params: float4, // x: 1/w, y: 1/h, z: near, w: far
}

struct PostUBO {
    view_proj:   gfx::mat4,
    params:      float4, // x: exposure, y: bloom_strength, z: flash_boost, w: debug_mode
    screen_info: float4, // x: 1/w, y: 1/h, z: weather, w: time_sec
    sun_screen:  float4, // x: sun_u, y: sun_v, z: sun_front (0..1), w: shaft_strength
    cam_fwd:     float4, // xyz: fwd, w: tan_half_fov
    cam_right:   float4, // xyz: right, w: aspect
    cam_up:      float4, // xyz: up, w: quality_tier
    eye_pos:     float4, // xyz: eye, w: near_z (0.12)
    sun_lcount:  float4, // xyz: sun_dir, w: active_light_count
}

struct BlurUBO {
    texel_dir: float4,
}

// --- GLSL 450 Compute Shader (16,384 Velocity-Stretched GPU Sparks) ----------

let GPU_PART_CS = """
    layout(local_size_x = 64, local_size_y = 1, local_size_z = 1) in;

    struct GpuParticle {
        vec4 pos_life;
        vec4 vel_age;
        vec4 color;
    };

    layout(set = 1, binding = 0) buffer Particles {
        GpuParticle items[];
    };

    layout(set = 2, binding = 0) uniform Params {
        vec4 burst_pos;   // xyz: origin, w: start_idx
        vec4 burst_info;  // x: dt, y: count, z: speed, w: time_sec
    };

    float hash11(float p) {
        p = fract(p * 0.1031);
        p *= p + 33.33;
        p *= p + p;
        return fract(p);
    }

    void main() {
        uint idx = gl_GlobalInvocationID.x;
        if (idx >= 16384u) return;

        float dt = burst_info.x;
        int start_i = int(burst_pos.w);
        int count_i = int(burst_info.y);
        if (start_i >= 0 && count_i > 0) {
            int rel = int(idx) - start_i;
            if (rel < 0) rel += 16384;
            if (rel >= 0 && rel < count_i) {
                float seed = float(idx) * 0.173 + burst_info.w * 13.7;
                vec3 dir = normalize(vec3(
                    hash11(seed + 1.1) * 2.0 - 1.0,
                    hash11(seed + 2.3) * 1.25 + 0.12,
                    hash11(seed + 3.7) * 2.0 - 1.0
                ));
                float spd = (0.35 + hash11(seed + 5.9) * 1.15) * burst_info.z;
                float hot = hash11(seed + 7.3);
                items[idx].pos_life = vec4(burst_pos.xyz + dir * 0.45, 0.22 + hash11(seed + 9.1) * 0.58);
                items[idx].vel_age  = vec4(dir * spd, 0.0);
                vec3 col = (hot > 0.72) ? vec3(6.5, 3.8, 1.2)
                         : (hot > 0.28) ? vec3(4.5, 1.6, 0.28)
                                        : vec3(1.4, 0.42, 0.10);
                float rad = (hot > 0.72) ? 0.042 : (hot > 0.28 ? 0.052 : 0.068);
                items[idx].color = vec4(col, rad);
                return;
            }
        }

        GpuParticle pt = items[idx];
        float life = pt.pos_life.w;
        float age = pt.vel_age.w;
        if (life <= 0.0 || age >= life || dt <= 0.0) return;

        age += dt;
        vec3 vel = pt.vel_age.xyz;
        vel.y -= 24.0 * dt;
        vel *= max(0.2, 1.0 - dt * 1.45);
        vec3 pos = pt.pos_life.xyz + vel * dt;
        if (pos.y < 0.04) {
            pos.y = 0.04;
            vel.y = abs(vel.y) * 0.42;
            vel.xz *= 0.62;
        }
        pt.pos_life.xyz = pos;
        pt.vel_age = vec4(vel, age);
        items[idx] = pt;
    }
""";

let GPU_PART_VS = """
    struct GpuParticle {
        vec4 pos_life;
        vec4 vel_age;
        vec4 color;
    };
    layout(location = 0) in vec2 a_corner;
    layout(set = 0, binding = 0) readonly buffer Particles {
        GpuParticle items[];
    };
    layout(set = 1, binding = 0) uniform Part {
        mat4 view_proj;
        vec4 cam_right;
        vec4 cam_up;
        vec4 sun_dir;
    };
    layout(location = 0) out vec2 v_uv;
    layout(location = 1) out vec4 v_color;
    layout(location = 2) out vec4 v_extra;
    void main() {
        GpuParticle pt = items[gl_InstanceIndex];
        float life = pt.pos_life.w;
        float age = pt.vel_age.w;
        if (life <= 0.0 || age >= life) {
            gl_Position = vec4(2.0, 2.0, 2.0, 1.0);
            v_uv = vec2(2.0);
            v_color = vec4(0.0);
            v_extra = vec4(1.0, 0.0, 1.0, 0.0);
            return;
        }
        float age_n = clamp(age / life, 0.0, 1.0);
        float fade = pow(1.0 - age_n, 1.25);
        float rad = pt.color.a * (0.45 + 0.55 * fade);

        // Stretch each GPU spark along its 3D flight velocity projected onto the view plane!
        vec3 vel = pt.vel_age.xyz;
        vec2 pv = vec2(dot(vel, cam_right.xyz), dot(vel, cam_up.xyz));
        float spd = length(pv);
        vec3 axis_l = (spd > 0.4)
            ? normalize(cam_right.xyz * pv.x + cam_up.xyz * pv.y)
            : cam_up.xyz;
        vec3 axis_w = (spd > 0.4)
            ? normalize(cam_right.xyz * (-pv.y) + cam_up.xyz * pv.x)
            : cam_right.xyz;
        float streak = clamp(rad + spd * 0.010, rad, rad * 3.4);
        vec3 world = pt.pos_life.xyz
                   + axis_w * (a_corner.x * rad * 0.65)
                   + axis_l * (a_corner.y * streak);
        v_uv = a_corner;
        // Cool orange-red as embers lose energy over lifetime.
        vec3 cool = mix(pt.color.rgb, pt.color.rgb * vec3(1.0, 0.42, 0.18), age_n * 0.8);
        v_color = vec4(cool, fade);
        v_extra = vec4(1.0, float(gl_InstanceIndex) * 0.13, age_n, sun_dir.w);
        gl_Position = view_proj * vec4(world, 1.0);
    }
""";

// --- Physical Atmospheric Sky Dome + Volumetric Clouds + Distant Mountains ---

let FULLSCREEN_VS = """
    layout(location = 0) out vec2 v_uv;
    void main() {
        vec2 uv = vec2(float((gl_VertexIndex << 1) & 2), float(gl_VertexIndex & 2));
        v_uv = uv;
        gl_Position = vec4(uv.x * 2.0 - 1.0, 1.0 - uv.y * 2.0, 0.0, 1.0);
    }
""";

let SKY_FS = """
    layout(location = 0) in vec2 v_uv;
    layout(location = 0) out vec4 out_hdr;
    layout(set = 3, binding = 0) uniform Sky {
        vec4 cam_fwd;   // xyz: fwd, w: tan_half_fov
        vec4 cam_right; // xyz: right, w: aspect
        vec4 cam_up;    // xyz: up, w: time_sec
        vec4 sun_dir;   // xyz: sun, w: debug_mode
        vec4 eye_pos;
    };

    float hash21(vec2 p) {
        p = fract(p * vec2(123.34, 456.21));
        p += dot(p, p + 45.32);
        return fract(p.x * p.y);
    }

    float noise2(vec2 p) {
        vec2 i = floor(p);
        vec2 f = fract(p);
        f = f * f * (3.0 - 2.0 * f);
        float a = hash21(i);
        float b = hash21(i + vec2(1.0, 0.0));
        float c = hash21(i + vec2(0.0, 1.0));
        float d = hash21(i + vec2(1.0, 1.0));
        return mix(mix(a, b, f.x), mix(c, d, f.x), f.y);
    }

    float fbm2(vec2 p) {
        float v = 0.0;
        float a = 0.5;
        mat2 rot = mat2(0.80, -0.60, 0.60, 0.80);
        for (int i = 0; i < 5; i++) {
            v += a * noise2(p);
            p = rot * p * 2.03 + vec2(17.1, 31.7);
            a *= 0.5;
        }
        return v;
    }

    void main() {
        int dbg = int(sun_dir.w + 0.5);
        if (dbg != 0) {
            out_hdr = vec4(0.10, 0.11, 0.13, 1.0);
            return;
        }
        vec2 ndc = vec2(v_uv.x * 2.0 - 1.0, 1.0 - v_uv.y * 2.0);
        vec3 rd = normalize(cam_fwd.xyz
                          + cam_right.xyz * (ndc.x * cam_right.w * cam_fwd.w)
                          + cam_up.xyz    * (ndc.y * cam_fwd.w));
        vec3 L = normalize(sun_dir.xyz);
        float t = cam_up.w;
        int weather = int(eye_pos.w + 0.5);

        // Multi-preset Frostbite Rayleigh + Mie sky scattering (Golden Hour / Storm / Dusk)
        float elev = clamp(rd.y, 0.0, 1.0);
        float sun_y = clamp(L.y, 0.10, 1.0);
        float golden = clamp(1.0 - (sun_y - 0.20) * 1.35, 0.0, 1.0);

        vec3 zenith  = mix(vec3(0.05, 0.18, 0.54), vec3(0.04, 0.12, 0.36), golden);
        vec3 mid_sky = mix(vec3(0.22, 0.44, 0.76), vec3(0.20, 0.34, 0.56), golden);
        vec3 horizon = mix(vec3(0.62, 0.72, 0.82), vec3(1.12, 0.62, 0.32), golden * 0.90);
        if (weather == 1) {
            zenith  = vec3(0.07, 0.10, 0.14);
            mid_sky = vec3(0.16, 0.21, 0.26);
            horizon = vec3(0.28, 0.34, 0.39);
        } else if (weather == 2) {
            zenith  = vec3(0.025, 0.045, 0.13);
            mid_sky = vec3(0.11, 0.11, 0.24);
            horizon = vec3(0.95, 0.34, 0.14);
        }

        vec3 sky = mix(horizon, mid_sky, pow(elev, 0.36));
        sky = mix(sky, zenith, smoothstep(0.10, 0.72, elev));

        // Solar Mie glow + crisp HDR sun disk (muted behind storm overcast)
        float mu = max(dot(rd, L), 0.0);
        float sun_vis = (weather == 1) ? 0.18 : 1.0;
        vec3 sun_tint = (weather == 2) ? vec3(1.55, 0.48, 0.16)
                      : mix(vec3(1.0, 0.92, 0.78), vec3(1.42, 0.72, 0.30), golden);
        sky += sun_tint * pow(mu, 5.5) * (0.34 + 0.52 * golden) * sun_vis;
        sky += sun_tint * pow(mu, 56.0) * 1.55 * sun_vis;
        float sun_disk = smoothstep(0.9992, 0.99975, mu) * ((weather == 1) ? 0.08 : 1.0);
        sky += vec3(32.0, 22.0, 12.0) * sun_disk;

        // Multi-layer animated FBM volumetric cumulus / storm clouds with silver-lining rim
        if (rd.y > 0.010) {
            float wind_s = (weather == 1) ? 0.032 : 0.012;
            vec2 cloud_uv = rd.xz / (rd.y + 0.13) * 1.45 + vec2(t * wind_s, t * wind_s * 0.42);
            float c1 = fbm2(cloud_uv);
            float c2 = fbm2(cloud_uv * 2.35 + vec2(4.2, -2.8) + t * wind_s * 0.5);
            float lo = (weather == 1) ? 0.26 : 0.44;
            float hi = (weather == 1) ? 0.68 : 0.79;
            float density = smoothstep(lo, hi, c1 * 0.68 + c2 * 0.40);
            density *= smoothstep(0.010, 0.15, rd.y);
            if (density > 0.001) {
                vec2 sun_step = L.xz / (max(L.y, 0.18) + 0.18) * 0.20;
                float c_lit = fbm2(cloud_uv + sun_step);
                float light_t = clamp((c1 - c_lit) * 3.6 + 0.52, 0.0, 1.0);
                vec3 cloud_dark = (weather == 1) ? vec3(0.08, 0.10, 0.13)
                                : (weather == 2) ? vec3(0.07, 0.06, 0.12)
                                : mix(vec3(0.16, 0.22, 0.34), vec3(0.24, 0.20, 0.28), golden);
                vec3 cloud_lit  = (weather == 1) ? vec3(0.32, 0.37, 0.43)
                                : (weather == 2) ? vec3(1.15, 0.42, 0.20)
                                : mix(vec3(1.30, 1.24, 1.14), vec3(1.85, 1.05, 0.58), golden);
                vec3 cloud_col  = mix(cloud_dark, cloud_lit, light_t);
                cloud_col += sun_tint * pow(mu, 7.0) * (1.0 - density * 0.42) * 1.35 * sun_vis;
                sky = mix(sky, cloud_col, density * ((weather == 1) ? 0.96 : 0.90));
            }
        }

        // Distant battlefield alpine mountain ranges with ridged rocky peaks & snow caps
        float az = atan(rd.z, rd.x);
        float ridge_f = 1.0 - abs(fbm2(vec2(az * 3.2 + 1.1, 0.7)) * 2.0 - 1.0);
        float far_peak  = 0.044 + ridge_f * 0.088 + fbm2(vec2(az * 6.5, 1.8)) * 0.032;
        float near_hill = 0.022 + fbm2(vec2(az * 5.8 - 3.7, 2.4)) * 0.052;
        if (rd.y < far_peak) {
            float ridge = fbm2(vec2(az * 18.0, rd.y * 52.0));
            float snow = smoothstep(0.092, 0.132, rd.y + (ridge - 0.5) * 0.024);
            vec3 rock_col = mix(vec3(0.11, 0.15, 0.24), vec3(0.24, 0.26, 0.32), ridge);
            vec3 peak_col = mix(rock_col, vec3(0.90, 0.84, 0.78), snow * 0.62);
            if (weather == 2) peak_col *= vec3(0.55, 0.48, 0.65);
            peak_col = mix(peak_col, horizon * 0.62, 0.48);
            float aa = smoothstep(far_peak, far_peak - 0.0022, rd.y);
            sky = mix(sky, peak_col, aa);
        }
        if (rd.y < near_hill) {
            float tree_tex = fbm2(vec2(az * 32.0, rd.y * 74.0));
            vec3 near_col = mix(vec3(0.06, 0.10, 0.09), vec3(0.15, 0.16, 0.12), tree_tex);
            vec3 flank_n = normalize(vec3(-cos(az), 0.42, -sin(az)));
            float flit = max(dot(flank_n, L), 0.0) * sun_vis;
            near_col += sun_tint * 0.16 * flit;
            near_col = mix(near_col, horizon * 0.50, 0.34);
            float aa = smoothstep(near_hill, near_hill - 0.002, rd.y);
            sky = mix(sky, near_col, aa);
        }
        if (rd.y < 0.0) {
            sky = mix(sky, vec3(0.10, 0.11, 0.09), smoothstep(0.0, -0.04, rd.y));
        }

        out_hdr = vec4(sky, 1.0);
    }
""";

// --- Box & Terrain Shaders (Triplanar Procedural PBR + Bump + IBL + CSM) -----

let BOX_INPUT_VS = """
    layout(location = 0) in vec3 a_pos;
    layout(location = 1) in vec3 a_normal;
    layout(location = 2) in vec3 i_position;
    layout(location = 3) in vec3 i_half;
    layout(location = 4) in vec4 i_rotation;
    layout(location = 5) in vec4 i_color;
    layout(location = 6) in vec4 i_material;
    layout(set = 1, binding = 0) uniform Scene {
        mat4 view_proj;
        mat4 light_near_vp;
        mat4 light_far_vp;
        vec4 env_time;
    };

    vec3 rotate_q(vec4 q, vec3 v) {
        vec3 t = 2.0 * cross(q.xyz, v);
        return v + q.w * t + cross(q.xyz, t);
    }

    vec3 world_corner() {
        vec3 w = i_position + rotate_q(i_rotation, a_pos * i_half);
        int mat_id = int(floor(i_color.a * 255.0 / 16.0 + 0.5));
        if (mat_id == 9) {
            // Subtle wind-driven sway on conifer crowns and 3D tactical grass tufts
            float h_w = clamp((a_pos.y + 0.95) * 0.5, 0.0, 1.0);
            float ph = env_time.x * (1.8 + env_time.y * 1.4) + i_position.x * 0.31 + i_position.z * 0.27;
            float sway = (sin(ph) + 0.4 * sin(ph * 2.3)) * h_w * h_w * env_time.y * 0.22;
            w.x += sway;
            w.z += sway * 0.55;
        }
        return w;
    }
""";

let SHADOW_NEAR_VS = """
    void main() { gl_Position = light_near_vp * vec4(world_corner(), 1.0); }
""";

let SHADOW_FAR_VS = """
    void main() { gl_Position = light_far_vp * vec4(world_corner(), 1.0); }
""";

let PBR_VS = """
    layout(location = 0) out vec3 v_world;
    layout(location = 1) out vec3 v_normal;
    layout(location = 2) out vec4 v_color;
    layout(location = 3) out vec4 v_mat;
    layout(location = 4) out vec4 v_shadow_near;
    layout(location = 5) out vec4 v_shadow_far;
    layout(location = 6) out vec3 v_local;
    layout(location = 7) out vec3 v_obj_pos;
    void main() {
        vec3 world = world_corner();
        v_world = world;
        v_normal = normalize(rotate_q(i_rotation, a_normal));
        v_color = i_color;
        v_mat = i_material;
        v_shadow_near = light_near_vp * vec4(world, 1.0);
        v_shadow_far  = light_far_vp  * vec4(world, 1.0);
        v_local = a_pos;
        v_obj_pos = a_pos * i_half; // Object-space metric coordinates (textures stick to flying debris!)
        gl_Position = view_proj * vec4(world, 1.0);
    }
""";

let SKIN_VS = """
    layout(location = 0) in vec3 a_pos;
    layout(location = 1) in vec3 a_normal;
    layout(location = 2) in vec4 a_color;
    layout(location = 3) in uvec4 a_joints;
    layout(location = 4) in vec4 a_weights;
    layout(set = 0, binding = 0) readonly buffer Bones {
        vec4 bone_cols[];
    };
    mat4 load_bone(uint idx) {
        uint b = min(idx, 31u) * 4u;
        return mat4(bone_cols[b], bone_cols[b + 1u], bone_cols[b + 2u], bone_cols[b + 3u]);
    }
    layout(set = 1, binding = 0) uniform Scene {
        mat4 view_proj;
        mat4 light_near_vp;
        mat4 light_far_vp;
        vec4 env_time;
    };
    layout(location = 0) out vec3 v_world;
    layout(location = 1) out vec3 v_normal;
    layout(location = 2) out vec4 v_color;
    layout(location = 3) out vec4 v_mat;
    layout(location = 4) out vec4 v_shadow_near;
    layout(location = 5) out vec4 v_shadow_far;
    layout(location = 6) out vec3 v_local;
    layout(location = 7) out vec3 v_obj_pos;
    void main() {
        mat4 skin = load_bone(a_joints.x) * a_weights.x
                  + load_bone(a_joints.y) * a_weights.y
                  + load_bone(a_joints.z) * a_weights.z
                  + load_bone(a_joints.w) * a_weights.w;
        vec3 world = (skin * vec4(a_pos, 1.0)).xyz;
        vec3 nrm = normalize((skin * vec4(a_normal, 0.0)).xyz);
        v_world = world;
        v_normal = nrm;
        v_color = a_color;
        v_mat = vec4(0.86, 0.04, 0.0, 0.0);
        v_shadow_near = light_near_vp * vec4(world, 1.0);
        v_shadow_far  = light_far_vp  * vec4(world, 1.0);
        v_local = a_pos;
        v_obj_pos = a_pos;
        gl_Position = view_proj * vec4(world, 1.0);
    }
""";

let TERRAIN_INPUT_VS = """
    layout(location = 0) in vec3 a_pos;
    layout(location = 1) in vec3 a_normal;
    layout(location = 2) in vec2 a_scorch;
    layout(set = 1, binding = 0) uniform Scene {
        mat4 view_proj;
        mat4 light_near_vp;
        mat4 light_far_vp;
        vec4 env_time;
    };
""";

let TERRAIN_SHADOW_NEAR_VS = """
    void main() { gl_Position = light_near_vp * vec4(a_pos, 1.0); }
""";

let TERRAIN_SHADOW_FAR_VS = """
    void main() { gl_Position = light_far_vp * vec4(a_pos, 1.0); }
""";

let TERRAIN_VS = """
    layout(location = 0) out vec3 v_world;
    layout(location = 1) out vec3 v_normal;
    layout(location = 2) out vec4 v_color;
    layout(location = 3) out vec4 v_mat;
    layout(location = 4) out vec4 v_shadow_near;
    layout(location = 5) out vec4 v_shadow_far;
    layout(location = 6) out vec3 v_local;
    layout(location = 7) out vec3 v_obj_pos;
    void main() {
        v_world = a_pos;
        v_normal = normalize(a_normal);
        // Tag 14 -> dedicated multi-layer battlefield terrain PBR shader in PBR_FS.
        v_color = vec4(0.45, 0.45, 0.42, 224.0 / 255.0);
        v_mat = vec4(0.90, 0.02, clamp(a_scorch.x, 0.0, 1.0), 0.0);
        v_shadow_near = light_near_vp * vec4(a_pos, 1.0);
        v_shadow_far  = light_far_vp  * vec4(a_pos, 1.0);
        v_local = vec3(0.0);
        v_obj_pos = a_pos;
        gl_Position = view_proj * vec4(a_pos, 1.0);
    }
""";

let PBR_FS = """
    layout(location = 0) in vec3 v_world;
    layout(location = 1) in vec3 v_normal;
    layout(location = 2) in vec4 v_color;
    layout(location = 3) in vec4 v_mat;
    layout(location = 4) in vec4 v_shadow_near;
    layout(location = 5) in vec4 v_shadow_far;
    layout(location = 6) in vec3 v_local;
    layout(location = 7) in vec3 v_obj_pos;
    layout(location = 0) out vec4 out_hdr;

    layout(set = 2, binding = 0) uniform sampler2DShadow shadow_near;
    layout(set = 2, binding = 1) uniform sampler2DShadow shadow_far;
    layout(set = 2, binding = 2) readonly buffer MaterialTable {
        vec4 mat_data[];
    };
    layout(set = 2, binding = 3) readonly buffer LightList {
        vec4 light_data[];
    };
    layout(set = 2, binding = 4) readonly buffer DecalList {
        vec4 decal_data[];
    };
    layout(set = 2, binding = 5) readonly buffer GiProbeGrid {
        vec4 probes[];
    };
    layout(set = 3, binding = 0) uniform Light {
        vec4 sun_dir;
        vec4 eye_pos;
        vec4 haze;
        vec4 weather_info; // x: weather, y: wetness, z: lightning, w: light_count
        vec4 decal_info;   // x: decal_count, y: gi_strength, z: quality_tier, w: unused
    };

    // Trilinear 3D Irradiance Probe Grid GI lookup (6x3x6 grid spanning [-25..25] x [1..13] x [-25..25])
    vec3 sample_gi_probes(vec3 wpos) {
        vec3 uvw = clamp((wpos - vec3(-25.0, 1.0, -25.0)) / vec3(50.0, 12.0, 50.0), vec3(0.0), vec3(0.999));
        vec3 gc = uvw * vec3(5.0, 2.0, 5.0);
        ivec3 i0 = ivec3(floor(gc));
        ivec3 i1 = min(i0 + ivec3(1), ivec3(5, 2, 5));
        vec3 f = fract(gc);
        vec3 c000 = probes[(i0.y * 6 + i0.z) * 6 + i0.x].rgb;
        vec3 c100 = probes[(i0.y * 6 + i0.z) * 6 + i1.x].rgb;
        vec3 c010 = probes[(i1.y * 6 + i0.z) * 6 + i0.x].rgb;
        vec3 c110 = probes[(i1.y * 6 + i0.z) * 6 + i1.x].rgb;
        vec3 c001 = probes[(i0.y * 6 + i1.z) * 6 + i0.x].rgb;
        vec3 c101 = probes[(i0.y * 6 + i1.z) * 6 + i1.x].rgb;
        vec3 c011 = probes[(i1.y * 6 + i1.z) * 6 + i0.x].rgb;
        vec3 c111 = probes[(i1.y * 6 + i1.z) * 6 + i1.x].rgb;
        vec3 c00 = mix(c000, c100, f.x);
        vec3 c10 = mix(c010, c110, f.x);
        vec3 c01 = mix(c001, c101, f.x);
        vec3 c11 = mix(c011, c111, f.x);
        return mix(mix(c00, c10, f.y), mix(c01, c11, f.y), f.z);
    }

    const float PI = 3.14159265;

    float hash21(vec2 p) {
        p = fract(p * vec2(123.34, 456.21));
        p += dot(p, p + 45.32);
        return fract(p.x * p.y);
    }

    float hash31(vec3 p) {
        p = fract(p * 0.1031);
        p += dot(p, p.yzx + 33.33);
        return fract((p.x + p.y) * p.z);
    }

    float noise2(vec2 p) {
        vec2 i = floor(p);
        vec2 f = fract(p);
        f = f * f * (3.0 - 2.0 * f);
        return mix(mix(hash21(i), hash21(i + vec2(1, 0)), f.x),
                   mix(hash21(i + vec2(0, 1)), hash21(i + vec2(1, 1)), f.x), f.y);
    }

    float fbm2(vec2 p) {
        float v = 0.0;
        float a = 0.5;
        for (int i = 0; i < 4; i++) {
            v += a * noise2(p);
            p = p * 2.07 + vec2(13.7, 29.3);
            a *= 0.5;
        }
        return v;
    }

    float noise3(vec3 p) {
        vec3 i = floor(p);
        vec3 f = fract(p);
        f = f * f * (3.0 - 2.0 * f);
        float a = mix(mix(hash31(i), hash31(i + vec3(1,0,0)), f.x),
                      mix(hash31(i + vec3(0,1,0)), hash31(i + vec3(1,1,0)), f.x), f.y);
        float b = mix(mix(hash31(i + vec3(0,0,1)), hash31(i + vec3(1,0,1)), f.x),
                      mix(hash31(i + vec3(0,1,1)), hash31(i + vec3(1,1,1)), f.x), f.y);
        return mix(a, b, f.z);
    }

    // Analytically anti-aliased running-bond brick pattern (zero moire at any distance)
    vec2 brick_pattern(vec2 uv) {
        vec2 st = uv * vec2(2.3, 5.4);
        float row = floor(st.y);
        st.x += mod(row, 2.0) * 0.5;
        vec2 cell = floor(st);
        vec2 f = fract(st);
        vec2 fw = clamp(fwidth(st) * 0.9, vec2(0.015), vec2(0.22));
        float mx = smoothstep(0.03, 0.03 + fw.x, f.x) * smoothstep(0.97, 0.97 - fw.x, f.x);
        float my = smoothstep(0.06, 0.06 + fw.y, f.y) * smoothstep(0.94, 0.94 - fw.y, f.y);
        return vec2(mx * my, hash21(cell));
    }

    // Procedural surface height field for analytical bump-normal relief.
    float surface_height(vec3 p, vec3 loc, int mat_id, float damage) {
        if (mat_id == 1) {
            // Brick mortar grooves + rough clay face
            vec2 uv = (abs(v_normal.x) > 0.65) ? p.zy : (abs(v_normal.y) > 0.65 ? p.xz : p.xy);
            vec2 br = brick_pattern(uv);
            return br.x * 0.72 + noise3(p * 14.0) * 0.22 - damage * noise3(p * 7.0) * 0.35;
        }
        if (mat_id == 2 || mat_id == 5) {
            // Brushed steel / armored panel seams + rivets
            vec2 uv = (abs(v_normal.y) > 0.7) ? p.xz : ((abs(v_normal.x) > 0.7) ? p.zy : p.xy);
            vec2 panel = abs(fract(uv * 1.15) - 0.5);
            float seam = smoothstep(0.46, 0.495, max(panel.x, panel.y));
            float grain = noise2(vec2(uv.x * 38.0, uv.y * 7.0)) * 0.08;
            return grain - seam * 0.45;
        }
        if (mat_id == 3) {
            // Wood planks + grain
            vec2 uv = (abs(v_normal.y) > 0.7) ? p.xz : ((abs(v_normal.x) > 0.7) ? p.zy : p.xy);
            float plank = smoothstep(0.0, 0.07, fract(uv.y * 5.2)) * smoothstep(1.0, 0.93, fract(uv.y * 5.2));
            float grain = noise2(vec2(uv.x * 4.0, uv.y * 36.0)) * 0.25;
            return plank * 0.55 + grain;
        }
        if (mat_id == 4) {
            // Corrugated fuel drum hoops along cylinder Y
            float rib1 = exp(-pow((abs(loc.y) - 0.34) * 18.0, 2.0));
            float rib2 = exp(-pow((abs(loc.y) - 0.92) * 20.0, 2.0));
            return (rib1 + rib2) * 0.85 + noise3(p * 16.0) * 0.08;
        }
        if (mat_id == 6) {
            // Armored tire chevron treads on cylinder side, recessed metallic rim on end caps
            if (abs(loc.y) > 0.92) {
                float r = length(loc.xz);
                float dish = smoothstep(0.58, 0.68, r) * 0.7;
                float hub  = (1.0 - smoothstep(0.18, 0.24, r)) * 0.4;
                return dish + hub;
            }
            float ang = atan(loc.z, loc.x);
            float lug = sin(ang * 20.0 + abs(loc.y) * 9.0) * 0.5 + 0.5;
            return smoothstep(0.35, 0.65, lug) * 0.85;
        }
        if (mat_id == 8) {
            // Rounded burlap sandbags: staggered sack pillows + woven jute cloth
            float row = floor(p.y * 3.8);
            float sx = fract(p.x * 1.15 + mod(row, 2.0) * 0.5);
            float sy = fract(p.y * 3.8);
            float sack = sin(sx * 3.14159) * sin(sy * 3.14159);
            float weave = sin(p.x * 46.0) * sin(p.z * 46.0) * 0.08;
            return sack * 0.72 + weave + noise3(p * 12.0) * 0.16;
        }
        if (mat_id == 9) {
            // Conifer pine needles / layered foliage bough roughness
            return noise3(p * 14.0) * 0.45 + noise3(p * 34.0) * 0.35;
        }
        if (mat_id == 10) {
            // Smooth longitudinal oiled Russian walnut gunstock grain (cylinder Y is barrel axis)
            float ang = atan(loc.z, loc.x);
            float streak = sin(ang * 14.0 + fbm2(vec2(loc.y * 2.4, ang * 1.8)) * 2.1) * 0.5 + 0.5;
            return streak * 0.18 + noise2(vec2(loc.y * 18.0, ang * 6.0)) * 0.06;
        }
        if (mat_id == 11) {
            // Deep corrugated ISO shipping container trapezoidal steel ribs
            vec2 uv = (abs(v_normal.x) > 0.65) ? p.zy : (abs(v_normal.y) > 0.65 ? p.xz : p.xy);
            float rib = smoothstep(-0.32, 0.32, sin(uv.x * 16.0));
            return rib * 1.15 + noise3(p * 12.0) * 0.06;
        }
        if (mat_id == 12) {
            // Stratified alpine granite rock facets
            float strata = sin(p.y * 7.5 + fbm2(p.xz * 1.2) * 3.5) * 0.25;
            return strata + noise3(p * 4.5) * 0.55 + noise3(p * 16.0) * 0.24;
        }
        if (mat_id == 14) {
            // Battlefield terrain: coarse gravel + crater subsoil chunks + concrete slab joints + cracks
            float d_pad = max(abs(p.x), abs(p.z));
            float h = fbm2(p.xz * 1.8) * 0.48 + noise2(p.xz * 11.0) * 0.24;
            if (d_pad < 11.5) {
                vec2 j = abs(fract(p.xz * 0.38) - 0.5);
                float joint = smoothstep(0.475, 0.498, max(j.x, j.y));
                float crack = smoothstep(0.46, 0.50, abs(fbm2(p.xz * 0.95) - 0.5));
                h = mix(h * 0.32 - joint * 0.60 - (1.0 - crack) * 0.14, h, smoothstep(9.0, 11.5, d_pad));
            }
            return h;
        }
        // Default: Poured reinforced concrete (formwork seams + coarse aggregate + damage cracks)
        vec2 uv = (abs(v_normal.y) > 0.7) ? p.xz : ((abs(v_normal.x) > 0.7) ? p.zy : p.xy);
        vec2 form = abs(fract(uv * 0.65) - 0.5);
        float seam = smoothstep(0.47, 0.498, max(form.x, form.y));
        float agg = noise3(p * 9.5) * 0.24 + noise3(p * 24.0) * 0.12;
        float crack = smoothstep(0.62 - damage * 0.25, 0.76 - damage * 0.2, noise3(p * 5.8));
        return agg - seam * 0.42 - crack * damage * 0.75;
    }

    vec3 perturb_normal(vec3 N, vec3 p, vec3 loc, int mat_id, float damage, float strength) {
        if (strength <= 0.001) return N;
        float eps = (mat_id == 14) ? 0.045 : 0.018;
        float h0 = surface_height(p, loc, mat_id, damage);
        float hx = surface_height(p + vec3(eps, 0.0, 0.0), loc + vec3(eps, 0.0, 0.0), mat_id, damage);
        float hy = surface_height(p + vec3(0.0, eps, 0.0), loc + vec3(0.0, eps, 0.0), mat_id, damage);
        float hz = surface_height(p + vec3(0.0, 0.0, eps), loc + vec3(0.0, 0.0, eps), mat_id, damage);
        vec3 grad = vec3(hx - h0, hy - h0, hz - h0) / eps;
        grad -= N * dot(grad, N);
        return normalize(N - grad * strength);
    }

    // Interleaved Gradient Noise (IGN): clean blue-noise-like dither without salt-and-pepper stipple.
    float ign(vec2 p) {
        return fract(52.9829189 * fract(dot(p, vec2(0.06711056, 0.00583715))));
    }

    // 9-tap rotated Vogel-disk PCF shadow filtering for smooth Frostbite penumbras.
    float pcf9(sampler2DShadow smap, vec2 uv, float z, float spread) {
        const vec2 taps[9] = vec2[9](
            vec2( 0.000,  0.000),
            vec2( 0.354,  0.000), vec2(-0.247,  0.340), vec2(-0.247, -0.340),
            vec2( 0.680,  0.494), vec2(-0.260,  0.800), vec2(-0.840,  0.000),
            vec2(-0.260, -0.800), vec2( 0.680, -0.494)
        );
        float ang = ign(gl_FragCoord.xy) * 6.283185;
        float ca = cos(ang), sa = sin(ang);
        mat2 rot = mat2(ca, -sa, sa, ca);
        float texel = spread / 2048.0;
        float lit = 0.0;
        for (int i = 0; i < 9; i++) {
            vec2 off = rot * taps[i] * texel;
            lit += texture(smap, vec3(uv + off, z));
        }
        return lit / 9.0;
    }

    float sample_csm(vec4 sn, vec4 sf) {
        vec3 pn = sn.xyz / sn.w;
        vec2 uvn = vec2(pn.x * 0.5 + 0.5, 0.5 - pn.y * 0.5);
        float edge_n = max(abs(uvn.x - 0.5), abs(uvn.y - 0.5));
        float sh_near = 1.0;
        bool has_near = (edge_n < 0.49 && pn.z >= 0.0 && pn.z <= 1.0);
        if (has_near) sh_near = pcf9(shadow_near, uvn, pn.z, 1.85);
        if (edge_n < 0.43 && has_near) return sh_near;

        vec3 pf = sf.xyz / sf.w;
        vec2 uvf = vec2(pf.x * 0.5 + 0.5, 0.5 - pf.y * 0.5);
        float sh_far = 1.0;
        if (uvf.x > 0.01 && uvf.x < 0.99 && uvf.y > 0.01 && uvf.y < 0.99 && pf.z >= 0.0 && pf.z <= 1.0) {
            sh_far = pcf9(shadow_far, uvf, pf.z, 2.2);
        }
        if (has_near) {
            float blend = smoothstep(0.43, 0.49, edge_n);
            return mix(sh_near, sh_far, blend);
        }
        return sh_far;
    }

    vec3 eval_brdf(vec3 N, vec3 V, vec3 L, vec3 albedo, float rough, float metal, vec3 radiance) {
        float NdotL = max(dot(N, L), 0.0);
        if (NdotL <= 0.0) return vec3(0.0);
        vec3 H = normalize(V + L);
        float NdotV = max(dot(N, V), 0.001);
        float NdotH = max(dot(N, H), 0.0);
        float HdotV = max(dot(H, V), 0.0);

        float a = rough * rough;
        float a2 = a * a;
        float denom = (NdotH * NdotH * (a2 - 1.0) + 1.0);
        float D = a2 / max(PI * denom * denom, 0.0001);

        float k = (rough + 1.0) * (rough + 1.0) / 8.0;
        float G = (NdotV / (NdotV * (1.0 - k) + k)) * (NdotL / (NdotL * (1.0 - k) + k));

        vec3 F0 = mix(vec3(0.04), albedo, metal);
        vec3 F = F0 + (1.0 - F0) * pow(1.0 - HdotV, 5.0);

        vec3 spec = (D * G * F) / max(4.0 * NdotV * NdotL, 0.001);
        vec3 kD = (1.0 - F) * (1.0 - metal);
        return (kD * albedo / PI + spec) * radiance * NdotL;
    }

    // Procedural sky/cloud/sun environment IBL reflection shared by puddles, glass & metals.
    vec3 eval_ibl(vec3 N, vec3 V, vec3 L, vec3 albedo, float rough, float metal, float golden, int weather, float time_sec) {
        float NdotV = max(dot(N, V), 0.001);
        vec3 R = reflect(-V, N);
        vec3 F0 = mix(vec3(0.04), albedo, metal);
        vec3 F = F0 + (max(vec3(1.0 - rough), F0) - F0) * pow(1.0 - NdotV, 5.0);

        vec3 sky_up  = mix(vec3(0.26, 0.44, 0.74), vec3(0.20, 0.32, 0.56), golden);
        vec3 sky_hor = mix(vec3(0.56, 0.60, 0.66), vec3(0.88, 0.54, 0.32), golden);
        vec3 gnd_col = vec3(0.14, 0.13, 0.10);
        if (weather == 1) {
            sky_up  = vec3(0.16, 0.21, 0.27);
            sky_hor = vec3(0.32, 0.38, 0.44);
            gnd_col = vec3(0.09, 0.10, 0.11);
        } else if (weather == 2) {
            sky_up  = vec3(0.03, 0.045, 0.12);
            sky_hor = vec3(0.32, 0.12, 0.08);
            gnd_col = vec3(0.025, 0.022, 0.032);
        }
        vec3 irr = (N.y >= 0.0) ? mix(sky_hor, sky_up, pow(N.y, 0.58))
                                : mix(sky_hor * 0.65, gnd_col, pow(-N.y, 0.55));
        float ibl_diff_scale = (weather == 2) ? 0.16 : ((weather == 1) ? 0.44 : 0.52);
        vec3 diff_ibl = irr * albedo * (1.0 - F) * (1.0 - metal) * ibl_diff_scale;

        // Specular environment reflection with analytical clouds & sun disk for puddles/armor/glass
        float ry = clamp(R.y, -1.0, 1.0);
        vec3 env = (ry >= 0.0) ? mix(sky_hor * 1.25, sky_up * 1.48, pow(ry, 0.45))
                               : mix(sky_hor * 0.42, gnd_col * 0.65, pow(-ry, 0.45));
        if (ry > 0.02 && rough < 0.48) {
            vec2 cuv = R.xz / (ry + 0.16) * 1.35 + vec2(time_sec * 0.012, time_sec * 0.005);
            float cld = smoothstep(0.38, 0.76, fbm2(cuv));
            vec3 cld_col = (weather == 1) ? vec3(0.45, 0.52, 0.60)
                         : (weather == 2) ? vec3(1.10, 0.44, 0.20)
                         : mix(vec3(1.20, 1.15, 1.08), vec3(1.65, 1.02, 0.58), golden);
            env = mix(env, cld_col, cld * (1.0 - rough * 1.9) * 0.78);
        }
        float r_sun = max(dot(R, L), 0.0);
        float spec_exp = mix(128.0, 6.0, rough * rough);
        float sun_vis = (weather == 1) ? 0.32 : 1.0;
        vec3 sun_s = (weather == 2) ? vec3(2.4, 0.76, 0.24)
                   : mix(vec3(1.5, 1.3, 1.0), vec3(2.3, 1.20, 0.55), golden);
        env += sun_s * pow(r_sun, spec_exp) * (1.0 - rough * 0.70) * sun_vis;
        env = mix(env, irr * 0.88, rough * rough * 0.60);
        float spec_boost = (weather == 1) ? 1.55 : 1.02;
        vec3 spec_ibl = env * F * (1.0 - rough * 0.40) * spec_boost;

        return diff_ibl + spec_ibl;
    }

    void main() {
        vec3 N0 = normalize(v_normal);
        vec3 V = normalize(eye_pos.xyz - v_world);
        vec3 L = normalize(sun_dir.xyz);
        int dbg = int(sun_dir.w + 0.5);
        int weather = int(weather_info.x + 0.5);
        float global_wet = clamp(weather_info.y, 0.0, 1.0);
        float lightning = weather_info.z;
        float time_sec = eye_pos.w;
        int mat_id = int(floor(v_color.a * 255.0 / 16.0 + 0.5));
        if (mat_id >= 15) mat_id = 0;

        float golden = clamp(1.0 - (clamp(L.y, 0.12, 1.0) - 0.20) * 1.4, 0.0, 1.0);
        float damage = clamp(v_mat.z, 0.0, 1.0);
        vec3 sample_p = (mat_id == 14) ? v_world : v_obj_pos;

        vec3 base = pow(v_color.rgb, vec3(2.2));
        float rough = v_mat.x;
        float metal = v_mat.y;
        float emissive = v_mat.w;
        float bump_str = 0.05;
        float puddle_mask = 0.0;
        vec3 albedo = base;

        if (mat_id == 14) {
            // Multi-layer AAA battlefield terrain: cracked concrete pad, stenciled target ring, tire ruts,
            // wind-rippled rain puddles, dry scrub steppe, rocky alpine ridges, and scorch craters!
            float n_macro = fbm2(v_world.xz * 0.085);
            float n_mid   = fbm2(v_world.xz * 0.45);
            float n_fine  = noise2(v_world.xz * 4.2);

            vec3 dry_grass = mix(vec3(0.14, 0.17, 0.095), vec3(0.23, 0.21, 0.12), n_macro);
            vec3 dirt_soil = mix(vec3(0.20, 0.16, 0.11), vec3(0.29, 0.23, 0.16), n_mid);
            vec3 gravel    = mix(vec3(0.24, 0.24, 0.22), vec3(0.35, 0.33, 0.29), n_fine);
            vec3 ground    = mix(dry_grass, dirt_soil, smoothstep(0.34, 0.68, n_macro * 0.7 + n_mid * 0.45));
            ground         = mix(ground, gravel, smoothstep(0.55, 0.85, n_fine) * 0.38);

            // Central reinforced concrete firing pad + weathered hazard border + tactical stenciled target ring
            float d_pad = max(abs(v_world.x), abs(v_world.z));
            float pad_mask = 1.0 - smoothstep(9.2, 11.4, d_pad + (n_mid - 0.5) * 1.1);
            vec2 pj = abs(fract(v_world.xz * 0.38) - 0.5);
            float joint = smoothstep(0.476, 0.498, max(pj.x, pj.y));
            float grime = fbm2(v_world.xz * 0.22 + vec2(4.1, -2.9));
            vec3 concrete_pad = mix(vec3(0.26, 0.26, 0.25), vec3(0.36, 0.35, 0.33), n_mid)
                              * (0.86 + 0.24 * grime) * (1.0 - joint * 0.46);
            // Yellow/black weathered hazard stripe ring at d_pad ~ 8.4m
            float stripe_band = smoothstep(8.15, 8.22, d_pad) * (1.0 - smoothstep(8.62, 8.70, d_pad));
            float diag = step(0.5, fract((v_world.x + v_world.z) * 0.85));
            vec3 hazard = mix(vec3(0.08, 0.08, 0.08), vec3(0.72, 0.48, 0.04), diag);
            concrete_pad = mix(concrete_pad, hazard, stripe_band * (0.80 - n_fine * 0.32));
            // Weathered tactical helipad staging circle + "H" stencil on the exposed front concrete apron (z = +6.4)
            vec2 heli_p = v_world.xz - vec2(0.0, 6.4);
            float heli_r = length(heli_p);
            float target_ring = smoothstep(2.75, 2.83, heli_r) * (1.0 - smoothstep(3.02, 3.10, heli_r));
            float h_left  = smoothstep(0.24, 0.17, abs(heli_p.x + 0.95)) * smoothstep(1.45, 1.36, abs(heli_p.y));
            float h_right = smoothstep(0.24, 0.17, abs(heli_p.x - 0.95)) * smoothstep(1.45, 1.36, abs(heli_p.y));
            float h_bar   = smoothstep(0.24, 0.17, abs(heli_p.y)) * smoothstep(1.02, 0.94, abs(heli_p.x));
            float h_mark  = max(target_ring, max(h_left, max(h_right, h_bar)));
            concrete_pad = mix(concrete_pad, vec3(0.76, 0.68, 0.42), h_mark * 0.62 * (1.0 - n_fine * 0.34));
            albedo = mix(ground, concrete_pad, pad_mask);

            // Tracked muddy dirt road + twin armored tire ruts along x ~ -11.5
            float road_dist = abs(v_world.x + 11.5 + sin(v_world.z * 0.08) * 1.1);
            float road_mask = (1.0 - smoothstep(2.0, 3.6, road_dist)) * (1.0 - pad_mask);
            float rut_l = exp(-pow((road_dist - 1.05) * 3.8, 2.0));
            vec3 road_col = mix(dirt_soil * 0.72, vec3(0.11, 0.09, 0.07), rut_l * 0.62);
            albedo = mix(albedo, road_col, road_mask * 0.82);
            float oil_d = length(v_world.xz - vec2(-11.5, 13.5));
            float oil_m = (1.0 - smoothstep(0.8, 2.6, oil_d)) * (0.6 + 0.4 * n_mid);
            albedo *= (1.0 - oil_m * 0.45);

            // Outer rolling alpine valley: olive woodland steppe, warm meadow grass & stratified cliff rock
            float slope = clamp(1.0 - N0.y, 0.0, 1.0);
            vec3 cliff_rock  = mix(vec3(0.14, 0.14, 0.14), vec3(0.28, 0.25, 0.22), n_mid);
            vec3 pine_floor  = mix(vec3(0.05, 0.08, 0.04), vec3(0.11, 0.14, 0.06), n_fine);
            vec3 ochre_grass = mix(vec3(0.13, 0.15, 0.075), vec3(0.23, 0.19, 0.10), n_macro);
            float outer_m = smoothstep(33.0, 43.0, d_pad);
            vec3 hill_col = mix(ochre_grass, pine_floor, smoothstep(0.42, 0.70, fbm2(v_world.xz * 0.045)));
            hill_col = mix(hill_col, cliff_rock, smoothstep(0.06, 0.22, slope) * 0.90);
            albedo = mix(albedo, hill_col, outer_m);

            // Deformed blast craters: displaced orange-brown subsoil rim + charred black carbon core
            float crater_d = clamp(-v_world.y * 1.1, 0.0, 1.0);
            vec3 subsoil = mix(vec3(0.22, 0.14, 0.08), vec3(0.12, 0.09, 0.06), n_fine);
            albedo = mix(albedo, subsoil, clamp(crater_d * 1.2 + damage * 0.5, 0.0, 1.0));
            float char_mask = smoothstep(0.22, 0.88, damage * (0.82 + 0.35 * n_mid));
            albedo = mix(albedo, vec3(0.020, 0.018, 0.016), char_mask * 0.94);

            // Frostbite wet puddles: dark damp concrete halo + mirror-crisp sky/cloud/sun reflections!
            float pn = fbm2(v_world.xz * 0.24 + vec2(2.3, -1.7));
            float p_lo = mix(0.55, 0.26, global_wet);
            float p_hi = mix(0.66, 0.40, global_wet);
            float area_m = clamp(pad_mask + road_mask * 0.6 + global_wet * (1.0 - outer_m) * 0.75, 0.0, 1.0);
            float puddle = smoothstep(p_lo, p_hi, pn) * area_m * (1.0 - damage * 0.7) * (1.0 - crater_d);
            float damp_ring = smoothstep(p_lo - 0.09, p_lo, pn) * area_m * (1.0 - damage * 0.6);
            puddle_mask = clamp(puddle, 0.0, 1.0);
            albedo *= (1.0 - damp_ring * 0.28 - puddle_mask * 0.26);
            rough = mix(mix(0.88, 0.96, char_mask) - pad_mask * 0.08 + (n_fine - 0.5) * 0.08 - oil_m * 0.35,
                        0.03, puddle_mask);
            bump_str = mix(0.082, 0.003, puddle_mask);
        } else if (mat_id == 1) {
            // Running-bond brick masonry with deep mortar seams, weathered rain streaks & ground moss
            vec2 uv = (abs(N0.x) > 0.65) ? sample_p.zy : (abs(N0.y) > 0.65 ? sample_p.xz : sample_p.xy);
            vec2 br = brick_pattern(uv);
            float b_var = 0.72 + br.y * 0.48;
            vec3 brick_col = base * vec3(b_var, b_var * (0.90 + 0.16 * hash21(uv * 2.0)), b_var * 0.85);
            vec3 mortar = vec3(0.30, 0.28, 0.25) * (0.82 + 0.32 * noise3(sample_p * 12.0));
            albedo = mix(mortar, brick_col, br.x);
            float streak = fbm2(vec2(uv.x * 2.6, uv.y * 0.45));
            albedo *= (0.86 + 0.20 * streak);
            float damp = smoothstep(1.3, 0.0, v_world.y) * 0.30;
            albedo *= (1.0 - damp);
            rough = mix(0.96, 0.76 + br.y * 0.14, br.x) - damp * 0.18;
            bump_str = 0.085;
        } else if (mat_id == 2) {
            // Brushed structural steel / weapon gunmetal with anisotropic wear & metallic sheen
            float n = noise3(sample_p * 18.0);
            float fine = noise3(sample_p * 52.0);
            albedo = base * (0.82 + 0.26 * n + 0.08 * fine);
            vec3 a = abs(v_local);
            float edge_w = smoothstep(0.88, 0.98, max(max(min(a.x, a.y), min(a.y, a.z)), min(a.x, a.z)));
            albedo = mix(albedo, vec3(0.58, 0.60, 0.63), edge_w * 0.38);
            rough = clamp(rough + (n - 0.5) * 0.18 - edge_w * 0.14, 0.15, 0.62);
            metal = clamp(metal, 0.78, 0.97);
            bump_str = 0.038;
        } else if (mat_id == 3) {
            // Military wooden crates with plank seams & dark steel corner brackets
            vec2 uv = (abs(N0.y) > 0.7) ? sample_p.xz : ((abs(N0.x) > 0.7) ? sample_p.zy : sample_p.xy);
            float grain = noise2(vec2(uv.x * 3.5, uv.y * 28.0));
            float plank = smoothstep(0.0, 0.07, fract(uv.y * 5.2)) * smoothstep(1.0, 0.93, fract(uv.y * 5.2));
            albedo = base * (0.76 + 0.36 * grain) * mix(0.42, 1.0, plank);
            vec3 a = abs(v_local);
            float frame = smoothstep(0.84, 0.92, max(max(min(a.x, a.y), min(a.y, a.z)), min(a.x, a.z)));
            albedo = mix(albedo, vec3(0.11, 0.12, 0.11), frame * 0.78);
            rough = mix(0.86, 0.40, frame);
            metal = mix(0.0, 0.68, frame);
            bump_str = 0.060;
        } else if (mat_id == 4) {
            // Corrugated red explosive fuel barrel with yellow/black diagonal hazard belt & metallic chimes
            float band = smoothstep(0.24, 0.21, abs(v_local.y));
            float ang = atan(v_local.z, v_local.x);
            float stripe = step(0.5, fract((ang * 1.9 + v_local.y * 3.0)));
            vec3 haz = mix(vec3(0.04, 0.04, 0.04), vec3(0.88, 0.62, 0.04), stripe);
            float wear = noise3(sample_p * 12.0);
            albedo = mix(base * (0.86 + 0.24 * wear), haz, band);
            float chime = smoothstep(0.88, 0.96, abs(v_local.y));
            albedo = mix(albedo, vec3(0.55, 0.57, 0.60), chime * 0.58);
            rough = clamp(0.30 + wear * 0.16 - chime * 0.12, 0.15, 0.65);
            metal = mix(0.54, 0.88, chime);
            bump_str = 0.068;
        } else if (mat_id == 5) {
            // Military armored vehicle hull: NATO weathered olive camo, chipped gunmetal edges, mud splatter
            float camo = fbm2(sample_p.xz * 1.1 + sample_p.y * 0.7);
            vec3 dark_pat = base * vec3(0.65, 0.70, 0.60);
            albedo = mix(base, dark_pat, smoothstep(0.45, 0.65, camo) * 0.45);
            vec3 a = abs(v_local);
            float edge_w = smoothstep(0.86, 0.97, max(max(min(a.x, a.y), min(a.y, a.z)), min(a.x, a.z)));
            albedo = mix(albedo, vec3(0.46, 0.48, 0.50), edge_w * 0.55);
            float mud = smoothstep(1.35, 0.35, v_world.y) * smoothstep(0.42, 0.78, noise3(v_world * 3.5));
            albedo = mix(albedo, vec3(0.15, 0.12, 0.085), mud * 0.70);
            rough = clamp(mix(rough, 0.26, edge_w * 0.5) + mud * 0.32, 0.18, 0.94);
            metal = clamp(mix(metal, 0.88, edge_w * 0.6) * (1.0 - mud * 0.8), 0.05, 0.92);
            bump_str = 0.036;
        } else if (mat_id == 6) {
            // Lugged armored tires + metallic recessed wheel hubs & lug bolts
            if (abs(v_local.y) > 0.92) {
                float r = length(v_local.xz);
                float is_rim = 1.0 - smoothstep(0.55, 0.60, r);
                float bolts = smoothstep(0.30, 0.34, r) * (1.0 - smoothstep(0.40, 0.44, r))
                            * step(0.68, sin(atan(v_local.z, v_local.x) * 6.0));
                vec3 rim_col = mix(vec3(0.24, 0.27, 0.22), vec3(0.58, 0.60, 0.58), bolts);
                albedo = mix(base, rim_col, is_rim);
                rough = mix(0.88, 0.34, is_rim);
                metal = mix(0.04, 0.84, is_rim);
            } else {
                float dust = smoothstep(0.48, 0.88, noise3(sample_p * 8.0)) * 0.36;
                albedo = mix(base, vec3(0.20, 0.17, 0.12), dust);
                rough = 0.90;
                metal = 0.02;
            }
            bump_str = 0.065;
        } else if (mat_id == 7) {
            // Reflective armored optics / scope lens / glass
            albedo = base;
            rough = 0.05;
            metal = 0.15;
            bump_str = 0.0;
        } else if (mat_id == 8) {
            // Burlap tactical sandbags with stitched seam darkening & cloth fibers
            float n = noise3(sample_p * 18.0);
            float seam_d = smoothstep(0.12, 0.0, abs(fract(v_local.y * 1.5) - 0.5));
            albedo = base * (0.80 + 0.32 * n) * (1.0 - seam_d * 0.22);
            rough = 0.95;
            metal = 0.0;
            bump_str = 0.068;
        } else if (mat_id == 9) {
            // Organic conifer pine needles & battlefield grass tufts (internal canopy AO + rich needle hues)
            float n1 = noise3(sample_p * 6.5);
            float n2 = noise3(sample_p * 24.0);
            float tip_ao = smoothstep(-0.95, 0.85, v_local.y) * 0.45 + 0.55;
            vec3 deep_pine = base * vec3(0.52, 0.62, 0.54);
            vec3 tip_pine  = base * vec3(1.18, 1.24, 0.96);
            albedo = mix(deep_pine, tip_pine, clamp(n1 * 0.65 + n2 * 0.35, 0.0, 1.0)) * tip_ao;
            rough = 0.86;
            metal = 0.0;
            bump_str = 0.11;
        } else if (mat_id == 10) {
            // Smooth oiled Russian walnut gunstock grain (longitudinal fibers along local Y, satin varnish)
            float ang = atan(v_local.z, v_local.x);
            float streak = sin(ang * 14.0 + fbm2(vec2(v_local.y * 2.4, ang * 1.8)) * 2.1) * 0.5 + 0.5;
            float pores = noise2(vec2(v_local.y * 22.0, ang * 8.0));
            albedo = mix(base * 0.62, base * 1.15, streak) * (0.92 + 0.14 * pores);
            rough = clamp(0.46 + (1.0 - streak) * 0.14, 0.38, 0.64);
            metal = 0.02;
            bump_str = 0.012;
        } else if (mat_id == 11) {
            // Deep corrugated ISO shipping container steel with bold vertical ribs, stencil stripe & rust wear
            vec2 uv = (abs(N0.x) > 0.65) ? sample_p.zy : (abs(N0.y) > 0.65 ? sample_p.xz : sample_p.xy);
            float rib = smoothstep(-0.32, 0.32, sin(uv.x * 16.0));
            float rust = smoothstep(0.62, 0.88, fbm2(sample_p.xz * 1.8 + sample_p.y * 1.4)) * smoothstep(1.6, 0.05, v_world.y);
            albedo = base * (0.68 + 0.42 * rib);
            // Crisp painted white tactical cargo stripe near top rail
            float stripe = smoothstep(0.55, 0.62, v_local.y) * (1.0 - smoothstep(0.70, 0.76, v_local.y)) * (1.0 - abs(N0.y));
            albedo = mix(albedo, vec3(0.76, 0.75, 0.70), stripe * 0.65);
            albedo = mix(albedo, vec3(0.24, 0.10, 0.04), rust * 0.65);
            rough = mix(0.42, 0.86, rust);
            metal = mix(0.62, 0.18, rust);
            bump_str = 0.105;
        } else if (mat_id == 12) {
            // Stratified alpine granite boulders with sunlit olive moss on upward faces
            float st = fbm2(sample_p.xz * 0.8 + sample_p.y * 1.6);
            float fine = noise3(sample_p * 12.0);
            vec3 rock = mix(base * 0.65, base * 1.25, st) * (0.85 + 0.25 * fine);
            float moss = smoothstep(0.52, 0.82, N0.y) * smoothstep(0.35, 0.72, fbm2(v_world.xz * 0.9));
            albedo = mix(rock, vec3(0.11, 0.16, 0.07), moss * 0.65);
            rough = 0.92;
            metal = 0.02;
            bump_str = 0.095;
        } else {
            // Reinforced concrete: formwork panels, rainwater runoff streaks, tie-rod dimples, damp base
            vec2 uv = (abs(N0.y) > 0.7) ? sample_p.xz : ((abs(N0.x) > 0.7) ? sample_p.zy : sample_p.xy);
            float stain = fbm2(vec2(uv.x * 1.6, uv.y * 0.30));
            float grain = noise3(sample_p * 6.5) * 0.16 + noise3(sample_p * 18.0) * 0.09;
            vec2 form = abs(fract(uv * 0.65) - 0.5);
            float seam = smoothstep(0.47, 0.498, max(form.x, form.y));
            vec2 fcell = fract(uv * 0.65) - 0.5;
            float tie = 1.0 - smoothstep(0.03, 0.055, length(abs(fcell) - vec2(0.28)));
            albedo = base * (0.84 + grain - stain * 0.18) * (1.0 - seam * 0.28 - tie * 0.38);
            float damp = smoothstep(1.2, 0.0, v_world.y) * 0.30;
            albedo *= (1.0 - damp);
            rough = clamp(rough + (grain - 0.12) * 0.25 - damp * 0.18, 0.45, 0.96);
            bump_str = 0.062;
        }

        // Apply data-driven GPU MaterialTable overrides (supports live `.kmat` hot-reload!)
        int m_idx = clamp(mat_id, 0, 15) * 3;
        vec4 m_ar  = mat_data[m_idx + 0];
        vec4 m_mb  = mat_data[m_idx + 1];
        vec4 m_sss = mat_data[m_idx + 2];
        albedo *= m_ar.rgb;
        bump_str *= (m_mb.y / max(bump_str, 0.001)) * 0.5 + 0.5;

        // World-space Deferred-style Decal Projection (bullet holes, blast scorch marks, oil stains on ANY surface!)
        int dcount = min(int(decal_info.x + 0.5), 128);
        float decal_vis = 0.0;
        for (int di = 0; di < dcount; di++) {
            vec4 dp = decal_data[di * 2 + 0];
            if (dp.w <= 0.001) continue;
            vec3 off = v_world - dp.xyz;
            float dist2 = dot(off, off);
            if (dist2 >= dp.w * dp.w) continue;
            vec4 dn = decal_data[di * 2 + 1];
            float align = dot(N0, normalize(dn.xyz));
            if (align < 0.25) continue;
            float r = sqrt(dist2) / dp.w;
            float dk = dn.w;
            float n_edge = noise3(v_world * 11.0);
            if (dk < 0.5) {
                // Bullet impact crater + cracked concrete dust halo
                float hole = smoothstep(0.42, 0.16, r + (n_edge - 0.5) * 0.18);
                float halo = smoothstep(0.95, 0.35, r) * (1.0 - hole);
                albedo = mix(albedo, vec3(0.03, 0.03, 0.03), hole * 0.92);
                albedo = mix(albedo, albedo * 0.62 + vec3(0.18, 0.17, 0.15), halo * 0.55);
                rough = mix(rough, 0.96, max(hole, halo * 0.5));
                decal_vis = max(decal_vis, max(hole, halo));
            } else if (dk < 1.5) {
                // Charred blast scorch mark projected onto walls, pillars, containers & vehicles
                float scorch = smoothstep(1.0, 0.12, r + (n_edge - 0.5) * 0.38) * smoothstep(0.25, 0.65, align);
                albedo = mix(albedo, vec3(0.025, 0.020, 0.018), scorch * 0.86);
                rough = mix(rough, 0.96, scorch * 0.8);
                decal_vis = max(decal_vis, scorch);
            } else {
                // Glossy dark oil / tire track stain
                float stain = smoothstep(1.0, 0.2, r + (n_edge - 0.5) * 0.25);
                albedo *= (1.0 - stain * 0.58);
                rough = mix(rough, 0.12, stain * 0.75);
                decal_vis = max(decal_vis, stain);
            }
        }

        // Global weather wetness (Storm mode slicks structures; unpaved terrain stays damp matte unless standing puddle!)
        if (global_wet > 0.01 && mat_id != 7 && mat_id != 9) {
            float exp_wet = global_wet * (0.45 + 0.55 * clamp(N0.y * 0.5 + 0.5, 0.0, 1.0));
            albedo *= mix(1.0, 0.72, exp_wet);
            if (mat_id == 14) {
                // Only standing puddles are mirror-smooth; wet dirt/grass stays matte >= 0.48 (zero tin-foil sparkle!)
                float min_t_r = mix(0.48, 0.03, puddle_mask);
                rough = mix(rough, max(min_t_r, rough * mix(0.62, 0.25, puddle_mask)), exp_wet);
            } else {
                rough = mix(rough, max(0.14, rough * 0.34), exp_wet);
            }
        }

        // Structural damage charring & fractured rebar/soot on non-terrain bodies
        if (mat_id != 14 && damage > 0.01) {
            float crack = smoothstep(0.58 - damage * 0.28, 0.74 - damage * 0.22, noise3(sample_p * 6.2));
            albedo = mix(albedo, albedo * vec3(0.14, 0.12, 0.11), damage * 0.72 + crack * damage * 0.55);
            rough = clamp(rough + damage * 0.18, 0.08, 0.98);
            metal = clamp(metal * (1.0 - damage * 0.55), 0.0, 1.0);
        }

        // Subtle beveled edge AO on block meshes (excluded for terrain, tires, glass, foliage, gunwood, rock)
        if (mat_id != 14 && mat_id != 6 && mat_id != 7 && mat_id != 9 && mat_id != 10 && mat_id != 12) {
            vec3 a = abs(v_local);
            float across = max(max(min(a.x, a.y), min(a.y, a.z)), min(a.x, a.z));
            float edge = 1.0 - 0.22 * smoothstep(0.88, 1.0, across);
            albedo *= edge;
        }

        // Distance-fade procedural bump so distant alpine hills stay silky smooth (zero stipple noise!)
        float cam_dist = length(eye_pos.xyz - v_world);
        float bump_fade = (mat_id == 14) ? (1.0 - smoothstep(26.0, 82.0, cam_dist))
                                         : (1.0 - smoothstep(42.0, 110.0, cam_dist));
        vec3 N = perturb_normal(N0, sample_p, v_local, mat_id, damage, bump_str * bump_fade);
        // Flatten puddle normals cleanly to world-up + gentle low-frequency rain ripples (eliminates noisy sparkle!)
        if (puddle_mask > 0.03) {
            float rip = sin(v_world.x * 6.5 + time_sec * 3.8) * cos(v_world.z * 6.5 - time_sec * 3.2);
            float r_amp = (weather == 1) ? 0.010 : 0.004;
            vec3 flat_n = normalize(vec3(rip * r_amp, 1.0, -rip * r_amp));
            N = normalize(mix(N, flat_n, clamp(puddle_mask * 0.96, 0.0, 0.98)));
        }
        // Kaplanyan/Frostbite Geometric Specular Anti-Aliasing: kills white wet pixel-sparkling fireflies!
        vec3 dndu = dFdx(N);
        vec3 dndv = dFdy(N);
        float n_var = clamp(dot(dndu, dndu) + dot(dndv, dndv), 0.0, 0.5);
        float min_r = (mat_id == 7 || puddle_mask > 0.25) ? 0.04 : 0.22;
        rough = clamp(sqrt(rough * rough + n_var * 0.55), min_r, 0.98);
        float shadow = sample_csm(v_shadow_near, v_shadow_far);

        if (dbg == 1) { out_hdr = vec4(albedo, 1.0); return; }
        if (dbg == 2) { out_hdr = vec4(N * 0.5 + 0.5, 1.0); return; }
        if (dbg == 3) { out_hdr = vec4(vec3(shadow), 1.0); return; }
        vec3 gi_bounce = sample_gi_probes(v_world) * decal_info.y;
        if (dbg == 6) {
            vec3 hemi_vis = mix(vec3(1.15, 0.78, 0.48), vec3(0.55, 0.88, 1.35), N.y * 0.5 + 0.5);
            out_hdr = vec4(gi_bounce * hemi_vis * 1.45, 1.0);
            return;
        }
        if (dbg == 7) { out_hdr = vec4(mix(albedo * 0.25, vec3(1.2, 0.35, 0.12), decal_vis), 1.0); return; }

        // Weather-calibrated direct sun + lightning flash + sky/cloud/sun IBL + 3D Irradiance Probe GI!
        vec3 sun_col = mix(vec3(4.2, 3.8, 3.3), vec3(5.0, 3.25, 1.88), golden);
        if (weather == 1) sun_col = vec3(0.85, 0.98, 1.15) + vec3(3.8, 4.4, 5.6) * lightning;
        else if (weather == 2) sun_col = vec3(1.25, 0.42, 0.16);

        vec3 color = eval_brdf(N, V, L, albedo, rough, metal, sun_col * shadow);
        color += eval_ibl(N, V, L, albedo, rough, metal, golden, weather, time_sec);
        color += gi_bounce * albedo * (1.0 - metal) * 0.72;

        // Backlit subsurface scattering translucency on alpine pine needles & scrub grass!
        if (mat_id == 9) {
            float back = pow(max(dot(-V, L), 0.0), 3.0);
            float rim  = pow(1.0 - max(dot(N, V), 0.0), 2.2);
            color += albedo * sun_col * (back * m_sss.x + rim * 0.14) * (0.35 + 0.65 * shadow);
        }

        // Up to 64 Simultaneous Dynamic Point & Spot Lights from GPU SSBO (explosions, RPG, floodlights, IFV headlights!)
        int lcount = min(int(weather_info.w + 0.5), 64);
        for (int i = 0; i < lcount; i++) {
            vec4 l_pr = light_data[i * 3 + 0];
            vec4 l_ck = light_data[i * 3 + 1];
            vec4 l_dc = light_data[i * 3 + 2];
            float lkind = l_ck.w;
            if (lkind < 0.5) continue;
            vec3 to_l = l_pr.xyz - v_world;
            float d = length(to_l);
            float r = max(l_pr.w, 1.0);
            if (d >= r) continue;
            vec3 ld = to_l / max(d, 0.001);
            float att = pow(1.0 - d / r, 1.6) / (1.0 + d * d * ((lkind > 1.5) ? 0.011 : 0.055));
            if (lkind > 1.5) {
                float cone = smoothstep(l_dc.w, min(0.98, l_dc.w + 0.35),
                                        dot(-ld, normalize(l_dc.xyz)));
                att *= cone;
            }
            if (att > 0.001) {
                color += eval_brdf(N, V, ld, albedo, rough, metal, l_ck.rgb * att);
            }
        }

        color += albedo * emissive * 6.0;

        // Aerial perspective height fog matched to active weather horizon
        vec3 ray = v_world - eye_pos.xyz;
        float dist = length(ray);
        float height_factor = exp(-max(0.0, v_world.y) * 0.075);
        float fog = 1.0 - exp(-dist * haze.w * (0.48 + 0.80 * height_factor));
        float sun_mie = pow(max(dot(ray / max(dist, 0.001), L), 0.0), 6.0);
        vec3 hor_col = mix(vec3(0.58, 0.66, 0.76), vec3(0.90, 0.58, 0.36), golden * 0.85);
        vec3 mie_col = mix(vec3(0.45, 0.36, 0.24), vec3(0.80, 0.42, 0.18), golden);
        if (weather == 1) { hor_col = vec3(0.24, 0.29, 0.34); mie_col = vec3(0.14, 0.18, 0.22); }
        else if (weather == 2) { hor_col = vec3(0.55, 0.24, 0.16); mie_col = vec3(0.95, 0.34, 0.14); }
        vec3 fog_col = hor_col + mie_col * sun_mie * 0.55;
        color = mix(color, fog_col, clamp(fog, 0.0, 0.88));
        out_hdr = vec4(color, 1.0);
    }
""";

// --- Volumetric FBM Fireballs, Lit Smoke Plumes & Shockwave Particles --------

let PART_VS = """
    layout(location = 0) in vec2 a_corner;
    layout(location = 1) in vec4 i_pos_size;
    layout(location = 2) in vec4 i_color;
    layout(location = 3) in vec4 i_extra;
    layout(set = 1, binding = 0) uniform Part {
        mat4 view_proj;
        vec4 cam_right;
        vec4 cam_up;
        vec4 sun_dir;
    };
    layout(location = 0) out vec2 v_uv;
    layout(location = 1) out vec4 v_color;
    layout(location = 2) out vec4 v_extra;
    void main() {
        float kind = i_extra.x;
        vec3 world;
        if (kind > 3.5 && kind < 4.5) {
            // Kind 4: horizontal expanding ground shockwave dust/pressure ring!
            world = i_pos_size.xyz + vec3(a_corner.x * i_pos_size.w, 0.0, a_corner.y * i_pos_size.w);
        } else {
            // Rotate billboard slightly by per-particle seed for organic cloud silhouette
            float ang = i_extra.y * 6.283185 + i_extra.z * 0.8;
            float ca = cos(ang), sa = sin(ang);
            vec2 rc = vec2(a_corner.x * ca - a_corner.y * sa, a_corner.x * sa + a_corner.y * ca);
            world = i_pos_size.xyz
                  + cam_right.xyz * (rc.x * i_pos_size.w)
                  + cam_up.xyz    * (rc.y * i_pos_size.w);
        }
        v_uv = a_corner;
        v_color = i_color;
        v_extra = i_extra;
        gl_Position = view_proj * vec4(world, 1.0);
    }
""";

let PART_FS = """
    layout(location = 0) in vec2 v_uv;
    layout(location = 1) in vec4 v_color;
    layout(location = 2) in vec4 v_extra;
    layout(location = 0) out vec4 out_hdr;

    float hash21(vec2 p) {
        p = fract(p * vec2(127.1, 311.7));
        p += dot(p, p + 34.12);
        return fract(p.x * p.y);
    }

    float noise2(vec2 p) {
        vec2 i = floor(p);
        vec2 f = fract(p);
        f = f * f * (3.0 - 2.0 * f);
        return mix(mix(hash21(i), hash21(i + vec2(1, 0)), f.x),
                   mix(hash21(i + vec2(0, 1)), hash21(i + vec2(1, 1)), f.x), f.y);
    }

    float fbm2(vec2 p) {
        float v = 0.0;
        float a = 0.5;
        for (int i = 0; i < 4; i++) {
            v += a * noise2(p);
            p = p * 2.05 + vec2(7.3, 19.1);
            a *= 0.5;
        }
        return v;
    }

    void main() {
        float r2 = dot(v_uv, v_uv);
        if (r2 > 1.0) discard;
        float r = sqrt(r2);
        int kind = int(v_extra.x + 0.5);
        float seed = v_extra.y;
        float age_n = v_extra.z;

        if (kind == 0) {
            // Turbulent incandescent Frostbite fireball core with smooth radial quad-edge fade (zero clipped borders!)
            float n = fbm2(v_uv * 2.6 + vec2(seed * 9.3, -age_n * 3.5));
            float edge_fade = smoothstep(1.0, 0.68, r);
            float mask = smoothstep(0.95, 0.18, r + (n - 0.5) * 0.45) * edge_fade;
            float core = smoothstep(0.68, 0.05, r + (n - 0.5) * 0.35) * edge_fade;
            vec3 flame = mix(vec3(1.6, 0.28, 0.04), vec3(6.5, 2.8, 0.45), core);
            flame = mix(flame, vec3(12.0, 9.5, 5.0), smoothstep(0.45, 0.95, core * (1.0 - age_n)));
            out_hdr = vec4(flame * v_color.rgb * 0.35, v_color.a * mask);
            return;
        }
        if (kind == 1) {
            // Crisp velocity-stretched hot spark / ember streak
            float core = pow(max(1.0 - r2, 0.0), 2.2);
            out_hdr = vec4(v_color.rgb * (0.7 + 0.8 * core), v_color.a * core);
            return;
        }
        if (kind == 4) {
            // Soft dusty FBM-eroded ground blast pressure wave (never a crisp white hula-hoop!)
            float dust = fbm2(v_uv * 3.8 + vec2(seed * 7.1, age_n * 1.2));
            float ring = exp(-pow((r - 0.68 + (dust - 0.5) * 0.22) * 4.8, 2.0));
            float fade_out = smoothstep(1.0, 0.72, r);
            out_hdr = vec4(v_color.rgb * (0.75 + 0.35 * dust), v_color.a * ring * fade_out * (0.45 + 0.55 * dust));
            return;
        }
        // Soft volumetric floodlight cone halo in Dusk/Storm (kind == 5)
        if (kind == 5) {
            float soft = pow(max(1.0 - r2, 0.0), 1.8);
            out_hdr = vec4(v_color.rgb, v_color.a * soft);
            return;
        }
        // Kind 2 & 3: Opaque billowing 3D-shaded volcanic soot smoke & concrete dust plumes
        float n = fbm2(v_uv * 2.5 + vec2(seed * 13.7, seed * 5.1 - age_n * 1.1));
        float shape = smoothstep(0.96, 0.20, r + (n - 0.5) * 0.52) * smoothstep(1.0, 0.68, r);
        if (shape < 0.01) discard;
        // Directional top-sunlit highlight + deep self-shadowed soot belly + warm blast under-glow
        float sun_lit = clamp(0.36 + v_uv.y * 0.44 - v_uv.x * 0.22 + (n - 0.5) * 0.50, 0.10, 1.25);
        vec3 col = v_color.rgb * sun_lit;
        if (kind == 2 && age_n < 0.42) {
            float glow = (1.0 - age_n / 0.42) * smoothstep(0.45, -0.65, v_uv.y);
            col += vec3(2.2, 0.68, 0.14) * glow * 0.65;
        }
        out_hdr = vec4(col, v_color.a * shape);
    }
""";

// --- 16-Tap Half-Res SSAO + Depth-Aware Bilateral Blur + ACES Filmic Post ----

let SSAO_FS = """
    layout(location = 0) in vec2 v_uv;
    layout(location = 0) out vec4 out_ao;
    layout(set = 2, binding = 0) uniform sampler2D depth_tex;
    layout(set = 3, binding = 0) uniform Ssao { vec4 params; };

    float linear_depth(float d) {
        float n = params.z;
        float f = params.w;
        return (n * f) / max(f - d * (f - n), 0.0001);
    }

    void main() {
        float d0 = texture(depth_tex, v_uv).r;
        if (d0 >= 0.9999) { out_ao = vec4(1.0); return; }
        float z0 = linear_depth(d0);
        // Interleaved Gradient Noise (IGN) eliminates salt-and-pepper SSAO stippling on hills!
        float angle = fract(52.9829189 * fract(dot(gl_FragCoord.xy, vec2(0.06711056, 0.00583715)))) * 6.283185;
        float ca = cos(angle), sa = sin(angle);
        mat2 rot = mat2(ca, -sa, sa, ca);

        const vec2 taps[16] = vec2[16](
            vec2( 0.28,  0.00), vec2(-0.28,  0.00), vec2( 0.00,  0.28), vec2( 0.00, -0.28),
            vec2( 0.44,  0.44), vec2(-0.44,  0.44), vec2( 0.44, -0.44), vec2(-0.44, -0.44),
            vec2( 0.85,  0.22), vec2(-0.85, -0.22), vec2( 0.22, -0.85), vec2(-0.22,  0.85),
            vec2( 0.96, -0.28), vec2(-0.96,  0.28), vec2(-0.28, -0.96), vec2( 0.28,  0.96)
        );
        float occ = 0.0;
        float radius_px = clamp(28.0 / max(z0 * 0.09, 0.50), 4.5, 30.0);
        for (int i = 0; i < 16; i++) {
            vec2 suv = clamp(v_uv + (rot * taps[i]) * params.xy * radius_px, vec2(0.001), vec2(0.999));
            float zs = linear_depth(texture(depth_tex, suv).r);
            float diff = z0 - zs;
            if (diff > 0.025 && diff < 2.2) {
                occ += smoothstep(2.2, 0.025, diff);
            }
        }
        // Fade SSAO gracefully at distant hills (> 95m) so fogged mountains stay silky clean
        float dist_fade = 1.0 - smoothstep(65.0, 125.0, z0);
        float ao = clamp(1.0 - (occ / 16.0) * 1.48 * dist_fade, 0.16, 1.0);
        out_ao = vec4(ao, d0, 0.0, 1.0);
    }
""";

let SSAO_BLUR_FS = """
    layout(location = 0) in vec2 v_uv;
    layout(location = 0) out vec4 out_ao;
    layout(set = 2, binding = 0) uniform sampler2D src_tex;
    layout(set = 3, binding = 0) uniform Blur { vec4 texel_dir; };
    void main() {
        vec2 c0 = texture(src_tex, v_uv).rg;
        float d0 = c0.g;
        float sum = c0.r * 0.24;
        float wsum = 0.24;
        const float offs[6] = float[6](-3.0, -2.0, -1.0, 1.0, 2.0, 3.0);
        const float wts[6]  = float[6](0.06, 0.12, 0.20, 0.20, 0.12, 0.06);
        for (int i = 0; i < 6; i++) {
            vec2 s = texture(src_tex, clamp(v_uv + texel_dir.xy * offs[i], vec2(0.001), vec2(0.999))).rg;
            float edge = exp(-abs(s.g - d0) * 520.0);
            float w = wts[i] * edge;
            sum += s.r * w;
            wsum += w;
        }
        out_ao = vec4(sum / max(wsum, 0.001), d0, 0.0, 1.0);
    }
""";

let BLOOM_EXTRACT_FS = """
    layout(location = 0) in vec2 v_uv;
    layout(location = 0) out vec4 out_bloom;
    layout(set = 2, binding = 0) uniform sampler2D hdr_tex;
    layout(set = 3, binding = 0) uniform Blur { vec4 texel_dir; };
    void main() {
        vec3 c = texture(hdr_tex, v_uv).rgb;
        float luma = dot(c, vec3(0.2126, 0.7152, 0.0722));
        float soft = clamp(luma - texel_dir.z + 0.25, 0.0, 0.5);
        soft = soft * soft / 1.0;
        float contrib = max(luma - texel_dir.z, soft) / max(luma, 0.001);
        out_bloom = vec4(c * contrib, 1.0);
    }
""";

let BLOOM_BLUR_FS = """
    layout(location = 0) in vec2 v_uv;
    layout(location = 0) out vec4 out_bloom;
    layout(set = 2, binding = 0) uniform sampler2D src_tex;
    layout(set = 3, binding = 0) uniform Blur { vec4 texel_dir; };
    void main() {
        vec2 step_uv = texel_dir.xy;
        vec3 sum = texture(src_tex, v_uv).rgb * 0.227027;
        sum += texture(src_tex, v_uv + step_uv * 1.3846).rgb * 0.316216;
        sum += texture(src_tex, v_uv - step_uv * 1.3846).rgb * 0.316216;
        sum += texture(src_tex, v_uv + step_uv * 3.2308).rgb * 0.070270;
        sum += texture(src_tex, v_uv - step_uv * 3.2308).rgb * 0.070270;
        out_bloom = vec4(sum, 1.0);
    }
""";

let TAA_FS = """
    layout(location = 0) in vec2 v_uv;
    layout(location = 0) out vec4 out_taa;
    layout(set = 2, binding = 0) uniform sampler2D curr_tex;
    layout(set = 2, binding = 1) uniform sampler2D hist_tex;
    layout(set = 2, binding = 2) uniform sampler2D depth_tex;
    layout(set = 3, binding = 0) uniform Taa {
        mat4 prev_view_proj;
        vec4 cam_fwd;   // xyz: fwd, w: tan_half_fov
        vec4 cam_right; // xyz: right, w: aspect
        vec4 cam_up;    // xyz: up, w: blend_alpha
        vec4 eye_pos;   // xyz: eye, w: enable_flag
        vec4 screen_px; // x: 1/w, y: 1/h, z: near, w: far
    };

    vec3 rgb_to_ycocg(vec3 c) {
        return vec3(
             0.25 * c.r + 0.50 * c.g + 0.25 * c.b,
             0.50 * c.r              - 0.50 * c.b,
            -0.25 * c.r + 0.50 * c.g - 0.25 * c.b
        );
    }

    vec3 ycocg_to_rgb(vec3 c) {
        return vec3(
            c.x + c.y - c.z,
            c.x + c.z,
            c.x - c.y - c.z
        );
    }

    void main() {
        vec3 curr = texture(curr_tex, v_uv).rgb;
        if (eye_pos.w < 0.5) {
            out_taa = vec4(curr, 1.0);
            return;
        }
        float d = texture(depth_tex, v_uv).r;
        float near_z = screen_px.z;
        float far_z = screen_px.w;
        float z_lin = (d >= 0.9999) ? (far_z * 0.95) : (near_z * far_z) / max(far_z - d * (far_z - near_z), 0.0001);
        vec2 ndc = vec2(v_uv.x * 2.0 - 1.0, 1.0 - v_uv.y * 2.0);
        vec3 ray = cam_fwd.xyz + cam_right.xyz * (ndc.x * cam_right.w * cam_fwd.w) + cam_up.xyz * (ndc.y * cam_fwd.w);
        vec3 wpos = eye_pos.xyz + ray * z_lin;
        vec4 pclip = prev_view_proj * vec4(wpos, 1.0);
        vec2 pndc = pclip.xy / max(pclip.w, 0.0001);
        vec2 puv = vec2(pndc.x * 0.5 + 0.5, 0.5 - pndc.y * 0.5);

        if (pclip.w <= 0.0 || puv.x < 0.002 || puv.x > 0.998 || puv.y < 0.002 || puv.y > 0.998) {
            out_taa = vec4(curr, 1.0);
            return;
        }

        // 3x3 YCoCg variance neighborhood clamping (eliminates ghosting on moving debris & fireballs)
        vec2 px = screen_px.xy;
        vec3 m1 = vec3(0.0);
        vec3 m2 = vec3(0.0);
        for (int dy = -1; dy <= 1; dy++) {
            for (int dx = -1; dx <= 1; dx++) {
                vec3 s = texture(curr_tex, clamp(v_uv + vec2(dx, dy) * px, vec2(0.001), vec2(0.999))).rgb;
                vec3 sy = rgb_to_ycocg(s / (1.0 + s));
                m1 += sy;
                m2 += sy * sy;
            }
        }
        vec3 mu = m1 / 9.0;
        vec3 sigma = sqrt(max(vec3(0.0), m2 / 9.0 - mu * mu));
        vec3 box_min = mu - sigma * 1.15;
        vec3 box_max = mu + sigma * 1.15;

        vec3 hist_raw = texture(hist_tex, puv).rgb;
        vec3 hist_y = clamp(rgb_to_ycocg(hist_raw / (1.0 + hist_raw)), box_min, box_max);
        vec3 hist_c = ycocg_to_rgb(hist_y);
        vec3 curr_c = curr / (1.0 + curr);
        vec3 resolved_c = mix(curr_c, hist_c, clamp(cam_up.w, 0.0, 0.88));
        vec3 resolved = resolved_c / max(vec3(0.001), 1.0 - resolved_c);
        out_taa = vec4(max(vec3(0.0), resolved), 1.0);
    }
""";

let TONEMAP_FS = """
    layout(location = 0) in vec2 v_uv;
    layout(location = 0) out vec4 out_ldr;
    layout(set = 2, binding = 0) uniform sampler2D hdr_tex;
    layout(set = 2, binding = 1) uniform sampler2D bloom_tex;
    layout(set = 2, binding = 2) uniform sampler2D ssao_tex;
    layout(set = 2, binding = 3) uniform sampler2D depth_tex;
    layout(set = 2, binding = 4) readonly buffer LightList {
        vec4 light_data[];
    };
    layout(set = 3, binding = 0) uniform Post {
        mat4 view_proj;
        vec4 params;      // x: exposure, y: bloom_strength, z: flash_boost, w: debug_mode
        vec4 screen_info; // x: 1/w, y: 1/h, z: weather, w: time_sec
        vec4 sun_screen;  // x: sun_u, y: sun_v, z: sun_front, w: shaft_strength
        vec4 cam_fwd;     // xyz: fwd, w: tan_half_fov
        vec4 cam_right;   // xyz: right, w: aspect
        vec4 cam_up;      // xyz: up, w: quality_tier
        vec4 eye_pos;     // xyz: eye, w: near_z
        vec4 sun_lcount;  // xyz: sun_dir, w: active_light_count
    };

    float luma_of(vec3 c) { return dot(c, vec3(0.2126, 0.7152, 0.0722)); }

    vec3 aces(vec3 x) {
        return clamp((x * (2.51 * x + 0.03)) / (x * (2.43 * x + 0.59) + 0.14), 0.0, 1.0);
    }

    float hash12(vec2 p) {
        vec3 p3 = fract(vec3(p.xyx) * 0.1031);
        p3 += dot(p3, p3.yzx + 33.33);
        return fract((p3.x + p3.y) * p3.z);
    }

    float lin_depth(float d) {
        float n = eye_pos.w;
        float f = 280.0;
        return (d >= 0.9999) ? f : (n * f) / max(f - d * (f - n), 0.0001);
    }

    vec3 reconstruct_wpos(vec2 uv, float z_lin) {
        vec2 ndc = vec2(uv.x * 2.0 - 1.0, 1.0 - uv.y * 2.0);
        vec3 ray = cam_fwd.xyz
                 + cam_right.xyz * (ndc.x * cam_right.w * cam_fwd.w)
                 + cam_up.xyz    * (ndc.y * cam_fwd.w);
        return eye_pos.xyz + ray * z_lin;
    }

    float ssr_puddle_mask(vec3 wpos, int weather) {
        vec2 p = wpos.xz * 0.24 + vec2(2.3, -1.7);
        vec2 ip = floor(p), fp = fract(p);
        fp = fp * fp * (3.0 - 2.0 * fp);
        float n = mix(mix(hash12(ip), hash12(ip + vec2(1,0)), fp.x),
                      mix(hash12(ip + vec2(0,1)), hash12(ip + vec2(1,1)), fp.x), fp.y);
        float wet = (weather == 1) ? 0.85 : ((weather == 2) ? 0.25 : 0.12);
        float d_pad = max(abs(wpos.x), abs(wpos.z));
        float pad_m = 1.0 - smoothstep(9.5, 13.0, d_pad);
        float lo = mix(0.55, 0.26, wet);
        float hi = mix(0.68, 0.42, wet);
        return smoothstep(lo, hi, n) * clamp(pad_m + wet * 0.65, 0.0, 1.0);
    }

    void main() {
        int dbg = int(params.w + 0.5);
        int weather = int(screen_info.z + 0.5);
        float ao = texture(ssao_tex, v_uv).r;
        if (dbg == 5) {
            out_ldr = vec4(vec3(ao), 1.0);
            return;
        }
        vec2 px = screen_info.xy;
        vec2 centered = v_uv * 2.0 - 1.0;
        float r2 = dot(centered, centered);

        // 1. FXAA-lite edge anti-aliasing + AMD FidelityFX CAS contrast-adaptive sharpening
        vec3 cM = texture(hdr_tex, v_uv).rgb;
        vec3 hdr = cM;
        if (dbg == 0) {
            vec3 cN = texture(hdr_tex, v_uv + vec2( 0.0, -px.y)).rgb;
            vec3 cS = texture(hdr_tex, v_uv + vec2( 0.0,  px.y)).rgb;
            vec3 cW = texture(hdr_tex, v_uv + vec2(-px.x,  0.0)).rgb;
            vec3 cE = texture(hdr_tex, v_uv + vec2( px.x,  0.0)).rgb;

            // Log-compressed luma so HDR fireballs don't blow out edge detection
            float lM = luma_of(cM / (1.0 + cM));
            float lN = luma_of(cN / (1.0 + cN));
            float lS = luma_of(cS / (1.0 + cS));
            float lW = luma_of(cW / (1.0 + cW));
            float lE = luma_of(cE / (1.0 + cE));
            float lMin = min(lM, min(min(lN, lS), min(lW, lE)));
            float lMax = max(lM, max(max(lN, lS), max(lW, lE)));
            float contrast = lMax - lMin;

            // FXAA directional blur on sharp aliased silhouette edges
            if (contrast > max(0.055, lMax * 0.14)) {
                vec3 cNW = texture(hdr_tex, v_uv + vec2(-px.x, -px.y)).rgb;
                vec3 cNE = texture(hdr_tex, v_uv + vec2( px.x, -px.y)).rgb;
                vec3 cSW = texture(hdr_tex, v_uv + vec2(-px.x,  px.y)).rgb;
                vec3 cSE = texture(hdr_tex, v_uv + vec2( px.x,  px.y)).rgb;
                float lNW = luma_of(cNW / (1.0 + cNW));
                float lNE = luma_of(cNE / (1.0 + cNE));
                float lSW = luma_of(cSW / (1.0 + cSW));
                float lSE = luma_of(cSE / (1.0 + cSE));
                vec2 dir = vec2(
                    -((lNW + lNE) - (lSW + lSE)),
                     ((lNW + lSW) - (lNE + lSE))
                );
                float dir_red = max((lNW + lNE + lSW + lSE) * 0.03125, 0.0078125);
                float rcp_min = 1.0 / (min(abs(dir.x), abs(dir.y)) + dir_red);
                dir = clamp(dir * rcp_min, vec2(-4.0), vec2(4.0)) * px;
                vec3 rgbA = 0.5 * (texture(hdr_tex, v_uv + dir * (1.0/3.0 - 0.5)).rgb
                                 + texture(hdr_tex, v_uv + dir * (2.0/3.0 - 0.5)).rgb);
                vec3 rgbB = rgbA * 0.5 + 0.25 * (texture(hdr_tex, v_uv + dir * -0.5).rgb
                                               + texture(hdr_tex, v_uv + dir *  0.5).rgb);
                float lB = luma_of(rgbB / (1.0 + rgbB));
                hdr = (lB < lMin || lB > lMax) ? rgbA : rgbB;
            } else {
                // FidelityFX CAS sharpening gated away from low-contrast distant fog so hills stay silky smooth!
                float cas_gate = smoothstep(0.018, 0.055, contrast);
                vec3 mn = min(cM, min(min(cN, cS), min(cW, cE)));
                vec3 mx = max(cM, max(max(cN, cS), max(cW, cE)));
                vec3 amp = clamp(min(mn, 2.0 - mx) / max(mx, vec3(0.001)), 0.0, 1.0);
                vec3 w = -sqrt(amp) * (0.12 * cas_gate);
                hdr = max(vec3(0.0), (cM + (cN + cS + cW + cE) * w) / (1.0 + 4.0 * w));
            }

            // Ultra-subtle blast-only chromatic fringe (max ~1px, zero neon rainbow truss!)
            if (params.z > 0.04) {
                vec2 ca = centered * r2 * min(params.z, 0.5) * 0.0008;
                hdr.r = texture(hdr_tex, clamp(v_uv + ca, vec2(0.001), vec2(0.999))).r;
                hdr.b = texture(hdr_tex, clamp(v_uv - ca, vec2(0.001), vec2(0.999))).b;
            }
        }

        // 2. Screen-space volumetric sun god-rays (32-tap smooth raymarch — zero checkerboard stipple!)
        vec3 god_rays = vec3(0.0);
        if (dbg == 0 && sun_screen.z > 0.01 && sun_screen.w > 0.01) {
            vec2 delta = (v_uv - sun_screen.xy) / 32.0 * 0.78;
            vec2 suv = v_uv;
            float decay = 1.0;
            float occ = 0.0;
            for (int i = 0; i < 32; i++) {
                suv -= delta;
                if (suv.x >= 0.0 && suv.x <= 1.0 && suv.y >= 0.0 && suv.y <= 1.0) {
                    float sd = texture(depth_tex, suv).r;
                    if (sd >= 0.9994) occ += decay;
                }
                decay *= 0.948;
            }
            float sun_rad = exp(-length(v_uv - sun_screen.xy) * 1.25);
            vec3 ray_tint = (weather == 2) ? vec3(1.25, 0.44, 0.16) : vec3(1.30, 0.84, 0.42);
            god_rays = ray_tint * (occ / 32.0) * sun_rad * sun_screen.z * sun_screen.w;
        }

        // Multi-layer parallax diagonal driving rain sheets in Overcast Storm weather!
        vec3 rain_add = vec3(0.0);
        if (dbg == 0 && weather == 1) {
            float t = screen_info.w;
            for (int layer = 0; layer < 2; layer++) {
                float sc = (layer == 0) ? 1.0 : 1.75;
                vec2 ruv = vec2(v_uv.x * 88.0 * sc + v_uv.y * 16.0 * sc, v_uv.y * 10.0 * sc - t * (14.0 + layer * 6.0));
                vec2 cell = floor(ruv);
                vec2 f = fract(ruv);
                float h = hash12(cell + float(layer) * 37.0);
                if (h > 0.82) {
                    float x_d = abs(f.x - fract(h * 17.3));
                    float streak = smoothstep(0.11, 0.0, x_d) * smoothstep(0.0, 0.25, f.y) * smoothstep(1.0, 0.55, f.y);
                    rain_add += vec3(0.55, 0.66, 0.78) * streak * ((layer == 0) ? 0.38 : 0.22);
                }
            }
        }

        if (dbg >= 1 && dbg != 5) {
            // Pure un-bloomed, un-graded diagnostic output for Albedo/Normal/CSM/Wire/GI/Decals
            out_ldr = vec4(pow(clamp(hdr, 0.0, 1.0), vec3(1.0 / 2.2)), 1.0);
            return;
        }

        // 3. AAA Screen-Space Contact Shadows + Real Wet-Puddle SSR + 3D Volumetric Spotlight Cones
        float d_center = texture(depth_tex, v_uv).r;
        float z_center = lin_depth(d_center);
        vec3 vol_beams = vec3(0.0);
        float contact_sh = 1.0;
        if (dbg == 0 && cam_up.w >= 1.5) {
            vec3 wpos = reconstruct_wpos(v_uv, z_center);
            vec3 view_vec = wpos - eye_pos.xyz;
            float v_dist = length(view_vec);
            vec3 rd = view_vec / max(v_dist, 0.0001);

            if (d_center < 0.9994) {
                // Reconstruct geometric normal from adjacent depth samples
                float zR = lin_depth(texture(depth_tex, clamp(v_uv + vec2(px.x, 0.0), vec2(0.001), vec2(0.999))).r);
                float zU = lin_depth(texture(depth_tex, clamp(v_uv - vec2(0.0, px.y), vec2(0.001), vec2(0.999))).r);
                vec3 pR = reconstruct_wpos(v_uv + vec2(px.x, 0.0), zR);
                vec3 pU = reconstruct_wpos(v_uv - vec2(0.0, px.y), zU);
                vec3 Ns = normalize(cross(pR - wpos, pU - wpos));
                if (dot(Ns, -rd) < 0.0) Ns = -Ns;

                // (a) 8-Tap Screen-Space Micro-Contact Shadows toward sun_dir (biased against steep crater creases!)
                vec3 Lsun = normalize(sun_lcount.xyz);
                if (z_center < 36.0 && dot(Ns, Lsun) > 0.16 && weather != 1 && (wpos.y > 0.08 || Ns.y > 0.92)) {
                    float occ_c = 0.0;
                    for (int ci = 1; ci <= 8; ci++) {
                        float step_m = 0.075 * float(ci);
                        vec3 sp = wpos + Lsun * step_m;
                        vec4 sc = view_proj * vec4(sp, 1.0);
                        if (sc.w > 0.01) {
                            vec2 suv = vec2(sc.x / sc.w * 0.5 + 0.5, 0.5 - sc.y / sc.w * 0.5);
                            if (suv.x > 0.01 && suv.x < 0.99 && suv.y > 0.01 && suv.y < 0.99) {
                                float sz = lin_depth(texture(depth_tex, suv).r);
                                float diff = sc.w - sz;
                                if (diff > 0.085 && diff < 0.42) {
                                    occ_c = max(occ_c, 1.0 - float(ci) / 9.0);
                                }
                            }
                        }
                    }
                    contact_sh = 1.0 - occ_c * 0.34 * (1.0 - smoothstep(22.0, 36.0, z_center));
                }

                // (b) Real 24-Step Screen-Space Reflections (SSR) on Smooth Concrete Pad Puddles (reflects tower, fireballs & lights!)
                float d_pad_ssr = max(abs(wpos.x), abs(wpos.z));
                if (Ns.y > 0.92 && abs(wpos.y) < 0.22 && d_pad_ssr < 12.0 && z_center < 52.0 && cam_up.w >= 2.0) {
                    float pm = ssr_puddle_mask(wpos, weather);
                    if (pm > 0.22) {
                        vec3 R = reflect(rd, normalize(vec3(sin(wpos.x * 6.5 + screen_info.w * 3.5) * 0.005, 1.0,
                                                            cos(wpos.z * 6.5 - screen_info.w * 3.0) * 0.005)));
                        if (R.y > 0.02) {
                            vec3 ssr_col = vec3(0.0);
                            float ssr_hit = 0.0;
                            float t_m = 0.35;
                            for (int ri = 0; ri < 24; ri++) {
                                vec3 rp = wpos + R * t_m;
                                vec4 rc = view_proj * vec4(rp, 1.0);
                                if (rc.w <= 0.1) break;
                                vec2 ruv = vec2(rc.x / rc.w * 0.5 + 0.5, 0.5 - rc.y / rc.w * 0.5);
                                if (ruv.x < 0.01 || ruv.x > 0.99 || ruv.y < 0.01 || ruv.y > 0.99) break;
                                float rz = lin_depth(texture(depth_tex, ruv).r);
                                float dz = rc.w - rz;
                                float thick = 0.45 + t_m * 0.08;
                                if (dz > 0.04 && dz < thick && rz < 180.0) {
                                    float edge = smoothstep(0.01, 0.12, ruv.x) * smoothstep(0.99, 0.88, ruv.x)
                                               * smoothstep(0.01, 0.12, ruv.y) * smoothstep(0.99, 0.88, ruv.y);
                                    ssr_col = 0.5 * (texture(hdr_tex, ruv).rgb
                                                   + texture(hdr_tex, clamp(ruv + vec2(0.0, px.y * 2.0), vec2(0.001), vec2(0.999))).rgb);
                                    ssr_hit = edge * (1.0 - float(ri) / 26.0);
                                    break;
                                }
                                t_m += 0.38 + float(ri) * 0.11;
                            }
                            if (ssr_hit > 0.01) {
                                float fres = 0.06 + 0.90 * pow(1.0 - max(dot(Ns, -rd), 0.0), 3.6);
                                float ssr_str = clamp(pm * fres * ssr_hit * ((weather == 1) ? 0.72 : 0.48), 0.0, 0.62);
                                hdr = mix(hdr, ssr_col, ssr_str);
                            }
                        }
                    }
                }
            }

            // (c) Crisp 3D Volumetric Spotlight Cones (tight focused beams — zero full-screen milky haze!)
            int lcount = min(int(sun_lcount.w + 0.5), 64);
            float vol_dens = (weather == 2) ? 0.0024 : ((weather == 1) ? 0.0018 : 0.00025);
            if (lcount > 0 && vol_dens > 0.0001) {
                float max_march = min(v_dist, 54.0);
                float dt_v = max_march / 28.0;
                for (int li = 0; li < lcount; li++) {
                    vec4 l_ck = light_data[li * 3 + 1];
                    if (l_ck.w < 1.5) continue;
                    vec4 l_pr = light_data[li * 3 + 0];
                    vec4 l_dc = light_data[li * 3 + 2];
                    vec3 lpos = l_pr.xyz;
                    float lrad = min(max(l_pr.w, 1.0), 36.0);
                    vec3 ldir = normalize(l_dc.xyz);
                    // Tight physical spotlight cone core so twin headlight beams & tower shafts read crisply!
                    float c_min = max(l_dc.w, 0.86);
                    vec3 acc = vec3(0.0);
                    for (int si = 0; si < 28; si++) {
                        float t = (float(si) + 0.5) * dt_v;
                        if (t < 1.5 || t >= max_march) continue;
                        vec3 sp = eye_pos.xyz + rd * t;
                        vec3 to_sp = sp - lpos;
                        float d = length(to_sp);
                        if (d < 0.8 || d >= lrad) continue;
                        vec3 l2p = to_sp / d;
                        float cone = smoothstep(c_min, min(0.995, c_min + 0.11), dot(l2p, ldir));
                        if (cone <= 0.001) continue;
                        cone = cone * cone;
                        float near_fade = smoothstep(0.8, 3.2, d);
                        float att = near_fade * pow(1.0 - d / lrad, 2.0) / (1.0 + d * d * 0.065);
                        acc += l_ck.rgb * (cone * att * dt_v * vol_dens);
                    }
                    vol_beams += acc;
                }
                vol_beams = min(vol_beams, vec3(0.38));
            }
        }

        vec3 bloom = texture(bloom_tex, v_uv).rgb;
        vec3 streak = (texture(bloom_tex, clamp(v_uv + vec2(0.016, 0.0), vec2(0.001), vec2(0.999))).rgb
                     + texture(bloom_tex, clamp(v_uv - vec2(0.016, 0.0), vec2(0.001), vec2(0.999))).rgb)
                     * vec3(0.55, 0.74, 1.15) * 0.06;

        float luma = luma_of(hdr);
        float ao_w = (dbg == 0) ? (1.0 - smoothstep(1.2, 3.0, luma)) * 0.88 : 0.0;
        float ao_apply = mix(1.0, ao, ao_w) * contact_sh;
        vec3 col = (hdr * ao_apply + (bloom + streak) * params.y + god_rays + vol_beams + rain_add) * (params.x + params.z * 0.35);

        col = aces(col);
        // Frostbite filmic split-tone color grade tailored per weather preset
        float gl = dot(col, vec3(0.299, 0.587, 0.114));
        vec3 shadow_tint = (weather == 1) ? vec3(0.86, 0.95, 1.08)
                         : (weather == 2) ? vec3(0.76, 0.80, 1.06)
                         : vec3(0.94, 0.98, 1.05);
        vec3 high_tint   = (weather == 1) ? vec3(0.96, 1.00, 1.04)
                         : (weather == 2) ? vec3(1.10, 0.92, 0.84)
                         : vec3(1.04, 1.00, 0.94);
        col *= mix(shadow_tint, high_tint, smoothstep(0.16, 0.78, gl));
        // Punchy filmic S-curve contrast (extra moody depth in Dusk)
        float s_amt = (weather == 2) ? 0.26 : 0.16;
        col = clamp(mix(col, col * col * (3.0 - 2.0 * col), s_amt), 0.0, 1.0);

        // Subtle vignette + ultra-fine anti-banding grain
        float vig = 1.0 - r2 * (0.14 + params.z * 0.14);
        col *= clamp(vig, 0.48, 1.0);
        float grain = (hash12(gl_FragCoord.xy + fract(screen_info.w) * 97.0) - 0.5) * 0.003;
        col = clamp(pow(col, vec3(1.0 / 2.2)) + grain, 0.0, 1.0);
        out_ldr = vec4(col, 1.0);
    }
""";

// --- Renderer State ----------------------------------------------------------

root struct Renderer3D {
    cube_vb:         gfx::Buffer          = gfx::Buffer { 0 },
    cube_ib:         gfx::Buffer          = gfx::Buffer { 0 },
    cube_indices:    i64                  = 0,
    cyl_vb:          gfx::Buffer          = gfx::Buffer { 0 },
    cyl_ib:          gfx::Buffer          = gfx::Buffer { 0 },
    cyl_indices:     i64                  = 0,
    cone_vb:         gfx::Buffer          = gfx::Buffer { 0 },
    cone_ib:         gfx::Buffer          = gfx::Buffer { 0 },
    cone_indices:    i64                  = 0,
    shard_vb:        gfx::Buffer          = gfx::Buffer { 0 },
    shard_ib:        gfx::Buffer          = gfx::Buffer { 0 },
    shard_indices:   i64                  = 0,
    pine_vb:         gfx::Buffer          = gfx::Buffer { 0 },
    pine_ib:         gfx::Buffer          = gfx::Buffer { 0 },
    pine_indices:    i64                  = 0,
    grass_vb:        gfx::Buffer          = gfx::Buffer { 0 },
    grass_ib:        gfx::Buffer          = gfx::Buffer { 0 },
    grass_indices:   i64                  = 0,
    rock_vb:         gfx::Buffer          = gfx::Buffer { 0 },
    rock_ib:         gfx::Buffer          = gfx::Buffer { 0 },
    rock_indices:    i64                  = 0,
    inst_vb:         gfx::Buffer          = gfx::Buffer { 0 },
    cyl_inst_vb:     gfx::Buffer          = gfx::Buffer { 0 },
    cone_inst_vb:    gfx::Buffer          = gfx::Buffer { 0 },
    shard_inst_vb:   gfx::Buffer          = gfx::Buffer { 0 },
    pine_inst_vb:    gfx::Buffer          = gfx::Buffer { 0 },
    grass_inst_vb:   gfx::Buffer          = gfx::Buffer { 0 },
    rock_inst_vb:    gfx::Buffer          = gfx::Buffer { 0 },
    terrain_vb:      gfx::Buffer          = gfx::Buffer { 0 },
    terrain_ib:      gfx::Buffer          = gfx::Buffer { 0 },
    terrain_indices: i64                  = 0,
    outer_vb:        gfx::Buffer          = gfx::Buffer { 0 },
    outer_ib:        gfx::Buffer          = gfx::Buffer { 0 },
    outer_indices:   i64                  = 0,
    part_vb:         gfx::Buffer          = gfx::Buffer { 0 },
    part_ib:         gfx::Buffer          = gfx::Buffer { 0 },
    part_inst_vb:    gfx::Buffer          = gfx::Buffer { 0 },
    gpu_part_buf:    gfx::Buffer          = gfx::Buffer { 0 },
    mat_buf:         gfx::Buffer          = gfx::Buffer { 0 },
    light_buf:       gfx::Buffer          = gfx::Buffer { 0 },
    decal_buf:       gfx::Buffer          = gfx::Buffer { 0 },
    probe_buf:       gfx::Buffer          = gfx::Buffer { 0 },
    bone_buf:        gfx::Buffer          = gfx::Buffer { 0 },
    skin_vb:         gfx::Buffer          = gfx::Buffer { 0 },
    skin_ib:         gfx::Buffer          = gfx::Buffer { 0 },
    skin_indices:    i64                  = 0,

    sky_pipe:        gfx::Pipeline        = gfx::Pipeline { 0 },
    shadow_near_p:   gfx::Pipeline        = gfx::Pipeline { 0 },
    shadow_far_p:    gfx::Pipeline        = gfx::Pipeline { 0 },
    tshadow_near_p:  gfx::Pipeline        = gfx::Pipeline { 0 },
    tshadow_far_p:   gfx::Pipeline        = gfx::Pipeline { 0 },
    pbr_pipe:        gfx::Pipeline        = gfx::Pipeline { 0 },
    wire_pipe:       gfx::Pipeline        = gfx::Pipeline { 0 },
    skin_pipe:       gfx::Pipeline        = gfx::Pipeline { 0 },
    terrain_pipe:    gfx::Pipeline        = gfx::Pipeline { 0 },
    terrain_wire:    gfx::Pipeline        = gfx::Pipeline { 0 },
    part_alpha:      gfx::Pipeline        = gfx::Pipeline { 0 },
    part_add:        gfx::Pipeline        = gfx::Pipeline { 0 },
    gpu_part_pipe:   gfx::Pipeline        = gfx::Pipeline { 0 },
    gpu_part_comp:   gfx::ComputePipeline = gfx::ComputePipeline { 0 },
    ssao_pipe:       gfx::Pipeline        = gfx::Pipeline { 0 },
    ssao_blur_pipe:  gfx::Pipeline        = gfx::Pipeline { 0 },
    taa_pipe:        gfx::Pipeline        = gfx::Pipeline { 0 },
    extract_pipe:    gfx::Pipeline        = gfx::Pipeline { 0 },
    blur_pipe:       gfx::Pipeline        = gfx::Pipeline { 0 },
    tonemap_pipe:    gfx::Pipeline        = gfx::Pipeline { 0 },

    csm_near:        gfx::Texture         = gfx::Texture { 0 },
    csm_far:         gfx::Texture         = gfx::Texture { 0 },
    shadow_cmp:      gfx::Sampler         = gfx::Sampler { 0 },
    linear_clamp:    gfx::Sampler         = gfx::Sampler { 0 },
    nearest_clamp:   gfx::Sampler         = gfx::Sampler { 0 },

    hdr_color:       gfx::Texture         = gfx::Texture { 0 },
    hdr_depth:       gfx::Texture         = gfx::Texture { 0 },
    hdr_hist_a:      gfx::Texture         = gfx::Texture { 0 },
    hdr_hist_b:      gfx::Texture         = gfx::Texture { 0 },
    ssao_tex:        gfx::Texture         = gfx::Texture { 0 },
    ssao_tmp:        gfx::Texture         = gfx::Texture { 0 },
    bloom_a:         gfx::Texture         = gfx::Texture { 0 },
    bloom_b:         gfx::Texture         = gfx::Texture { 0 },
    rt_w:            i64                  = 0,
    rt_h:            i64                  = 0,

    terrain_verts:   TerrainVertex[>..]   = [],
    alpha_parts:     PartInstance[>..]    = [],
    add_parts:       PartInstance[>..]    = [],
    part_upload:     PartInstance[>..]    = [],
    lights_cpu:      GpuLight[>..]        = [],
    decals_cpu:      GpuDecal[>..]        = [],
    decal_cursor:    i64                  = 0,
    gi_probes:       float4[>..]          = [],
    prev_vp:         gfx::mat4            = gfx::mat4_identity,
    taa_frame:       i64                  = 0,
    hist_flip:       bool                 = false,
    has_history:     bool                 = false,
    skin_draw_ready: bool                 = false,
    last_draw_calls: i64                  = 0,
    last_lights:     i64                  = 0,
    last_drawn:      i64                  = 0,
    last_culled:     i64                  = 0,
    cull_boxes:      BoxInstance[>..]     = [],
    cull_cyls:       BoxInstance[>..]     = [],
    cull_cones:      BoxInstance[>..]     = [],
    cull_shards:     BoxInstance[>..]     = [],
    cull_pines:      BoxInstance[>..]     = [],
    cull_grass:      BoxInstance[>..]     = [],
    cull_rocks:      BoxInstance[>..]     = [],
    gpu_cursor:      i64                  = 0,
    pending_burst:   bool                 = false,
    burst_origin:    float3               = float3 { 0.0, 0.0, 0.0 },
    burst_speed:     f32                  = 14.0,
    burst_count:     i64                  = 0,
    ready:           bool                 = false,
}

fn build_cube(verts: Vertex[>..]&, indices: u16[>..]&) {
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
            float2 { -1.0, -1.0 }, float2 {  1.0, -1.0 },
            float2 {  1.0,  1.0 }, float2 { -1.0,  1.0 },
        ];
        for c in corners {
            verts.push(Vertex {
                pos: n + u * float3 { c.x, c.x, c.x } + v * float3 { c.y, c.y, c.y },
                normal: n,
            });
        }
        indices.append([base, base + 1, base + 2, base, base + 2, base + 3]);
    }
}

fn build_cylinder(verts: Vertex[>..]&, indices: u16[>..]&) {
    let segs: i64 = 20;
    let two_pi: f32 = 6.2831853;
    for i in segs {
        let a0 = i * two_pi / segs;
        let a1 = (i + 1) * two_pi / segs;
        let c0 = cos(a0); let s0 = sin(a0);
        let c1 = cos(a1); let s1 = sin(a1);
        let base = verts.len as u16;
        verts.push(Vertex { pos: float3 { c0, -1.0, s0 }, normal: float3 { c0, 0.0, s0 } });
        verts.push(Vertex { pos: float3 { c1, -1.0, s1 }, normal: float3 { c1, 0.0, s1 } });
        verts.push(Vertex { pos: float3 { c1,  1.0, s1 }, normal: float3 { c1, 0.0, s1 } });
        verts.push(Vertex { pos: float3 { c0,  1.0, s0 }, normal: float3 { c0, 0.0, s0 } });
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

fn build_cone(verts: Vertex[>..]&, indices: u16[>..]&) {
    let segs: i64 = 16;
    let two_pi: f32 = 6.2831853;
    // Tapered unit cone along Y: base at y=-1 (radius 1), apex at y=+1 (radius 0)
    for i in segs {
        let a0 = i * two_pi / segs;
        let a1 = (i + 1) * two_pi / segs;
        let am = (a0 + a1) * 0.5;
        let c0 = cos(a0); let s0 = sin(a0);
        let c1 = cos(a1); let s1 = sin(a1);
        let n0 = normalize(float3 { c0, 0.5, s0 });
        let n1 = normalize(float3 { c1, 0.5, s1 });
        let nm = normalize(float3 { cos(am), 0.5, sin(am) });
        let base = verts.len as u16;
        verts.push(Vertex { pos: float3 { c0, -1.0, s0 }, normal: n0 });
        verts.push(Vertex { pos: float3 { c1, -1.0, s1 }, normal: n1 });
        verts.push(Vertex { pos: float3 { 0.0, 1.0, 0.0 }, normal: nm });
        indices.append([base, base + 2, base + 1]);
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

// Irregular fractured rock/concrete chunk parsed through CBMC-verified mesh_obj::parse_obj.
let SHARD_OBJ = """
v  0.00  1.05  0.05
v  0.92  0.22  0.48
v  0.28  0.30 -0.95
v -0.88  0.18 -0.45
v -0.52  0.25  0.86
v  0.55 -0.85  0.35
v -0.45 -0.92 -0.32
v -0.10 -0.78  0.75
f 1 3 2
f 1 4 3
f 1 5 4
f 1 2 5
f 2 3 6
f 3 7 6
f 3 4 7
f 4 5 8
f 4 8 7
f 5 2 8
f 2 6 8
f 6 7 8
""";

fn build_shard_mesh(verts: Vertex[>..]&, indices: u16[>..]&) {
    var md = mesh_obj::MeshData { .. };
    let ok = mesh_obj::parse_obj(SHARD_OBJ, md);
    assert(ok);
    for i in md.positions.len {
        verts.push(Vertex { pos: md.positions[i], normal: md.normals[i] });
    }
    for idx in md.indices { indices.push(idx as u16); }
    // Append 2 prominent protruding bent steel rebar spikes (3-4cm thick) to distinguish Voronoi chunks at 720p!
    let rods: float3[4] = [
        float3 { 0.35, 0.12, 0.18 },    float3 { 1.92, 0.68, 0.62 },
        float3 { -0.35, -0.08, -0.22 }, float3 { -1.84, 0.38, -0.85 },
    ];
    let r_rad: f32 = 0.090;
    for ri in 2 {
        let p0 = rods[ri * 2];
        let p1 = rods[ri * 2 + 1];
        let d = normalize(p1 - p0);
        let u = normalize(cross(d, float3 { 0.0, 1.0, 0.0 }));
        let v = cross(d, u);
        let b = verts.len as u16;
        let segs: i64 = 6;
        for si in segs {
            let ang: f32 = si * 6.2831853 / segs;
            let n = u * float3 { cos(ang), cos(ang), cos(ang) } + v * float3 { sin(ang), sin(ang), sin(ang) };
            let off = n * float3 { r_rad, r_rad, r_rad };
            verts.push(Vertex { pos: p0 + off, normal: n });
            verts.push(Vertex { pos: p1 + off, normal: n });
        }
        for si in segs {
            let sn = (si + 1) % segs;
            let a0 = b + (si * 2) as u16;
            let a1 = a0 + 1;
            let b0 = b + (sn * 2) as u16;
            let b1 = b0 + 1;
            indices.append([a0, b0, a1, b0, b1, a1]);
        }
    }
}

// Full-bodied 6-tier asymmetrical alpine spruce/pine crown (wide drooping boughs, zero spearhead cones!).
fn build_pine_crown(verts: Vertex[>..]&, indices: u16[>..]&) {
    let tiers: i64 = 6;
    let lobes: i64 = 8;
    let ring_pts: i64 = lobes * 2;
    let two_pi: f32 = 6.2831853;
    for t in tiers {
        let t_f: f32 = t;
        let tf: f32 = t_f / 5.0; // 0 (bottom) .. 1 (top)
        let y_top: f32 = -0.18 + tf * 1.18;
        let y_bot: f32 = -0.96 + tf * 1.48;
        // Full wide base tapering organically with varied bough overhang
        let r_out: f32 = (1.34 - tf * tf * 0.92) * (0.90 + 0.14 * sin(t_f * 2.3 + 0.5));
        let r_in: f32  = r_out * 0.58;
        let twist: f32 = t_f * 0.67;
        let apex = float3 { 0.08 * sin(t_f * 1.9), y_top, 0.08 * cos(t_f * 1.4) };
        let hub  = float3 { 0.0, y_bot + 0.18, 0.0 };

        for i in ring_pts {
            let i_next = (i + 1) % ring_pts;
            let a0: f32 = twist + i * two_pi / ring_pts;
            let a1: f32 = twist + i_next * two_pi / ring_pts;
            let is_tip0 = (i % 2) == 0;
            let is_tip1 = (i_next % 2) == 0;
            let j0: f32 = 0.78 + 0.34 * sin(a0 * 2.0 + t_f * 2.1);
            let j1: f32 = 0.78 + 0.34 * sin(a1 * 2.0 + t_f * 2.1);
            let rad0: f32 = if is_tip0 { r_out * j0 } else { r_in * (0.85 + 0.2 * cos(a0 * 3.0)) };
            let rad1: f32 = if is_tip1 { r_out * j1 } else { r_in * (0.85 + 0.2 * cos(a1 * 3.0)) };
            let droop0: f32 = if is_tip0 { -0.24 * (1.0 - tf * 0.45) } else { 0.06 };
            let droop1: f32 = if is_tip1 { -0.24 * (1.0 - tf * 0.45) } else { 0.06 };
            let p0 = float3 { cos(a0) * rad0, y_bot + droop0, sin(a0) * rad0 };
            let p1 = float3 { cos(a1) * rad1, y_bot + droop1, sin(a1) * rad1 };

            let e1 = p1 - apex;
            let e2 = p0 - apex;
            let fn_top = normalize(cross(e1, e2));
            let base = verts.len as u16;
            verts.push(Vertex { pos: apex, normal: normalize(fn_top + float3 { 0.0, 0.42, 0.0 }) });
            verts.push(Vertex { pos: p1, normal: normalize(fn_top + float3 { cos(a1) * 0.35, 0.20, sin(a1) * 0.35 }) });
            verts.push(Vertex { pos: p0, normal: normalize(fn_top + float3 { cos(a0) * 0.35, 0.20, sin(a0) * 0.35 }) });
            indices.append([base, base + 1, base + 2]);

            let ub = verts.len as u16;
            let fn_bot = float3 { 0.0, -1.0, 0.0 };
            verts.push(Vertex { pos: hub, normal: fn_bot });
            verts.push(Vertex { pos: p0,  normal: fn_bot });
            verts.push(Vertex { pos: p1,  normal: fn_bot });
            indices.append([ub, ub + 1, ub + 2]);
        }
    }
}

// Organic sculpted multi-lobe granite boulder mesh (latitude/longitude sphere with 3D rock displacement).
fn boulder_pt(theta: f32, phi: f32) -> float3 {
    let sp: f32 = sin(phi);
    let cp: f32 = cos(phi);
    let nx: f32 = sp * cos(theta);
    let ny: f32 = cp;
    let nz: f32 = sp * sin(theta);
    // Multi-frequency organic granite weathering lobes + flattened base contact
    let lobe: f32 = 0.86 + 0.16 * sin(nx * 3.1 + 0.7) * cos(nz * 2.9 - 0.4)
                  + 0.10 * sin(ny * 4.5 + nx * 2.7)
                  + 0.06 * cos(nz * 5.2 - ny * 3.8);
    let y_flat: f32 = if ny < -0.25 { -0.25 + (ny + 0.25) * 0.45 } else { ny };
    return float3 { nx * lobe, y_flat * lobe * 0.88, nz * lobe };
}

fn build_boulder(verts: Vertex[>..]&, indices: u16[>..]&) {
    let slices: i64 = 12;
    let stacks: i64 = 7;
    let pi: f32 = 3.14159265;
    let two_pi: f32 = 6.2831853;
    for st in stacks {
        let st_f: f32 = st;
        let phi0: f32 = (st_f / stacks) * pi;
        let phi1: f32 = ((st_f + 1.0) / stacks) * pi;
        for sl in slices {
            let sl_f: f32 = sl;
            let th0: f32 = (sl_f / slices) * two_pi;
            let th1: f32 = ((sl_f + 1.0) / slices) * two_pi;
            let p00 = boulder_pt(th0, phi0);
            let p10 = boulder_pt(th1, phi0);
            let p01 = boulder_pt(th0, phi1);
            let p11 = boulder_pt(th1, phi1);
            if st > 0 {
                let n = normalize(cross(p10 - p00, p01 - p00));
                let b = verts.len as u16;
                verts.push(Vertex { pos: p00, normal: n });
                verts.push(Vertex { pos: p10, normal: n });
                verts.push(Vertex { pos: p01, normal: n });
                indices.append([b, b + 1, b + 2]);
            }
            if st < stacks - 1 {
                let n = normalize(cross(p11 - p10, p01 - p10));
                let b = verts.len as u16;
                verts.push(Vertex { pos: p10, normal: n });
                verts.push(Vertex { pos: p11, normal: n });
                verts.push(Vertex { pos: p01, normal: n });
                indices.append([b, b + 1, b + 2]);
            }
        }
    }
}

// 3D crossed-arch dry scrub grass & tactical reed tuft (double-faced blades for clean CULL_BACK rendering).
fn build_grass_tuft(verts: Vertex[>..]&, indices: u16[>..]&) {
    let blades: i64 = 7;
    let two_pi: f32 = 6.2831853;
    for i in blades {
        let fi: f32 = i;
        let ang: f32 = fi * two_pi / blades + 0.23;
        let ca: f32 = cos(ang);
        let sa: f32 = sin(ang);
        let lean: f32 = 0.45 + 0.35 * sin(fi * 2.3);
        let h: f32 = 0.72 + 0.28 * cos(fi * 1.7);
        let w: f32 = 0.14;
        let rx: f32 = -sa * w;
        let rz: f32 =  ca * w;
        let ox: f32 = ca * 0.14;
        let oz: f32 = sa * 0.14;
        let b0 = float3 { ox - rx, -1.0, oz - rz };
        let b1 = float3 { ox + rx, -1.0, oz + rz };
        let m0 = float3 { ox + ca * lean * 0.38 - rx * 0.65, -1.0 + h * 1.05, oz + sa * lean * 0.38 - rz * 0.65 };
        let m1 = float3 { ox + ca * lean * 0.38 + rx * 0.65, -1.0 + h * 1.05, oz + sa * lean * 0.38 + rz * 0.65 };
        let tip = float3 { ox + ca * lean, -1.0 + h * 2.0, oz + sa * lean };
        let n_up = normalize(float3 { ca * 0.25, 0.94, sa * 0.25 });

        // Front side
        let f = verts.len as u16;
        verts.push(Vertex { pos: b0,  normal: n_up });
        verts.push(Vertex { pos: b1,  normal: n_up });
        verts.push(Vertex { pos: m1,  normal: n_up });
        verts.push(Vertex { pos: m0,  normal: n_up });
        verts.push(Vertex { pos: tip, normal: n_up });
        indices.append([f, f + 1, f + 2, f, f + 2, f + 3, f + 3, f + 2, f + 4]);
        // Back side (reversed winding, upward normal for soft translucent lighting)
        indices.append([f, f + 2, f + 1, f, f + 3, f + 2, f + 3, f + 4, f + 2]);
    }
}

// Smooth articulated 6-bone GPU-skinned First-Person Operator Arms & Gloved Hands mesh:
// Bones 0,1,2 = Left (upper arm -> forearm -> gloved palm/fingers), Bones 3,4,5 = Right.
// Smooth vertex skinning weights eliminate segmented cylinder seams at wrists & elbows!
fn push_skinned_tube(verts: SkinnedVertex[>..]&, indices: u16[>..]&,
                     b_lo: u8, b_hi: u8, r0: f32, r1: f32, col_lo: u8[4], col_hi: u8[4]) {
    let rings: i64 = 6;
    let segs: i64 = 12;
    let two_pi: f32 = 6.2831853;
    let base = verts.len as u16;
    for ri in rings + 1 {
        let fr: f32 = ri;
        let t: f32 = fr / rings; // 0..1 along local +Z bone axis
        let rad: f32 = r0 + (r1 - r0) * t;
        // Smooth LBS joint weight transition near t=0.8..1.0 so forearm blends seamlessly into glove
        let w_hi: f32 = clamp((t - 0.72) / 0.28, 0.0, 1.0);
        let w_lo: f32 = 1.0 - w_hi;
        let col = if t > 0.85 { col_hi } else { col_lo };
        for si in segs {
            let fs: f32 = si;
            let ang: f32 = fs * two_pi / segs;
            let ca: f32 = cos(ang);
            let sa: f32 = sin(ang);
            verts.push(SkinnedVertex {
                pos: float3 { ca * rad, sa * rad, t },
                normal: float3 { ca, sa, 0.0 },
                color: col,
                joints: [b_lo, b_hi, 0, 0],
                weights: float4 { w_lo, w_hi, 0.0, 0.0 },
            });
        }
    }
    for ri in rings {
        let r_base = base + (ri * segs) as u16;
        let r_next = base + ((ri + 1) * segs) as u16;
        for si in segs {
            let sn = (si + 1) % segs;
            let a = r_base + si as u16;
            let b = r_base + sn as u16;
            let c = r_next + si as u16;
            let d = r_next + sn as u16;
            indices.append([a, b, c, b, d, c]);
        }
    }
}

// Smooth multi-segment rounded capsule / tapered cylinder for AAA organic fingers, palm & cuffs!
fn push_skinned_capsule(verts: SkinnedVertex[>..]&, indices: u16[>..]&,
                        bone: u8, p0: float3, p1: float3, rx: f32, ry: f32, col: u8[4]) {
    let segs: i64 = 10;
    let rings: i64 = 4;
    let two_pi: f32 = 6.2831853;
    let delta = p1 - p0;
    let dlen = max(0.001, length(delta));
    let ax = delta * float3 { 1.0 / dlen, 1.0 / dlen, 1.0 / dlen };
    var ux = cross(float3 { 0.0, 1.0, 0.0 }, ax);
    if length(ux) < 0.01 { ux = cross(float3 { 1.0, 0.0, 0.0 }, ax); }
    ux = normalize(ux);
    let uy = cross(ax, ux);
    let base = verts.len as u16;
    for ri in rings + 1 {
        let t: f32 = (ri as f32) / rings;
        // Rounded hemispherical taper at ends (sin curve) for organic rounded fingertips & knuckles
        let prof: f32 = if ri == 0 || ri == rings { 0.42 } else if ri == 1 || ri == rings - 1 { 0.92 } else { 1.0 };
        let c = p0 + delta * float3 { t, t, t };
        for si in segs {
            let ang: f32 = si * two_pi / segs;
            let ca = cos(ang);
            let sa = sin(ang);
            let dir = ux * float3 { ca, ca, ca } + uy * float3 { sa, sa, sa };
            let off = ux * float3 { ca * rx * prof, ca * rx * prof, ca * rx * prof }
                    + uy * float3 { sa * ry * prof, sa * ry * prof, sa * ry * prof };
            verts.push(SkinnedVertex {
                pos: c + off,
                normal: normalize(dir),
                color: col,
                joints: [bone, bone, 0, 0],
                weights: float4 { 1.0, 0.0, 0.0, 0.0 },
            });
        }
    }
    for ri in rings {
        let r0 = base + (ri * segs) as u16;
        let r1 = base + ((ri + 1) * segs) as u16;
        for si in segs {
            let sn = (si + 1) % segs;
            let a = r0 + si as u16;
            let b = r0 + sn as u16;
            let c = r1 + si as u16;
            let d = r1 + sn as u16;
            indices.append([a, b, c, b, d, c]);
        }
    }
}

fn push_gloved_hand(verts: SkinnedVertex[>..]&, indices: u16[>..]&, bone: u8, thumb_sign: f32) {
    let cuff:    u8[4] = [30, 34, 30, MAT_TAG_FABRIC];
    let palm:    u8[4] = [144, 118, 86, MAT_TAG_FABRIC];
    let knuckle: u8[4] = [28, 30, 34, MAT_TAG_ARMOR];
    let finger:  u8[4] = [128, 104, 74, MAT_TAG_FABRIC];
    // Rounded cordura velcro wrist cuff + high-contrast coyote-tan palm + dark carbon knuckle guard
    push_skinned_capsule(verts, indices, bone, float3 { 0.0, 0.0, -0.05 }, float3 { 0.0, 0.0, 0.22 }, 0.048, 0.042, cuff);
    push_skinned_capsule(verts, indices, bone, float3 { 0.0, 0.002, 0.16 }, float3 { 0.0, 0.008, 0.74 }, 0.052, 0.036, palm);
    push_skinned_capsule(verts, indices, bone, float3 { -0.046, 0.034, 0.62 }, float3 { 0.046, 0.034, 0.62 }, 0.017, 0.017, knuckle);
    // 4 smooth rounded 2-phalanx curved coyote-tan fingers wrapping naturally around the weapon grip
    for fi in 4 {
        let fx: f32 = -0.036 + fi * 0.024;
        let arch: f32 = if fi == 1 || fi == 2 { 0.006 } else { 0.0 };
        push_skinned_capsule(verts, indices, bone,
                             float3 { fx, 0.012 + arch, 0.66 }, float3 { fx, 0.004 + arch, 0.96 },
                             0.0115, 0.012, finger);
        push_skinned_capsule(verts, indices, bone,
                             float3 { fx, 0.004 + arch, 0.94 }, float3 { fx, -0.038 + arch, 1.04 },
                             0.0105, 0.011, finger);
    }
    // Rounded 2-segment opposable thumb bracing along the side of the grip/handguard
    push_skinned_capsule(verts, indices, bone,
                         float3 { thumb_sign * 0.040, 0.010, 0.34 }, float3 { thumb_sign * 0.062, 0.028, 0.66 },
                         0.0155, 0.0145, finger);
    push_skinned_capsule(verts, indices, bone,
                         float3 { thumb_sign * 0.062, 0.028, 0.64 }, float3 { thumb_sign * 0.048, 0.036, 0.88 },
                         0.0135, 0.0125, finger);
}

fn build_fps_arms(verts: SkinnedVertex[>..]&, indices: u16[>..]&) {
    let sleeve: u8[4] = [74, 84, 64, MAT_TAG_FABRIC];
    let cuff:   u8[4] = [32, 36, 32, MAT_TAG_FABRIC];
    // Anatomically fuller tactical combat sleeves tapering cleanly into wrist cuffs & 5-digit gloves
    push_skinned_tube(verts, indices, 0, 1, 0.062, 0.052, sleeve, sleeve);
    push_skinned_tube(verts, indices, 1, 2, 0.052, 0.040, sleeve, cuff);
    push_gloved_hand(verts, indices, 2, -1.0);
    push_skinned_tube(verts, indices, 3, 4, 0.062, 0.052, sleeve, sleeve);
    push_skinned_tube(verts, indices, 4, 5, 0.052, 0.040, sleeve, cuff);
    push_gloved_hand(verts, indices, 5, 1.0);
}

fn ensure_targets(r: Renderer3D&, w: i64, h: i64) {
    if w < 1 || h < 1 { return; }
    if r.rt_w == w && r.rt_h == h && r.hdr_color.id != 0 { return; }
    release_tex(r.hdr_color);
    release_tex(r.hdr_depth);
    release_tex(r.hdr_hist_a);
    release_tex(r.hdr_hist_b);
    release_tex(r.ssao_tex);
    release_tex(r.ssao_tmp);
    release_tex(r.bloom_a);
    release_tex(r.bloom_b);
    r.rt_w = w;
    r.rt_h = h;
    r.has_history = false;
    let bw = max(1, w / 2) as i32;
    let bh = max(1, h / 2) as i32;
    r.hdr_color = gfx::texture(gfx::TextureDesc {
        format: gfx::RGBA16F, usage: gfx::SAMPLED | gfx::COLOR_TARGET,
        width: w as i32, height: h as i32,
    });
    r.hdr_depth = gfx::depth_target(w, h);
    r.hdr_hist_a = gfx::texture(gfx::TextureDesc {
        format: gfx::RGBA16F, usage: gfx::SAMPLED | gfx::COLOR_TARGET,
        width: w as i32, height: h as i32,
    });
    r.hdr_hist_b = gfx::texture(gfx::TextureDesc {
        format: gfx::RGBA16F, usage: gfx::SAMPLED | gfx::COLOR_TARGET,
        width: w as i32, height: h as i32,
    });
    r.ssao_tex = gfx::texture(gfx::TextureDesc {
        format: gfx::RGBA16F, usage: gfx::SAMPLED | gfx::COLOR_TARGET,
        width: bw, height: bh,
    });
    r.ssao_tmp = gfx::texture(gfx::TextureDesc {
        format: gfx::RGBA16F, usage: gfx::SAMPLED | gfx::COLOR_TARGET,
        width: bw, height: bh,
    });
    r.bloom_a = gfx::texture(gfx::TextureDesc {
        format: gfx::RGBA16F, usage: gfx::SAMPLED | gfx::COLOR_TARGET,
        width: bw, height: bh,
    });
    r.bloom_b = gfx::texture(gfx::TextureDesc {
        format: gfx::RGBA16F, usage: gfx::SAMPLED | gfx::COLOR_TARGET,
        width: bw, height: bh,
    });
}

fn upload_terrain(r: Renderer3D&, tf: terrain::Field&) {
    if !r.ready || tf.heights.len != terrain::CELLS { return; }
    if !tf.dirty && r.terrain_verts.len == terrain::CELLS { return; }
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
                pos: float3 { wx, h, wz },
                normal: n,
                scorch: float2 { sc, 0.0 },
            });
        }
    }
    gfx::update_buffer(r.terrain_vb, bytes_of(r.terrain_verts));
    tf.dirty = false;
}

fn outer_terrain_h(x: f32, z: f32) -> f32 {
    let d = max(0.0, max(abs(x), abs(z)) - terrain::HALF_SPAN);
    if d <= 0.01 { return 0.0; }
    let t = clamp(d / 30.0, 0.0, 1.0);
    let blend = t * t * (3.0 - 2.0 * t);
    let rise = clamp((d - 16.0) / 165.0, 0.0, 1.0);
    // Layered alpine rolling hills + sharp ridged rocky escarpments
    let hills = 5.8 * sin(x * 0.023 + 0.7) * cos(z * 0.021 - 0.5)
              + 8.2 * sin((x * 0.014 - z * 0.012) + 1.2)
              + 2.8 * sin(x * 0.058) * sin(z * 0.054);
    let ridge = (1.0 - abs(sin(x * 0.018 + z * 0.014 + 0.4))) * 6.5 * clamp((d - 14.0) / 55.0, 0.0, 1.0);
    return blend * (hills + ridge + rise * rise * 34.0 + 1.1);
}

fn build_outer_terrain(verts: TerrainVertex[>..]&, indices: u16[>..]&) {
    // 12 concentric square rings from HALF_SPAN (37.6m) to 260m, 56 segs per side -> sculpted alpine valley.
    let rings: f32[12] = [37.6, 43.0, 50.0, 60.0, 74.0, 92.0, 114.0, 138.0, 166.0, 196.0, 228.0, 260.0];
    let segs: i64 = 56;
    let ring_verts: i64 = segs * 4;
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
    r.burst_count = clamp((power * 1.7) as i64, 70, 210);
}

// Persistent world-space decal ring buffer (0=bullet hole, 1=blast scorch, 2=oil stain).
fn add_decal(r: Renderer3D&, pos: float3, normal: float3, radius: f32, kind: i32) {
    if r.decals_cpu.len < MAX_DECALS { r.decals_cpu.resize(MAX_DECALS, GpuDecal { .. }); }
    let idx = r.decal_cursor % MAX_DECALS;
    r.decal_cursor += 1;
    let n = if length(normal) > 0.001 { normalize(normal) } else { float3 { 0.0, 1.0, 0.0 } };
    r.decals_cpu[idx] = GpuDecal {
        pos_rad: float4 { pos.x, pos.y, pos.z, max(0.08, radius) },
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
        gfx::update_buffer(r.mat_buf, bytes_of(lib.entries));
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
    r.skin_draw_ready = true;
}

// Real-time 108-probe 3D Irradiance Grid GI update (warm ground bounce + cool sky fill + clamped dynamic light bounce!).
fn update_gi_probes(r: Renderer3D&, sun: float3, weather: i32, active_lights: i64) {
    if r.gi_probes.len != GI_PROBES { r.gi_probes.resize(GI_PROBES, float4 { 0.0, 0.0, 0.0, 1.0 }); }
    let sky_b = if weather == WEATHER_STORM { float3 { 0.08, 0.12, 0.18 } }
                else if weather == WEATHER_DUSK { float3 { 0.05, 0.06, 0.14 } }
                else { float3 { 0.12, 0.22, 0.38 } };
    let sun_b = if weather == WEATHER_STORM { float3 { 0.05, 0.05, 0.06 } }
                else if weather == WEATHER_DUSK { float3 { 0.16, 0.07, 0.03 } }
                else { float3 { 0.34, 0.22, 0.11 } };
    let sun_y = clamp(sun.y, 0.12, 1.0);
    for iy in GI_NY {
        let py: f32 = 1.0 + iy * 6.0;
        let h_t: f32 = iy / 2.0;
        for iz in GI_NZ {
            let pz: f32 = -25.0 + iz * 10.0;
            for ix in GI_NX {
                let px: f32 = -25.0 + ix * 10.0;
                // Distinct warm earth/concrete ground bounce at iy=0, cool azure sky fill at iy=2
                let sky_w = 0.35 + 0.65 * h_t;
                let gnd_w = (1.0 - 0.65 * h_t) * (0.45 + 0.55 * sun_y);
                var irr = sky_b * float3 { sky_w, sky_w, sky_w }
                        + sun_b * float3 { gnd_w, gnd_w, gnd_w };
                // Accumulate indirect multi-bounce from dynamic lights with soft energy conservation clamp
                var dyn_irr = float3 { 0.0, 0.0, 0.0 };
                for li in active_lights {
                    let lt = r.lights_cpu[li];
                    if lt.color_kind.w < 0.5 { continue; }
                    let dx = px - lt.pos_rad.x;
                    let dy = py - lt.pos_rad.y;
                    let dz = pz - lt.pos_rad.z;
                    let d2 = dx * dx + dy * dy + dz * dz;
                    let rad = max(4.0, lt.pos_rad.w * 1.25);
                    if d2 < rad * rad {
                        let d = sqrt(d2);
                        let w = (1.0 - d / rad) * (1.0 - d / rad) / (1.0 + d2 * 0.08);
                        dyn_irr = dyn_irr + float3 { lt.color_kind.x * w * 0.05, lt.color_kind.y * w * 0.05, lt.color_kind.z * w * 0.05 };
                    }
                }
                // Soft Reinhard cap on dynamic probe injection so headlights never saturate GI to white!
                irr = irr + float3 {
                    dyn_irr.x / (1.0 + dyn_irr.x) * 0.55,
                    dyn_irr.y / (1.0 + dyn_irr.y) * 0.55,
                    dyn_irr.z / (1.0 + dyn_irr.z) * 0.55,
                };
                let idx = (iy * GI_NZ + iz) * GI_NX + ix;
                r.gi_probes[idx] = float4 { irr.x, irr.y, irr.z, 1.0 };
            }
        }
    }
    if r.ready && r.probe_buf.id != 0 {
        gfx::update_buffer(r.probe_buf, bytes_of(r.gi_probes));
    }
}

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

fn shutdown(r: Renderer3D&) {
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
    release_buf(r.rock_inst_vb);
    release_buf(r.terrain_vb);    release_buf(r.terrain_ib);
    release_buf(r.outer_vb);      release_buf(r.outer_ib);
    release_buf(r.part_vb);       release_buf(r.part_ib);
    release_buf(r.part_inst_vb);  release_buf(r.gpu_part_buf);
    release_buf(r.mat_buf);       release_buf(r.light_buf);
    release_buf(r.decal_buf);     release_buf(r.probe_buf);
    release_buf(r.bone_buf);      release_buf(r.skin_vb);
    release_buf(r.skin_ib);

    release_pipe(r.sky_pipe);
    release_pipe(r.shadow_near_p);  release_pipe(r.shadow_far_p);
    release_pipe(r.tshadow_near_p); release_pipe(r.tshadow_far_p);
    release_pipe(r.pbr_pipe);       release_pipe(r.wire_pipe);
    release_pipe(r.skin_pipe);
    release_pipe(r.terrain_pipe);   release_pipe(r.terrain_wire);
    release_pipe(r.part_alpha);     release_pipe(r.part_add);
    release_pipe(r.gpu_part_pipe);
    if r.gpu_part_comp.id != 0 {
        gfx::release(r.gpu_part_comp);
        r.gpu_part_comp = gfx::ComputePipeline { 0 };
    }
    release_pipe(r.ssao_pipe);      release_pipe(r.ssao_blur_pipe);
    release_pipe(r.taa_pipe);
    release_pipe(r.extract_pipe);   release_pipe(r.blur_pipe);
    release_pipe(r.tonemap_pipe);

    release_tex(r.csm_near);   release_tex(r.csm_far);
    release_tex(r.hdr_color);  release_tex(r.hdr_depth);
    release_tex(r.hdr_hist_a); release_tex(r.hdr_hist_b);
    release_tex(r.ssao_tex);   release_tex(r.ssao_tmp);
    release_tex(r.bloom_a);    release_tex(r.bloom_b);

    release_samp(r.shadow_cmp);
    release_samp(r.linear_clamp);
    release_samp(r.nearest_clamp);

    r.terrain_verts.clear();
    r.alpha_parts.clear();
    r.add_parts.clear();
    r.part_upload.clear();
    r.lights_cpu.clear();
    r.decals_cpu.clear();
    r.gi_probes.clear();
    r.has_history = false;
    r.skin_draw_ready = false;
    r.rt_w = 0;
    r.rt_h = 0;
    r.ready = false;
}

fn live_handles(r: const Renderer3D&) -> i64 {
    var n: i64 = 0;
    if r.cube_vb.id != 0 { n += 1; }      if r.cube_ib.id != 0 { n += 1; }
    if r.cyl_vb.id != 0 { n += 1; }       if r.cyl_ib.id != 0 { n += 1; }
    if r.cone_vb.id != 0 { n += 1; }      if r.cone_ib.id != 0 { n += 1; }
    if r.shard_vb.id != 0 { n += 1; }     if r.shard_ib.id != 0 { n += 1; }
    if r.pine_vb.id != 0 { n += 1; }      if r.pine_ib.id != 0 { n += 1; }
    if r.grass_vb.id != 0 { n += 1; }     if r.grass_ib.id != 0 { n += 1; }
    if r.rock_vb.id != 0 { n += 1; }      if r.rock_ib.id != 0 { n += 1; }
    if r.inst_vb.id != 0 { n += 1; }      if r.cyl_inst_vb.id != 0 { n += 1; }
    if r.cone_inst_vb.id != 0 { n += 1; } if r.shard_inst_vb.id != 0 { n += 1; }
    if r.pine_inst_vb.id != 0 { n += 1; } if r.grass_inst_vb.id != 0 { n += 1; }
    if r.rock_inst_vb.id != 0 { n += 1; }
    if r.terrain_vb.id != 0 { n += 1; }   if r.terrain_ib.id != 0 { n += 1; }
    if r.outer_vb.id != 0 { n += 1; }     if r.outer_ib.id != 0 { n += 1; }
    if r.part_vb.id != 0 { n += 1; }      if r.part_ib.id != 0 { n += 1; }
    if r.part_inst_vb.id != 0 { n += 1; } if r.gpu_part_buf.id != 0 { n += 1; }
    if r.mat_buf.id != 0 { n += 1; }      if r.light_buf.id != 0 { n += 1; }
    if r.decal_buf.id != 0 { n += 1; }    if r.probe_buf.id != 0 { n += 1; }
    if r.bone_buf.id != 0 { n += 1; }     if r.skin_vb.id != 0 { n += 1; }
    if r.skin_ib.id != 0 { n += 1; }
    if r.sky_pipe.id != 0 { n += 1; }
    if r.shadow_near_p.id != 0 { n += 1; }  if r.shadow_far_p.id != 0 { n += 1; }
    if r.tshadow_near_p.id != 0 { n += 1; } if r.tshadow_far_p.id != 0 { n += 1; }
    if r.pbr_pipe.id != 0 { n += 1; }       if r.wire_pipe.id != 0 { n += 1; }
    if r.skin_pipe.id != 0 { n += 1; }
    if r.terrain_pipe.id != 0 { n += 1; }   if r.terrain_wire.id != 0 { n += 1; }
    if r.part_alpha.id != 0 { n += 1; }     if r.part_add.id != 0 { n += 1; }
    if r.gpu_part_pipe.id != 0 { n += 1; }  if r.gpu_part_comp.id != 0 { n += 1; }
    if r.ssao_pipe.id != 0 { n += 1; }      if r.ssao_blur_pipe.id != 0 { n += 1; }
    if r.taa_pipe.id != 0 { n += 1; }
    if r.extract_pipe.id != 0 { n += 1; }   if r.blur_pipe.id != 0 { n += 1; }
    if r.tonemap_pipe.id != 0 { n += 1; }
    if r.csm_near.id != 0 { n += 1; }       if r.csm_far.id != 0 { n += 1; }
    if r.hdr_color.id != 0 { n += 1; }      if r.hdr_depth.id != 0 { n += 1; }
    if r.hdr_hist_a.id != 0 { n += 1; }     if r.hdr_hist_b.id != 0 { n += 1; }
    if r.ssao_tex.id != 0 { n += 1; }       if r.ssao_tmp.id != 0 { n += 1; }
    if r.bloom_a.id != 0 { n += 1; }        if r.bloom_b.id != 0 { n += 1; }
    if r.shadow_cmp.id != 0 { n += 1; }
    if r.linear_clamp.id != 0 { n += 1; }
    if r.nearest_clamp.id != 0 { n += 1; }
    return n;
}

fn init(r: Renderer3D&) {
    if r.ready { shutdown(r); }
    var verts: Vertex[>..] = [];
    var indices: u16[>..] = [];
    build_cube(verts, indices);
    r.cube_vb = gfx::vertex_buffer(bytes_of(verts));
    r.cube_ib = gfx::index_buffer(bytes_of(indices));
    r.cube_indices = indices.len;

    verts.clear();
    indices.clear();
    build_cylinder(verts, indices);
    r.cyl_vb = gfx::vertex_buffer(bytes_of(verts));
    r.cyl_ib = gfx::index_buffer(bytes_of(indices));
    r.cyl_indices = indices.len;

    verts.clear();
    indices.clear();
    build_cone(verts, indices);
    r.cone_vb = gfx::vertex_buffer(bytes_of(verts));
    r.cone_ib = gfx::index_buffer(bytes_of(indices));
    r.cone_indices = indices.len;

    verts.clear();
    indices.clear();
    build_shard_mesh(verts, indices);
    r.shard_vb = gfx::vertex_buffer(bytes_of(verts));
    r.shard_ib = gfx::index_buffer(bytes_of(indices));
    r.shard_indices = indices.len;

    verts.clear();
    indices.clear();
    build_pine_crown(verts, indices);
    r.pine_vb = gfx::vertex_buffer(bytes_of(verts));
    r.pine_ib = gfx::index_buffer(bytes_of(indices));
    r.pine_indices = indices.len;

    verts.clear();
    indices.clear();
    build_grass_tuft(verts, indices);
    r.grass_vb = gfx::vertex_buffer(bytes_of(verts));
    r.grass_ib = gfx::index_buffer(bytes_of(indices));
    r.grass_indices = indices.len;

    verts.clear();
    indices.clear();
    build_boulder(verts, indices);
    r.rock_vb = gfx::vertex_buffer(bytes_of(verts));
    r.rock_ib = gfx::index_buffer(bytes_of(indices));
    r.rock_indices = indices.len;

    let one_box: BoxInstance[1] = [default<BoxInstance>()];
    let empty: u8[>..] = [];
    let ibytes = bytes_of(one_box).len;
    r.inst_vb = gfx::buffer(gfx::BUFFER_VERTEX, MAX_INSTANCES * ibytes, empty);
    r.cyl_inst_vb = gfx::buffer(gfx::BUFFER_VERTEX, 1024 * ibytes, empty);
    r.cone_inst_vb = gfx::buffer(gfx::BUFFER_VERTEX, 1024 * ibytes, empty);
    r.shard_inst_vb = gfx::buffer(gfx::BUFFER_VERTEX, 1024 * ibytes, empty);
    r.pine_inst_vb = gfx::buffer(gfx::BUFFER_VERTEX, 512 * ibytes, empty);
    r.grass_inst_vb = gfx::buffer(gfx::BUFFER_VERTEX, 1024 * ibytes, empty);
    r.rock_inst_vb = gfx::buffer(gfx::BUFFER_VERTEX, 256 * ibytes, empty);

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

    // Seamless outer rolling battlefield valley skirt extending from 37.6m to 255m
    var o_verts: TerrainVertex[>..] = [];
    var o_idx: u16[>..] = [];
    build_outer_terrain(o_verts, o_idx);
    r.outer_vb = gfx::vertex_buffer(bytes_of(o_verts));
    r.outer_ib = gfx::index_buffer(bytes_of(o_idx));
    r.outer_indices = o_idx.len;

    let quad_v: PartVertex[4] = [
        PartVertex { corner: float2 { -1.0, -1.0 } },
        PartVertex { corner: float2 {  1.0, -1.0 } },
        PartVertex { corner: float2 {  1.0,  1.0 } },
        PartVertex { corner: float2 { -1.0,  1.0 } },
    ];
    let quad_i: u16[6] = [0, 1, 2, 0, 2, 3];
    r.part_vb = gfx::vertex_buffer(bytes_of(quad_v));
    r.part_ib = gfx::index_buffer(bytes_of(quad_i));
    let one_part: PartInstance[1] = [default<PartInstance>()];
    r.part_inst_vb = gfx::buffer(gfx::BUFFER_VERTEX, MAX_PART_INST * bytes_of(one_part).len, empty);

    var zero_gpu: GpuParticle[>..] = [];
    zero_gpu.resize(GPU_PARTICLES, default<GpuParticle>());
    r.gpu_part_buf = gfx::buffer(gfx::BUFFER_COMPUTE_WRITE | gfx::BUFFER_STORAGE, bytes_of(zero_gpu));

    // Data-driven GPU storage buffers: MaterialTable(16), LightList(64), DecalList(128), GI Probes(108), BonePalette(32)
    var def_mats = materials::Library { .. };
    materials::init_defaults(def_mats);
    r.mat_buf = gfx::buffer(gfx::BUFFER_STORAGE, bytes_of(def_mats.entries));

    r.lights_cpu.clear();
    r.lights_cpu.resize(MAX_LIGHTS, GpuLight { .. });
    r.light_buf = gfx::buffer(gfx::BUFFER_STORAGE, bytes_of(r.lights_cpu));

    r.decals_cpu.clear();
    r.decals_cpu.resize(MAX_DECALS, GpuDecal { .. });
    r.decal_cursor = 0;
    r.decal_buf = gfx::buffer(gfx::BUFFER_STORAGE, bytes_of(r.decals_cpu));

    r.gi_probes.clear();
    r.gi_probes.resize(GI_PROBES, float4 { 0.14, 0.13, 0.11, 1.0 });
    r.probe_buf = gfx::buffer(gfx::BUFFER_STORAGE, bytes_of(r.gi_probes));

    let id_bones: skeleton::Mat4[32] = [skeleton::mat4_identity(); 32];
    r.bone_buf = gfx::buffer(gfx::BUFFER_STORAGE, bytes_of(id_bones));

    var sverts: SkinnedVertex[>..] = [];
    var sidx: u16[>..] = [];
    build_fps_arms(sverts, sidx);
    r.skin_vb = gfx::vertex_buffer(bytes_of(sverts));
    r.skin_ib = gfx::index_buffer(bytes_of(sidx));
    r.skin_indices = sidx.len;

    // Pipelines
    let fs_vs = embed_shader("vert", FULLSCREEN_VS);
    let post_desc = gfx::PipelineDesc { cull: gfx::CULL_NONE, depth_test: false, depth_write: false };
    r.sky_pipe = gfx::pipeline(fs_vs, embed_shader("frag", SKY_FS), post_desc);

    var pbr_desc = gfx::PipelineDesc {
        cull: gfx::CULL_BACK, depth_test: true, depth_write: true, instance_location: 2,
    };
    pbr_desc.formats[5] = gfx::VERTEX_UBYTE4_NORM;
    let pbr_fs = embed_shader("frag", PBR_FS);
    let pbr_vs = embed_shader("vert", BOX_INPUT_VS, PBR_VS);
    r.pbr_pipe = gfx::pipeline(pbr_vs, pbr_fs, pbr_desc);

    var wire_desc = pbr_desc;
    wire_desc.wireframe = true;
    wire_desc.cull = gfx::CULL_NONE;
    r.wire_pipe = gfx::pipeline(pbr_vs, pbr_fs, wire_desc);

    var skin_desc = gfx::PipelineDesc {
        cull: gfx::CULL_NONE, depth_test: true, depth_write: true,
    };
    skin_desc.formats[2] = gfx::VERTEX_UBYTE4_NORM;
    skin_desc.formats[3] = gfx::VERTEX_UBYTE4;
    r.skin_pipe = gfx::pipeline(embed_shader("vert", SKIN_VS), pbr_fs, skin_desc);

    let t_desc = gfx::PipelineDesc { cull: gfx::CULL_BACK, depth_test: true, depth_write: true };
    let t_vs = embed_shader("vert", TERRAIN_INPUT_VS, TERRAIN_VS);
    r.terrain_pipe = gfx::pipeline(t_vs, pbr_fs, t_desc);
    var tw_desc = t_desc;
    tw_desc.wireframe = true;
    tw_desc.cull = gfx::CULL_NONE;
    r.terrain_wire = gfx::pipeline(t_vs, pbr_fs, tw_desc);

    var sh_desc = gfx::PipelineDesc {
        cull: gfx::CULL_FRONT, depth_test: true, depth_write: true, instance_location: 2,
        depth_bias: 0.45, depth_bias_slope: 1.05,
    };
    sh_desc.formats[5] = gfx::VERTEX_UBYTE4_NORM;
    let empty_fs = embed_shader("frag", "void main() { }");
    r.shadow_near_p = gfx::pipeline(embed_shader("vert", BOX_INPUT_VS, SHADOW_NEAR_VS), empty_fs, sh_desc);
    r.shadow_far_p  = gfx::pipeline(embed_shader("vert", BOX_INPUT_VS, SHADOW_FAR_VS),  empty_fs, sh_desc);

    let tsh_desc = gfx::PipelineDesc {
        cull: gfx::CULL_NONE, depth_test: true, depth_write: true,
        depth_bias: 1.25, depth_bias_slope: 1.9,
    };
    r.tshadow_near_p = gfx::pipeline(embed_shader("vert", TERRAIN_INPUT_VS, TERRAIN_SHADOW_NEAR_VS), empty_fs, tsh_desc);
    r.tshadow_far_p  = gfx::pipeline(embed_shader("vert", TERRAIN_INPUT_VS, TERRAIN_SHADOW_FAR_VS),  empty_fs, tsh_desc);

    let pa_desc = gfx::PipelineDesc {
        cull: gfx::CULL_NONE, depth_test: true, depth_write: false,
        blend: gfx::BLEND_ALPHA, instance_location: 1,
    };
    let padd_desc = gfx::PipelineDesc {
        cull: gfx::CULL_NONE, depth_test: true, depth_write: false,
        blend: gfx::BLEND_ADD, instance_location: 1,
    };
    let part_vs = embed_shader("vert", PART_VS);
    let part_fs = embed_shader("frag", PART_FS);
    r.part_alpha = gfx::pipeline(part_vs, part_fs, pa_desc);
    r.part_add = gfx::pipeline(part_vs, part_fs, padd_desc);

    let gp_desc = gfx::PipelineDesc {
        cull: gfx::CULL_NONE, depth_test: true, depth_write: false, blend: gfx::BLEND_ADD,
    };
    r.gpu_part_pipe = gfx::pipeline(embed_shader("vert", GPU_PART_VS), part_fs, gp_desc);
    r.gpu_part_comp = gfx::compute_pipeline(embed_shader("comp", GPU_PART_CS));

    r.ssao_pipe = gfx::pipeline(fs_vs, embed_shader("frag", SSAO_FS), post_desc);
    r.ssao_blur_pipe = gfx::pipeline(fs_vs, embed_shader("frag", SSAO_BLUR_FS), post_desc);
    r.taa_pipe = gfx::pipeline(fs_vs, embed_shader("frag", TAA_FS), post_desc);
    r.extract_pipe = gfx::pipeline(fs_vs, embed_shader("frag", BLOOM_EXTRACT_FS), post_desc);
    r.blur_pipe = gfx::pipeline(fs_vs, embed_shader("frag", BLOOM_BLUR_FS), post_desc);
    r.tonemap_pipe = gfx::pipeline(fs_vs, embed_shader("frag", TONEMAP_FS), post_desc);

    r.csm_near = gfx::depth_target(SHADOW_SIZE, SHADOW_SIZE);
    r.csm_far  = gfx::depth_target(SHADOW_SIZE, SHADOW_SIZE);
    r.shadow_cmp = gfx::shadow_sampler();
    r.linear_clamp = gfx::sampler(gfx::LINEAR, gfx::CLAMP);
    r.nearest_clamp = gfx::sampler(gfx::NEAREST, gfx::CLAMP);

    let sz = gfx::screen_size();
    ensure_targets(r, sz.x, sz.y);
    r.ready = true;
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
            burst_pos: float4 { r.burst_origin.x, r.burst_origin.y, r.burst_origin.z, start_i },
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
                  dst: BoxInstance[>..]&, culled: i64&) -> i64 {
    dst.clear();
    let lim = min(src.len, cap);
    for i in lim {
        let inst = src[i];
        let rad = length(inst.half) * 1.15;
        if culling::sphere_visible(f, inst.position, rad) {
            dst.push(inst);
        } else {
            culled += 1;
        }
    }
    return dst.len;
}

fn render(r: Renderer3D&, boxes: const BoxInstance[:],
          cylinders: const BoxInstance[:], cones: const BoxInstance[:], shards: const BoxInstance[:],
          pines: const BoxInstance[:], grass: const BoxInstance[:], rocks: const BoxInstance[:],
          tf: terrain::Field&, pool: const particles::Pool&,
          eye: float3, target: float3, sun_elevation: f32,
          debug_mode: i32, time_sec: f32, dt: f32,
          weather: i32 = 0, lightning: f32 = 0.0,
          extra_lights: const GpuLight[:] = [],
          taa_enabled: bool = true, quality_tier: i32 = 3) {
    let sz = gfx::screen_size();
    if sz.x < 1 || sz.y < 1 { return; }
    ensure_targets(r, sz.x, sz.y);
    upload_terrain(r, tf);
    step_gpu_particles(r, dt, time_sec);

    let box_count = min(boxes.len, MAX_INSTANCES);
    if box_count > 0 { gfx::update_buffer(r.inst_vb, bytes_of(boxes[..box_count])); }
    let cyl_count = min(cylinders.len, 1024);
    if cyl_count > 0 { gfx::update_buffer(r.cyl_inst_vb, bytes_of(cylinders[..cyl_count])); }
    let cone_count = min(cones.len, 1024);
    if cone_count > 0 { gfx::update_buffer(r.cone_inst_vb, bytes_of(cones[..cone_count])); }
    let shard_count = min(shards.len, 1024);
    if shard_count > 0 { gfx::update_buffer(r.shard_inst_vb, bytes_of(shards[..shard_count])); }
    let pine_count = min(pines.len, 512);
    if pine_count > 0 { gfx::update_buffer(r.pine_inst_vb, bytes_of(pines[..pine_count])); }
    let grass_count = min(grass.len, 1024);
    if grass_count > 0 { gfx::update_buffer(r.grass_inst_vb, bytes_of(grass[..grass_count])); }
    let rock_count = min(rocks.len, 256);
    if rock_count > 0 { gfx::update_buffer(r.rock_inst_vb, bytes_of(rocks[..rock_count])); }

    let aspect = sz.x as f32 / sz.y;
    let up = float3 { 0.0, 1.0, 0.0 };
    let fov: f32 = 0.96;
    let view = gfx::look_at(eye, target, up);
    let proj_raw = gfx::perspective(fov, aspect, 0.12, 280.0);
    let view_proj_unjit = gfx::mul(proj_raw, view);
    var proj = proj_raw;
    let use_taa = taa_enabled && debug_mode == DEBUG_PBR && quality_tier >= 2;
    if use_taa {
        let j_idx = (r.taa_frame % 8) + 1;
        let jx = (halton(j_idx, 2) - 0.5) * (1.25 / sz.x);
        let jy = (halton(j_idx, 3) - 0.5) * (1.25 / sz.y);
        proj.c2.x += jx;
        proj.c2.y += jy;
    }
    let view_proj = gfx::mul(proj, view);

    let eff_elev: f32 = if weather == WEATHER_DUSK { min(sun_elevation, 0.16) } else { sun_elevation };
    let elev = clamp(eff_elev, 0.12, 1.42);
    // Front-3/4 oblique Frostbite sun azimuth: creates dramatic side-rim sculpting, puddle glints & god-rays!
    let azim: f32 = if weather == WEATHER_DUSK { -1.85 } else { -1.58 };
    let sun = normalize(float3 { cos(elev) * cos(azim), sin(elev), cos(elev) * sin(azim) });
    let sun_eye = sun * float3 { 68.0, 68.0, 68.0 };
    let light_view = gfx::look_at(sun_eye, float3 { 0.0, 2.0, 0.0 }, up);
    let near_vp = gfx::mul(gfx::ortho(-22.0, 22.0, -22.0, 22.0, 1.0, 145.0), light_view);
    let far_vp  = gfx::mul(gfx::ortho(-68.0, 68.0, -68.0, 68.0, 1.0, 175.0), light_view);
    let wind_str: f32 = if weather == WEATHER_STORM { 1.45 } else { 0.35 };
    let scene = SceneUBO {
        view_proj: view_proj,
        light_near_vp: near_vp,
        light_far_vp: far_vp,
        env_time: float4 { time_sec, wind_str, weather, 0.0 },
    };

    // Pass 1a: CSM Near Shadow Cascade (2048x2048, +-22m high detail)
    gfx::begin_pass(gfx::PassDesc { depth: r.csm_near });
    gfx::uniforms(gfx::VERTEX, 0, scene);
    gfx::bind(r.shadow_near_p);
    if box_count > 0 {
        gfx::bind_vertex_buffer(0, r.cube_vb, 0);
        gfx::bind_vertex_buffer(1, r.inst_vb, 0);
        gfx::bind_index_buffer(r.cube_ib, 2);
        gfx::draw_indexed_instanced(r.cube_indices, box_count);
    }
    if cyl_count > 0 {
        gfx::bind_vertex_buffer(0, r.cyl_vb, 0);
        gfx::bind_vertex_buffer(1, r.cyl_inst_vb, 0);
        gfx::bind_index_buffer(r.cyl_ib, 2);
        gfx::draw_indexed_instanced(r.cyl_indices, cyl_count);
    }
    if cone_count > 0 {
        gfx::bind_vertex_buffer(0, r.cone_vb, 0);
        gfx::bind_vertex_buffer(1, r.cone_inst_vb, 0);
        gfx::bind_index_buffer(r.cone_ib, 2);
        gfx::draw_indexed_instanced(r.cone_indices, cone_count);
    }
    if shard_count > 0 {
        gfx::bind_vertex_buffer(0, r.shard_vb, 0);
        gfx::bind_vertex_buffer(1, r.shard_inst_vb, 0);
        gfx::bind_index_buffer(r.shard_ib, 2);
        gfx::draw_indexed_instanced(r.shard_indices, shard_count);
    }
    if pine_count > 0 {
        gfx::bind_vertex_buffer(0, r.pine_vb, 0);
        gfx::bind_vertex_buffer(1, r.pine_inst_vb, 0);
        gfx::bind_index_buffer(r.pine_ib, 2);
        gfx::draw_indexed_instanced(r.pine_indices, pine_count);
    }
    if rock_count > 0 {
        gfx::bind_vertex_buffer(0, r.rock_vb, 0);
        gfx::bind_vertex_buffer(1, r.rock_inst_vb, 0);
        gfx::bind_index_buffer(r.rock_ib, 2);
        gfx::draw_indexed_instanced(r.rock_indices, rock_count);
    }
    gfx::bind(r.tshadow_near_p);
    gfx::bind_vertex_buffer(0, r.terrain_vb, 0);
    gfx::bind_index_buffer(r.terrain_ib, 2);
    gfx::draw_indexed(r.terrain_indices);
    gfx::end_pass();

    // Pass 1b: CSM Far Shadow Cascade (2048x2048, +-62m wide battlefield)
    gfx::begin_pass(gfx::PassDesc { depth: r.csm_far });
    gfx::uniforms(gfx::VERTEX, 0, scene);
    gfx::bind(r.shadow_far_p);
    if box_count > 0 {
        gfx::bind_vertex_buffer(0, r.cube_vb, 0);
        gfx::bind_vertex_buffer(1, r.inst_vb, 0);
        gfx::bind_index_buffer(r.cube_ib, 2);
        gfx::draw_indexed_instanced(r.cube_indices, box_count);
    }
    if cyl_count > 0 {
        gfx::bind_vertex_buffer(0, r.cyl_vb, 0);
        gfx::bind_vertex_buffer(1, r.cyl_inst_vb, 0);
        gfx::bind_index_buffer(r.cyl_ib, 2);
        gfx::draw_indexed_instanced(r.cyl_indices, cyl_count);
    }
    if cone_count > 0 {
        gfx::bind_vertex_buffer(0, r.cone_vb, 0);
        gfx::bind_vertex_buffer(1, r.cone_inst_vb, 0);
        gfx::bind_index_buffer(r.cone_ib, 2);
        gfx::draw_indexed_instanced(r.cone_indices, cone_count);
    }
    if shard_count > 0 {
        gfx::bind_vertex_buffer(0, r.shard_vb, 0);
        gfx::bind_vertex_buffer(1, r.shard_inst_vb, 0);
        gfx::bind_index_buffer(r.shard_ib, 2);
        gfx::draw_indexed_instanced(r.shard_indices, shard_count);
    }
    if pine_count > 0 {
        gfx::bind_vertex_buffer(0, r.pine_vb, 0);
        gfx::bind_vertex_buffer(1, r.pine_inst_vb, 0);
        gfx::bind_index_buffer(r.pine_ib, 2);
        gfx::draw_indexed_instanced(r.pine_indices, pine_count);
    }
    if rock_count > 0 {
        gfx::bind_vertex_buffer(0, r.rock_vb, 0);
        gfx::bind_vertex_buffer(1, r.rock_inst_vb, 0);
        gfx::bind_index_buffer(r.rock_ib, 2);
        gfx::draw_indexed_instanced(r.rock_indices, rock_count);
    }
    gfx::bind(r.tshadow_far_p);
    gfx::bind_vertex_buffer(0, r.terrain_vb, 0);
    gfx::bind_index_buffer(r.terrain_ib, 2);
    gfx::draw_indexed(r.terrain_indices);
    gfx::end_pass();

    // Populate 64-Light Dynamic SSBO (explosions + RPG/IFV extra_lights + Dusk/Storm floodlight spotlights)
    if r.lights_cpu.len != MAX_LIGHTS { r.lights_cpu.resize(MAX_LIGHTS, GpuLight { .. }); }
    var lcount: i64 = 0;
    for i in 4 {
        let fl = pool.lights[i];
        let power = particles::light_intensity(fl);
        if power > 0.01 && lcount < MAX_LIGHTS {
            r.lights_cpu[lcount] = GpuLight {
                pos_rad: float4 { fl.pos.x, fl.pos.y, fl.pos.z, fl.radius },
                color_kind: float4 { fl.color.x * power, fl.color.y * power, fl.color.z * power, 1.0 },
                dir_cone: float4 { 0.0, -1.0, 0.0, 0.0 },
            };
            lcount += 1;
        }
    }
    for el in extra_lights {
        if lcount < MAX_LIGHTS && el.color_kind.w > 0.5 {
            r.lights_cpu[lcount] = el;
            lcount += 1;
        }
    }
    if weather == WEATHER_STORM || weather == WEATHER_DUSK {
        let fl_power: f32 = if weather == WEATHER_DUSK { 96.0 } else { 52.0 };
        let towers: float2[4] = [
            float2 { -24.0, -22.0 }, float2 {  24.0, -22.0 },
            float2 { -24.0,  22.0 }, float2 {  24.0,  22.0 },
        ];
        for ft in towers {
            if lcount < MAX_LIGHTS {
                let aim = normalize(float3 { -ft.x * 0.55, -15.2, -ft.y * 0.55 });
                r.lights_cpu[lcount] = GpuLight {
                    pos_rad: float4 { ft.x, 15.2, ft.y, 54.0 },
                    color_kind: float4 { 1.0 * fl_power, 0.84 * fl_power, 0.56 * fl_power, 2.0 },
                    dir_cone: float4 { aim.x, aim.y, aim.z, 0.50 },
                };
                lcount += 1;
            }
        }
    }
    for i in lcount..MAX_LIGHTS { r.lights_cpu[i] = GpuLight { .. }; }
    gfx::update_buffer(r.light_buf, bytes_of(r.lights_cpu));
    r.last_lights = lcount;

    // Update 108-probe 3D Irradiance Grid GI from active sky, sun, blasts & spotlights!
    let gi_str: f32 = if quality_tier >= 1 { 0.65 } else { 0.0 };
    if gi_str > 0.0 { update_gi_probes(r, sun, weather, lcount); }

    let fog_dens: f32 = if weather == WEATHER_STORM { 0.0032 } else if weather == WEATHER_DUSK { 0.0022 } else { 0.0020 };
    let wet_val: f32 = if weather == WEATHER_STORM { 0.85 } else if weather == WEATHER_DUSK { 0.25 } else { 0.12 };
    let active_decals = min(r.decal_cursor, MAX_DECALS);
    let l_ubo = LightUBO {
        sun_dir: float4 { sun.x, sun.y, sun.z, debug_mode },
        eye_pos: float4 { eye.x, eye.y, eye.z, time_sec },
        haze: float4 { 0.44, 0.52, 0.64, fog_dens },
        weather_info: float4 { weather, wet_val, lightning, lcount },
        decal_info: float4 { active_decals, gi_str, quality_tier, 0.0 },
    };

    let fwd = normalize(target - eye);
    let cam_r = normalize(cross(fwd, up));
    let cam_u = cross(cam_r, fwd);
    let tan_hf = tan(fov * 0.5);
    var draws: i64 = 0;

    // 6-Plane Gribb-Hartmann Frustum Culling for the Main PBR Pass (keeps CSM shadow casters complete!)
    let frust = culling::extract_frustum(view_proj_unjit.c0, view_proj_unjit.c1, view_proj_unjit.c2, view_proj_unjit.c3);
    var culled_n: i64 = 0;
    let vis_boxes  = filter_frustum(frust, boxes,     MAX_INSTANCES, r.cull_boxes,  culled_n);
    let vis_cyls   = filter_frustum(frust, cylinders, 1024,          r.cull_cyls,   culled_n);
    let vis_cones  = filter_frustum(frust, cones,     1024,          r.cull_cones,  culled_n);
    let vis_shards = filter_frustum(frust, shards,    1024,          r.cull_shards, culled_n);
    let vis_pines  = filter_frustum(frust, pines,     512,           r.cull_pines,  culled_n);
    let vis_grass  = filter_frustum(frust, grass,     1024,          r.cull_grass,  culled_n);
    let vis_rocks  = filter_frustum(frust, rocks,     256,           r.cull_rocks,  culled_n);
    if vis_boxes  > 0 { gfx::update_buffer(r.inst_vb,       bytes_of(r.cull_boxes)); }
    if vis_cyls   > 0 { gfx::update_buffer(r.cyl_inst_vb,   bytes_of(r.cull_cyls)); }
    if vis_cones  > 0 { gfx::update_buffer(r.cone_inst_vb,  bytes_of(r.cull_cones)); }
    if vis_shards > 0 { gfx::update_buffer(r.shard_inst_vb, bytes_of(r.cull_shards)); }
    if vis_pines  > 0 { gfx::update_buffer(r.pine_inst_vb,  bytes_of(r.cull_pines)); }
    if vis_grass  > 0 { gfx::update_buffer(r.grass_inst_vb, bytes_of(r.cull_grass)); }
    if vis_rocks  > 0 { gfx::update_buffer(r.rock_inst_vb,  bytes_of(r.cull_rocks)); }
    r.last_culled = culled_n;
    r.last_drawn  = vis_boxes + vis_cyls + vis_cones + vis_shards + vis_pines + vis_grass + vis_rocks;

    // Pass 2: Physical Sky Dome + Volumetric Clouds + Distant Mountains + HDR PBR + GPU Skinned Mesh
    gfx::begin_pass(r.hdr_color, r.hdr_depth, float4 { 0.0, 0.0, 0.0, 1.0 });
    gfx::bind(r.sky_pipe);
    gfx::uniforms(gfx::FRAGMENT, 0, SkyUBO {
        cam_fwd:   float4 { fwd.x, fwd.y, fwd.z, tan_hf },
        cam_right: float4 { cam_r.x, cam_r.y, cam_r.z, aspect },
        cam_up:    float4 { cam_u.x, cam_u.y, cam_u.z, time_sec },
        sun_dir:   float4 { sun.x, sun.y, sun.z, debug_mode },
        eye_pos:   float4 { eye.x, eye.y, eye.z, weather },
    });
    gfx::draw(3);
    draws += 1;

    gfx::bind(if debug_mode == DEBUG_WIREFRAME { r.wire_pipe } else { r.pbr_pipe });
    gfx::bind_texture(gfx::FRAGMENT, 0, r.csm_near, r.shadow_cmp);
    gfx::bind_texture(gfx::FRAGMENT, 1, r.csm_far,  r.shadow_cmp);
    gfx::bind_storage_buffer(gfx::FRAGMENT, 0, r.mat_buf);
    gfx::bind_storage_buffer(gfx::FRAGMENT, 1, r.light_buf);
    gfx::bind_storage_buffer(gfx::FRAGMENT, 2, r.decal_buf);
    gfx::bind_storage_buffer(gfx::FRAGMENT, 3, r.probe_buf);
    gfx::uniforms(gfx::VERTEX, 0, scene);
    gfx::uniforms(gfx::FRAGMENT, 0, l_ubo);
    if vis_boxes > 0 {
        gfx::bind_vertex_buffer(0, r.cube_vb, 0);
        gfx::bind_vertex_buffer(1, r.inst_vb, 0);
        gfx::bind_index_buffer(r.cube_ib, 2);
        gfx::draw_indexed_instanced(r.cube_indices, vis_boxes);
        draws += 1;
    }
    if vis_cyls > 0 {
        gfx::bind_vertex_buffer(0, r.cyl_vb, 0);
        gfx::bind_vertex_buffer(1, r.cyl_inst_vb, 0);
        gfx::bind_index_buffer(r.cyl_ib, 2);
        gfx::draw_indexed_instanced(r.cyl_indices, vis_cyls);
        draws += 1;
    }
    if vis_cones > 0 {
        gfx::bind_vertex_buffer(0, r.cone_vb, 0);
        gfx::bind_vertex_buffer(1, r.cone_inst_vb, 0);
        gfx::bind_index_buffer(r.cone_ib, 2);
        gfx::draw_indexed_instanced(r.cone_indices, vis_cones);
        draws += 1;
    }
    if vis_shards > 0 {
        gfx::bind_vertex_buffer(0, r.shard_vb, 0);
        gfx::bind_vertex_buffer(1, r.shard_inst_vb, 0);
        gfx::bind_index_buffer(r.shard_ib, 2);
        gfx::draw_indexed_instanced(r.shard_indices, vis_shards);
        draws += 1;
    }
    if vis_pines > 0 {
        gfx::bind_vertex_buffer(0, r.pine_vb, 0);
        gfx::bind_vertex_buffer(1, r.pine_inst_vb, 0);
        gfx::bind_index_buffer(r.pine_ib, 2);
        gfx::draw_indexed_instanced(r.pine_indices, vis_pines);
        draws += 1;
    }
    if vis_grass > 0 {
        gfx::bind_vertex_buffer(0, r.grass_vb, 0);
        gfx::bind_vertex_buffer(1, r.grass_inst_vb, 0);
        gfx::bind_index_buffer(r.grass_ib, 2);
        gfx::draw_indexed_instanced(r.grass_indices, vis_grass);
        draws += 1;
    }
    if vis_rocks > 0 {
        gfx::bind_vertex_buffer(0, r.rock_vb, 0);
        gfx::bind_vertex_buffer(1, r.rock_inst_vb, 0);
        gfx::bind_index_buffer(r.rock_ib, 2);
        gfx::draw_indexed_instanced(r.rock_indices, vis_rocks);
        draws += 1;
    }
    // GPU-Skinned 6-Bone Articulated First-Person Operator Arms & Gloved Hands
    if r.skin_draw_ready && r.skin_indices > 0 {
        gfx::bind(r.skin_pipe);
        gfx::bind_storage_buffer(gfx::VERTEX, 0, r.bone_buf);
        gfx::bind_vertex_buffer(0, r.skin_vb, 0);
        gfx::bind_index_buffer(r.skin_ib, 2);
        gfx::draw_indexed(r.skin_indices);
        draws += 1;
    }
    gfx::bind(if debug_mode == DEBUG_WIREFRAME { r.terrain_wire } else { r.terrain_pipe });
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
    gfx::end_pass();
    r.last_draw_calls = draws;

    // Pass 3: Volumetric FBM Fireballs, Lit Smoke, Shockwaves & 16k Velocity-Stretched GPU Sparks
    if debug_mode == DEBUG_PBR {
        let pubo = PartUBO {
            view_proj: view_proj,
            cam_right: float4 { cam_r.x, cam_r.y, cam_r.z, 0.0 },
            cam_up: float4 { cam_u.x, cam_u.y, cam_u.z, 0.0 },
            sun_dir: float4 { sun.x, sun.y, sun.z, time_sec },
        };
        r.alpha_parts.clear();
        r.add_parts.clear();
        for i in pool.items.len {
            let pt = pool.items[i];
            let age_n = clamp(pt.age / max(0.01, pt.life), 0.0, 1.0);
            let fade = clamp(1.0 - age_n, 0.0, 1.0);
            let seed = ((i * 73 + 19) % 257) as f32 / 257.0;
            let inst = PartInstance {
                pos_size: float4 { pt.pos.x, pt.pos.y, pt.pos.z, pt.size },
                color: float4 { pt.color.x, pt.color.y, pt.color.z, pt.color.w * fade },
                extra: float4 { pt.kind, seed, age_n, time_sec },
            };
            if pt.kind == particles::KIND_FIRE || pt.kind == particles::KIND_SPARK {
                if r.add_parts.len < MAX_PART_INST { r.add_parts.push(inst); }
            } else {
                if r.alpha_parts.len < MAX_PART_INST { r.alpha_parts.push(inst); }
            }
        }
        // Subtle additive volumetric light-cone haze descending from the 4 corner floodlights in Dusk & Storm!
        if weather == WEATHER_DUSK || weather == WEATHER_STORM {
            let f_towers: float2[4] = [
                float2 { -24.0, -22.0 }, float2 {  24.0, -22.0 },
                float2 { -24.0,  22.0 }, float2 {  24.0,  22.0 },
            ];
            let base_a: f32 = if weather == WEATHER_DUSK { 0.14 } else { 0.07 };
            for ft in f_towers {
                let aim = normalize(float3 { -ft.x * 0.58, -15.2, -ft.y * 0.58 });
                for k in 5 {
                    let fk: f32 = k + 1;
                    let d = fk * 2.2;
                    let bp = float3 { ft.x, 15.0, ft.y } + aim * float3 { d, d, d };
                    if r.add_parts.len < MAX_PART_INST {
                        r.add_parts.push(PartInstance {
                            pos_size: float4 { bp.x, bp.y, bp.z, 1.3 + fk * 0.85 },
                            color: float4 { 1.0, 0.86, 0.62, base_a * (1.0 - fk * 0.14) },
                            extra: float4 { 5.0, 0.0, 0.0, time_sec },
                        });
                    }
                }
            }
        }
        r.part_upload.clear();
        r.part_upload.append(r.alpha_parts);
        r.part_upload.append(r.add_parts);
        let cap = min(r.part_upload.len, MAX_PART_INST);
        if cap > 0 { gfx::update_buffer(r.part_inst_vb, bytes_of(r.part_upload[..cap])); }

        var pdesc = gfx::PassDesc { depth: r.hdr_depth, clear_color: false, clear_depth: false };
        pdesc.color[0] = r.hdr_color;
        gfx::begin_pass(pdesc);
        gfx::bind_vertex_buffer(0, r.part_vb, 0);
        gfx::bind_index_buffer(r.part_ib, 2);
        gfx::uniforms(gfx::VERTEX, 0, pubo);
        if cap > 0 {
            gfx::bind_vertex_buffer(1, r.part_inst_vb, 0);
            if r.alpha_parts.len > 0 {
                gfx::bind(r.part_alpha);
                gfx::draw_indexed(6, r.alpha_parts.len, 0, 0, 0);
            }
            let add_n = min(r.add_parts.len, cap - r.alpha_parts.len);
            if add_n > 0 {
                gfx::bind(r.part_add);
                gfx::draw_indexed(6, add_n, 0, 0, r.alpha_parts.len);
            }
        }
        gfx::bind(r.gpu_part_pipe);
        gfx::bind_storage_buffer(gfx::VERTEX, 0, r.gpu_part_buf);
        gfx::draw_indexed_instanced(6, GPU_PARTICLES);
        gfx::end_pass();
    }

    // Pass 3.5: Temporal Anti-Aliasing (TAA) Resolve with prev_view_proj reprojection + YCoCg variance clamp
    let dst_hist = if r.hist_flip { r.hdr_hist_b } else { r.hdr_hist_a };
    let src_hist = if r.hist_flip { r.hdr_hist_a } else { r.hdr_hist_b };
    let taa_active: f32 = if use_taa && r.has_history { 1.0 } else { 0.0 };
    gfx::begin_pass(dst_hist, gfx::Texture { 0 }, float4 { 0.0, 0.0, 0.0, 1.0 });
    gfx::bind(r.taa_pipe);
    gfx::bind_texture(gfx::FRAGMENT, 0, r.hdr_color, r.linear_clamp);
    gfx::bind_texture(gfx::FRAGMENT, 1, src_hist, r.linear_clamp);
    gfx::bind_texture(gfx::FRAGMENT, 2, r.hdr_depth, r.nearest_clamp);
    gfx::uniforms(gfx::FRAGMENT, 0, TaaUBO {
        prev_view_proj: r.prev_vp,
        cam_fwd:        float4 { fwd.x, fwd.y, fwd.z, tan_hf },
        cam_right:      float4 { cam_r.x, cam_r.y, cam_r.z, aspect },
        cam_up:         float4 { cam_u.x, cam_u.y, cam_u.z, 0.80 },
        eye_pos:        float4 { eye.x, eye.y, eye.z, taa_active },
        screen_px:      float4 { 1.0 / sz.x, 1.0 / sz.y, 0.12, 280.0 },
    });
    gfx::draw(3);
    gfx::end_pass();
    r.prev_vp = view_proj_unjit;
    r.has_history = true;
    r.hist_flip = !r.hist_flip;
    r.taa_frame += 1;
    let resolved_hdr = dst_hist;

    // Pass 4a/b/c: Half-res 16-Tap SSAO + 2-Pass Bilateral Depth-Aware Blur
    let bw = max(1, r.rt_w / 2) as f32;
    let bh = max(1, r.rt_h / 2) as f32;
    gfx::begin_pass(r.ssao_tex, gfx::Texture { 0 }, float4 { 1.0, 1.0, 1.0, 1.0 });
    if quality_tier >= 1 {
        gfx::bind(r.ssao_pipe);
        gfx::bind_texture(gfx::FRAGMENT, 0, r.hdr_depth, r.nearest_clamp);
        gfx::uniforms(gfx::FRAGMENT, 0, SsaoUBO { params: float4 { 1.0 / bw, 1.0 / bh, 0.12, 280.0 } });
        gfx::draw(3);
    }
    gfx::end_pass();

    if quality_tier >= 1 {
        gfx::begin_pass(r.ssao_tmp, gfx::Texture { 0 }, float4 { 1.0, 1.0, 1.0, 1.0 });
        gfx::bind(r.ssao_blur_pipe);
        gfx::bind_texture(gfx::FRAGMENT, 0, r.ssao_tex, r.nearest_clamp);
        gfx::uniforms(gfx::FRAGMENT, 0, BlurUBO { texel_dir: float4 { 1.25 / bw, 0.0, 0.0, 0.0 } });
        gfx::draw(3);
        gfx::end_pass();

        gfx::begin_pass(r.ssao_tex, gfx::Texture { 0 }, float4 { 1.0, 1.0, 1.0, 1.0 });
        gfx::bind(r.ssao_blur_pipe);
        gfx::bind_texture(gfx::FRAGMENT, 0, r.ssao_tmp, r.nearest_clamp);
        gfx::uniforms(gfx::FRAGMENT, 0, BlurUBO { texel_dir: float4 { 0.0, 1.25 / bh, 0.0, 0.0 } });
        gfx::draw(3);
        gfx::end_pass();
    }

    // Pass 4d/e/f: Half-res HDR Bloom Extract & Wide Separable Gaussian Blur
    gfx::begin_pass(r.bloom_a, gfx::Texture { 0 }, float4 { 0.0, 0.0, 0.0, 1.0 });
    gfx::bind(r.extract_pipe);
    gfx::bind_texture(gfx::FRAGMENT, 0, resolved_hdr, r.linear_clamp);
    gfx::uniforms(gfx::FRAGMENT, 0, BlurUBO { texel_dir: float4 { 0.0, 0.0, 1.25, 0.0 } });
    gfx::draw(3);
    gfx::end_pass();

    gfx::begin_pass(r.bloom_b, gfx::Texture { 0 }, float4 { 0.0, 0.0, 0.0, 1.0 });
    gfx::bind(r.blur_pipe);
    gfx::bind_texture(gfx::FRAGMENT, 0, r.bloom_a, r.linear_clamp);
    gfx::uniforms(gfx::FRAGMENT, 0, BlurUBO { texel_dir: float4 { 1.35 / bw, 0.0, 0.0, 0.0 } });
    gfx::draw(3);
    gfx::end_pass();

    gfx::begin_pass(r.bloom_a, gfx::Texture { 0 }, float4 { 0.0, 0.0, 0.0, 1.0 });
    gfx::bind(r.blur_pipe);
    gfx::bind_texture(gfx::FRAGMENT, 0, r.bloom_b, r.linear_clamp);
    gfx::uniforms(gfx::FRAGMENT, 0, BlurUBO { texel_dir: float4 { 0.0, 1.35 / bh, 0.0, 0.0 } });
    gfx::draw(3);
    gfx::end_pass();

    // Pass 5: TAA + FXAA + CAS Sharpening + Volumetric Sun God-Rays + SSAO + ACES Grading -> Screen
    let sun_dot = dot(sun, fwd);
    var sun_u: f32 = 0.5;
    var sun_v: f32 = 0.5;
    var sun_front: f32 = 0.0;
    if sun_dot > 0.08 {
        let ndc_x = dot(sun, cam_r) / (sun_dot * aspect * tan_hf);
        let ndc_y = dot(sun, cam_u) / (sun_dot * tan_hf);
        sun_u = ndc_x * 0.5 + 0.5;
        sun_v = 0.5 - ndc_y * 0.5;
        sun_front = clamp((sun_dot - 0.08) * 1.4, 0.0, 1.0);
    }
    let shaft_str: f32 = if weather == WEATHER_STORM || quality_tier == 0 { 0.0 }
                         else if weather == WEATHER_DUSK { 0.42 } else { 0.36 };
    let exp_val: f32 = if weather == WEATHER_STORM { 1.12 } else if weather == WEATHER_DUSK { 0.78 } else { 1.06 };
    let bloom_str: f32 = if debug_mode == DEBUG_PBR { 0.48 } else { 0.0 };

    gfx::begin_screen(float4 { 0.0, 0.0, 0.0, 1.0 });
    gfx::bind(r.tonemap_pipe);
    gfx::bind_texture(gfx::FRAGMENT, 0, resolved_hdr, r.linear_clamp);
    gfx::bind_texture(gfx::FRAGMENT, 1, r.bloom_a, r.linear_clamp);
    gfx::bind_texture(gfx::FRAGMENT, 2, r.ssao_tex, r.linear_clamp);
    gfx::bind_texture(gfx::FRAGMENT, 3, r.hdr_depth, r.nearest_clamp);
    gfx::bind_storage_buffer(gfx::FRAGMENT, 0, r.light_buf);
    gfx::uniforms(gfx::FRAGMENT, 0, PostUBO {
        view_proj:   view_proj_unjit,
        params:      float4 { exp_val, bloom_str, pool.exposure_flash + lightning * 0.55, debug_mode },
        screen_info: float4 { 1.0 / sz.x, 1.0 / sz.y, weather, time_sec },
        sun_screen:  float4 { sun_u, sun_v, sun_front, shaft_str },
        cam_fwd:     float4 { fwd.x, fwd.y, fwd.z, tan_hf },
        cam_right:   float4 { cam_r.x, cam_r.y, cam_r.z, aspect },
        cam_up:      float4 { cam_u.x, cam_u.y, cam_u.z, quality_tier },
        eye_pos:     float4 { eye.x, eye.y, eye.z, 0.12 },
        sun_lcount:  float4 { sun.x, sun.y, sun.z, lcount },
    });
    gfx::draw(3);
    gfx::end_pass();
}
