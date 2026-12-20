// Frostbite-grade Multi-Pass 3D GPU Renderer on K's SDL3 GPU (`gfx`):
//   Compute Pass: 16,384 GPU debris/spark particles simulated directly on GPU
//   Pass 1a/1b:   2-Cascade Shadow Maps (CSM Near 20m + Far 56m, 2048x2048 PCF)
//   Pass 2:       RGBA16F HDR Cook-Torrance PBR (Instanced Boxes + Deformable
//                 Crater Terrain + 4 Dynamic Blast Lights + Volumetric Height Fog)
//   Pass 3:       HDR VFX Particles (CPU smoke/fire + 16,384 GPU Compute sparks)
//   Pass 4a:      Half-Res Screen-Space Ambient Occlusion (SSAO from depth)
//   Pass 4b/c/d:  Half-Res Bloom Extract & Separable Blur
//   Pass 5:       SSAO + Bloom + ACES Filmic Tone Mapping -> Screen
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
    color:    u8[4],
    material: float4, // x: roughness, y: metallic, z: damage, w: emissive
}

struct PartVertex {
    corner: float2,
}

struct PartInstance {
    pos_size: float4,
    color:    float4,
}

// 48-byte std430 GPU particle record (3 x float4).
struct GpuParticle {
    pos_life: float4, // xyz: pos, w: max_life
    vel_age:  float4, // xyz: vel, w: age (>= life means dead)
    color:    float4, // rgb: HDR color, a: radius
}

// std140 uniform blocks (strictly mat4 / float4).
struct SceneUBO {
    view_proj:        gfx::mat4,
    light_near_vp:    gfx::mat4,
    light_far_vp:     gfx::mat4,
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

// --- GLSL 450 Compute Shader (16,384 GPU Particles) --------------------------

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
                    hash11(seed + 2.3) * 1.1 + 0.15,
                    hash11(seed + 3.7) * 2.0 - 1.0
                ));
                float spd = (0.35 + hash11(seed + 5.9) * 1.15) * burst_info.z;
                float hot = hash11(seed + 7.3);
                items[idx].pos_life = vec4(burst_pos.xyz + dir * 0.35, 0.55 + hash11(seed + 9.1) * 1.35);
                items[idx].vel_age  = vec4(dir * spd, 0.0);
                // Mix incandescent orange sparks and dark glowing cinder chunks.
                vec3 col = mix(vec3(0.45, 0.42, 0.38), vec3(4.8, 2.2, 0.45), step(0.32, hot));
                float rad = mix(0.11, 0.065, step(0.32, hot));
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
        vel.y -= 14.5 * dt;
        vel *= max(0.2, 1.0 - dt * 0.45);
        vec3 pos = pt.pos_life.xyz + vel * dt;
        if (pos.y < 0.05) {
            pos.y = 0.05;
            vel.y = abs(vel.y) * 0.38;
            vel.xz *= 0.65;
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
    };
    layout(location = 0) out vec2 v_uv;
    layout(location = 1) out vec4 v_color;
    void main() {
        GpuParticle pt = items[gl_InstanceIndex];
        float life = pt.pos_life.w;
        float age = pt.vel_age.w;
        if (life <= 0.0 || age >= life) {
            gl_Position = vec4(2.0, 2.0, 2.0, 1.0);
            v_uv = vec2(2.0);
            v_color = vec4(0.0);
            return;
        }
        float fade = clamp(1.0 - age / life, 0.0, 1.0);
        float rad = pt.color.a * (0.4 + 0.6 * fade);
        vec3 world = pt.pos_life.xyz
                   + cam_right.xyz * (a_corner.x * rad)
                   + cam_up.xyz    * (a_corner.y * rad);
        v_uv = a_corner;
        v_color = vec4(pt.color.rgb, fade);
        gl_Position = view_proj * vec4(world, 1.0);
    }
