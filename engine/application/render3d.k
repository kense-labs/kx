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

let DEBUG_PBR:       i32 = 0;
let DEBUG_ALBEDO:    i32 = 1;
let DEBUG_NORMAL:    i32 = 2;
let DEBUG_SHADOW:    i32 = 3;
let DEBUG_WIREFRAME: i32 = 4;
let DEBUG_SSAO:      i32 = 5;

// Encoded into BoxInstance.color[3] (mat_id * 16) for zero-overhead procedural PBR dispatch.
let MAT_TAG_CONCRETE:  u8 = 0;
let MAT_TAG_BRICK:     u8 = 16;
let MAT_TAG_STEEL:     u8 = 32;
let MAT_TAG_WOOD:      u8 = 48;
let MAT_TAG_EXPLOSIVE: u8 = 64;
let MAT_TAG_ARMOR:     u8 = 80;
let MAT_TAG_TIRE:      u8 = 96;
let MAT_TAG_GLASS:     u8 = 112;
let MAT_TAG_FABRIC:    u8 = 128;

let SHADOW_SIZE:   i64 = 2048;
let MAX_INSTANCES: i64 = 8192;
let MAX_PART_INST: i64 = 4096;
let GPU_PARTICLES: i64 = 16384;

struct Vertex {
    pos:    float3,
    normal: float3,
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
}

struct SkyUBO {
    cam_fwd:   float4, // xyz: fwd, w: tan(fov/2)
    cam_right: float4, // xyz: right, w: aspect
    cam_up:    float4, // xyz: up, w: time_sec
    sun_dir:   float4, // xyz: toward sun, w: debug_mode
    eye_pos:   float4, // xyz: eye, w: unused
}

struct LightUBO {
    sun_dir:     float4,       // xyz: toward sun, w: debug_mode
    eye_pos:     float4,       // xyz: eye, w: time_sec
    haze:        float4,       // rgb: fog color, w: density
    flash_pos:   float4[4],    // xyz: pos, w: radius
    flash_color: float4[4],    // rgb: HDR radiance, w: active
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
    params: float4, // x: exposure, y: bloom_strength, z: flash_boost, w: debug_mode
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
                float spd = (0.32 + hash11(seed + 5.9) * 1.25) * burst_info.z;
                float hot = hash11(seed + 7.3);
                items[idx].pos_life = vec4(burst_pos.xyz + dir * 0.35, 0.45 + hash11(seed + 9.1) * 1.45);
                items[idx].vel_age  = vec4(dir * spd, 0.0);
                // Mix white-hot welding sparks, deep orange embers, and dark glowing cinders.
                vec3 col = (hot > 0.72) ? vec3(7.5, 4.4, 1.4)
                         : (hot > 0.28) ? vec3(5.2, 1.8, 0.32)
                                        : vec3(1.6, 0.45, 0.12);
                float rad = (hot > 0.72) ? 0.055 : (hot > 0.28 ? 0.07 : 0.095);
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
        vel.y -= 15.0 * dt;
        vel *= max(0.2, 1.0 - dt * 0.55);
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
        float streak = clamp(rad + spd * 0.024, rad, rad * 8.5);
        vec3 world = pt.pos_life.xyz
                   + axis_w * (a_corner.x * rad * 0.72)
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

        // Golden-hour / battlefield Rayleigh + Mie sky scattering (deep cobalt zenith + vibrant amber horizon)
        float elev = clamp(rd.y, 0.0, 1.0);
        float sun_y = clamp(L.y, 0.15, 1.0);
        float golden = clamp(1.0 - (sun_y - 0.20) * 1.35, 0.0, 1.0);

        vec3 zenith  = mix(vec3(0.06, 0.20, 0.56), vec3(0.05, 0.14, 0.40), golden);
        vec3 mid_sky = mix(vec3(0.24, 0.46, 0.78), vec3(0.22, 0.36, 0.58), golden);
        vec3 horizon = mix(vec3(0.64, 0.74, 0.84), vec3(1.05, 0.64, 0.36), golden * 0.88);

        vec3 sky = mix(horizon, mid_sky, pow(elev, 0.38));
        sky = mix(sky, zenith, smoothstep(0.10, 0.72, elev));

        // Solar Mie glow + crisp HDR sun disk
        float mu = max(dot(rd, L), 0.0);
        vec3 sun_tint = mix(vec3(1.0, 0.92, 0.78), vec3(1.35, 0.72, 0.32), golden);
        sky += sun_tint * pow(mu, 5.5) * (0.34 + 0.48 * golden);
        sky += sun_tint * pow(mu, 56.0) * 1.45;
        float sun_disk = smoothstep(0.9992, 0.99975, mu);
        sky += vec3(28.0, 21.0, 12.0) * sun_disk;

        // Multi-layer animated FBM volumetric cumulus clouds with strong sunlit sculpting
        if (rd.y > 0.012) {
            vec2 cloud_uv = rd.xz / (rd.y + 0.13) * 1.45 + vec2(t * 0.012, t * 0.005);
            float c1 = fbm2(cloud_uv);
            float c2 = fbm2(cloud_uv * 2.25 + vec2(4.2, -2.8) + t * 0.006);
            float density = smoothstep(0.45, 0.80, c1 * 0.70 + c2 * 0.38);
            float horizon_fade = smoothstep(0.012, 0.16, rd.y);
            density *= horizon_fade;
            if (density > 0.001) {
                vec2 sun_step = L.xz / (max(L.y, 0.2) + 0.2) * 0.18;
                float c_lit = fbm2(cloud_uv + sun_step);
                float light_t = clamp((c1 - c_lit) * 3.4 + 0.52, 0.0, 1.0);
                vec3 cloud_dark = mix(vec3(0.17, 0.23, 0.34), vec3(0.24, 0.21, 0.28), golden);
                vec3 cloud_lit  = mix(vec3(1.25, 1.20, 1.12), vec3(1.75, 1.05, 0.62), golden);
                vec3 cloud_col  = mix(cloud_dark, cloud_lit, light_t);
                cloud_col += sun_tint * pow(mu, 8.0) * (1.0 - density * 0.45) * 1.25;
                sky = mix(sky, cloud_col, density * 0.90);
            }
        }