""";

// --- Box & Terrain Shaders (CSM + Cook-Torrance PBR + Volumetric Fog) --------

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
    void main() {
        vec3 world = world_corner();
        v_world = world;
        v_normal = normalize(rotate_q(i_rotation, a_normal));
        v_color = i_color;
        v_mat = i_material;
        v_shadow_near = light_near_vp * vec4(world, 1.0);
        v_shadow_far  = light_far_vp  * vec4(world, 1.0);
        v_local = a_pos;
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
    void main() {
        v_world = a_pos;
        v_normal = normalize(a_normal);
        // Tri-layer ground color: tarmac/concrete apron + crater soil + charred core.
        float crater_depth = clamp(-a_pos.y * 0.85, 0.0, 1.0);
        vec3 base = mix(vec3(0.42, 0.44, 0.41), vec3(0.30, 0.25, 0.20), crater_depth);
        v_color = vec4(base, 1.0);
        v_mat = vec4(0.92, 0.02, clamp(a_scorch.x, 0.0, 1.0), 0.0);
        v_shadow_near = light_near_vp * vec4(a_pos, 1.0);
        v_shadow_far  = light_far_vp  * vec4(a_pos, 1.0);
        v_local = vec3(0.0); // no cube edge bevel on terrain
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

    float hash31(vec3 p) {
        p = fract(p * 0.1031);
        p += dot(p, p.yzx + 33.33);
        return fract((p.x + p.y) * p.z);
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

    float pcf4(sampler2DShadow smap, vec2 uv, float z) {
        float texel = 1.0 / 2048.0;
        float lit = 0.0;
        lit += texture(smap, vec3(uv + vec2(-texel, -texel), z));
        lit += texture(smap, vec3(uv + vec2( texel, -texel), z));
        lit += texture(smap, vec3(uv + vec2(-texel,  texel), z));
        lit += texture(smap, vec3(uv + vec2( texel,  texel), z));
        return lit * 0.25;
    }

    float sample_csm(vec4 sn, vec4 sf) {
        vec3 pn = sn.xyz / sn.w;
        vec2 uvn = vec2(pn.x * 0.5 + 0.5, 0.5 - pn.y * 0.5);
        if (uvn.x > 0.02 && uvn.x < 0.98 && uvn.y > 0.02 && uvn.y < 0.98 && pn.z >= 0.0 && pn.z <= 1.0) {
            return pcf4(shadow_near, uvn, pn.z);
        }
        vec3 pf = sf.xyz / sf.w;
        vec2 uvf = vec2(pf.x * 0.5 + 0.5, 0.5 - pf.y * 0.5);
        if (uvf.x > 0.0 && uvf.x < 1.0 && uvf.y > 0.0 && uvf.y < 1.0 && pf.z >= 0.0 && pf.z <= 1.0) {
            return pcf4(shadow_far, uvf, pf.z);
        }
        return 1.0;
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

    void main() {
        vec3 N = normalize(v_normal);
        vec3 V = normalize(eye_pos.xyz - v_world);
        vec3 L = normalize(sun_dir.xyz);
        int dbg = int(sun_dir.w + 0.5);

        vec3 base = pow(v_color.rgb, vec3(2.2));
        float grain = noise3(v_world * 3.0) * 0.14 + noise3(v_world * 11.0) * 0.07;
        float damage = clamp(v_mat.z, 0.0, 1.0);
        float crack = smoothstep(0.60 - damage * 0.25, 0.78 - damage * 0.2, noise3(v_world * 6.5));
        vec3 albedo = base * (0.90 + grain);
        albedo = mix(albedo, albedo * vec3(0.16, 0.14, 0.13), damage * 0.78 + crack * damage * 0.5);

        vec3 a = abs(v_local);
        float across = max(max(min(a.x, a.y), min(a.y, a.z)), min(a.x, a.z));
        float edge = 1.0 - 0.30 * smoothstep(0.86, 1.0, across);
        albedo *= edge;

        float rough = clamp(v_mat.x + damage * 0.16 - grain * 0.14, 0.08, 0.98);
        float metal = clamp(v_mat.y * (1.0 - damage * 0.6), 0.0, 1.0);
        float shadow = sample_csm(v_shadow_near, v_shadow_far);

        if (dbg == 1) { out_hdr = vec4(albedo, 1.0); return; }
        if (dbg == 2) { out_hdr = vec4(N * 0.5 + 0.5, 1.0); return; }
        if (dbg == 3) { out_hdr = vec4(vec3(shadow), 1.0); return; }

        vec3 sun_rad = vec3(3.45, 3.18, 2.75) * shadow;
        vec3 color = eval_brdf(N, V, L, albedo, rough, metal, sun_rad);

        vec3 sky_col = mix(vec3(0.18, 0.16, 0.14), vec3(0.32, 0.44, 0.62), N.y * 0.5 + 0.5);
        color += albedo * sky_col * (1.0 - metal * 0.65) * 0.75;

        for (int i = 0; i < 4; i++) {
            if (flash_color[i].w <= 0.0) continue;
            vec3 to_l = flash_pos[i].xyz - v_world;
            float d = length(to_l);
            float r = max(flash_pos[i].w, 1.0);
            if (d < r) {
                float att = pow(1.0 - d / r, 2.0) / (1.0 + d * d * 0.15);
                color += eval_brdf(N, V, to_l / max(d, 0.001), albedo, rough, metal,
                                   flash_color[i].rgb * att);
            }
        }

        color += albedo * v_mat.w * 4.5;

        // Volumetric height-exponential fog with Mie forward sun scattering.
        vec3 ray = v_world - eye_pos.xyz;
        float dist = length(ray);
        float height_factor = exp(-max(0.0, v_world.y) * 0.08);
        float fog = 1.0 - exp(-dist * haze.w * (0.55 + 0.75 * height_factor));
        float sun_mie = pow(max(dot(ray / max(dist, 0.001), L), 0.0), 6.0);
        vec3 fog_col = haze.rgb + vec3(0.45, 0.34, 0.20) * sun_mie * 0.45;
        color = mix(color, fog_col, clamp(fog, 0.0, 0.90));
        out_hdr = vec4(color, 1.0);
    }
""";

let PART_VS = """
    layout(location = 0) in vec2 a_corner;
    layout(location = 1) in vec4 i_pos_size;
    layout(location = 2) in vec4 i_color;
    layout(set = 1, binding = 0) uniform Part {
        mat4 view_proj;
        vec4 cam_right;
        vec4 cam_up;
    };
    layout(location = 0) out vec2 v_uv;
    layout(location = 1) out vec4 v_color;
    void main() {
        vec3 world = i_pos_size.xyz
                   + cam_right.xyz * (a_corner.x * i_pos_size.w)
                   + cam_up.xyz    * (a_corner.y * i_pos_size.w);
        v_uv = a_corner;
        v_color = i_color;
        gl_Position = view_proj * vec4(world, 1.0);
    }
""";

let PART_FS = """
    layout(location = 0) in vec2 v_uv;
    layout(location = 1) in vec4 v_color;
    layout(location = 0) out vec4 out_hdr;
    void main() {
        float r2 = dot(v_uv, v_uv);
        if (r2 > 1.0) discard;
        float soft = pow(1.0 - r2, 1.6);
        out_hdr = vec4(v_color.rgb, v_color.a * soft);
    }
""";

let FULLSCREEN_VS = """
    layout(location = 0) out vec2 v_uv;
    void main() {
        vec2 uv = vec2(float((gl_VertexIndex << 1) & 2), float(gl_VertexIndex & 2));
        v_uv = uv;
        gl_Position = vec4(uv.x * 2.0 - 1.0, 1.0 - uv.y * 2.0, 0.0, 1.0);
    }
""";