        // Distant battlefield alpine mountain ranges with sunlit rock/snow peaks
        float az = atan(rd.z, rd.x);
        float far_peak  = 0.048 + fbm2(vec2(az * 2.8 + 1.3, 0.5)) * 0.105;
        float near_hill = 0.024 + fbm2(vec2(az * 5.6 - 3.7, 2.4)) * 0.055;
        if (rd.y < far_peak) {
            float ridge = fbm2(vec2(az * 16.0, rd.y * 48.0));
            float snow = smoothstep(0.095, 0.135, rd.y + (ridge - 0.5) * 0.025);
            vec3 rock_col = mix(vec3(0.14, 0.19, 0.29), vec3(0.26, 0.28, 0.34), ridge);
            vec3 peak_col = mix(rock_col, vec3(0.88, 0.80, 0.72), snow * 0.55);
            peak_col = mix(peak_col, horizon * 0.68, 0.52);
            float aa = smoothstep(far_peak, far_peak - 0.0025, rd.y);
            sky = mix(sky, peak_col, aa);
        }
        if (rd.y < near_hill) {
            float tree_tex = fbm2(vec2(az * 30.0, rd.y * 72.0));
            vec3 near_col = mix(vec3(0.08, 0.12, 0.11), vec3(0.18, 0.18, 0.14), tree_tex);
            vec3 flank_n = normalize(vec3(-cos(az), 0.42, -sin(az)));
            float flit = max(dot(flank_n, L), 0.0);
            near_col += vec3(0.20, 0.13, 0.07) * flit * (0.4 + 0.6 * golden);
            near_col = mix(near_col, horizon * 0.54, 0.36);
            float aa = smoothstep(near_hill, near_hill - 0.002, rd.y);
            sky = mix(sky, near_col, aa);
        }
        if (rd.y < 0.0) {
            sky = mix(sky, vec3(0.12, 0.13, 0.10), smoothstep(0.0, -0.04, rd.y));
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
    };

    vec3 rotate_q(vec4 q, vec3 v) {
        vec3 t = 2.0 * cross(q.xyz, v);
        return v + q.w * t + cross(q.xyz, t);
    }