// Half-res Screen-Space Ambient Occlusion (SSAO) from linearized depth buffer.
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
        float angle = fract(sin(dot(v_uv * vec2(127.1, 311.7), vec2(12.9898, 78.233))) * 43758.5453) * 6.283185;
        float ca = cos(angle);
        float sa = sin(angle);
        mat2 rot = mat2(ca, -sa, sa, ca);

        vec2 offsets[8] = vec2[8](
            vec2( 1.0,  0.0), vec2(-1.0,  0.0), vec2( 0.0,  1.0), vec2( 0.0, -1.0),
            vec2( 0.7,  0.7), vec2(-0.7,  0.7), vec2( 0.7, -0.7), vec2(-0.7, -0.7)
        );
        float occ = 0.0;
        float radius_px = clamp(18.0 / max(z0 * 0.12, 0.6), 3.0, 22.0);
        for (int i = 0; i < 8; i++) {
            float ring = (i < 4) ? 0.55 : 1.0;
            vec2 dir = rot * offsets[i];
            vec2 suv = clamp(v_uv + dir * params.xy * radius_px * ring, vec2(0.001), vec2(0.999));
            float zs = linear_depth(texture(depth_tex, suv).r);
            float diff = z0 - zs;
            if (diff > 0.08 && diff < 2.2) {
                occ += smoothstep(2.2, 0.08, diff);
            }
        }
        float ao = clamp(1.0 - (occ / 8.0) * 0.58, 0.38, 1.0);
        out_ao = vec4(vec3(ao), 1.0);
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
        float keep = max(luma - texel_dir.z, 0.0) / max(luma, 0.001);
        out_bloom = vec4(c * keep, 1.0);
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
        vec3 hdr = texture(hdr_tex, v_uv).rgb;
        vec3 bloom = texture(bloom_tex, v_uv).rgb;
        float ao_apply = (dbg == 0) ? mix(1.0, ao, 0.82) : 1.0;
        vec3 col = (hdr * ao_apply + bloom * params.y) * (params.x + params.z * 0.45);
        col = aces(col);
        vec2 centered = v_uv * 2.0 - 1.0;
        float vig = 1.0 - dot(centered, centered) * 0.14;
        col *= clamp(vig, 0.55, 1.0);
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
    shard_vb:        gfx::Buffer          = gfx::Buffer { 0 },
    shard_ib:        gfx::Buffer          = gfx::Buffer { 0 },
    shard_indices:   i64                  = 0,
    inst_vb:         gfx::Buffer          = gfx::Buffer { 0 },
    cyl_inst_vb:     gfx::Buffer          = gfx::Buffer { 0 },
    shard_inst_vb:   gfx::Buffer          = gfx::Buffer { 0 },
    terrain_vb:     gfx::Buffer          = gfx::Buffer { 0 },
    terrain_ib:     gfx::Buffer          = gfx::Buffer { 0 },
    terrain_indices: i64                 = 0,
    part_vb:        gfx::Buffer          = gfx::Buffer { 0 },
    part_ib:        gfx::Buffer          = gfx::Buffer { 0 },
    part_inst_vb:   gfx::Buffer          = gfx::Buffer { 0 },
    gpu_part_buf:   gfx::Buffer          = gfx::Buffer { 0 },

    shadow_near_p:  gfx::Pipeline        = gfx::Pipeline { 0 },
    shadow_far_p:   gfx::Pipeline        = gfx::Pipeline { 0 },
    tshadow_near_p: gfx::Pipeline        = gfx::Pipeline { 0 },
    tshadow_far_p:  gfx::Pipeline        = gfx::Pipeline { 0 },
    pbr_pipe:       gfx::Pipeline        = gfx::Pipeline { 0 },
    wire_pipe:      gfx::Pipeline        = gfx::Pipeline { 0 },
    terrain_pipe:   gfx::Pipeline        = gfx::Pipeline { 0 },
    terrain_wire:   gfx::Pipeline        = gfx::Pipeline { 0 },
    part_alpha:     gfx::Pipeline        = gfx::Pipeline { 0 },
    part_add:       gfx::Pipeline        = gfx::Pipeline { 0 },
    gpu_part_pipe:  gfx::Pipeline        = gfx::Pipeline { 0 },
    gpu_part_comp:  gfx::ComputePipeline = gfx::ComputePipeline { 0 },
    ssao_pipe:      gfx::Pipeline        = gfx::Pipeline { 0 },
    extract_pipe:   gfx::Pipeline        = gfx::Pipeline { 0 },
    blur_pipe:      gfx::Pipeline        = gfx::Pipeline { 0 },
    tonemap_pipe:   gfx::Pipeline        = gfx::Pipeline { 0 },

    csm_near:       gfx::Texture         = gfx::Texture { 0 },
    csm_far:        gfx::Texture         = gfx::Texture { 0 },
    shadow_cmp:     gfx::Sampler         = gfx::Sampler { 0 },
    linear_clamp:   gfx::Sampler         = gfx::Sampler { 0 },
    nearest_clamp:  gfx::Sampler         = gfx::Sampler { 0 },

    hdr_color:      gfx::Texture         = gfx::Texture { 0 },
    hdr_depth:      gfx::Texture         = gfx::Texture { 0 },
    ssao_tex:       gfx::Texture         = gfx::Texture { 0 },
    bloom_a:        gfx::Texture         = gfx::Texture { 0 },
    bloom_b:        gfx::Texture         = gfx::Texture { 0 },
    rt_w:           i64                  = 0,
    rt_h:           i64                  = 0,

    terrain_verts:  TerrainVertex[>..]   = [],
    alpha_parts:    PartInstance[>..]    = [],
    add_parts:      PartInstance[>..]    = [],
    gpu_cursor:     i64                  = 0,
    pending_burst:  bool                 = false,
    burst_origin:   float3               = float3 { 0.0, 0.0, 0.0 },
    burst_speed:    f32                  = 14.0,
    burst_count:    i64                  = 0,
    ready:          bool                 = false,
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
    let segs: i64 = 16;
    let two_pi: f32 = 6.2831853;
    // Side walls (unit cylinder along Y: y in [-1, 1], radius 1 in XZ)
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
    // Top cap (+Y)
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
    // Bottom cap (-Y)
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
    if r.hdr_color.id != 0 { gfx::release(r.hdr_color); }
    if r.hdr_depth.id != 0 { gfx::release(r.hdr_depth); }
    if r.ssao_tex.id != 0 { gfx::release(r.ssao_tex); }
    if r.bloom_a.id != 0 { gfx::release(r.bloom_a); }
    if r.bloom_b.id != 0 { gfx::release(r.bloom_b); }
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
        format: gfx::RGBA8, usage: gfx::SAMPLED | gfx::COLOR_TARGET,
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