    vec3 world_corner() {
        return i_position + rotate_q(i_rotation, a_pos * i_half);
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

let TERRAIN_INPUT_VS = """
    layout(location = 0) in vec3 a_pos;
    layout(location = 1) in vec3 a_normal;
    layout(location = 2) in vec2 a_scorch;
    layout(set = 1, binding = 0) uniform Scene {
        mat4 view_proj;
        mat4 light_near_vp;
        mat4 light_far_vp;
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
    layout(set = 3, binding = 0) uniform Light {
        vec4 sun_dir;
        vec4 eye_pos;
        vec4 haze;
        vec4 flash_pos[4];
        vec4 flash_color[4];
    };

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
            // Sandbag burlap weave + pillowed seams
            float weave = sin(p.x * 42.0) * sin(p.z * 42.0) * 0.12;
            float pillows = smoothstep(0.0, 0.18, fract(p.x * 1.4)) * smoothstep(1.0, 0.82, fract(p.x * 1.4));
            return pillows * 0.6 + weave + noise3(p * 10.0) * 0.2;
        }
        if (mat_id == 14) {
            // Battlefield terrain: coarse gravel + crater subsoil chunks + concrete slab joints
            float d_pad = max(abs(p.x), abs(p.z));
            float h = fbm2(p.xz * 1.8) * 0.45 + noise2(p.xz * 11.0) * 0.22;
            if (d_pad < 11.5) {
                vec2 j = abs(fract(p.xz * 0.38) - 0.5);
                float joint = smoothstep(0.475, 0.498, max(j.x, j.y));
                h = mix(h * 0.35 - joint * 0.55, h, smoothstep(9.0, 11.5, d_pad));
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

    // 9-tap rotated Vogel-disk PCF shadow filtering for smooth Frostbite penumbras.
    float pcf9(sampler2DShadow smap, vec2 uv, float z, float spread) {
        const vec2 taps[9] = vec2[9](
            vec2( 0.000,  0.000),
            vec2( 0.354,  0.000), vec2(-0.247,  0.340), vec2(-0.247, -0.340),
            vec2( 0.680,  0.494), vec2(-0.260,  0.800), vec2(-0.840,  0.000),
            vec2(-0.260, -0.800), vec2( 0.680, -0.494)
        );
        float ang = hash21(floor(gl_FragCoord.xy)) * 6.283185;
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

    // Procedural split-tone sky/horizon/sun environment IBL reflection.
    vec3 eval_ibl(vec3 N, vec3 V, vec3 L, vec3 albedo, float rough, float metal, float golden) {
        float NdotV = max(dot(N, V), 0.001);
        vec3 R = reflect(-V, N);
        vec3 F0 = mix(vec3(0.04), albedo, metal);
        vec3 F = F0 + (max(vec3(1.0 - rough), F0) - F0) * pow(1.0 - NdotV, 5.0);

        // Diffuse irradiance: cool zenith sky + warm dusty horizon + dark earth bounce
        vec3 sky_up  = mix(vec3(0.28, 0.44, 0.72), vec3(0.22, 0.34, 0.56), golden);
        vec3 sky_hor = mix(vec3(0.55, 0.58, 0.62), vec3(0.82, 0.54, 0.34), golden);
        vec3 gnd_col = vec3(0.16, 0.14, 0.11);
        vec3 irr = (N.y >= 0.0) ? mix(sky_hor, sky_up, pow(N.y, 0.6))
                                : mix(sky_hor * 0.65, gnd_col, pow(-N.y, 0.55));
        vec3 diff_ibl = irr * albedo * (1.0 - F) * (1.0 - metal) * 0.58;

        // Specular environment reflection (sky dome + horizon band + glossy sun highlight)
        float ry = clamp(R.y, -1.0, 1.0);
        vec3 env = (ry >= 0.0) ? mix(sky_hor * 1.15, sky_up * 1.35, pow(ry, 0.5))
                               : mix(sky_hor * 0.45, gnd_col * 0.7, pow(-ry, 0.45));
        float r_sun = max(dot(R, L), 0.0);
        float spec_exp = mix(96.0, 6.0, rough * rough);
        env += mix(vec3(1.4, 1.25, 1.0), vec3(1.9, 1.1, 0.55), golden) * pow(r_sun, spec_exp) * (1.0 - rough * 0.75);
        // Blur reflection toward average ambient at high roughness
        env = mix(env, irr * 0.9, rough * rough * 0.65);
        vec3 spec_ibl = env * F * (1.0 - rough * 0.45) * 0.85;

        return diff_ibl + spec_ibl;
    }

    void main() {
        vec3 N0 = normalize(v_normal);
        vec3 V = normalize(eye_pos.xyz - v_world);
        vec3 L = normalize(sun_dir.xyz);
        int dbg = int(sun_dir.w + 0.5);
        int mat_id = int(floor(v_color.a * 255.0 / 16.0 + 0.5));
        if (mat_id >= 15) mat_id = 0;

        float golden = clamp(1.0 - (clamp(L.y, 0.15, 1.0) - 0.20) * 1.4, 0.0, 1.0);
        float damage = clamp(v_mat.z, 0.0, 1.0);
        vec3 sample_p = (mat_id == 14) ? v_world : v_obj_pos;

        vec3 base = pow(v_color.rgb, vec3(2.2));
        float rough = v_mat.x;
        float metal = v_mat.y;
        float emissive = v_mat.w;
        float bump_str = 0.05;
        vec3 albedo = base;

        if (mat_id == 14) {
            // Multi-layer AAA battlefield terrain: cracked concrete firing pad, dirt tracks, dry scrub grass, scorch craters!
            float n_macro = fbm2(v_world.xz * 0.085);
            float n_mid   = fbm2(v_world.xz * 0.45);
            float n_fine  = noise2(v_world.xz * 3.8);

            vec3 dry_grass = mix(vec3(0.16, 0.19, 0.11), vec3(0.24, 0.22, 0.13), n_macro);
            vec3 dirt_soil = mix(vec3(0.22, 0.18, 0.13), vec3(0.30, 0.24, 0.18), n_mid);
            vec3 gravel    = mix(vec3(0.26, 0.26, 0.24), vec3(0.36, 0.34, 0.30), n_fine);
            vec3 ground    = mix(dry_grass, dirt_soil, smoothstep(0.36, 0.68, n_macro * 0.7 + n_mid * 0.45));
            ground         = mix(ground, gravel, smoothstep(0.55, 0.85, n_fine) * 0.35);

            // Central reinforced concrete firing pad + tactical yellow caution border
            float d_pad = max(abs(v_world.x), abs(v_world.z));
            float pad_mask = 1.0 - smoothstep(9.2, 11.4, d_pad + (n_mid - 0.5) * 1.2);
            vec2 pj = abs(fract(v_world.xz * 0.38) - 0.5);
            float joint = smoothstep(0.475, 0.498, max(pj.x, pj.y));
            vec3 concrete_pad = mix(vec3(0.29, 0.29, 0.27), vec3(0.36, 0.35, 0.33), n_mid) * (1.0 - joint * 0.42);
            // Yellow hazard stripe ring at d_pad ~ 8.4m
            float stripe_band = smoothstep(8.15, 8.22, d_pad) * (1.0 - smoothstep(8.62, 8.70, d_pad));
            float diag = step(0.5, fract((v_world.x + v_world.z) * 0.85));
            vec3 hazard = mix(vec3(0.10, 0.10, 0.09), vec3(0.68, 0.46, 0.05), diag);
            concrete_pad = mix(concrete_pad, hazard, stripe_band * (0.78 - n_fine * 0.28));
            albedo = mix(ground, concrete_pad, pad_mask);

            // Tracked dirt road leading from armored vehicle staging area
            float road_dist = abs(v_world.x + 11.5);
            float road_mask = (1.0 - smoothstep(1.8, 3.2, road_dist)) * (1.0 - pad_mask);
            albedo = mix(albedo, dirt_soil * 0.74, road_mask * 0.75);

            // Outer rolling battlefield hills: rich olive steppe, sunlit rocky ridges & dark woodland patches
            float slope = clamp(1.0 - N0.y, 0.0, 1.0);
            vec3 cliff_rock = mix(vec3(0.18, 0.17, 0.16), vec3(0.30, 0.27, 0.23), n_mid);
            vec3 pine_scrub = mix(vec3(0.05, 0.09, 0.045), vec3(0.10, 0.14, 0.06), n_fine);
            vec3 ochre_grass = mix(vec3(0.14, 0.16, 0.08), vec3(0.24, 0.20, 0.11), n_macro);
            float outer_m = smoothstep(34.0, 44.0, d_pad);
            vec3 hill_col = mix(ochre_grass, pine_scrub, smoothstep(0.46, 0.72, fbm2(v_world.xz * 0.042)));
            hill_col = mix(hill_col, cliff_rock, smoothstep(0.06, 0.24, slope) * 0.88);
            albedo = mix(albedo, hill_col, outer_m);

            // Deformed blast craters: displaced orange-brown subsoil rim + charred black carbon core
            float crater_d = clamp(-v_world.y * 1.1, 0.0, 1.0);
            vec3 subsoil = mix(vec3(0.24, 0.15, 0.09), vec3(0.14, 0.10, 0.07), n_fine);
            albedo = mix(albedo, subsoil, clamp(crater_d * 1.2 + damage * 0.5, 0.0, 1.0));
            float char_mask = smoothstep(0.22, 0.88, damage * (0.82 + 0.35 * n_mid));
            albedo = mix(albedo, vec3(0.025, 0.022, 0.020), char_mask * 0.92);

            // Frostbite signature: rain-damp specular puddles on concrete firing pad reflecting golden sky!
            float puddle = smoothstep(0.60, 0.72, fbm2(v_world.xz * 0.26 + vec2(2.3, -1.7)))
                         * pad_mask * (1.0 - damage) * (1.0 - crater_d);
            albedo *= (1.0 - puddle * 0.32);
            rough = mix(mix(0.88, 0.96, char_mask) - pad_mask * 0.08 + (n_fine - 0.5) * 0.08, 0.07, puddle);
            bump_str = mix(0.075, 0.008, puddle);
        } else if (mat_id == 1) {
            // Running-bond brick masonry with mortar seams, brick hue variance, soot & cracks
            vec2 uv = (abs(N0.x) > 0.65) ? sample_p.zy : (abs(N0.y) > 0.65 ? sample_p.xz : sample_p.xy);
            vec2 br = brick_pattern(uv);
            float b_var = 0.76 + br.y * 0.42;
            vec3 brick_col = base * vec3(b_var, b_var * (0.92 + 0.14 * hash21(uv * 2.0)), b_var * 0.88);
            vec3 mortar = vec3(0.32, 0.30, 0.27) * (0.85 + 0.3 * noise3(sample_p * 12.0));
            albedo = mix(mortar, brick_col, br.x);
            rough = mix(0.95, 0.78 + br.y * 0.12, br.x);
            bump_str = 0.065;
        } else if (mat_id == 2) {
            // Brushed structural steel with rivet lines & metallic sheen
            float n = noise3(sample_p * 14.0);
            albedo = base * (0.84 + 0.28 * n);
            rough = clamp(rough + (n - 0.5) * 0.18, 0.18, 0.65);
            metal = clamp(metal, 0.75, 0.96);
            bump_str = 0.035;
        } else if (mat_id == 3) {
            // Military wooden crates with plank seams & dark corner reinforcement
            vec2 uv = (abs(N0.y) > 0.7) ? sample_p.xz : ((abs(N0.x) > 0.7) ? sample_p.zy : sample_p.xy);
            float grain = noise2(vec2(uv.x * 3.5, uv.y * 28.0));
            float plank = smoothstep(0.0, 0.07, fract(uv.y * 5.2)) * smoothstep(1.0, 0.93, fract(uv.y * 5.2));
            albedo = base * (0.78 + 0.34 * grain) * mix(0.45, 1.0, plank);
            vec3 a = abs(v_local);
            float frame = smoothstep(0.84, 0.92, max(max(min(a.x, a.y), min(a.y, a.z)), min(a.x, a.z)));
            albedo = mix(albedo, vec3(0.12, 0.13, 0.12), frame * 0.75);
            rough = mix(0.86, 0.42, frame);
            metal = mix(0.0, 0.65, frame);
            bump_str = 0.055;
        } else if (mat_id == 4) {
            // Corrugated red explosive fuel barrel with yellow/black diagonal hazard belt
            float band = smoothstep(0.24, 0.21, abs(v_local.y));
            float ang = atan(v_local.z, v_local.x);
            float stripe = step(0.5, fract((ang * 1.9 + v_local.y * 3.0)));
            vec3 haz = mix(vec3(0.04, 0.04, 0.04), vec3(0.85, 0.60, 0.04), stripe);
            float wear = noise3(sample_p * 12.0);
            albedo = mix(base * (0.86 + 0.24 * wear), haz, band);
            // Metallic rim wear on top/bottom chimes
            float chime = smoothstep(0.88, 0.96, abs(v_local.y));
            albedo = mix(albedo, vec3(0.52, 0.54, 0.56), chime * 0.55);
            rough = clamp(0.32 + wear * 0.16 - chime * 0.12, 0.16, 0.65);
            metal = mix(0.52, 0.85, chime);
            bump_str = 0.065;
        } else if (mat_id == 5) {
            // Military armored vehicle hull: NATO weathered olive, chipped gunmetal edges, ground mud splatter!
            float camo = fbm2(sample_p.xz * 1.1 + sample_p.y * 0.7);
            vec3 dark_pat = base * vec3(0.68, 0.72, 0.62);
            albedo = mix(base, dark_pat, smoothstep(0.45, 0.65, camo) * 0.42);
            vec3 a = abs(v_local);
            float edge_w = smoothstep(0.86, 0.97, max(max(min(a.x, a.y), min(a.y, a.z)), min(a.x, a.z)));
            albedo = mix(albedo, vec3(0.44, 0.46, 0.48), edge_w * 0.55);
            float mud = smoothstep(1.35, 0.35, v_world.y) * smoothstep(0.42, 0.78, noise3(v_world * 3.5));
            albedo = mix(albedo, vec3(0.16, 0.13, 0.09), mud * 0.68);
            rough = clamp(mix(rough, 0.28, edge_w * 0.5) + mud * 0.32, 0.20, 0.94);
            metal = clamp(mix(metal, 0.88, edge_w * 0.6) * (1.0 - mud * 0.8), 0.05, 0.92);
            bump_str = 0.032;
        } else if (mat_id == 6) {
            // Lugged armored tires + metallic recessed wheel hubs & lug bolts
            if (abs(v_local.y) > 0.92) {
                float r = length(v_local.xz);
                float is_rim = 1.0 - smoothstep(0.55, 0.60, r);
                float bolts = smoothstep(0.30, 0.34, r) * (1.0 - smoothstep(0.40, 0.44, r))
                            * step(0.68, sin(atan(v_local.z, v_local.x) * 6.0));
                vec3 rim_col = mix(vec3(0.24, 0.27, 0.22), vec3(0.55, 0.58, 0.56), bolts);
                albedo = mix(base, rim_col, is_rim);
                rough = mix(0.88, 0.36, is_rim);
                metal = mix(0.04, 0.82, is_rim);
            } else {
                float dust = smoothstep(0.5, 0.9, noise3(sample_p * 8.0)) * 0.32;
                albedo = mix(base, vec3(0.20, 0.17, 0.13), dust);
                rough = 0.90;
                metal = 0.02;
            }
            bump_str = 0.06;
        } else if (mat_id == 7) {
            // Reflective armored glass / glowing optics
            albedo = base;
            rough = 0.08;
            metal = 0.12;
            bump_str = 0.0;
        } else if (mat_id == 8) {
            // Burlap sandbags / tactical cloth
            float n = noise3(sample_p * 16.0);
            albedo = base * (0.84 + 0.28 * n);
            rough = 0.94;
            metal = 0.0;
            bump_str = 0.055;
        } else {
            // Reinforced concrete: formwork panels, water staining, aggregate, rebar cracks
            vec2 uv = (abs(N0.y) > 0.7) ? sample_p.xz : ((abs(N0.x) > 0.7) ? sample_p.zy : sample_p.xy);
            float stain = fbm2(vec2(uv.x * 1.4, uv.y * 0.35));
            float grain = noise3(sample_p * 6.5) * 0.16 + noise3(sample_p * 18.0) * 0.08;
            vec2 form = abs(fract(uv * 0.65) - 0.5);
            float seam = smoothstep(0.47, 0.498, max(form.x, form.y));
            // Subtle tie-rod dimples inside concrete formwork panels
            vec2 fcell = fract(uv * 0.65) - 0.5;
            float tie = 1.0 - smoothstep(0.03, 0.055, length(abs(fcell) - vec2(0.28)));
            albedo = base * (0.86 + grain - stain * 0.14) * (1.0 - seam * 0.24 - tie * 0.35);
            // Ground-contact damp grime near y=0
            float damp = smoothstep(1.2, 0.0, v_world.y) * 0.28;
            albedo *= (1.0 - damp);
            rough = clamp(rough + (grain - 0.12) * 0.25 - damp * 0.18, 0.48, 0.96);
            bump_str = 0.052;
        }

        // Structural damage charring & fractured rebar/soot on non-terrain bodies
        if (mat_id != 14 && damage > 0.01) {
            float crack = smoothstep(0.58 - damage * 0.28, 0.74 - damage * 0.22, noise3(sample_p * 6.2));
            albedo = mix(albedo, albedo * vec3(0.14, 0.12, 0.11), damage * 0.72 + crack * damage * 0.55);
            rough = clamp(rough + damage * 0.18, 0.08, 0.98);
            metal = clamp(metal * (1.0 - damage * 0.55), 0.0, 1.0);
        }

        // Subtle beveled edge AO on block meshes (excluded for terrain, tires, glass)
        if (mat_id != 14 && mat_id != 6 && mat_id != 7) {
            vec3 a = abs(v_local);
            float across = max(max(min(a.x, a.y), min(a.y, a.z)), min(a.x, a.z));
            float edge = 1.0 - 0.22 * smoothstep(0.88, 1.0, across);
            albedo *= edge;
        }

        vec3 N = perturb_normal(N0, sample_p, v_local, mat_id, damage, bump_str);
        float shadow = sample_csm(v_shadow_near, v_shadow_far);

        if (dbg == 1) { out_hdr = vec4(albedo, 1.0); return; }
        if (dbg == 2) { out_hdr = vec4(N * 0.5 + 0.5, 1.0); return; }
        if (dbg == 3) { out_hdr = vec4(vec3(shadow), 1.0); return; }

        // Split-tone Frostbite direct sun + sky/horizon IBL
        vec3 sun_col = mix(vec3(4.1, 3.75, 3.25), vec3(4.8, 3.25, 1.95), golden);
        vec3 color = eval_brdf(N, V, L, albedo, rough, metal, sun_col * shadow);
        color += eval_ibl(N, V, L, albedo, rough, metal, golden);

        // 4 transient dynamic HDR blast & muzzle flash point lights
        for (int i = 0; i < 4; i++) {
            if (flash_color[i].w <= 0.0) continue;
            vec3 to_l = flash_pos[i].xyz - v_world;
            float d = length(to_l);
            float r = max(flash_pos[i].w, 1.0);
            if (d < r) {
                float att = pow(1.0 - d / r, 2.0) / (1.0 + d * d * 0.14);
                color += eval_brdf(N, V, to_l / max(d, 0.001), albedo, rough, metal,
                                   flash_color[i].rgb * att);
            }
        }

        color += albedo * emissive * 6.0;

        // Aerial perspective height fog matched to golden-hour sky horizon
        vec3 ray = v_world - eye_pos.xyz;
        float dist = length(ray);
        float height_factor = exp(-max(0.0, v_world.y) * 0.075);
        float fog = 1.0 - exp(-dist * haze.w * (0.48 + 0.80 * height_factor));
        float sun_mie = pow(max(dot(ray / max(dist, 0.001), L), 0.0), 6.0);
        vec3 hor_col = mix(vec3(0.60, 0.68, 0.78), vec3(0.88, 0.60, 0.40), golden * 0.85);
        vec3 fog_col = hor_col + mix(vec3(0.45, 0.36, 0.24), vec3(0.75, 0.42, 0.18), golden) * sun_mie * 0.55;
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
        if (kind > 3.5) {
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
            // Turbulent incandescent Frostbite fireball core
            float n = fbm2(v_uv * 2.6 + vec2(seed * 9.3, -age_n * 3.5));
            float mask = smoothstep(1.0, 0.18, r + (n - 0.5) * 0.52);
            float core = smoothstep(0.68, 0.05, r + (n - 0.5) * 0.35);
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
            // Expanding ground shockwave ring
            float ring = exp(-pow((r - 0.82) * 14.0, 2.0));
            float dust = fbm2(v_uv * 4.5 + vec2(seed * 5.0));
            out_hdr = vec4(v_color.rgb, v_color.a * ring * (0.55 + 0.45 * dust));
            return;
        }
        // Kind 2 & 3: Billowing volumetric 3D-shaded smoke & concrete dust clouds
        float n = fbm2(v_uv * 2.4 + vec2(seed * 13.7, seed * 5.1 - age_n * 1.4));
        float shape = smoothstep(0.98, 0.22, r + (n - 0.5) * 0.58);
        if (shape < 0.01) discard;
        // Directional top-right sun highlight + warm lower blast bounce for 3D puff volume
        float sun_lit = clamp(0.48 + v_uv.y * 0.38 + v_uv.x * 0.22 + (n - 0.5) * 0.45, 0.15, 1.2);
        vec3 col = v_color.rgb * sun_lit;
        if (kind == 2 && age_n < 0.45) {
            float glow = (1.0 - age_n / 0.45) * smoothstep(0.5, -0.6, v_uv.y);
            col += vec3(1.6, 0.55, 0.12) * glow * 0.55;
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
        float angle = fract(sin(dot(floor(gl_FragCoord.xy), vec2(12.9898, 78.233))) * 43758.5453) * 6.283185;
        float ca = cos(angle), sa = sin(angle);
        mat2 rot = mat2(ca, -sa, sa, ca);

        const vec2 taps[16] = vec2[16](
            vec2( 0.28,  0.00), vec2(-0.28,  0.00), vec2( 0.00,  0.28), vec2( 0.00, -0.28),
            vec2( 0.44,  0.44), vec2(-0.44,  0.44), vec2( 0.44, -0.44), vec2(-0.44, -0.44),
            vec2( 0.85,  0.22), vec2(-0.85, -0.22), vec2( 0.22, -0.85), vec2(-0.22,  0.85),
            vec2( 0.96, -0.28), vec2(-0.96,  0.28), vec2(-0.28, -0.96), vec2( 0.28,  0.96)
        );
        float occ = 0.0;
        float radius_px = clamp(24.0 / max(z0 * 0.10, 0.55), 4.0, 28.0);
        for (int i = 0; i < 16; i++) {
            vec2 suv = clamp(v_uv + (rot * taps[i]) * params.xy * radius_px, vec2(0.001), vec2(0.999));
            float zs = linear_depth(texture(depth_tex, suv).r);
            float diff = z0 - zs;
            if (diff > 0.05 && diff < 2.6) {
                occ += smoothstep(2.6, 0.05, diff);
            }
        }
        float ao = clamp(1.0 - (occ / 16.0) * 1.05, 0.22, 1.0);
        out_ao = vec4(ao, d0, 0.0, 1.0); // store raw depth in .g for bilateral blur!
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
        float sum = c0.r * 0.28;
        float wsum = 0.28;
        const float offs[4] = float[4](-2.0, -1.0, 1.0, 2.0);
        const float wts[4]  = float[4](0.12, 0.24, 0.24, 0.12);
        for (int i = 0; i < 4; i++) {
            vec2 s = texture(src_tex, clamp(v_uv + texel_dir.xy * offs[i], vec2(0.001), vec2(0.999))).rg;
            float edge = exp(-abs(s.g - d0) * 450.0);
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

let TONEMAP_FS = """
    layout(location = 0) in vec2 v_uv;
    layout(location = 0) out vec4 out_ldr;
    layout(set = 2, binding = 0) uniform sampler2D hdr_tex;
    layout(set = 2, binding = 1) uniform sampler2D bloom_tex;
    layout(set = 2, binding = 2) uniform sampler2D ssao_tex;
    layout(set = 3, binding = 0) uniform Post { vec4 params; };

    vec3 aces(vec3 x) {
        return clamp((x * (2.51 * x + 0.03)) / (x * (2.43 * x + 0.59) + 0.14), 0.0, 1.0);
    }

    void main() {
        int dbg = int(params.w + 0.5);
        float ao = texture(ssao_tex, v_uv).r;
        if (dbg == 5) {
            out_ldr = vec4(vec3(ao), 1.0);
            return;
        }
        // Subtle Frostbite edge chromatic dispersion on PBR view
        vec2 centered = v_uv * 2.0 - 1.0;
        float r2 = dot(centered, centered);
        vec3 hdr;
        if (dbg == 0) {
            vec2 ca = centered * r2 * 0.0012;
            hdr.r = texture(hdr_tex, clamp(v_uv + ca, vec2(0.001), vec2(0.999))).r;
            hdr.g = texture(hdr_tex, v_uv).g;
            hdr.b = texture(hdr_tex, clamp(v_uv - ca, vec2(0.001), vec2(0.999))).b;
        } else {
            hdr = texture(hdr_tex, v_uv).rgb;
        }
        vec3 bloom = texture(bloom_tex, v_uv).rgb;
        // Subtle horizontal anamorphic lens flare streak on high-energy blooms (Frostbite signature!)
        vec3 streak = (texture(bloom_tex, clamp(v_uv + vec2(0.022, 0.0), vec2(0.001), vec2(0.999))).rgb
                     + texture(bloom_tex, clamp(v_uv - vec2(0.022, 0.0), vec2(0.001), vec2(0.999))).rgb)
                     * vec3(0.55, 0.72, 1.15) * 0.12;

        float luma = dot(hdr, vec3(0.2126, 0.7152, 0.0722));
        // Protect bright sky & fireballs from SSAO darkening
        float ao_w = (dbg == 0) ? (1.0 - smoothstep(1.2, 3.0, luma)) * 0.85 : 0.0;
        float ao_apply = mix(1.0, ao, ao_w);
        vec3 col = (hdr * ao_apply + (bloom + streak) * params.y) * (params.x + params.z * 0.45);

        col = aces(col);
        // Subtle Frostbite cinematic color grade: crisp teal-steel shadows, warm sunlit highlights
        float gl = dot(col, vec3(0.299, 0.587, 0.114));
        vec3 shadow_tint = vec3(0.94, 0.98, 1.05);
        vec3 high_tint   = vec3(1.04, 1.00, 0.94);
        col *= mix(shadow_tint, high_tint, smoothstep(0.18, 0.78, gl));
        // Mild S-curve contrast boost
        col = clamp(mix(col, col * col * (3.0 - 2.0 * col), 0.14), 0.0, 1.0);

        float vig = 1.0 - r2 * 0.16;
        col *= clamp(vig, 0.52, 1.0);
        out_ldr = vec4(pow(col, vec3(1.0 / 2.2)), 1.0);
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
    inst_vb:         gfx::Buffer          = gfx::Buffer { 0 },
    cyl_inst_vb:     gfx::Buffer          = gfx::Buffer { 0 },
    cone_inst_vb:    gfx::Buffer          = gfx::Buffer { 0 },
    shard_inst_vb:   gfx::Buffer          = gfx::Buffer { 0 },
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

    sky_pipe:        gfx::Pipeline        = gfx::Pipeline { 0 },
    shadow_near_p:   gfx::Pipeline        = gfx::Pipeline { 0 },
    shadow_far_p:    gfx::Pipeline        = gfx::Pipeline { 0 },
    tshadow_near_p:  gfx::Pipeline        = gfx::Pipeline { 0 },
    tshadow_far_p:   gfx::Pipeline        = gfx::Pipeline { 0 },
    pbr_pipe:        gfx::Pipeline        = gfx::Pipeline { 0 },
    wire_pipe:       gfx::Pipeline        = gfx::Pipeline { 0 },
    terrain_pipe:    gfx::Pipeline        = gfx::Pipeline { 0 },
    terrain_wire:    gfx::Pipeline        = gfx::Pipeline { 0 },
    part_alpha:      gfx::Pipeline        = gfx::Pipeline { 0 },
    part_add:        gfx::Pipeline        = gfx::Pipeline { 0 },
    gpu_part_pipe:   gfx::Pipeline        = gfx::Pipeline { 0 },
    gpu_part_comp:   gfx::ComputePipeline = gfx::ComputePipeline { 0 },
    ssao_pipe:       gfx::Pipeline        = gfx::Pipeline { 0 },
    ssao_blur_pipe:  gfx::Pipeline        = gfx::Pipeline { 0 },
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
}

fn ensure_targets(r: Renderer3D&, w: i64, h: i64) {
    if w < 1 || h < 1 { return; }
    if r.rt_w == w && r.rt_h == h && r.hdr_color.id != 0 { return; }
    release_tex(r.hdr_color);
    release_tex(r.hdr_depth);
    release_tex(r.ssao_tex);
    release_tex(r.ssao_tmp);
    release_tex(r.bloom_a);
    release_tex(r.bloom_b);
    r.rt_w = w;
    r.rt_h = h;
    let bw = max(1, w / 2) as i32;
    let bh = max(1, h / 2) as i32;
    r.hdr_color = gfx::texture(gfx::TextureDesc {
        format: gfx::RGBA16F, usage: gfx::SAMPLED | gfx::COLOR_TARGET,
        width: w as i32, height: h as i32,
    });
    r.hdr_depth = gfx::depth_target(w, h);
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
    let t = clamp(d / 32.0, 0.0, 1.0);
    let blend = t * t * (3.0 - 2.0 * t);
    let rise = clamp((d - 18.0) / 170.0, 0.0, 1.0);
    let hills = 5.5 * sin(x * 0.024 + 0.7) * cos(z * 0.021 - 0.5)
              + 7.5 * sin((x * 0.015 - z * 0.013) + 1.2)
              + 2.4 * sin(x * 0.062) * sin(z * 0.058);
    return blend * (hills + rise * rise * 28.0 + 1.2);
}

fn build_outer_terrain(verts: TerrainVertex[>..]&, indices: u16[>..]&) {
    // 10 concentric square rings from HALF_SPAN (37.6m) to 255m, 40 segs per side -> 160 verts/ring.
    let rings: f32[10] = [37.6, 44.0, 54.0, 68.0, 88.0, 114.0, 145.0, 180.0, 218.0, 255.0];
    let segs: i64 = 40;
    let ring_verts: i64 = segs * 4;
    for ri in 10 {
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
                let hx = outer_terrain_h(x + 1.5, z) - outer_terrain_h(x - 1.5, z);
                let hz = outer_terrain_h(x, z + 1.5) - outer_terrain_h(x, z - 1.5);
                let n = normalize(float3 { -hx, 3.0, -hz });
                verts.push(TerrainVertex { pos: float3 { x, h, z }, normal: n, scorch: float2 { 0.0, 1.0 } });
            }
        }
    }
    for ri in 9 {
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
    r.burst_speed = clamp(power * 0.13, 8.5, 24.0);
    r.burst_count = clamp((power * 8.5) as i64, 380, 1250);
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
    release_buf(r.inst_vb);       release_buf(r.cyl_inst_vb);
    release_buf(r.cone_inst_vb);  release_buf(r.shard_inst_vb);
    release_buf(r.terrain_vb);    release_buf(r.terrain_ib);
    release_buf(r.outer_vb);      release_buf(r.outer_ib);
    release_buf(r.part_vb);       release_buf(r.part_ib);
    release_buf(r.part_inst_vb);  release_buf(r.gpu_part_buf);

    release_pipe(r.sky_pipe);
    release_pipe(r.shadow_near_p);  release_pipe(r.shadow_far_p);
    release_pipe(r.tshadow_near_p); release_pipe(r.tshadow_far_p);
    release_pipe(r.pbr_pipe);       release_pipe(r.wire_pipe);
    release_pipe(r.terrain_pipe);   release_pipe(r.terrain_wire);
    release_pipe(r.part_alpha);     release_pipe(r.part_add);
    release_pipe(r.gpu_part_pipe);
    if r.gpu_part_comp.id != 0 {
        gfx::release(r.gpu_part_comp);
        r.gpu_part_comp = gfx::ComputePipeline { 0 };
    }
    release_pipe(r.ssao_pipe);      release_pipe(r.ssao_blur_pipe);
    release_pipe(r.extract_pipe);   release_pipe(r.blur_pipe);
    release_pipe(r.tonemap_pipe);

    release_tex(r.csm_near);  release_tex(r.csm_far);
    release_tex(r.hdr_color); release_tex(r.hdr_depth);
    release_tex(r.ssao_tex);  release_tex(r.ssao_tmp);
    release_tex(r.bloom_a);   release_tex(r.bloom_b);

    release_samp(r.shadow_cmp);
    release_samp(r.linear_clamp);
    release_samp(r.nearest_clamp);

    r.terrain_verts.clear();
    r.alpha_parts.clear();
    r.add_parts.clear();
    r.part_upload.clear();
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
    if r.inst_vb.id != 0 { n += 1; }      if r.cyl_inst_vb.id != 0 { n += 1; }
    if r.cone_inst_vb.id != 0 { n += 1; } if r.shard_inst_vb.id != 0 { n += 1; }
    if r.terrain_vb.id != 0 { n += 1; }   if r.terrain_ib.id != 0 { n += 1; }
    if r.outer_vb.id != 0 { n += 1; }     if r.outer_ib.id != 0 { n += 1; }
    if r.part_vb.id != 0 { n += 1; }      if r.part_ib.id != 0 { n += 1; }
    if r.part_inst_vb.id != 0 { n += 1; } if r.gpu_part_buf.id != 0 { n += 1; }
    if r.sky_pipe.id != 0 { n += 1; }
    if r.shadow_near_p.id != 0 { n += 1; }  if r.shadow_far_p.id != 0 { n += 1; }
    if r.tshadow_near_p.id != 0 { n += 1; } if r.tshadow_far_p.id != 0 { n += 1; }
    if r.pbr_pipe.id != 0 { n += 1; }       if r.wire_pipe.id != 0 { n += 1; }
    if r.terrain_pipe.id != 0 { n += 1; }   if r.terrain_wire.id != 0 { n += 1; }
    if r.part_alpha.id != 0 { n += 1; }     if r.part_add.id != 0 { n += 1; }
    if r.gpu_part_pipe.id != 0 { n += 1; }  if r.gpu_part_comp.id != 0 { n += 1; }
    if r.ssao_pipe.id != 0 { n += 1; }      if r.ssao_blur_pipe.id != 0 { n += 1; }
    if r.extract_pipe.id != 0 { n += 1; }   if r.blur_pipe.id != 0 { n += 1; }
    if r.tonemap_pipe.id != 0 { n += 1; }
    if r.csm_near.id != 0 { n += 1; }       if r.csm_far.id != 0 { n += 1; }
    if r.hdr_color.id != 0 { n += 1; }      if r.hdr_depth.id != 0 { n += 1; }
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

    let one_box: BoxInstance[1] = [default<BoxInstance>()];
    let empty: u8[>..] = [];
    let ibytes = bytes_of(one_box).len;
    r.inst_vb = gfx::buffer(gfx::BUFFER_VERTEX, MAX_INSTANCES * ibytes, empty);
    r.cyl_inst_vb = gfx::buffer(gfx::BUFFER_VERTEX, 1024 * ibytes, empty);
    r.cone_inst_vb = gfx::buffer(gfx::BUFFER_VERTEX, 1024 * ibytes, empty);
    r.shard_inst_vb = gfx::buffer(gfx::BUFFER_VERTEX, 1024 * ibytes, empty);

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

    let t_desc = gfx::PipelineDesc { cull: gfx::CULL_BACK, depth_test: true, depth_write: true };
    let t_vs = embed_shader("vert", TERRAIN_INPUT_VS, TERRAIN_VS);
    r.terrain_pipe = gfx::pipeline(t_vs, pbr_fs, t_desc);
    var tw_desc = t_desc;
    tw_desc.wireframe = true;
    tw_desc.cull = gfx::CULL_NONE;
    r.terrain_wire = gfx::pipeline(t_vs, pbr_fs, tw_desc);

    var sh_desc = gfx::PipelineDesc {
        cull: gfx::CULL_FRONT, depth_test: true, depth_write: true, instance_location: 2,
        depth_bias: 1.25, depth_bias_slope: 1.9,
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

fn render(r: Renderer3D&, boxes: const BoxInstance[:],
          cylinders: const BoxInstance[:], cones: const BoxInstance[:], shards: const BoxInstance[:],
          tf: terrain::Field&, pool: const particles::Pool&,
          eye: float3, target: float3, sun_elevation: f32,
          debug_mode: i32, time_sec: f32, dt: f32) {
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

    let aspect = sz.x as f32 / sz.y;
    let up = float3 { 0.0, 1.0, 0.0 };
    let fov: f32 = 0.96;
    let view = gfx::look_at(eye, target, up);
    let proj = gfx::perspective(fov, aspect, 0.12, 280.0);
    let view_proj = gfx::mul(proj, view);

    let elev = clamp(sun_elevation, 0.16, 1.42);
    let azim: f32 = 0.78;
    let sun = normalize(float3 { cos(elev) * cos(azim), sin(elev), cos(elev) * sin(azim) });
    let sun_eye = sun * float3 { 68.0, 68.0, 68.0 };
    let light_view = gfx::look_at(sun_eye, float3 { 0.0, 2.0, 0.0 }, up);
    let near_vp = gfx::mul(gfx::ortho(-22.0, 22.0, -22.0, 22.0, 1.0, 145.0), light_view);
    let far_vp  = gfx::mul(gfx::ortho(-62.0, 62.0, -62.0, 62.0, 1.0, 170.0), light_view);
    let scene = SceneUBO { view_proj: view_proj, light_near_vp: near_vp, light_far_vp: far_vp };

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
    gfx::bind(r.tshadow_far_p);
    gfx::bind_vertex_buffer(0, r.terrain_vb, 0);
    gfx::bind_index_buffer(r.terrain_ib, 2);
    gfx::draw_indexed(r.terrain_indices);
    gfx::end_pass();

    // Dynamic blast & muzzle flash point lights
    var l_ubo = LightUBO {
        sun_dir: float4 { sun.x, sun.y, sun.z, debug_mode },
        eye_pos: float4 { eye.x, eye.y, eye.z, time_sec },
        haze: float4 { 0.44, 0.52, 0.64, 0.0024 },
        flash_pos: [float4 { 0.0, 0.0, 0.0, 1.0 }; 4],
        flash_color: [float4 { 0.0, 0.0, 0.0, 0.0 }; 4],
    };
    for i in 4 {
        let fl = pool.lights[i];
        let power = particles::light_intensity(fl);
        if power > 0.01 {
            l_ubo.flash_pos[i] = float4 { fl.pos.x, fl.pos.y, fl.pos.z, fl.radius };
            l_ubo.flash_color[i] = float4 { fl.color.x * power, fl.color.y * power, fl.color.z * power, 1.0 };
        }
    }

    let fwd = normalize(target - eye);
    let cam_r = normalize(cross(fwd, up));
    let cam_u = cross(cam_r, fwd);

    // Pass 2: Physical Sky Dome + Volumetric Clouds + Distant Mountains + HDR PBR Scene
    gfx::begin_pass(r.hdr_color, r.hdr_depth, float4 { 0.0, 0.0, 0.0, 1.0 });
    gfx::bind(r.sky_pipe);
    gfx::uniforms(gfx::FRAGMENT, 0, SkyUBO {
        cam_fwd:   float4 { fwd.x, fwd.y, fwd.z, tan(fov * 0.5) },
        cam_right: float4 { cam_r.x, cam_r.y, cam_r.z, aspect },
        cam_up:    float4 { cam_u.x, cam_u.y, cam_u.z, time_sec },
        sun_dir:   float4 { sun.x, sun.y, sun.z, debug_mode },
        eye_pos:   float4 { eye.x, eye.y, eye.z, 0.0 },
    });
    gfx::draw(3);

    gfx::bind(if debug_mode == DEBUG_WIREFRAME { r.wire_pipe } else { r.pbr_pipe });
    gfx::bind_texture(gfx::FRAGMENT, 0, r.csm_near, r.shadow_cmp);
    gfx::bind_texture(gfx::FRAGMENT, 1, r.csm_far,  r.shadow_cmp);
    gfx::uniforms(gfx::VERTEX, 0, scene);
    gfx::uniforms(gfx::FRAGMENT, 0, l_ubo);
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
    gfx::bind(if debug_mode == DEBUG_WIREFRAME { r.terrain_wire } else { r.terrain_pipe });
    gfx::bind_vertex_buffer(0, r.terrain_vb, 0);
    gfx::bind_index_buffer(r.terrain_ib, 2);
    gfx::draw_indexed(r.terrain_indices);
    if r.outer_indices > 0 {
        gfx::bind_vertex_buffer(0, r.outer_vb, 0);
        gfx::bind_index_buffer(r.outer_ib, 2);
        gfx::draw_indexed(r.outer_indices);
    }
    gfx::end_pass();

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

    // Pass 4a/b/c: Half-res 16-Tap SSAO + 2-Pass Bilateral Depth-Aware Blur
    let bw = max(1, r.rt_w / 2) as f32;
    let bh = max(1, r.rt_h / 2) as f32;
    gfx::begin_pass(r.ssao_tex, gfx::Texture { 0 }, float4 { 1.0, 1.0, 1.0, 1.0 });
    gfx::bind(r.ssao_pipe);
    gfx::bind_texture(gfx::FRAGMENT, 0, r.hdr_depth, r.nearest_clamp);
    gfx::uniforms(gfx::FRAGMENT, 0, SsaoUBO { params: float4 { 1.0 / bw, 1.0 / bh, 0.12, 280.0 } });
    gfx::draw(3);
    gfx::end_pass();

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

    // Pass 4d/e/f: Half-res HDR Bloom Extract & Wide Separable Gaussian Blur
    gfx::begin_pass(r.bloom_a, gfx::Texture { 0 }, float4 { 0.0, 0.0, 0.0, 1.0 });
    gfx::bind(r.extract_pipe);
    gfx::bind_texture(gfx::FRAGMENT, 0, r.hdr_color, r.linear_clamp);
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

    // Pass 5: Bilateral SSAO + Anamorphic Bloom + Frostbite Filmic ACES Grading -> Screen
    gfx::begin_screen(float4 { 0.0, 0.0, 0.0, 1.0 });
    gfx::bind(r.tonemap_pipe);
    gfx::bind_texture(gfx::FRAGMENT, 0, r.hdr_color, r.linear_clamp);
    gfx::bind_texture(gfx::FRAGMENT, 1, r.bloom_a, r.linear_clamp);
    gfx::bind_texture(gfx::FRAGMENT, 2, r.ssao_tex, r.linear_clamp);
    let bloom_str: f32 = if debug_mode == DEBUG_PBR { 0.58 } else { 0.0 };
    gfx::uniforms(gfx::FRAGMENT, 0, PostUBO {
        params: float4 { 1.08, bloom_str, pool.exposure_flash, debug_mode },
    });
    gfx::draw(3);
    gfx::end_pass();
}