fn queue_gpu_burst(r: Renderer3D&, origin: float3, power: f32) {
    r.pending_burst = true;
    r.burst_origin = origin;
    r.burst_speed = clamp(power * 0.13, 8.0, 26.0);
    r.burst_count = clamp((power * 16.0) as i64, 512, 2400);
}

fn init(r: Renderer3D&) {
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
    build_shard_mesh(verts, indices);
    r.shard_vb = gfx::vertex_buffer(bytes_of(verts));
    r.shard_ib = gfx::index_buffer(bytes_of(indices));
    r.shard_indices = indices.len;

    let one_box: BoxInstance[1] = [default<BoxInstance>()];
    let empty: u8[>..] = [];
    let ibytes = bytes_of(one_box).len;
    r.inst_vb = gfx::buffer(gfx::BUFFER_VERTEX, MAX_INSTANCES * ibytes, empty);
    r.cyl_inst_vb = gfx::buffer(gfx::BUFFER_VERTEX, 1024 * ibytes, empty);
    r.shard_inst_vb = gfx::buffer(gfx::BUFFER_VERTEX, 1024 * ibytes, empty);

    // Terrain mesh buffers (48x48 vertices, 47x47x6 indices)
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

    // Particle billboard quad + CPU & 16,384 GPU Compute storage buffers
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
        depth_bias: 1.2, depth_bias_slope: 1.8,
    };
    sh_desc.formats[5] = gfx::VERTEX_UBYTE4_NORM;
    let empty_fs = embed_shader("frag", "void main() { }");
    r.shadow_near_p = gfx::pipeline(embed_shader("vert", BOX_INPUT_VS, SHADOW_NEAR_VS), empty_fs, sh_desc);
    r.shadow_far_p  = gfx::pipeline(embed_shader("vert", BOX_INPUT_VS, SHADOW_FAR_VS),  empty_fs, sh_desc);

    let tsh_desc = gfx::PipelineDesc {
        cull: gfx::CULL_NONE, depth_test: true, depth_write: true,
        depth_bias: 1.2, depth_bias_slope: 1.8,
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

    let fs_vs = embed_shader("vert", FULLSCREEN_VS);
    let post_desc = gfx::PipelineDesc { cull: gfx::CULL_NONE, depth_test: false, depth_write: false };
    r.ssao_pipe = gfx::pipeline(fs_vs, embed_shader("frag", SSAO_FS), post_desc);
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
          cylinders: const BoxInstance[:], shards: const BoxInstance[:],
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
    let shard_count = min(shards.len, 1024);
    if shard_count > 0 { gfx::update_buffer(r.shard_inst_vb, bytes_of(shards[..shard_count])); }

    let aspect = sz.x as f32 / sz.y;
    let up = float3 { 0.0, 1.0, 0.0 };
    let view = gfx::look_at(eye, target, up);
    let proj = gfx::perspective(1.0, aspect, 0.2, 260.0);
    let view_proj = gfx::mul(proj, view);

    let elev = clamp(sun_elevation, 0.18, 1.42);
    let azim: f32 = 0.65;
    let sun = normalize(float3 { cos(elev) * cos(azim), sin(elev), cos(elev) * sin(azim) });
    let sun_eye = sun * float3 { 64.0, 64.0, 64.0 };
    let light_view = gfx::look_at(sun_eye, float3 { 0.0, 2.0, 0.0 }, up);
    let near_vp = gfx::mul(gfx::ortho(-20.0, 20.0, -20.0, 20.0, 1.0, 140.0), light_view);
    let far_vp  = gfx::mul(gfx::ortho(-56.0, 56.0, -56.0, 56.0, 1.0, 160.0), light_view);
    let scene = SceneUBO { view_proj: view_proj, light_near_vp: near_vp, light_far_vp: far_vp };

    // Pass 1a: CSM Near Shadow Cascade (2048x2048, +-20m high detail)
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

    // Pass 1b: CSM Far Shadow Cascade (2048x2048, +-56m wide battlefield)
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

    // Dynamic blast point lights
    var l_ubo = LightUBO {
        sun_dir: float4 { sun.x, sun.y, sun.z, debug_mode },
        eye_pos: float4 { eye.x, eye.y, eye.z, time_sec },
        haze: float4 { 0.44, 0.52, 0.64, 0.0048 },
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

    // Pass 2: HDR PBR Scene Pass (Boxes + Cylindrical Wheels/Barrels + Jagged OBJ Shards + Terrain)
    let sky = float4 { 0.36, 0.48, 0.66, 1.0 };
    gfx::begin_pass(r.hdr_color, r.hdr_depth, sky);
    gfx::bind_texture(gfx::FRAGMENT, 0, r.csm_near, r.shadow_cmp);
    gfx::bind_texture(gfx::FRAGMENT, 1, r.csm_far,  r.shadow_cmp);
    gfx::uniforms(gfx::VERTEX, 0, scene);
    gfx::uniforms(gfx::FRAGMENT, 0, l_ubo);
    gfx::bind(if debug_mode == DEBUG_WIREFRAME { r.wire_pipe } else { r.pbr_pipe });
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
    gfx::end_pass();

    // Pass 3: VFX Particles (CPU smoke/fire + 16,384 GPU Compute sparks)
    if debug_mode == DEBUG_PBR {
        let fwd = normalize(target - eye);
        let cam_r = normalize(cross(fwd, up));
        let cam_u = cross(cam_r, fwd);
        let pubo = PartUBO {
            view_proj: view_proj,
            cam_right: float4 { cam_r.x, cam_r.y, cam_r.z, 0.0 },
            cam_up: float4 { cam_u.x, cam_u.y, cam_u.z, 0.0 },
        };
        r.alpha_parts.clear();
        r.add_parts.clear();
        for i in pool.items.len {
            let pt = pool.items[i];
            let fade = clamp(1.0 - pt.age / max(0.01, pt.life), 0.0, 1.0);
            let inst = PartInstance {
                pos_size: float4 { pt.pos.x, pt.pos.y, pt.pos.z, pt.size },
                color: float4 { pt.color.x, pt.color.y, pt.color.z, pt.color.w * fade },
            };
            if pt.kind == particles::KIND_FIRE || pt.kind == particles::KIND_SPARK {
                if r.add_parts.len < MAX_PART_INST { r.add_parts.push(inst); }
            } else {
                if r.alpha_parts.len < MAX_PART_INST { r.alpha_parts.push(inst); }
            }
        }
        var combined: PartInstance[>..] = [];
        combined.append(r.alpha_parts);
        combined.append(r.add_parts);
        let cap = min(combined.len, MAX_PART_INST);
        if cap > 0 { gfx::update_buffer(r.part_inst_vb, bytes_of(combined[..cap])); }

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
        // Single-draw-call 16,384 GPU Compute sparks/embers
        gfx::bind(r.gpu_part_pipe);
        gfx::bind_storage_buffer(gfx::VERTEX, 0, r.gpu_part_buf);
        gfx::draw_indexed_instanced(6, GPU_PARTICLES);
        gfx::end_pass();
    }

    // Pass 4a: Half-res SSAO from HDR Depth
    let bw = max(1, r.rt_w / 2) as f32;
    let bh = max(1, r.rt_h / 2) as f32;
    gfx::begin_pass(r.ssao_tex, gfx::Texture { 0 }, float4 { 1.0, 1.0, 1.0, 1.0 });
    gfx::bind(r.ssao_pipe);
    gfx::bind_texture(gfx::FRAGMENT, 0, r.hdr_depth, r.nearest_clamp);
    gfx::uniforms(gfx::FRAGMENT, 0, SsaoUBO { params: float4 { 1.0 / bw, 1.0 / bh, 0.2, 260.0 } });
    gfx::draw(3);
    gfx::end_pass();

    // Pass 4b/c/d: Half-res Bloom Extract & Separable Gaussian Blur
    gfx::begin_pass(r.bloom_a, gfx::Texture { 0 }, float4 { 0.0, 0.0, 0.0, 1.0 });
    gfx::bind(r.extract_pipe);
    gfx::bind_texture(gfx::FRAGMENT, 0, r.hdr_color, r.linear_clamp);
    gfx::uniforms(gfx::FRAGMENT, 0, BlurUBO { texel_dir: float4 { 0.0, 0.0, 1.15, 0.0 } });
    gfx::draw(3);
    gfx::end_pass();

    gfx::begin_pass(r.bloom_b, gfx::Texture { 0 }, float4 { 0.0, 0.0, 0.0, 1.0 });
    gfx::bind(r.blur_pipe);
    gfx::bind_texture(gfx::FRAGMENT, 0, r.bloom_a, r.linear_clamp);
    gfx::uniforms(gfx::FRAGMENT, 0, BlurUBO { texel_dir: float4 { 1.0 / bw, 0.0, 0.0, 0.0 } });
    gfx::draw(3);
    gfx::end_pass();

    gfx::begin_pass(r.bloom_a, gfx::Texture { 0 }, float4 { 0.0, 0.0, 0.0, 1.0 });
    gfx::bind(r.blur_pipe);
    gfx::bind_texture(gfx::FRAGMENT, 0, r.bloom_b, r.linear_clamp);
    gfx::uniforms(gfx::FRAGMENT, 0, BlurUBO { texel_dir: float4 { 0.0, 1.0 / bh, 0.0, 0.0 } });
    gfx::draw(3);
    gfx::end_pass();

    // Pass 5: SSAO + Bloom + ACES Filmic Tone Mapping -> Screen
    gfx::begin_screen(float4 { 0.0, 0.0, 0.0, 1.0 });
    gfx::bind(r.tonemap_pipe);
    gfx::bind_texture(gfx::FRAGMENT, 0, r.hdr_color, r.linear_clamp);
    gfx::bind_texture(gfx::FRAGMENT, 1, r.bloom_a, r.linear_clamp);
    gfx::bind_texture(gfx::FRAGMENT, 2, r.ssao_tex, r.linear_clamp);
    let bloom_str: f32 = if debug_mode == DEBUG_PBR { 0.55 } else { 0.0 };
    gfx::uniforms(gfx::FRAGMENT, 0, PostUBO {
        params: float4 { 1.05, bloom_str, pool.exposure_flash, debug_mode },
    });
    gfx::draw(3);
    gfx::end_pass();
}
