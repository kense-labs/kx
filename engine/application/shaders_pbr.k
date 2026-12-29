// Voyager First-Principles Geometry, Shadow (3-CSM + Spot), 4-MRT Principled BSDF (Clearcoat,
// SSS, Sheen, POM, 32 Procedural Materials + Texture Array), Refractive Water/Glass, and Particle Shaders.
namespace shaders_pbr;

// --- 1. GPU Compute 16k Velocity-Stretched Sparks ---
let GPU_PART_CS = """
    layout(local_size_x = 64, local_size_y = 1, local_size_z = 1) in;

    struct Particle {
        vec4 pos_life;
        vec4 vel_max;
        vec4 color_size;
    };

    layout(set = 1, binding = 0) buffer Particles {
        Particle items[];
    };

    layout(set = 2, binding = 0) uniform Sim {
        vec4 burst_pos;  // xyz: origin, w: start_index (<0 if no burst)
        vec4 burst_info; // x: dt, y: count, z: speed, w: time_sec
    };

    float hash1(uint x) {
        x ^= x >> 16u;
        x *= 0x7feb352du;
        x ^= x >> 15u;
        x *= 0x846ca68bu;
        x ^= x >> 16u;
        return float(x & 0x00ffffffu) / 16777216.0;
    }

    void main() {
        uint idx = gl_GlobalInvocationID.x;
        if (idx >= 16384u) return;

        float dt = burst_info.x;
        Particle p = items[idx];

        if (burst_pos.w >= 0.0) {
            uint start = uint(burst_pos.w);
            uint count = uint(burst_info.y);
            uint rel = (idx + 16384u - start) & 16383u;
            if (rel < count) {
                uint seed = idx * 747796405u + uint(burst_info.w * 4096.0) + 2891336453u;
                float a = hash1(seed) * 6.283185;
                float u = hash1(seed + 11u) * 2.0 - 1.0;
                float s = sqrt(max(0.0, 1.0 - u * u));
                vec3 dir = vec3(cos(a) * s, abs(u) * 0.92 + 0.14, sin(a) * s);
                float spd = burst_info.z * (0.42 + hash1(seed + 23u) * 1.15);
                float life = 0.65 + hash1(seed + 37u) * 1.45;
                float hot = hash1(seed + 53u);
                p.pos_life = vec4(burst_pos.xyz + dir * 0.35, life);
                p.vel_max = vec4(dir * spd, life);
                vec3 col = mix(vec3(5.8, 1.5, 0.22), vec3(7.5, 4.6, 1.4), hot);
                p.color_size = vec4(col, 0.055 + hash1(seed + 71u) * 0.065);
            }
        }

        if (p.pos_life.w > 0.0) {
            p.vel_max.y -= 11.5 * dt;
            p.vel_max.xyz *= max(0.0, 1.0 - 0.55 * dt);
            p.pos_life.xyz += p.vel_max.xyz * dt;
            if (p.pos_life.y < 0.05) {
                p.pos_life.y = 0.05;
                p.vel_max.y = abs(p.vel_max.y) * 0.42;
                p.vel_max.xz *= 0.68;
            }
            p.pos_life.w = max(0.0, p.pos_life.w - dt);
        }
        items[idx] = p;
    }
""";

let GPU_PART_VS = """
    layout(location = 0) in vec2 a_corner;

    struct Particle {
        vec4 pos_life;
        vec4 vel_max;
        vec4 color_size;
    };

    layout(set = 0, binding = 0) readonly buffer Particles {
        Particle items[];
    };

    layout(set = 1, binding = 0) uniform PartScene {
        mat4 view_proj;
        vec4 cam_right;
        vec4 cam_up;
        vec4 sun_dir;
    };

    layout(location = 0) out vec2 v_uv;
    layout(location = 1) out vec4 v_color;
    layout(location = 2) out vec4 v_extra;
    layout(location = 3) out vec4 v_world_sz;

    void main() {
        Particle p = items[gl_InstanceIndex];
        float life = p.pos_life.w;
        if (life <= 0.0) {
            gl_Position = vec4(2.0, 2.0, 2.0, 1.0);
            v_uv = vec2(0.0);
            v_color = vec4(0.0);
            v_extra = vec4(3.0, 0.0, 1.0, 0.0);
            v_world_sz = vec4(0.0, 0.0, 0.0, 0.2);
            return;
        }
        float age_n = 1.0 - clamp(life / max(p.vel_max.w, 0.05), 0.0, 1.0);
        float fade = pow(1.0 - age_n, 1.25);
        float sz = p.color_size.w * (0.45 + 0.55 * fade);
        vec3 vel = p.vel_max.xyz;
        float spd = length(vel);
        vec3 axis = (spd > 0.25) ? (vel / spd) : cam_up.xyz;
        vec3 view_dir = normalize(cross(cam_right.xyz, cam_up.xyz));
        vec3 side = cross(axis, view_dir);
        float sl = length(side);
        side = (sl > 0.01) ? (side / sl) : cam_right.xyz;
        float stretch = clamp(1.0 + spd * 0.28, 1.0, 6.5);
        vec3 world = p.pos_life.xyz
                   + side * (a_corner.x * sz * 0.65)
                   + axis * (a_corner.y * sz * stretch);
        v_uv = a_corner;
        v_color = vec4(p.color_size.rgb, fade);
        v_extra = vec4(1.0, float(gl_InstanceIndex & 255u) / 255.0, age_n, sun_dir.w);
        v_world_sz = vec4(world, max(sz, 0.15));
        gl_Position = view_proj * vec4(world, 1.0);
    }
""";

// --- 2. Geometry Vertex Shaders (Legacy Instanced Primitives, Arbitrary MeshVertex, Skin, Terrain) ---

let BOX_SHADOW_VS = """
    layout(location = 0) in vec3 a_pos;
    layout(location = 1) in vec3 a_normal;
    layout(location = 2) in vec3 i_position;
    layout(location = 3) in vec3 i_half;
    layout(location = 4) in vec4 i_rotation;
    layout(location = 5) in vec4 i_color;
    layout(location = 6) in vec4 i_material;
    layout(set = 1, binding = 0) uniform ShadowPass {
        mat4 shadow_vp;
        vec4 env_time;
    };
    vec3 rotate_q(vec4 q, vec3 v) {
        vec3 t = 2.0 * cross(q.xyz, v);
        return v + q.w * t + cross(q.xyz, t);
    }
    void main() {
        vec3 w = i_position + rotate_q(i_rotation, a_pos * i_half);
        int mat_id = int(floor(i_color.a * 255.0 / 16.0 + 0.5));
        if (mat_id == 9) {
            float h_w = clamp((a_pos.y + 0.95) * 0.5, 0.0, 1.0);
            float ph = env_time.x * (1.8 + env_time.y * 1.4) + i_position.x * 0.31 + i_position.z * 0.27;
            float sway = (sin(ph) + 0.4 * sin(ph * 2.3)) * h_w * h_w * env_time.y * 0.22;
            w.x += sway; w.z += sway * 0.55;
        }
        gl_Position = shadow_vp * vec4(w, 1.0);
    }
""";

let MESH_SHADOW_VS = """
    layout(location = 0) in vec3 a_pos;
    layout(location = 1) in vec3 a_normal;
    layout(location = 2) in vec4 a_tangent;
    layout(location = 3) in vec2 a_uv;
    layout(location = 4) in vec4 a_vcolor;
    layout(location = 5) in vec3 i_pos;
    layout(location = 6) in vec3 i_scale;
    layout(location = 7) in vec4 i_rot;
    layout(location = 8) in vec4 i_color;
    layout(location = 9) in vec4 i_mat;
    layout(location = 10) in vec3 i_prev_pos;
    layout(location = 11) in vec4 i_prev_rot;
    layout(set = 1, binding = 0) uniform ShadowPass {
        mat4 shadow_vp;
        vec4 env_time;
    };
    vec3 rotate_q(vec4 q, vec3 v) {
        vec3 t = 2.0 * cross(q.xyz, v);
        return v + q.w * t + cross(q.xyz, t);
    }
    void main() {
        vec3 w = i_pos + rotate_q(i_rot, a_pos * i_scale);
        gl_Position = shadow_vp * vec4(w, 1.0);
    }
""";

// Alpha-Cutout Foliage Shadow Shader -> casts REAL dappled pine-needle & oak-leaf shadows in CSM + God-Rays!
let MESH_SHADOW_CUTOUT_VS = """
    layout(location = 0) in vec3 a_pos;
    layout(location = 1) in vec3 a_normal;
    layout(location = 2) in vec4 a_tangent;
    layout(location = 3) in vec2 a_uv;
    layout(location = 4) in vec4 a_vcolor;
    layout(location = 5) in vec3 i_pos;
    layout(location = 6) in vec3 i_scale;
    layout(location = 7) in vec4 i_rot;
    layout(location = 8) in vec4 i_color;
    layout(location = 9) in vec4 i_mat;
    layout(location = 10) in vec3 i_prev_pos;
    layout(location = 11) in vec4 i_prev_rot;
    layout(set = 1, binding = 0) uniform ShadowPass {
        mat4 shadow_vp;
        vec4 env_time;
    };
    layout(location = 0) out vec3 v_uv_mat;
    vec3 rotate_q(vec4 q, vec3 v) {
        vec3 t = 2.0 * cross(q.xyz, v);
        return v + q.w * t + cross(q.xyz, t);
    }
    void main() {
        vec3 w = i_pos + rotate_q(i_rot, a_pos * i_scale);
        if (i_mat.z > 0.5) {
            float h_w = clamp(a_pos.y * 0.22, 0.0, 1.0);
            float ph = env_time.x * (1.5 + env_time.y * 1.2) + w.x * 0.25 + w.z * 0.23;
            float sway = (sin(ph) + 0.35 * sin(ph * 2.1)) * h_w * h_w * env_time.y * 0.14;
            w.x += sway; w.z += sway * 0.6;
        }
        v_uv_mat = vec3(a_uv, i_mat.x);
        gl_Position = shadow_vp * vec4(w, 1.0);
    }
""";

let MESH_SHADOW_CUTOUT_FS = """
    layout(location = 0) in vec3 v_uv_mat;
    layout(set = 2, binding = 0) uniform sampler2DArray tex_array;
    layout(set = 2, binding = 1) readonly buffer MaterialTable {
        vec4 mat_data[];
    };
    void main() {
        int mat_id = clamp(int(v_uv_mat.z + 0.5), 0, 255);
        int proc_id = int(mat_data[mat_id * 6 + 2].w + 0.5);
        float layer = (proc_id == 32) ? 0.0 : ((proc_id == 33) ? 3.0 : 6.0);
        float a = texture(tex_array, vec3(clamp(v_uv_mat.xy, vec2(0.0), vec2(1.0)), layer)).a;
        if (a < 0.36) discard;
    }
""";

let TERRAIN_SHADOW_VS = """
    layout(location = 0) in vec3 a_pos;
    layout(location = 1) in vec3 a_normal;
    layout(location = 2) in vec2 a_scorch;
    layout(set = 1, binding = 0) uniform ShadowPass {
        mat4 shadow_vp;
        vec4 env_time;
    };
    void main() {
        gl_Position = shadow_vp * vec4(a_pos, 1.0);
    }
""";

// Shared Scene UBO for main 4-MRT geometry pass (std140: 2*mat4 + 2*vec4 = 160 bytes)
// Shadows are transformed in PBR_FS using LightUBO matrices so VS outputs stay compact (9 vec4s max)!
let BOX_PBR_VS = """
    layout(location = 0) in vec3 a_pos;
    layout(location = 1) in vec3 a_normal;
    layout(location = 2) in vec3 i_position;
    layout(location = 3) in vec3 i_half;
    layout(location = 4) in vec4 i_rotation;
    layout(location = 5) in vec4 i_color;
    layout(location = 6) in vec4 i_material;
    layout(set = 1, binding = 0) uniform Scene {
        mat4 view_proj;
        mat4 prev_view_proj;
        vec4 env_time;   // x: time_sec, y: wind_str, z: weather, w: unused
        vec4 jitter_cur; // xy: curr jitter, zw: prev jitter
    };
    layout(location = 0) out vec3 v_world;
    layout(location = 1) out vec3 v_normal;
    layout(location = 2) out vec4 v_tangent;
    layout(location = 3) out vec4 v_color;     // rgb: sRGB tint, a: baked AO
    layout(location = 4) out vec4 v_mat;       // x: rough, y: metal, z: damage, w: emissive
    layout(location = 5) out vec4 v_uv_matid;  // xy: uv, z: mat_id (0..255), w: is_custom_mesh (0=box, 1=mesh)
    layout(location = 6) out vec3 v_local;
    layout(location = 7) out vec3 v_obj_pos;
    layout(location = 8) out vec4 v_curr_clip;
    layout(location = 9) out vec4 v_prev_clip;

    vec3 rotate_q(vec4 q, vec3 v) {
        vec3 t = 2.0 * cross(q.xyz, v);
        return v + q.w * t + cross(q.xyz, t);
    }

    void main() {
        vec3 world = i_position + rotate_q(i_rotation, a_pos * i_half);
        int mat_id = int(floor(i_color.a * 255.0 / 16.0 + 0.5));
        if (mat_id > 15) mat_id = 0;
        if (mat_id == 9) {
            float h_w = clamp((a_pos.y + 0.95) * 0.5, 0.0, 1.0);
            float ph = env_time.x * (1.8 + env_time.y * 1.4) + i_position.x * 0.31 + i_position.z * 0.27;
            float sway = (sin(ph) + 0.4 * sin(ph * 2.3)) * h_w * h_w * env_time.y * 0.18;
            world.x += sway; world.z += sway * 0.55;
        }
        vec3 nrm = normalize(rotate_q(i_rotation, a_normal));
        vec3 up_v = (abs(nrm.y) < 0.92) ? vec3(0.0, 1.0, 0.0) : vec3(1.0, 0.0, 0.0);
        vec3 tan_v = normalize(cross(up_v, nrm));
        v_world = world;
        v_normal = nrm;
        v_tangent = vec4(tan_v, 1.0);
        v_color = vec4(i_color.rgb, 1.0);
        v_mat = i_material;
        vec3 obj_p = a_pos * i_half;
        vec2 uv = (abs(nrm.y) > 0.7) ? obj_p.xz : ((abs(nrm.x) > 0.7) ? obj_p.zy : obj_p.xy);
        v_uv_matid = vec4(uv, float(mat_id), 0.0);
        v_local = a_pos;
        v_obj_pos = obj_p;
        vec4 cc = view_proj * vec4(world, 1.0);
        v_curr_clip = cc;
        v_prev_clip = prev_view_proj * vec4(world, 1.0);
        gl_Position = cc;
    }
""";

// Arbitrary glTF / OBJ / Procedural MeshVertex + MeshInstance with exact per-object motion vectors!
let MESH_PBR_VS = """
    layout(location = 0) in vec3 a_pos;
    layout(location = 1) in vec3 a_normal;
    layout(location = 2) in vec4 a_tangent;
    layout(location = 3) in vec2 a_uv;
    layout(location = 4) in vec4 a_vcolor; // rgb: vertex color, a: baked AO
    layout(location = 5) in vec3 i_pos;
    layout(location = 6) in vec3 i_scale;
    layout(location = 7) in vec4 i_rot;
    layout(location = 8) in vec4 i_color;  // rgb: instance tint
    layout(location = 9) in vec4 i_mat;    // x: mat_id (0..255), y: damage, z: wind_flag, w: emissive_boost
    layout(location = 10) in vec3 i_prev_pos;
    layout(location = 11) in vec4 i_prev_rot;
    layout(set = 1, binding = 0) uniform Scene {
        mat4 view_proj;
        mat4 prev_view_proj;
        vec4 env_time;
        vec4 jitter_cur;
    };
    layout(location = 0) out vec3 v_world;
    layout(location = 1) out vec3 v_normal;
    layout(location = 2) out vec4 v_tangent;
    layout(location = 3) out vec4 v_color;
    layout(location = 4) out vec4 v_mat;
    layout(location = 5) out vec4 v_uv_matid;
    layout(location = 6) out vec3 v_local;
    layout(location = 7) out vec3 v_obj_pos;
    layout(location = 8) out vec4 v_curr_clip;
    layout(location = 9) out vec4 v_prev_clip;

    vec3 rotate_q(vec4 q, vec3 v) {
        vec3 t = 2.0 * cross(q.xyz, v);
        return v + q.w * t + cross(q.xyz, t);
    }

    void main() {
        vec3 scaled = a_pos * i_scale;
        vec3 world = i_pos + rotate_q(i_rot, scaled);
        vec3 prev_world = i_prev_pos + rotate_q(i_prev_rot, scaled);
        if (i_mat.z > 0.5) {
            // Subtle wind flutter for organic foliage canopies
            float h_w = clamp(a_pos.y * 0.22, 0.0, 1.0);
            float ph = env_time.x * (1.5 + env_time.y * 1.2) + world.x * 0.25 + world.z * 0.23;
            float sway = (sin(ph) + 0.35 * sin(ph * 2.1)) * h_w * h_w * env_time.y * 0.14;
            world.x += sway; world.z += sway * 0.6;
        }
        vec3 inv_s = 1.0 / max(abs(i_scale), vec3(0.001));
        vec3 nrm = normalize(rotate_q(i_rot, a_normal * inv_s));
        vec3 tan_w = normalize(rotate_q(i_rot, a_tangent.xyz * i_scale));
        v_world = world;
        v_normal = nrm;
        v_tangent = vec4(tan_w, a_tangent.w);
        v_color = vec4(i_color.rgb * a_vcolor.rgb, a_vcolor.a);
        v_mat = vec4(-1.0, -1.0, i_mat.y, i_mat.w); // negative rough/metal tells PBR_FS to read directly from MaterialTable!
        v_uv_matid = vec4(a_uv, i_mat.x, 1.0);
        v_local = clamp(a_pos, vec3(-1.0), vec3(1.0));
        v_obj_pos = scaled;
        vec4 cc = view_proj * vec4(world, 1.0);
        v_curr_clip = cc;
        v_prev_clip = prev_view_proj * vec4(prev_world, 1.0);
        gl_Position = cc;
    }
""";

let SKIN_PBR_VS = """
    layout(location = 0) in vec3 a_pos;
    layout(location = 1) in vec3 a_normal;
    layout(location = 2) in vec4 a_color;
    layout(location = 3) in uvec4 a_joints;
    layout(location = 4) in vec4 a_weights;
    layout(set = 0, binding = 0) readonly buffer Bones {
        vec4 bone_cols[];
    };
    mat4 load_bone(uint idx) {
        uint base = uint(gl_InstanceIndex) * 32u;
        uint b = min(base + min(idx, 31u), 4095u) * 4u;
        return mat4(bone_cols[b], bone_cols[b + 1u], bone_cols[b + 2u], bone_cols[b + 3u]);
    }
    layout(set = 1, binding = 0) uniform Scene {
        mat4 view_proj;
        mat4 prev_view_proj;
        vec4 env_time;
        vec4 jitter_cur;
    };
    layout(location = 0) out vec3 v_world;
    layout(location = 1) out vec3 v_normal;
    layout(location = 2) out vec4 v_tangent;
    layout(location = 3) out vec4 v_color;
    layout(location = 4) out vec4 v_mat;
    layout(location = 5) out vec4 v_uv_matid;
    layout(location = 6) out vec3 v_local;
    layout(location = 7) out vec3 v_obj_pos;
    layout(location = 8) out vec4 v_curr_clip;
    layout(location = 9) out vec4 v_prev_clip;

    void main() {
        mat4 skin = load_bone(a_joints.x) * a_weights.x
                  + load_bone(a_joints.y) * a_weights.y
                  + load_bone(a_joints.z) * a_weights.z
                  + load_bone(a_joints.w) * a_weights.w;
        vec3 world = (skin * vec4(a_pos, 1.0)).xyz;
        vec3 nrm = normalize((skin * vec4(a_normal, 0.0)).xyz);
        vec3 up_v = (abs(nrm.y) < 0.92) ? vec3(0.0, 1.0, 0.0) : vec3(1.0, 0.0, 0.0);
        int mat_id = int(floor(a_color.a * 255.0 / 16.0 + 0.5));
        if (mat_id >= 15) mat_id = 8;
        v_world = world;
        v_normal = nrm;
        v_tangent = vec4(normalize(cross(up_v, nrm)), 1.0);
        v_color = vec4(a_color.rgb, 1.0);
        v_mat = vec4(0.86, 0.04, 0.0, 0.0);
        v_uv_matid = vec4(a_pos.xy, float(mat_id), 0.0);
        v_local = a_pos;
        v_obj_pos = a_pos;
        vec4 cc = view_proj * vec4(world, 1.0);
        v_curr_clip = cc;
        v_prev_clip = prev_view_proj * vec4(world, 1.0);
        gl_Position = cc;
    }
""";

let TERRAIN_PBR_VS = """
    layout(location = 0) in vec3 a_pos;
    layout(location = 1) in vec3 a_normal;
    layout(location = 2) in vec2 a_scorch;
    layout(set = 1, binding = 0) uniform Scene {
        mat4 view_proj;
        mat4 prev_view_proj;
        vec4 env_time;
        vec4 jitter_cur;
    };
    layout(location = 0) out vec3 v_world;
    layout(location = 1) out vec3 v_normal;
    layout(location = 2) out vec4 v_tangent;
    layout(location = 3) out vec4 v_color;
    layout(location = 4) out vec4 v_mat;
    layout(location = 5) out vec4 v_uv_matid;
    layout(location = 6) out vec3 v_local;
    layout(location = 7) out vec3 v_obj_pos;
    layout(location = 8) out vec4 v_curr_clip;
    layout(location = 9) out vec4 v_prev_clip;

    void main() {
        vec3 nrm = normalize(a_normal);
        v_world = a_pos;
        v_normal = nrm;
        v_tangent = vec4(normalize(cross(vec3(0.0, 0.0, 1.0), nrm)), 1.0);
        v_color = vec4(0.45, 0.45, 0.42, 1.0);
        v_mat = vec4(0.88, 0.02, clamp(a_scorch.x, 0.0, 1.0), 0.0);
        v_uv_matid = vec4(a_pos.xz * 0.25, 14.0, 0.0);
        v_local = vec3(0.0);
        v_obj_pos = a_pos;
        vec4 cc = view_proj * vec4(a_pos, 1.0);
        v_curr_clip = cc;
        v_prev_clip = prev_view_proj * vec4(a_pos, 1.0);
        gl_Position = cc;
    }
""";

// --- 3. Unified 4-MRT Principled BSDF Fragment Shader (3-CSM PCSS + Spot Shadow + POM + Clearcoat + SSS + Sheen) ---
// Bias a signed slice into [0, 2^32) without losing any coordinate bits.
fn material_slice(z: i64) -> i64
    requires z >= -2147483648 && z <= 2147483647
    ensures result >= 0 && result < 4294967296
    ensures result - 2147483648 == z
{
    return z + 2147483648;
}

let MATERIAL_CELLS = """
    float material_cell2(vec2 xy) {
        return lattice_value(ivec2(xy), 3266489917u);
    }

    float hash31(vec3 p) {
        ivec3 cell = ivec3(p);
        uint slice = uint(cell.z) ^ 0x80000000u;
        return lattice_value(cell.xy, slice * 277803737u);
    }
""";

// Squared screen-space gradients for specular AA. Both geometry and
// procedural relief use the affine numerator of the perspective interpolant.
let SURFACE_GRADIENTS = """
    vec4 surface_gradients(vec3 vertex_normal, vec3 p, float clip_w) {
        // All four PBR vertex shaders pass through gl_Position as v_curr_clip.
        // Its perspective-interpolated w is 1 / sum(barycentric_i / w_i).
        // Use this explicit varying because translated fragment-position w
        // has opposite reciprocal conventions on the two hardware paths.
        // Preserve the sign of extrapolated w in uncovered helper lanes.
        float inv_w = 1.0 / (abs(clip_w) > 1e-10 ? clip_w : 1e-10);
        vec3 numerator = vertex_normal * inv_w;
        float inv_len = inversesqrt(max(dot(numerator, numerator), 1e-20));
        vec3 geo_n = numerator * inv_len;
        vec3 dx = dFdx(numerator);
        vec3 dy = dFdy(numerator);
        vec3 dndu = (dx - geo_n * dot(geo_n, dx)) * inv_len;
        vec3 dndv = (dy - geo_n * dot(geo_n, dy)) * inv_len;
        vec3 dpdx = (dFdx(p * inv_w) - p * dFdx(inv_w)) * clip_w;
        vec3 dpdy = (dFdy(p * inv_w) - p * dFdy(inv_w)) * clip_w;
        return vec4(dot(dndu, dndu), dot(dndv, dndv), dot(dpdx, dpdx), dot(dpdy, dpdy));
    }
""";

let PBR_FS = """
    layout(location = 0) in vec3 v_world;
    layout(location = 1) in vec3 v_normal;
    layout(location = 2) in vec4 v_tangent;
    layout(location = 3) in vec4 v_color;     // rgb: sRGB tint, a: baked AO
    layout(location = 4) in vec4 v_mat;       // x: rough (<0 -> read MaterialTable), y: metal, z: damage, w: emissive
    layout(location = 5) in vec4 v_uv_matid;  // xy: uv, z: mat_id (0..255), w: is_custom_mesh
    layout(location = 6) in vec3 v_local;
    layout(location = 7) in vec3 v_obj_pos;
    layout(location = 8) in vec4 v_curr_clip;
    layout(location = 9) in vec4 v_prev_clip;

    layout(location = 0) out vec4 out_hdr;          // Direct + Emissive HDR radiance (fog-free for crisp SSR/SSGI!)
    layout(location = 1) out vec4 out_norm_rough;   // xyz: perturbed world shading normal, w: effective roughness
    layout(location = 2) out vec4 out_albedo_metal; // rgb: linear albedo, w: metallic
    layout(location = 3) out vec4 out_vel_extra;    // xy: motion vector, z: clearcoat, w: baked/cavity AO

    layout(set = 2, binding = 0) uniform sampler2D csm_c0;
    layout(set = 2, binding = 1) uniform sampler2D csm_c1;
    layout(set = 2, binding = 2) uniform sampler2D csm_c2;
    layout(set = 2, binding = 3) uniform sampler2D spot_shadow;
    layout(set = 2, binding = 4) uniform sampler2DArray tex_array;
    layout(set = 2, binding = 5) uniform sampler2DArray decal_array;
    layout(set = 2, binding = 6) uniform sampler2D svt_indirection;
    layout(set = 2, binding = 7) uniform sampler2D svt_atlas;
    layout(set = 2, binding = 8) readonly buffer MaterialTable {
        vec4 mat_data[]; // 6 vec4s per material (256 materials max)
    };
    layout(set = 2, binding = 9) readonly buffer LightList {
        vec4 light_data[]; // 3 vec4s per light (1024 lights max)
    };
    layout(set = 2, binding = 10) readonly buffer DecalList {
        vec4 decal_data[]; // 2 vec4s per decal (512 decals max)
    };
    layout(set = 2, binding = 11) readonly buffer ClusterGrid {
        uint cluster_data[]; // 16x9x24x32 clustered Forward+ light grid
    };

    layout(set = 3, binding = 0) uniform Light {
        mat4 light_vp0;
        mat4 light_vp1;
        mat4 light_vp2;
        mat4 spot_vp;
        vec4 sun_dir;      // xyz: sun, w: debug_mode
        vec4 eye_pos;      // xyz: eye, w: time_sec
        vec4 weather_info; // x: weather, y: wetness, z: lightning, w: light_count
        vec4 decal_info;   // x: decal_count, y: sun_intensity, z: quality_tier, w: spot_shadow_idx
        vec4 jitter_info;  // xy: curr jitter ndc, zw: prev jitter ndc
        vec4 cam_fwd_z;    // xyz: cam_fwd, w: near_z
        vec4 cluster_cfg;  // x: far_z, y: cluster_enabled (1=clustered), z: unused, w: unused
    };

    const float PI = 3.14159265;

    float hash21(vec2 p) {
        p = fract(p * vec2(123.34, 456.21));
        p += dot(p, p + 45.32);
        return fract(p.x * p.y);
    }

    float noise2(vec2 p) {
        vec2 i = floor(p);
        vec2 f = fract(p);
        f = f * f * (3.0 - 2.0 * f);
        return mix(mix(material_cell2(i), material_cell2(i + vec2(1, 0)), f.x),
                   mix(material_cell2(i + vec2(0, 1)), material_cell2(i + vec2(1, 1)), f.x), f.y);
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

    float ign(vec2 p) {
        return fract(52.9829189 * fract(dot(p, vec2(0.06711056, 0.00583715))));
    }

    // Running-bond brick pattern with analytical anti-aliasing (gradient-free variant for FXC loop-safe normal taps)
    vec2 brick_pattern_fw(vec2 uv, vec2 fw) {
        vec2 st = uv * vec2(2.3, 5.4);
        float row = floor(st.y);
        st.x += mod(row, 2.0) * 0.5;
        vec2 cell = floor(st);
        vec2 f = fract(st);
        float mx = smoothstep(0.04, 0.04 + fw.x, f.x) * (1.0 - smoothstep(0.96 - fw.x, 0.96, f.x));
        float my = smoothstep(0.07, 0.07 + fw.y, f.y) * (1.0 - smoothstep(0.93 - fw.y, 0.93, f.y));
        return vec2(mx * my, hash21(cell));
    }

    vec2 brick_pattern(vec2 uv) {
        vec2 st = uv * vec2(2.3, 5.4);
        vec2 fw = clamp(fwidth(st) * 0.85, vec2(0.012), vec2(0.20));
        return brick_pattern_fw(uv, fw);
    }

    // Cobblestone Voronoi/staggered rounded stone pavers
    vec2 cobble_pattern(vec2 uv) {
        vec2 st = uv * 2.8;
        float row = floor(st.y);
        st.x += mod(row, 2.0) * 0.48 + sin(row * 1.7) * 0.15;
        vec2 cell = floor(st);
        vec2 f = fract(st) - 0.5;
        float r = max(abs(f.x) * 1.05, abs(f.y) * 1.15);
        float dome = 1.0 - smoothstep(0.34, 0.49, length(f * vec2(1.0, 1.08)) * 0.55 + r * 0.55);
        return vec2(dome, hash21(cell));
    }

    // Terracotta barrel roof tiles
    vec2 rooftile_pattern(vec2 uv) {
        vec2 st = uv * vec2(3.4, 2.2);
        vec2 cell = floor(st);
        vec2 f = fract(st);
        float barrel = sin(f.x * PI);
        float overlap = smoothstep(0.0, 0.12, f.y);
        return vec2(barrel * overlap, hash21(cell));
    }

    // Procedural surface heightfield for analytical micro-bump & POM relief
    float surface_height(vec3 p, vec3 loc, vec2 uv_in, int proc_id, float damage, vec2 brick_fw) {
        if (proc_id == 1) {
            vec2 uv = (abs(v_normal.x) > 0.65) ? p.zy : (abs(v_normal.y) > 0.65 ? p.xz : p.xy);
            vec2 br = brick_pattern_fw(uv, brick_fw);
            return br.x * 0.78 + noise3(p * 14.0) * 0.20 - damage * noise3(p * 7.0) * 0.35;
        }
        if (proc_id == 2 || proc_id == 5) {
            vec2 uv = (abs(v_normal.y) > 0.7) ? p.xz : ((abs(v_normal.x) > 0.7) ? p.zy : p.xy);
            vec2 panel = abs(fract(uv * 1.15) - 0.5);
            float seam = smoothstep(0.46, 0.495, max(panel.x, panel.y));
            float grain = noise2(vec2(uv.x * 38.0, uv.y * 7.0)) * 0.08;
            return grain - seam * 0.45;
        }
        if (proc_id == 3 || proc_id == 24) {
            vec2 uv = (abs(v_normal.y) > 0.7) ? p.xz : ((abs(v_normal.x) > 0.7) ? p.zy : p.xy);
            float fy = fract(uv.y * 5.2);
            float plank = smoothstep(0.0, 0.07, fy) * (1.0 - smoothstep(0.93, 1.0, fy));
            float grain = noise2(vec2(uv.x * 4.0, uv.y * 36.0)) * 0.25;
            return plank * 0.55 + grain;
        }
        if (proc_id == 4) {
            float rib1 = exp(-pow((abs(loc.y) - 0.34) * 18.0, 2.0));
            float rib2 = exp(-pow((abs(loc.y) - 0.92) * 20.0, 2.0));
            return (rib1 + rib2) * 0.85 + noise3(p * 16.0) * 0.08;
        }
        if (proc_id == 6) {
            // Subtle high-frequency tarmac racing tire sipes strictly on the tread face (zero chunky diagonal off-road blocks!)
            float ang = atan(loc.z, loc.x);
            float on_tread = 1.0 - smoothstep(0.10, 0.13, abs(loc.y));
            float sipe = (sin(ang * 56.0 + abs(loc.y) * 18.0) * 0.5 + 0.5) * on_tread;
            return sipe * 0.14;
        }
        if (proc_id == 8) {
            float weave = sin(p.x * 46.0) * sin(p.z * 46.0) * 0.08;
            return weave + noise3(p * 12.0) * 0.22;
        }
        if (proc_id == 9) {
            return noise3(p * 12.0) * 0.45 + noise3(p * 30.0) * 0.32;
        }
        if (proc_id == 10) {
            float ang = atan(loc.z, loc.x);
            float streak = sin(ang * 14.0 + fbm2(vec2(loc.y * 2.4, ang * 1.8)) * 2.1) * 0.5 + 0.5;
            return streak * 0.18 + noise2(vec2(loc.y * 18.0, ang * 6.0)) * 0.06;
        }
        if (proc_id == 11) {
            // Object-local vertical corrugated ISO steel ribs (works identically at ANY container yaw rotation!)
            float on_top = step(0.86, abs(loc.y));
            float rib_u = (on_top > 0.5) ? (loc.z * 3.05) : ((abs(loc.x) > abs(loc.z)) ? (loc.z * 3.05) : (loc.x * 1.24));
            float rib = smoothstep(-0.35, 0.35, sin(rib_u * 24.0));
            return rib * 1.65 + noise3(p * 18.0) * 0.08;
        }
        if (proc_id == 12) {
            float strata = sin(p.y * 5.2 + fbm2(p.xz * 0.9) * 2.8) * 0.20;
            return strata + fbm2(p.xz * 2.4 + p.y * 1.4) * 0.36 + noise3(p * 6.0) * 0.12;
        }
        if (proc_id == 14) {
            float d_pad = max(abs(p.x), abs(p.z));
            float h = fbm2(p.xz * 1.8) * 0.48 + noise2(p.xz * 11.0) * 0.24;
            if (d_pad < 11.5) {
                vec2 j = abs(fract(p.xz * 0.38) - 0.5);
                float joint = smoothstep(0.475, 0.498, max(j.x, j.y));
                h = mix(h * 0.32 - joint * 0.60, h, smoothstep(9.0, 11.5, d_pad));
            }
            return h;
        }
        if (proc_id == 16) {
            // Coarse wet asphalt mineral aggregate + fine cracks
            return noise2(p.xz * 26.0) * 0.35 + fbm2(p.xz * 6.5) * 0.42;
        }
        if (proc_id == 18) {
            // Hand-troweled Mediterranean/alpine stucco plaster
            return fbm2(p.xy * 3.5 + p.zy * 2.5) * 0.42 + noise3(p * 18.0) * 0.16;
        }
        if (proc_id == 19) {
            vec2 rt = rooftile_pattern(uv_in);
            return rt.x * 0.85 + noise3(p * 14.0) * 0.12;
        }
        if (proc_id == 20) {
            vec2 cb = cobble_pattern(p.xz * 1.15);
            return cb.x * 0.88 + noise2(p.xz * 22.0) * 0.14;
        }
        if (proc_id == 21) {
            // Deep vertical conifer/oak bark furrows
            float ang = atan(loc.z, loc.x);
            float furrow = sin(ang * 14.0 + fbm2(vec2(ang * 2.5, p.y * 1.6)) * 4.5);
            return furrow * 0.45 + fbm2(vec2(ang * 6.0, p.y * 4.2)) * 0.45;
        }
        if (proc_id == 22) {
            // High-frequency multi-scale pine needle litter, moss cushions, pebbles & humus relief (kills PS2 smooth slope!)
            return fbm2(p.xz * 2.8) * 0.38 + fbm2(p.xz * 12.0) * 0.28 + noise2(p.xz * 34.0) * 0.16;
        }
        if (proc_id == 25) {
            // Cut limestone ashlar blocks with subtle recessed joints
            vec2 uv = (abs(v_normal.x) > 0.65) ? p.zy : (abs(v_normal.y) > 0.65 ? p.xz : p.xy);
            vec2 st = uv * vec2(1.15, 2.2);
            st.x += mod(floor(st.y), 2.0) * 0.5;
            vec2 f = fract(st);
            float joint = smoothstep(0.025, 0.06, f.x) * (1.0 - smoothstep(0.94, 0.975, f.x))
                        * smoothstep(0.04, 0.09, f.y) * (1.0 - smoothstep(0.91, 0.96, f.y));
            return joint * 0.55 + noise3(p * 9.0) * 0.22;
        }
        if (proc_id == 27) {
            return noise3(p * 12.0) * 0.16;
        }
        if (proc_id == 0) {
            vec2 uv = (abs(v_normal.y) > 0.7) ? p.xz : ((abs(v_normal.x) > 0.7) ? p.zy : p.xy);
            vec2 form = abs(fract(uv * 0.65) - 0.5);
            float seam = smoothstep(0.47, 0.498, max(form.x, form.y));
            float agg = noise3(p * 9.5) * 0.24 + noise3(p * 24.0) * 0.12;
            return agg - seam * 0.42 - damage * noise3(p * 5.8) * 0.55;
        }
        return 0.0;
    }

    vec3 perturb_normal(vec3 N, vec3 p, vec3 loc, vec2 uv_in, int proc_id, float damage, float strength) {
        vec2 buv = (abs(v_normal.x) > 0.65) ? p.zy : (abs(v_normal.y) > 0.65 ? p.xz : p.xy);
        vec2 brick_fw = clamp(fwidth(buv * vec2(2.3, 5.4)) * 0.85, vec2(0.012), vec2(0.20));
        if (strength <= 0.001 || proc_id == 7 || proc_id == 17 || proc_id == 23 || proc_id >= 28) return N;
        float eps = (proc_id == 14) ? 0.042 : 0.014;
        // Dynamic loop bound prevents FXC from inlining 4 copies of the 20-branch heightfield (cuts cold D3D12 compile time by >5x).
        int taps = 4 + int(min(0.0, eye_pos.w));
        float h0 = 0.0;
        float hx = 0.0;
        float hy = 0.0;
        float hz = 0.0;
        for (int k = 0; k < taps; k++) {
            vec3 dp = (k == 1) ? vec3(eps, 0.0, 0.0) : ((k == 2) ? vec3(0.0, eps, 0.0) : ((k == 3) ? vec3(0.0, 0.0, eps) : vec3(0.0)));
            vec2 duv = (k == 1) ? vec2(eps, 0.0) : ((k == 2) ? vec2(0.0, eps) : ((k == 3) ? vec2(eps, eps) : vec2(0.0)));
            float hk = surface_height(p + dp, loc + dp, uv_in + duv, proc_id, damage, brick_fw);
            if (k == 0) h0 = hk;
            else if (k == 1) hx = hk;
            else if (k == 2) hy = hk;
            else hz = hk;
        }
        vec3 grad = vec3(hx - h0, hy - h0, hz - h0) / eps;
        grad -= N * dot(grad, N);
        vec3 dn = grad * strength;
        // Clamp bump tilt to <= ~26 deg so curved meshes NEVER self-flip normals or spawn terminator acne!
        float dl = length(dn);
        if (dl > 0.38) dn *= (0.38 / dl);
        return normalize(N - dn);
    }

    // --- Bilinear-Interpolated Contact-Hardening PCSS Soft Shadow Filter (Zero Binary Stairsteps!) ---
    float sample_shadow_bilinear(sampler2D smap, vec2 uv, float z_cmp, float map_res) {
        vec2 tc = uv * map_res - 0.5;
        vec2 f = fract(tc);
        vec2 base = (floor(tc) + 0.5) / map_res;
        float tx = 1.0 / map_res;
        float s00 = (z_cmp <= textureLod(smap, clamp(base,                     vec2(0.001), vec2(0.999)), 0.0).r) ? 1.0 : 0.0;
        float s10 = (z_cmp <= textureLod(smap, clamp(base + vec2(tx, 0.0),     vec2(0.001), vec2(0.999)), 0.0).r) ? 1.0 : 0.0;
        float s01 = (z_cmp <= textureLod(smap, clamp(base + vec2(0.0, tx),     vec2(0.001), vec2(0.999)), 0.0).r) ? 1.0 : 0.0;
        float s11 = (z_cmp <= textureLod(smap, clamp(base + vec2(tx, tx),      vec2(0.001), vec2(0.999)), 0.0).r) ? 1.0 : 0.0;
        return mix(mix(s00, s10, f.x), mix(s01, s11, f.x), f.y);
    }

    float pcss_filter(sampler2D smap, vec2 uv, float z, float light_size, float bias, float map_res, float slope_dz) {
        const vec2 taps[16] = vec2[16](
            vec2( 0.000,  0.000), vec2( 0.250,  0.000), vec2(-0.180,  0.240), vec2(-0.180, -0.240),
            vec2( 0.440,  0.280), vec2(-0.160,  0.500), vec2(-0.520,  0.020), vec2(-0.140, -0.500),
            vec2( 0.460, -0.320), vec2( 0.780,  0.060), vec2( 0.560,  0.640), vec2(-0.040,  0.840),
            vec2(-0.640,  0.560), vec2(-0.860, -0.140), vec2(-0.480, -0.720), vec2( 0.340, -0.780)
        );
        float ang = ign(gl_FragCoord.xy) * 6.283185;
        float ca = cos(ang), sa = sin(ang);
        mat2 rot = mat2(ca, -sa, sa, ca);

        // Step 1: 8-tap blocker search with analytical receiver-plane slope margin (zero curved-surface self-acne!)
        float search_r = (light_size * 4.0) / map_res;
        float blocker_sum = 0.0;
        float blockers = 0.0;
        for (int i = 0; i < 8; i++) {
            vec2 off = rot * taps[i * 2] * search_r;
            float tap_bias = bias + length(off) * slope_dz;
            float d = textureLod(smap, clamp(uv + off, vec2(0.001), vec2(0.999)), 0.0).r;
            if (d < z - tap_bias) {
                blocker_sum += d;
                blockers += 1.0;
            }
        }
        if (blockers < 0.5) return 1.0;

        float avg_blocker = blocker_sum / blockers;
        // Silky contact-hardening penumbra (1.5 texels near contact -> 7.0 texels for tall/far casters!)
        float penumbra = clamp((z - avg_blocker) * 120.0 * light_size, 1.5, 7.0) / map_res;

        // Step 2: 8-tap IGN-rotated bilinear Vogel disk PCF with per-tap receiver-plane depth bias!
        float lit = 0.0;
        for (int j = 0; j < 8; j++) {
            vec2 off = rot * taps[j * 2] * penumbra;
            float tap_cmp = z - bias - length(off) * slope_dz;
            lit += sample_shadow_bilinear(smap, clamp(uv + off, vec2(0.002), vec2(0.998)), tap_cmp, map_res);
        }
        return lit / 8.0;
    }

    float pcf8_filter(sampler2D smap, vec2 uv, float z, float radius_px, float bias, float map_res, float slope_dz) {
        const vec2 taps[8] = vec2[8](
            vec2( 0.000,  0.000), vec2(-0.180,  0.240), vec2( 0.440,  0.280), vec2(-0.520,  0.020),
            vec2( 0.460, -0.320), vec2( 0.560,  0.640), vec2(-0.640,  0.560), vec2(-0.480, -0.720)
        );
        float ang = ign(gl_FragCoord.xy) * 6.283185;
        float ca = cos(ang), sa = sin(ang);
        mat2 rot = mat2(ca, -sa, sa, ca);
        float rad = radius_px / map_res;
        float lit = 0.0;
        for (int j = 0; j < 8; j++) {
            vec2 off = rot * taps[j] * rad;
            float tap_cmp = z - bias - length(off) * slope_dz;
            float d = textureLod(smap, clamp(uv + off, vec2(0.002), vec2(0.998)), 0.0).r;
            lit += (tap_cmp <= d) ? 1.0 : 0.0;
        }
        return lit / 8.0;
    }

    float sample_csm3(vec3 wpos, vec3 N_geom, vec3 L, float nrm_scale) {
        float ndotl = max(dot(N_geom, L), 0.0);
        if (ndotl < 0.015) return 0.0;
        float slope_b = max(0.00070, 0.0030 * (1.0 - ndotl));
        // Analytical tangent slope tan(theta) for exact receiver-plane PCF bias on spheres, capsules & rocks!
        float tan_th = clamp(sqrt(max(0.0, 1.0 - ndotl * ndotl)) / max(ndotl, 0.14), 0.0, 5.5);

        // Cascade 0: Ultra-crisp +-10.5m hero zone (single pcss_filter site avoids 2x FXC inlining!)
        vec3 wp0 = wpos + N_geom * ((0.018 + 0.028 * (1.0 - ndotl)) * nrm_scale);
        vec4 p0 = light_vp0 * vec4(wp0, 1.0);
        vec2 uv0 = vec2(p0.x * 0.5 + 0.5, 0.5 - p0.y * 0.5);
        float e0 = max(abs(uv0.x - 0.5), abs(uv0.y - 0.5));
        bool in0 = (e0 < 0.48 && p0.z >= 0.0 && p0.z <= 1.0);
        float sh0 = 1.0;
        if (in0) {
            sh0 = pcss_filter(csm_c0, uv0, p0.z, 2.5, slope_b * 0.70, 2048.0, 0.138 * tan_th);
            if (e0 < 0.44) return sh0;
        }

        // Cascade 1: Mid-ground +-34m (8-tap IGN-rotated Vogel PCF)
        vec3 wp1 = wpos + N_geom * ((0.048 + 0.068 * (1.0 - ndotl)) * nrm_scale);
        vec4 p1 = light_vp1 * vec4(wp1, 1.0);
        vec2 uv1 = vec2(p1.x * 0.5 + 0.5, 0.5 - p1.y * 0.5);
        float e1 = max(abs(uv1.x - 0.5), abs(uv1.y - 0.5));
        float sh1 = 1.0;
        bool has1 = (e1 < 0.48 && p1.z >= 0.0 && p1.z <= 1.0);
        if (has1) sh1 = pcf8_filter(csm_c1, uv1, p1.z, 3.0, slope_b * 1.10, 2048.0, 0.34 * tan_th);
        if (in0) return mix(sh0, sh1, smoothstep(0.44, 0.48, e0));
        if (e1 < 0.43 && has1) return sh1;

        // Cascade 2: Wide valley/town +-110m (8-tap IGN-rotated Vogel PCF)
        vec3 wp2 = wpos + N_geom * ((0.11 + 0.14 * (1.0 - ndotl)) * nrm_scale);
        vec4 p2 = light_vp2 * vec4(wp2, 1.0);
        vec2 uv2 = vec2(p2.x * 0.5 + 0.5, 0.5 - p2.y * 0.5);
        float sh2 = 1.0;
        if (uv2.x > 0.01 && uv2.x < 0.99 && uv2.y > 0.01 && uv2.y < 0.99 && p2.z >= 0.0 && p2.z <= 1.0) {
            sh2 = pcf8_filter(csm_c2, uv2, p2.z, 2.5, slope_b * 1.55, 2048.0, 0.78 * tan_th);
        }
        if (has1) return mix(sh1, sh2, smoothstep(0.43, 0.48, e1));
        return sh2;
    }

    float sample_spot_shadow(vec3 wpos, vec3 N_geom) {
        vec4 sp = spot_vp * vec4(wpos + N_geom * 0.025, 1.0);
        if (sp.w <= 0.05) return 1.0;
        vec3 pn = sp.xyz / sp.w;
        vec2 uv = vec2(pn.x * 0.5 + 0.5, 0.5 - pn.y * 0.5);
        if (uv.x < 0.01 || uv.x > 0.99 || uv.y < 0.01 || uv.y > 0.99 || pn.z <= 0.0 || pn.z >= 1.0) return 1.0;
        return pcf8_filter(spot_shadow, uv, pn.z, 2.5, 0.0018, 1024.0, 0.14);
    }

    // --- OpenPBR / Principled Direct BRDF (GGX + Clearcoat + Charlie Sheen) ---
    float d_ggx(float NdotH, float rough) {
        float a = rough * rough;
        float a2 = a * a;
        float denom = NdotH * NdotH * (a2 - 1.0) + 1.0;
        return a2 / max(PI * denom * denom, 0.0001);
    }

    float g_smith(float NdotV, float NdotL, float rough) {
        float k = (rough + 1.0) * (rough + 1.0) / 8.0;
        return (NdotV / (NdotV * (1.0 - k) + k)) * (NdotL / (NdotL * (1.0 - k) + k));
    }

    // Estevez-Kulla Charlie sheen distribution for velvety/moss/fur/cloth retro-reflection
    float d_charlie(float rough, float NdotH) {
        float inv_r = 1.0 / max(rough * rough, 0.04);
        float cos2h = NdotH * NdotH;
        float sin2h = max(1.0 - cos2h, 0.0078125);
        return (2.0 + inv_r) * pow(sin2h, inv_r * 0.5) / (2.0 * PI);
    }

    vec3 eval_principled_brdf(vec3 N, vec3 V, vec3 L, vec3 albedo, float rough, float metal,
                              float clearcoat, float coat_rough, float sheen, vec3 radiance) {
        float NdotL = max(dot(N, L), 0.0);
        if (NdotL <= 0.0) return vec3(0.0);
        vec3 H = normalize(V + L);
        float NdotV = max(dot(N, V), 0.001);
        float NdotH = max(dot(N, H), 0.0);
        float HdotV = max(dot(H, V), 0.0);

        float D = d_ggx(NdotH, rough);
        float G = g_smith(NdotV, NdotL, rough);
        vec3 F0 = mix(vec3(0.04), albedo, metal);
        vec3 F = F0 + (1.0 - F0) * pow(1.0 - HdotV, 5.0);
        vec3 spec = (D * G * F) / max(4.0 * NdotV * NdotL, 0.001);
        vec3 kD = (1.0 - F) * (1.0 - metal);
        vec3 base_lobe = kD * albedo / PI + spec;

        // Sheen retro-reflective grazing lobe (cloth, foliage, velvet, fur)
        if (sheen > 0.01) {
            float Ds = d_charlie(0.55, NdotH);
            vec3 sheen_col = mix(vec3(1.0), albedo * 1.4, 0.45);
            base_lobe += sheen_col * sheen * Ds * 0.25;
        }

        // Clearcoat dual-lobe lacquer / water film (IOR 1.5 -> F0=0.04) with energy attenuation!
        if (clearcoat > 0.01) {
            float Dc = d_ggx(NdotH, clamp(coat_rough, 0.03, 0.6));
            float Gc = g_smith(NdotV, NdotL, clamp(coat_rough, 0.03, 0.6));
            float Fc = 0.04 + 0.96 * pow(1.0 - HdotV, 5.0);
            float coat_spec = (Dc * Gc * Fc) / max(4.0 * NdotV * NdotL, 0.001);
            base_lobe = base_lobe * (1.0 - clearcoat * Fc) + vec3(coat_spec * clearcoat);
        }

        return base_lobe * radiance * NdotL;
    }

    void main() {
        vec3 N0 = normalize(v_normal);
        int mat_id = clamp(int(v_uv_matid.z + 0.5), 0, 255);
        int m_idx = mat_id * 6;
        vec4 m_ar    = mat_data[m_idx + 0]; // rgb: tint/base, w: roughness
        vec4 m_mb    = mat_data[m_idx + 1]; // x: metal, y: bump_scale, z: uv_scale, w: wear
        vec4 m_sss   = mat_data[m_idx + 2]; // x: sss_strength, y: emissive_scale, z: wet_bias, w: proc_id
        vec4 m_cs    = mat_data[m_idx + 3]; // x: clearcoat, y: coat_rough, z: sheen, w: sheen_rough
        vec4 m_et    = mat_data[m_idx + 4]; // rgb: emissive_hdr, w: transmission
        vec4 m_tex   = mat_data[m_idx + 5]; // x: albedo_layer, y: normal_layer, z: orm_layer, w: ior

        int proc_id = int(m_sss.w + 0.5);
        vec3 V = normalize(eye_pos.xyz - v_world);
        // Ensure double-sided porous foliage cards always shade toward the viewer cleanly!
        if (proc_id >= 32 && proc_id <= 34 && dot(N0, V) < 0.0) {
            N0 = -N0;
        }
        vec3 T0 = normalize(v_tangent.xyz - N0 * dot(v_tangent.xyz, N0));
        vec3 B0 = cross(N0, T0) * v_tangent.w;
        mat3 TBN = mat3(T0, B0, N0);

        vec3 L = normalize(sun_dir.xyz);
        int dbg = int(sun_dir.w + 0.5);
        int weather = int(weather_info.x + 0.5);
        float global_wet = clamp(weather_info.y, 0.0, 1.0);
        float lightning = weather_info.z;
        float time_sec = eye_pos.w;

        bool is_custom = v_uv_matid.w > 0.5;
        float damage = clamp(v_mat.z, 0.0, 1.0);
        vec3 sample_p = (proc_id == 14 || proc_id == 16 || proc_id == 20 || proc_id == 22) ? v_world : v_obj_pos;
        vec2 uv_tex = v_uv_matid.xy * max(m_mb.z, 0.05);

        vec3 base = pow(clamp(v_color.rgb, vec3(0.0), vec3(1.0)), vec3(2.2));
        // Only mesh vertices carry authored AO. Perspective interpolation
        // of a constant one can land below one before the FP16 store.
        float vertex_ao = is_custom ? v_color.a : 1.0;
        float baked_ao = clamp(vertex_ao, 0.22, 1.0);
        float rough = (v_mat.x >= 0.0) ? v_mat.x : m_ar.w;
        float metal = (v_mat.y >= 0.0) ? v_mat.y : m_mb.x;
        float clearcoat = m_cs.x;
        float coat_rough = m_cs.y;
        float sheen = m_cs.z;
        float sss_str = m_sss.x;
        float emissive_scalar = max(v_mat.w, 0.0);
        vec3 emissive_hdr = m_et.rgb * m_sss.y + base * emissive_scalar * 6.0;
        float bump_str = m_mb.y;
        float puddle_mask = 0.0;
        vec3 albedo = base * m_ar.rgb;
        vec3 baked_ts_nrm = vec3(0.0, 0.0, 1.0);
        bool use_baked_nrm = false;

        bool direct_pbr = !is_custom && (mat_id == 13 || mat_id == 15);
        if (direct_pbr) {
            proc_id = -1;
            albedo = base;
            bump_str = clearcoat = sheen = sss_str = 0.0;
            emissive_hdr = base * emissive_scalar * 6.0;
            m_tex.xyz = vec3(-1.0);
            if (mat_id == 15 && v_local.y > 0.999) {
                vec2 uv = v_obj_pos.xz * 2.0;
                vec2 fw = max(fwidth(uv), vec2(0.00001));
                vec2 delta = abs(fract(uv + 0.5) - 0.5);
                vec2 grid_ln = (1.0 - smoothstep(vec2(0.0), fw, delta))
                             * (1.0 - smoothstep(vec2(0.08), vec2(0.32), fw));
                albedo = mix(albedo, vec3(0.48, 0.65, 0.78), 0.37 * max(grid_ln.x, grid_ln.y));
            }
        }

        // Optional Real PBR Texture Array & Custom 512x512 Typography/Decal Canvas Sampling (4x mip-0 supersampled -> print-sharp at any distance!)
        if (m_tex.x >= 100.0) {
            vec2 duv = clamp(v_uv_matid.xy, vec2(0.002), vec2(0.998));
            float dslot = m_tex.x - 100.0;
            vec2 du_dx = clamp(dFdx(duv) * 0.28, vec2(-0.015), vec2(0.015));
            vec2 du_dy = clamp(dFdy(duv) * 0.28, vec2(-0.015), vec2(0.015));
            vec4 dcol = 0.25 * (
                textureLod(decal_array, vec3(clamp(duv + du_dx + du_dy, vec2(0.002), vec2(0.998)), dslot), 0.0) +
                textureLod(decal_array, vec3(clamp(duv - du_dx - du_dy, vec2(0.002), vec2(0.998)), dslot), 0.0) +
                textureLod(decal_array, vec3(clamp(duv + du_dx - du_dy, vec2(0.002), vec2(0.998)), dslot), 0.0) +
                textureLod(decal_array, vec3(clamp(duv - du_dx + du_dy, vec2(0.002), vec2(0.998)), dslot), 0.0)
            );
            vec3 dlin = pow(clamp(dcol.rgb, vec3(0.0), vec3(1.0)), vec3(2.2));
            albedo *= dlin;
            // Subtle crisp embossed micro-relief on painted signage & stamped aluminum plates!
            float lx1 = dot(textureLod(decal_array, vec3(duv + vec2(0.0025, 0.0), dslot), 0.0).rgb, vec3(0.3, 0.6, 0.1));
            float lx0 = dot(textureLod(decal_array, vec3(duv - vec2(0.0025, 0.0), dslot), 0.0).rgb, vec3(0.3, 0.6, 0.1));
            float ly1 = dot(textureLod(decal_array, vec3(duv + vec2(0.0, 0.0025), dslot), 0.0).rgb, vec3(0.3, 0.6, 0.1));
            float ly0 = dot(textureLod(decal_array, vec3(duv - vec2(0.0, 0.0025), dslot), 0.0).rgb, vec3(0.3, 0.6, 0.1));
            baked_ts_nrm = normalize(vec3((lx0 - lx1) * 0.50, (ly0 - ly1) * 0.50, 1.0));
            use_baked_nrm = true;
            // Matte wood/enamel street & cafe signage suppresses harsh grazing GGX sun glare so dark plaques stay deep & legible!
            if (rough > 0.58 && metal < 0.15) {
                rough = max(rough, 0.92);
                clearcoat = 0.0;
            }
        } else if (m_tex.x >= 0.0) {
            vec3 tex_alb = pow(texture(tex_array, vec3(uv_tex, m_tex.x)).rgb, vec3(2.2));
            albedo *= tex_alb;
        }
        if (m_tex.z >= 0.0) {
            vec3 orm = texture(tex_array, vec3(uv_tex, m_tex.z)).rgb;
            baked_ao *= orm.r;
            rough *= orm.g;
            metal *= orm.b;
        }

        // --- Pure-K UE5 Live Material Graph Bytecode VM (proc_id 100..131 -> mat_data[1536 + slot*128]) ---
        if (proc_id >= 100 && proc_id < 132) {
            int vm_slot = proc_id - 100;
            int vm_base = 1536 + vm_slot * 128;
            vec3 vm_r[16];
            for (int ri = 0; ri < 16; ri++) vm_r[ri] = vec3(0.0);
            int vm_max = (time_sec < -1e9) ? 0 : 64;
            for (int ip = 0; ip < vm_max; ip++) {
                vec4 hdr = mat_data[vm_base + ip * 2 + 0];
                int op = int(hdr.x + 0.5);
                if (op <= 0) break;
                vec4 prm = mat_data[vm_base + ip * 2 + 1];
                int dst = clamp(int(hdr.y + 0.5), 0, 15);
                int ra  = clamp(int(hdr.z + 0.5), 0, 15);
                int rb  = clamp(int(hdr.w + 0.5), 0, 15);
                vec3 a = vm_r[ra];
                vec3 b = vm_r[rb];
                vec3 vm_res = vec3(0.0);
                bool vm_wr = false;
                if (op == 1)      { vm_res = prm.xyz; vm_wr = true; }
                else if (op == 2) { vm_res = vec3(uv_tex, 0.0); vm_wr = true; }
                else if (op == 3) { vm_res = v_world; vm_wr = true; }
                else if (op == 4) { vm_res = N0; vm_wr = true; }
                else if (op == 5) { vm_res = vec3(time_sec, sin(time_sec), cos(time_sec)); vm_wr = true; }
                else if (op == 6) {
                    float f = pow(1.0 - clamp(dot(N0, V), 0.0, 1.0), max(0.5, prm.x));
                    vm_res = vec3(f); vm_wr = true;
                }
                else if (op == 7)  { vm_res = a + b; vm_wr = true; }
                else if (op == 8)  { vm_res = a - b; vm_wr = true; }
                else if (op == 9)  { vm_res = a * b; vm_wr = true; }
                else if (op == 10) {
                    int rc = clamp(int(prm.x + 0.5), 0, 15);
                    vm_res = mix(a, b, clamp(vm_r[rc].x, 0.0, 1.0)); vm_wr = true;
                }
                else if (op == 11) {
                    float sc = (abs(prm.x) > 0.0001) ? prm.x : 1.0;
                    vm_res = sin(a * sc + prm.y); vm_wr = true;
                }
                else if (op == 12) { vm_res = clamp(a, vec3(0.0), vec3(1.0)); vm_wr = true; }
                else if (op == 13) {
                    float sc = max(0.01, prm.x);
                    float nv = 0.5 + 0.5 * sin(a.x * sc * 3.1 + cos(a.y * sc * 2.7 + sin(a.z * sc * 2.3)));
                    vm_res = vec3(nv); vm_wr = true;
                }
                else if (op == 14) albedo = clamp(a, vec3(0.0), vec3(1.0));
                else if (op == 15) rough = clamp(a.x, 0.04, 1.0);
                else if (op == 16) metal = clamp(a.x, 0.0, 1.0);
                else if (op == 17) emissive_hdr = max(a, vec3(0.0));
                else if (op == 18) clearcoat = clamp(a.x, 0.0, 1.0);
                else if (op == 19) {
                    float layer = clamp(prm.x, 0.0, 31.0);
                    float sc = (abs(prm.y) > 0.0001) ? prm.y : 1.0;
                    vm_res = pow(textureLod(tex_array, vec3(a.xy * sc, layer), 0.0).rgb, vec3(2.2)); vm_wr = true;
                }
                else if (op == 20) {
                    float layer = clamp(prm.x, 0.0, 31.0);
                    float sc = (abs(prm.y) > 0.0001) ? prm.y : 0.5;
                    vec3 bw = abs(N0);
                    bw /= max(0.0001, bw.x + bw.y + bw.z);
                    vec3 cx = pow(textureLod(tex_array, vec3(a.yz * sc, layer), 0.0).rgb, vec3(2.2));
                    vec3 cy = pow(textureLod(tex_array, vec3(a.xz * sc, layer), 0.0).rgb, vec3(2.2));
                    vec3 cz = pow(textureLod(tex_array, vec3(a.xy * sc, layer), 0.0).rgb, vec3(2.2));
                    vm_res = cx * bw.x + cy * bw.y + cz * bw.z; vm_wr = true;
                }
                else if (op == 21) {
                    float e0 = prm.x;
                    float e1 = (abs(prm.y - e0) > 0.0001) ? prm.y : (e0 + 1.0);
                    vm_res = smoothstep(vec3(e0), vec3(e1), a); vm_wr = true;
                }
                else if (op == 22) bump_str = clamp(a.x, 0.0, 1.0);
                if (vm_wr) vm_r[dst] = vm_res;
            }
        }

        // --- Live 3D Mesh Streaming Virtual Texturing (proc_id == 132 -> Indirection -> 2048^2 Physical Atlas!) ---
        if (proc_id == 132) {
            vec2 vuv = fract(v_world.xz * 0.0625 + 0.5);
            vec4 ind = textureLod(svt_indirection, vuv, 0.0);
            if (ind.a > 0.1) {
                float ptx = floor(ind.r * 255.0 + 0.5);
                float pty = floor(ind.g * 255.0 + 0.5);
                vec2 local_uv = clamp(fract(vuv * 16.0), vec2(0.04), vec2(0.96)); // 2px border-safe bilinear clamp!
                vec2 atlas_uv = (vec2(ptx, pty) + local_uv) / 32.0;
                albedo = pow(textureLod(svt_atlas, atlas_uv, 0.0).rgb, vec3(2.2));
            }
            bump_str = 0.0;
        }

        // --- UE5.5 Substrate Optical BSDFs (proc_id 133=Thin-Film Iridescence, 134=Anisotropic Brushed Metal, 135=Metallic Micro-Flake Glint) ---
        if (proc_id == 133) {
            // Physical Airy Thin-Film Interference (soap-bubble / oil-slick / anodized titanium spectral phase shift)
            float nv_tf = clamp(abs(dot(N0, V)), 0.02, 1.0);
            float opd = 2.0 * 1.48 * (380.0 + 180.0 * sin(v_world.x * 2.4 + v_world.z * 2.1)) * nv_tf;
            vec3 airy = 0.5 + 0.5 * cos(opd * vec3(0.0155, 0.0185, 0.0228) + vec3(0.0, 2.094, 4.188));
            albedo = mix(albedo, albedo * (0.55 + 0.85 * airy), 0.78);
            metal = max(metal, 0.82);
            rough = clamp(rough * 0.45, 0.06, 0.24);
            clearcoat = max(clearcoat, 0.90);
            coat_rough = 0.04;
            bump_str = 0.0;
        } else if (proc_id == 134) {
            // Brushed Anisotropic Metal micro-grooves along tangent axis T0
            float brush = noise2(vec2(dot(v_world, T0) * 6.0, dot(v_world, B0) * 68.0));
            albedo *= (0.86 + 0.28 * brush);
            metal = max(metal, 0.92);
            rough = clamp(rough, 0.16, 0.55);
            bump_str = 0.0;
        } else if (proc_id == 135) {
            // Dual-Layer Substrate Metallic Car Paint + Clearcoat + Stochastic Micro-Flake Glint
            clearcoat = max(clearcoat, 0.95);
            coat_rough = 0.035;
            metal = clamp(max(metal, 0.55), 0.35, 0.85);
            rough = clamp(rough, 0.18, 0.42);
            bump_str = 0.0;
        }

        // --- Procedural Surface Synthesis (32 Materials covering Military, Nature, Automotive, Towns, Stylized) ---
        if (proc_id == 14) {
            // Battlefield multi-layer terrain (concrete pad, helipad H, muddy road, rolling hills, craters, puddles)
            float n_macro = fbm2(v_world.xz * 0.085);
            float n_mid   = fbm2(v_world.xz * 0.45);
            float n_fine  = noise2(v_world.xz * 4.2);
            vec3 dry_grass = mix(vec3(0.12, 0.16, 0.08), vec3(0.20, 0.19, 0.10), n_macro);
            vec3 dirt_soil = mix(vec3(0.18, 0.14, 0.10), vec3(0.26, 0.21, 0.15), n_mid);
            vec3 gravel    = mix(vec3(0.22, 0.22, 0.20), vec3(0.32, 0.31, 0.28), n_fine);
            vec3 ground    = mix(dry_grass, dirt_soil, smoothstep(0.34, 0.68, n_macro * 0.7 + n_mid * 0.45));
            ground         = mix(ground, gravel, smoothstep(0.55, 0.85, n_fine) * 0.36);

            float d_pad = max(abs(v_world.x), abs(v_world.z));
            float pad_edge_n = (n_mid - 0.5) * 1.85 + (n_fine - 0.5) * 0.55;
            float pad_mask = 1.0 - smoothstep(8.9, 11.7, d_pad + pad_edge_n);
            float pad_dirt_bleed = smoothstep(7.4, 10.6, d_pad + pad_edge_n * 0.75) * (0.45 + 0.55 * n_mid);
            vec2 pj = abs(fract(v_world.xz * 0.38) - 0.5);
            float joint = smoothstep(0.476, 0.498, max(pj.x, pj.y));
            float grime = fbm2(v_world.xz * 0.22 + vec2(4.1, -2.9));
            vec3 concrete_pad = mix(vec3(0.24, 0.24, 0.23), vec3(0.34, 0.33, 0.31), n_mid)
                              * (0.86 + 0.24 * grime) * (1.0 - joint * 0.46);
            baked_ao *= (1.0 - joint * pad_mask * 0.28);
            float stripe_band = smoothstep(8.15, 8.22, d_pad) * (1.0 - smoothstep(8.62, 8.70, d_pad));
            float diag = step(0.5, fract((v_world.x + v_world.z) * 0.85));
            vec3 hazard = mix(vec3(0.06, 0.06, 0.06), vec3(0.70, 0.46, 0.04), diag);
            concrete_pad = mix(concrete_pad, hazard, stripe_band * (0.76 - n_fine * 0.34));
            vec2 heli_p = v_world.xz - vec2(0.0, 6.4);
            float heli_r = length(heli_p);
            float target_ring = smoothstep(2.75, 2.83, heli_r) * (1.0 - smoothstep(3.02, 3.10, heli_r));
            // Strictly ascending Metal-safe smoothstep for Helipad H markings!
            float h_left  = (1.0 - smoothstep(0.17, 0.24, abs(heli_p.x + 0.95))) * (1.0 - smoothstep(1.36, 1.45, abs(heli_p.y)));
            float h_right = (1.0 - smoothstep(0.17, 0.24, abs(heli_p.x - 0.95))) * (1.0 - smoothstep(1.36, 1.45, abs(heli_p.y)));
            float h_bar   = (1.0 - smoothstep(0.17, 0.24, abs(heli_p.y))) * (1.0 - smoothstep(0.94, 1.02, abs(heli_p.x)));
            float h_mark  = max(target_ring, max(h_left, max(h_right, h_bar)));
            concrete_pad = mix(concrete_pad, vec3(0.72, 0.64, 0.40), h_mark * 0.60 * (1.0 - n_fine * 0.34));
            // Natural wind-blown gravel/dust bleed softening the concrete pad perimeter
            concrete_pad = mix(concrete_pad, mix(dirt_soil, gravel, 0.45), pad_dirt_bleed * 0.58);
            albedo = mix(ground, concrete_pad, pad_mask);

            float road_dist = abs(v_world.x + 11.5 + sin(v_world.z * 0.08) * 1.1);
            float road_mask = (1.0 - smoothstep(2.0, 3.6, road_dist)) * (1.0 - pad_mask);
            float rut_l = exp(-pow((road_dist - 1.05) * 3.8, 2.0));
            albedo = mix(albedo, mix(dirt_soil * 0.70, vec3(0.10, 0.08, 0.06), rut_l * 0.62), road_mask * 0.82);

            float slope = clamp(1.0 - N0.y, 0.0, 1.0);
            float rock_strata = sin(v_world.y * 1.45 + fbm2(v_world.xz * 0.14) * 3.2) * 0.5 + 0.5;
            float hill_detail = fbm2(v_world.xz * 0.35) * 0.6 + n_fine * 0.4;
            vec3 cliff_rock  = mix(vec3(0.11, 0.11, 0.12), vec3(0.24, 0.22, 0.19), rock_strata * 0.65 + n_mid * 0.35) * (0.76 + 0.42 * hill_detail);
            vec3 pine_floor  = mix(vec3(0.045, 0.078, 0.038), vec3(0.095, 0.135, 0.058), hill_detail);
            vec3 ochre_grass = mix(vec3(0.11, 0.145, 0.068), vec3(0.20, 0.175, 0.085), hill_detail);
            float outer_m = smoothstep(31.0, 42.0, d_pad);
            vec3 hill_col = mix(ochre_grass, pine_floor, smoothstep(0.38, 0.68, fbm2(v_world.xz * 0.055)));
            hill_col = mix(hill_col, cliff_rock, smoothstep(0.05, 0.20, slope) * 0.92);
            albedo = mix(albedo, hill_col, outer_m);

            float crater_d = clamp(-v_world.y * 1.1, 0.0, 1.0);
            vec3 subsoil = mix(vec3(0.20, 0.13, 0.07), vec3(0.11, 0.08, 0.05), n_fine);
            albedo = mix(albedo, subsoil, clamp(crater_d * 1.2 + damage * 0.5, 0.0, 1.0));
            float char_mask = smoothstep(0.22, 0.88, damage * (0.82 + 0.35 * n_mid));
            albedo = mix(albedo, vec3(0.02, 0.018, 0.016), char_mask * 0.94);

            // Rain puddles ONLY when weather wetness is active -> dry golden-hour concrete stays crisp & matte!
            float wet_gate = smoothstep(0.22, 0.52, global_wet);
            float pn = fbm2(v_world.xz * 0.24 + vec2(2.3, -1.7));
            float p_lo = mix(0.62, 0.30, global_wet);
            float p_hi = mix(0.74, 0.44, global_wet);
            float area_m = clamp(pad_mask + road_mask * 0.6 + global_wet * (1.0 - outer_m) * 0.75, 0.0, 1.0) * wet_gate;
            puddle_mask = clamp(smoothstep(p_lo, p_hi, pn) * area_m * (1.0 - damage * 0.7) * (1.0 - crater_d), 0.0, 1.0);
            float damp_ring = smoothstep(p_lo - 0.09, p_lo, pn) * area_m * (1.0 - damage * 0.6);
            albedo *= (1.0 - damp_ring * 0.28 - puddle_mask * 0.26);
            rough = mix(mix(0.88, 0.96, char_mask) - pad_mask * 0.05 + (n_fine - 0.5) * 0.08, 0.035, puddle_mask);
            clearcoat = max(clearcoat, puddle_mask * 0.95);
            coat_rough = mix(coat_rough, 0.03, puddle_mask);
            // Dual-scale rotated 1024^2 crushed-granite micro-normals on pad, dirt & alpine cliffs (ZERO bark/cobble tiling!)
            vec2 r_uv = vec2(v_world.x * 0.7986 - v_world.z * 0.6018, v_world.x * 0.6018 + v_world.z * 0.7986);
            vec3 pad_n = texture(tex_array, vec3(v_world.xz * 0.95, 10.0)).xyz * 2.0 - 1.0;
            vec3 dir_n1 = texture(tex_array, vec3(v_world.xz * 0.78, 10.0)).xyz * 2.0 - 1.0;
            vec3 dir_n2 = texture(tex_array, vec3(r_uv * 0.24, 10.0)).xyz * 2.0 - 1.0;
            vec3 dir_n = normalize(vec3((dir_n1.xy * 0.72 + dir_n2.xy * 0.68) * (1.0 + outer_m * 0.55), 0.75));
            vec3 terr_n = mix(dir_n * 0.92, pad_n * 1.15, pad_mask);
            baked_ts_nrm = normalize(mix(vec3(terr_n.xy, max(terr_n.z, 0.42)), vec3(0.0, 0.0, 1.0), puddle_mask * 0.92));
            use_baked_nrm = true;
            bump_str = mix(0.068, 0.002, puddle_mask);
        } else if (proc_id == 1) {
            // Running-bond brick masonry WITH 5-step Parallax Occlusion Mapping (POM) for real recessed mortar!
            vec2 uv = (abs(N0.x) > 0.65) ? sample_p.zy : (abs(N0.y) > 0.65 ? sample_p.xz : sample_p.xy);
            vec3 v_ts = normalize(vec3(dot(V, T0), dot(V, B0), max(abs(dot(V, N0)), 0.28)));
            vec2 p_dir = v_ts.xy / v_ts.z * 0.035;
            vec2 p_uv = uv;
            for (int pi = 0; pi < 4; pi++) {
                float bh = brick_pattern(p_uv).x;
                p_uv -= p_dir * (1.0 - bh) * 0.25;
            }
            vec2 br = brick_pattern(p_uv);
            float b_var = 0.72 + br.y * 0.46;
            vec3 brick_col = albedo * vec3(b_var, b_var * (0.88 + 0.16 * hash21(p_uv * 2.0)), b_var * 0.84);
            vec3 mortar = vec3(0.24, 0.22, 0.20) * (0.82 + 0.30 * noise3(sample_p * 12.0));
            albedo = mix(mortar, brick_col, br.x);
            baked_ao *= mix(0.62, 1.0, br.x); // Deep mortar groove occlusion!
            float streak = fbm2(vec2(p_uv.x * 2.6, p_uv.y * 0.45));
            albedo *= (0.85 + 0.20 * streak);
            float damp = (1.0 - smoothstep(0.0, 1.3, v_world.y)) * 0.34;
            albedo *= (1.0 - damp);
            rough = mix(0.96, 0.74 + br.y * 0.14, br.x) - damp * 0.18;
            bump_str = 0.095;
        } else if (proc_id >= 32 && proc_id <= 34) {
            // Voyager V2 Porous Alpha-Cutout Mipmapped Foliage Cards (32=Pine Bough, 33=Oak Spray, 34=Sword-Fern)!
            float base_l = (proc_id == 32) ? 0.0 : ((proc_id == 33) ? 3.0 : 6.0);
            vec2 fuv = clamp(v_uv_matid.xy, vec2(0.002), vec2(0.998));
            vec4 alb_a = texture(tex_array, vec3(fuv, base_l));
            // Volumetric feathery alpha-cutout coverage (lush conifer needle clusters — zero fishbone combs AND zero solid wedges!)
            float cov_boost = 1.0 + clamp(length(eye_pos.xyz - v_world) * 0.009, 0.0, 0.24);
            if (alb_a.a * cov_boost < 0.37) discard;
            vec3 leaf_n = texture(tex_array, vec3(fuv, base_l + 1.0)).xyz * 2.0 - 1.0;
            vec4 orm = texture(tex_array, vec3(fuv, base_l + 2.0));
            // Keep rich baked per-needle / per-leaf color with strong micro-normal relief & sunlit backlit translucency!
            vec3 tint_m = mix(vec3(1.0), clamp(albedo * 2.6, vec3(0.45), vec3(1.45)), 0.42);
            albedo = pow(alb_a.rgb, vec3(2.2)) * tint_m;
            if (proc_id == 34) {
                // Grounded root-contact moss shading on sword-ferns (deep velvety PNW emerald, zero glossy plastic or lime!)
                albedo *= mix(0.32, 0.94, clamp(vertex_ao, 0.0, 1.0));
            }
            // Lift minimum inner-canopy AO & soften sub-pixel pine needle normal chatter (eliminates black foliage holes & normal noise!)
            baked_ao = max(baked_ao * orm.r, (proc_id == 33) ? 0.44 : 0.36);
            rough = (proc_id == 34) ? clamp(max(orm.g, 0.62), 0.60, 0.92) : clamp(orm.g * 0.92 - global_wet * 0.06, 0.42, 0.90);
            clearcoat = 0.0;
            metal = 0.0;
            sss_str = max(sss_str, orm.b * ((proc_id == 34) ? 1.45 : 1.25));
            float n_amt = (proc_id == 32) ? 0.68 : 0.86;
            baked_ts_nrm = normalize(vec3(leaf_n.xy * n_amt, max(leaf_n.z, 0.38)));
            use_baked_nrm = true;
            bump_str = 0.0;
        } else if (proc_id == 16) {
            // Voyager First-Principles Rain-Drenched Micro-Aggregate Asphalt + Real Wheel-Rut Puddles + Wind Ripples!
            vec2 auv = v_world.xz * 1.45;
            vec4 asp_a = texture(tex_array, vec3(auv, 9.0));
            vec3 asp_n = texture(tex_array, vec3(auv, 10.0)).xyz * 2.0 - 1.0;
            vec4 asp_orm = texture(tex_array, vec3(auv, 11.0));
            float h_micro = asp_a.a;
            float macro_pat = 0.80 + 0.40 * fbm2(v_world.xz * 0.16);
            // Physically calibrated wet dark charcoal asphalt (true linear diffuse 0.020..0.044)
            vec3 dry_asp = pow(asp_a.rgb, vec3(2.2)) * 0.28 * macro_pat * (0.85 + 0.40 * albedo / vec3(0.11, 0.115, 0.125));

            float u_road = v_uv_matid.x;
            float tire_tr = exp(-pow((abs(u_road - 0.5) - 0.175) * 9.2, 2.0));
            float paint_chip = fbm2(v_world.xz * 3.8 + vec2(1.1, -0.7));
            float paint_wear = smoothstep(0.24, 0.62, paint_chip) * (0.58 + 0.42 * h_micro);
            float center_line = (1.0 - smoothstep(0.005, 0.011, abs(u_road - 0.5))) * step(0.45, fract(v_uv_matid.y * 0.35));
            float edge_line = 1.0 - smoothstep(0.0035, 0.0075, abs(abs(u_road - 0.5) - 0.365));
            // Organic crumbled wet gravel/moss/needle shoulder edge completing BEFORE road dips under valley_floor
            float sh_jit = (fbm2(v_world.xz * 1.35) - 0.5) * 0.052;
            float shoulder = smoothstep(0.372 + sh_jit, 0.416 + sh_jit, abs(u_road - 0.5));
            float moss_edge = smoothstep(0.405 + sh_jit, 0.442 + sh_jit, abs(u_road - 0.5));
            float lane_only = 1.0 - smoothstep(0.34, 0.39, abs(u_road - 0.5));

            vec3 wet_asp = mix(dry_asp, dry_asp * 0.54, tire_tr * 0.62);
            wet_asp = mix(wet_asp, vec3(0.62, 0.43, 0.09), center_line * 0.72 * paint_wear);
            wet_asp = mix(wet_asp, vec3(0.64, 0.66, 0.64), edge_line * 0.52 * paint_wear);
            // Scattered fallen wet pine needles / amber forest litter near road edges!
            float edge_litter = smoothstep(0.25, 0.37, abs(u_road - 0.5)) * (1.0 - shoulder)
                              * smoothstep(0.56, 0.80, fbm2(v_world.xz * 3.2 + vec2(4.2, -1.9)));
            wet_asp = mix(wet_asp, vec3(0.085, 0.048, 0.018), edge_litter * 0.52);

            // Crisp 1024^2 mipmapped wet gravel shoulder blending seamlessly into dark mossy forest earth!
            vec4 sh_a = texture(tex_array, vec3(v_world.xz * 2.10, 9.0));
            vec3 sh_n = texture(tex_array, vec3(v_world.xz * 2.10, 10.0)).xyz * 2.0 - 1.0;
            float sh_g = clamp(sh_a.a, 0.0, 1.0);
            float sh_m = smoothstep(0.36, 0.74, fbm2(v_world.xz * 1.25));
            vec3 gravel_sh = mix(vec3(0.020, 0.016, 0.012), vec3(0.090, 0.084, 0.074), pow(sh_g, 0.85));
            vec3 moss_sh = mix(vec3(0.018, 0.042, 0.014), vec3(0.058, 0.082, 0.026), sh_m) * (0.45 + 1.05 * sh_g);
            gravel_sh = mix(gravel_sh, moss_sh, moss_edge * 0.94);
            albedo = mix(wet_asp, gravel_sh, shoulder);

            // Physical rainwater pooling in wheel ruts & organic tarmac depressions (38-55% standing mirror puddles at wetness=0.92!)
            float macro_dep = fbm2(v_world.xz * 0.17 + vec2(1.7, -2.3)) * 0.58
                            + fbm2(v_world.xz * 0.48 + vec2(-3.1, 1.4)) * 0.42;
            float pool_field = macro_dep + tire_tr * 0.26;
            float wet_drive = smoothstep(0.18, 0.85, global_wet);
            float water_lvl = clamp((pool_field - (0.56 - wet_drive * 0.24)) * 2.45, 0.0, 1.0);
            // Individual granite aggregate peaks poke cleanly through the puddle meniscus edge!
            puddle_mask = clamp(smoothstep(h_micro * 0.68 + 0.08, h_micro * 0.68 + 0.24, water_lvl) * lane_only * wet_drive, 0.0, 1.0);
            float damp_halo = clamp(smoothstep(h_micro * 0.55 - 0.10, h_micro * 0.55 + 0.14, water_lvl) * lane_only * wet_drive, 0.0, 1.0);
            float wet_sheen = clamp(max(damp_halo, wet_drive * (0.52 + 0.30 * tire_tr)) * lane_only, 0.0, 1.0);

            // Porous asphalt darkens significantly when saturated with water (Beer-Lambert internal scattering)
            albedo *= (1.0 - wet_sheen * 0.26 - puddle_mask * 0.44);
            baked_ao *= mix(asp_orm.r, 1.0, puddle_mask * 0.72);

            // Damp bitumen keeps glossy wet specular sheen (0.20..0.38) while standing puddles become liquid mirrors (0.018)!
            float dry_r = clamp(asp_orm.g * 1.18, 0.52, 0.86);
            float damp_r = mix(dry_r, clamp(0.19 + h_micro * 0.18, 0.18, 0.40), wet_sheen);
            float base_r = mix(damp_r, 0.92, shoulder);
            rough = mix(base_r, 0.018, puddle_mask);
            clearcoat = max(puddle_mask, wet_sheen * 0.58) * (1.0 - shoulder);
            coat_rough = mix(0.15, 0.012, puddle_mask);

            // Rich crushed-granite micro-normals on damp asphalt; mirror puddles with crisp subtle wind ripples!
            float t_rip = eye_pos.w;
            vec2 wind_rip = vec2(
                sin(v_world.x * 18.0 + v_world.z * 11.0 + t_rip * 2.2) + 0.5 * cos(v_world.x * 34.0 - t_rip * 3.1),
                cos(v_world.z * 21.0 - v_world.x * 9.0 - t_rip * 1.9) + 0.5 * sin(v_world.z * 37.0 + t_rip * 2.8)
            ) * 0.014;
            vec3 road_n = mix(vec3(asp_n.xy * 1.95, max(asp_n.z, 0.30)), vec3(sh_n.xy * 1.65, max(sh_n.z, 0.28)), shoulder);
            baked_ts_nrm = normalize(mix(road_n, vec3(wind_rip, 1.0), puddle_mask * 0.95));
            use_baked_nrm = true;
            bump_str = 0.0;
        } else if (proc_id == 17) {
            // WRC Automotive Candy-Metallic Clearcoat Lacquer: crisp door/hood shutlines, subtle livery stripe, wet mud spray & beads!
            float flake = noise3(sample_p * 185.0);
            float seam_hood = exp(-pow((sample_p.z - 1.12) * 55.0, 2.0)) * smoothstep(0.65, 0.85, N0.y);
            float seam_d1   = exp(-pow((sample_p.z - 0.44) * 58.0, 2.0)) * smoothstep(0.55, 0.80, abs(N0.x));
            float seam_d2   = exp(-pow((sample_p.z + 0.72) * 58.0, 2.0)) * smoothstep(0.55, 0.80, abs(N0.x));
            float panel_seam = clamp(seam_hood + seam_d1 + seam_d2, 0.0, 1.0);
            // Bold unmistakable WRC motorsport vinyl livery: crisp white & rally-gold horizontal beltline stripes (uninterrupted clearcoat hood!)
            float on_side = smoothstep(0.35, 0.62, abs(N0.x)) * smoothstep(-1.90, -1.64, sample_p.z) * (1.0 - smoothstep(1.64, 1.90, sample_p.z));
            float st_w = (1.0 - smoothstep(0.036, 0.048, abs(sample_p.y - 0.465))) * on_side;
            float st_g = (1.0 - smoothstep(0.015, 0.023, abs(sample_p.y - 0.405))) * on_side;
            float white_liv = clamp(st_w, 0.0, 1.0);
            float any_liv = clamp(max(white_liv, st_g), 0.0, 1.0);
            albedo = mix(albedo, vec3(0.96, 0.96, 0.94), white_liv * 0.96);
            albedo = mix(albedo, vec3(0.98, 0.72, 0.08), st_g * 0.96);
            float bead_g = smoothstep(0.50, 0.85, N0.y) * smoothstep(0.30, 0.75, global_wet);
            float beads = smoothstep(0.82, 0.94, noise3(sample_p * 52.0)) * bead_g;
            albedo = albedo * (0.94 + 0.14 * flake) * (1.0 - panel_seam * 0.85);
            // Subtle wet mud/gravel splash strictly on bottom rocker edge (below gold livery stripe!)
            float arch_z = max(exp(-pow((sample_p.z - 1.28) * 1.8, 2.0)), exp(-pow((sample_p.z + 1.34) * 1.7, 2.0)));
            float mud_h = 0.27 + arch_z * 0.13;
            float mud_n = fbm2(sample_p.zy * 5.6 + sample_p.xy * 4.2) * 0.65 + noise3(sample_p * 28.0) * 0.35;
            float mud = (1.0 - smoothstep(0.20, mud_h, v_world.y)) * smoothstep(0.46, 0.80, mud_n) * smoothstep(0.25, 0.65, abs(N0.x) + abs(N0.z) * 0.5);
            albedo = mix(albedo, vec3(0.075, 0.060, 0.044), mud * 0.72);
            rough = mix(clamp(rough + (flake - 0.5) * 0.03 - beads * 0.03 + any_liv * 0.10, 0.09, 0.26), 0.86, mud);
            metal = mix(clamp(metal, 0.22, 0.44) * (1.0 - any_liv * 0.90), 0.02, mud);
            clearcoat = mix(mix(1.0, 0.58, any_liv), 0.10, mud);
            coat_rough = mix(0.012, 0.34, mud);
            bump_str = mix(0.001 + beads * 0.008, 0.028, mud);
        } else if (proc_id == 18) {
            // Voyager First-Principles Aged Mediterranean Lime Stucco (trowel relief, hairline plaster cracks, exposed warm brick patches & plinth damp!)
            vec2 suv = ((abs(N0.x) > 0.65) ? v_world.zy : ((abs(N0.y) > 0.65) ? v_world.xz : v_world.xy)) * 0.38;
            vec4 st_a = texture(tex_array, vec3(suv, 18.0));
            vec3 st_n = texture(tex_array, vec3(suv, 19.0)).xyz * 2.0 - 1.0;
            vec4 st_orm = texture(tex_array, vec3(suv, 20.0));
            float macro = 0.82 + 0.34 * fbm2(v_world.xz * 0.28 + v_world.y * 0.24);
            float base_damp = (1.0 - smoothstep(0.0, 1.25, v_world.y)) * (0.34 + 0.22 * fbm2(v_world.xz * 1.4));
            float eave_ao = smoothstep(4.2, 5.4, v_world.y) * (1.0 - smoothstep(5.4, 7.2, v_world.y)) * 0.14;
            float rain_streak = smoothstep(0.52, 0.82, fbm2(vec2(suv.x * 5.8, suv.y * 0.48))) * smoothstep(1.1, 4.8, v_world.y) * 0.18;
            float crack_f = abs(fbm2(suv * 3.6 + vec2(2.3, -1.1)) - 0.5);
            float crack_m = (1.0 - smoothstep(0.004, 0.018, crack_f)) * smoothstep(0.52, 0.78, fbm2(suv * 1.4));
            float spall = smoothstep(0.68, 0.84, fbm2(suv * 2.2 + vec2(-3.1, 0.7))) * (1.0 - smoothstep(0.15, 1.65, v_world.y));
            vec3 under_brick = vec3(0.42, 0.24, 0.16) * (0.78 + 0.36 * noise3(v_world * 9.0));
            vec3 stucco_c = albedo * mix(vec3(1.0), pow(st_a.rgb, vec3(2.2)), 0.82) * macro * (1.0 - base_damp - rain_streak - eave_ao - crack_m * 0.38);
            albedo = mix(stucco_c, under_brick, spall * 0.55);
            baked_ao *= st_orm.r * (1.0 - base_damp * 0.38 - eave_ao * 0.55 - crack_m * 0.45);
            rough = clamp(st_orm.g + (macro - 0.96) * 0.22 - base_damp * 0.12 + spall * 0.14, 0.56, 0.96);
            baked_ts_nrm = normalize(vec3(st_n.xy * 1.05, max(st_n.z, 0.36)));
            use_baked_nrm = true;
            bump_str = 0.0;
        } else if (proc_id == 19) {
            // Voyager First-Principles Aged Mediterranean Clay Barrel Tiles (varied kiln-fired sienna/ochre/soot per tile + lichen/moss!)
            vec2 tcell = floor(v_world.xz * vec2(2.8, 2.2));
            float th1 = hash21(tcell);
            float th2 = hash21(tcell + vec2(13.7, 29.1));
            float clay_n = fbm2(v_world.xz * 3.1 + v_world.y * 1.8);
            float speck = noise3(v_world * 26.0);
            float moss_g = smoothstep(0.62, 0.88, fbm2(v_world.xz * 0.92 + vec2(1.4, -2.1))) * 0.30;
            float soot_g = smoothstep(0.68, 0.92, th2) * 0.28;
            // Subtle white mineral salt-efflorescence & weathered porous clay grit on Tuscan terracotta pots/tiles!
            float salt_eff = smoothstep(0.64, 0.88, fbm2(v_world.xy * 4.2 + v_world.zy * 3.8)) * 0.22;
            vec3 clay_n_ts = texture(tex_array, vec3(v_world.xz * 2.2 + vec2(0.0, v_world.y * 2.2), 10.0)).xyz * 2.0 - 1.0;
            vec3 tile_var = mix(vec3(0.76, 0.68, 0.62), vec3(1.22, 1.06, 0.88), th1);
            albedo = albedo * tile_var * (0.76 + 0.34 * clay_n + 0.12 * speck) * (1.0 - soot_g);
            albedo = mix(albedo, vec3(0.20, 0.26, 0.12), moss_g);
            albedo = mix(albedo, vec3(0.56, 0.50, 0.44), salt_eff);
            baked_ao *= (0.76 + 0.24 * clay_n);
            rough = clamp(0.68 + (1.0 - clay_n) * 0.24 + moss_g * 0.18 + salt_eff * 0.22, 0.58, 0.96);
            baked_ts_nrm = normalize(vec3(clay_n_ts.xy * 0.72, max(clay_n_ts.z, 0.48)));
            use_baked_nrm = true;
            bump_str = 0.048;
        } else if (proc_id == 20) {
            // Voyager V2 European Granite Cobblestone Setts WITH 16-Step Adaptive POM + Linear Secant Refinement!
            vec2 base_cuv = v_world.xz * 0.26;
            float cam_d = length(eye_pos.xyz - v_world);
            float view_n = max(abs(dot(V, N0)), 0.18);
            // Smoothly taper parallax depth at grazing angles & distance (strictly ascending smoothstep for Metal!)
            float pom_scale = 0.048 * smoothstep(0.16, 0.54, view_n) * (1.0 - smoothstep(5.5, 28.0, cam_d));
            vec2 cuv = base_cuv;
            if (pom_scale > 0.001) {
                vec3 v_ts = normalize(vec3(dot(V, T0), dot(V, B0), max(view_n, 0.34)));
                const float N_STEPS = 16.0;
                float layer_d = 1.0 / N_STEPS;
                vec2 p_step = (v_ts.xy / v_ts.z) * (pom_scale / N_STEPS);
                float cur_layer = 1.0;
                float h_sample = textureLod(tex_array, vec3(cuv, 12.0), 0.0).a;
                float prev_h = h_sample;
                vec2 prev_cuv = cuv;
                for (int pi = 0; pi < 16; pi++) {
                    if (h_sample >= cur_layer) break;
                    prev_cuv = cuv;
                    prev_h = h_sample;
                    cuv -= p_step;
                    cur_layer -= layer_d;
                    h_sample = textureLod(tex_array, vec3(cuv, 12.0), 0.0).a;
                }
                // Exact secant linear interpolation between bracketing height samples (eliminates stair-steps!)
                float after_d = h_sample - cur_layer;
                float before_d = prev_h - (cur_layer + layer_d);
                float sec_w = clamp(after_d / max(after_d - before_d, 0.0001), 0.0, 1.0);
                cuv = mix(cuv, prev_cuv, sec_w);
            }
            vec4 cb_a = texture(tex_array, vec3(cuv, 12.0));
            vec3 cb_n = texture(tex_array, vec3(cuv, 13.0)).xyz * 2.0 - 1.0;
            vec4 cb_orm = texture(tex_array, vec3(cuv, 14.0));
            // Rich authentic Italian granite sett variation: warm Tuscan travertine, rose porphyry, cool basalt & dusty mortar!
            vec2 st_id = floor(cuv * vec2(10.0, 14.0));
            float st_h1 = hash21(st_id);
            float st_h2 = hash21(st_id + vec2(17.3, 9.1));
            float st_h3 = hash21(st_id + vec2(41.7, 23.4));
            vec3 stone_tint = mix(vec3(0.68, 0.72, 0.79), vec3(1.26, 1.04, 0.82), st_h1);
            stone_tint = mix(stone_tint, vec3(1.16, 0.84, 0.74), smoothstep(0.66, 0.94, st_h3) * 0.62);
            stone_tint *= (0.72 + 0.52 * st_h2);
            float macro_patina = 0.70 + 0.48 * fbm2(v_world.xz * 0.16);
            float dirt_joint = 1.0 - smoothstep(0.18, 0.52, cb_a.a);
            // Overlay 1024^2 micro-granite mineral grit + chipped-stone normal detail (kills smooth plastic/chocolate-bar cobble pillows!)
            vec4 grit_a = texture(tex_array, vec3(v_world.xz * 2.15, 9.0));
            vec3 grit_n = texture(tex_array, vec3(v_world.xz * 2.15, 10.0)).xyz * 2.0 - 1.0;
            albedo = pow(cb_a.rgb, vec3(2.2)) * stone_tint * macro_patina * (0.76 + 0.48 * grit_a.a) * mix(vec3(1.14), albedo * 2.05, 0.35);
            albedo = mix(albedo, vec3(0.24, 0.21, 0.17) * (0.72 + 0.56 * grit_a.a), dirt_joint * 0.48);
            baked_ao *= clamp(cb_orm.r * (0.80 + 0.28 * st_h2), 0.22, 1.0);
            // Distinct crisp fountain splash wet-zone apron (r=2.77..4.55m) + subtle mossy cobblestone crevices!
            float r_fnt = length(v_world.xz);
            float splash_n = fbm2(v_world.xz * 0.85 + vec2(1.3, -0.8));
            float edge_r = 4.45 + (splash_n - 0.5) * 1.25;
            float f_splash = (1.0 - smoothstep(edge_r - 0.45, edge_r, r_fnt)) * (1.0 - smoothstep(0.02, 0.16, abs(v_world.y)));
            float j_moss = dirt_joint * smoothstep(0.56, 0.82, fbm2(v_world.xz * 1.35 + vec2(-2.1, 3.4)));
            albedo = mix(albedo, vec3(0.055, 0.105, 0.032), j_moss * 0.65);
            float wet_g = max(smoothstep(0.18, 0.48, global_wet), f_splash);
            float pn = fbm2(v_world.xz * 0.24 + vec2(3.1, -1.4));
            puddle_mask = clamp(max(
                smoothstep(0.54 - wet_g * 0.24, 0.72 - wet_g * 0.24, pn) * wet_g * (1.0 - cb_a.a * 0.40),
                f_splash * smoothstep(0.10, 0.58, 1.0 - cb_a.a * 0.50 + splash_n * 0.35) * 0.95
            ), 0.0, 1.0);
            // Per-stone worn-smooth vs rough-hewn granite specular variation + wet fountain apron sheen!
            float curb_r = smoothstep(2.68, 2.74, r_fnt) * (1.0 - smoothstep(3.02, 3.08, r_fnt)) * (1.0 - smoothstep(0.02, 0.16, abs(v_world.y)));
            float curb_j = 1.0 - smoothstep(0.04, 0.09, abs(fract(atan(v_world.z, v_world.x) * 4.5) - 0.5));
            albedo = mix(albedo, vec3(0.36, 0.35, 0.33) * (1.0 - curb_j * 0.55), curb_r * 0.82);
            albedo *= (1.0 - f_splash * 0.40 - puddle_mask * 0.18);
            float dry_r = clamp(mix(0.46, 0.94, st_h2) * (0.72 + 0.48 * cb_orm.g) + dirt_joint * 0.24, 0.42, 0.96);
            rough = mix(clamp(dry_r - f_splash * 0.58, 0.06, 0.96), 0.022, puddle_mask);
            clearcoat = max(f_splash * 0.92, puddle_mask);
            coat_rough = mix(0.045, 0.015, max(f_splash, puddle_mask));
            vec2 st_tilt = vec2(st_h1 - 0.5, st_h3 - 0.5) * 0.18 * (1.0 - dirt_joint);
            baked_ts_nrm = normalize(mix(vec3((cb_n.xy * 0.86 + grit_n.xy * 0.48 + st_tilt) * (1.0 - curb_r * 0.5), max(cb_n.z, 0.34)), vec3(0.0, 0.0, 1.0), max(puddle_mask * 0.92, f_splash * 0.48)));
            use_baked_nrm = true;
            bump_str = 0.0;
        } else if (proc_id == 21) {
            // Voyager V2 Furrowed Organic Tree Bark (512^2 Mipmapped Plates + Moss + Soil Moisture Wicking!)
            vec2 buv = vec2(v_uv_matid.x * 1.2, v_uv_matid.y * 0.38);
            vec4 bk_a = texture(tex_array, vec3(buv, 15.0));
            vec3 bk_n = texture(tex_array, vec3(buv, 16.0)).xyz * 2.0 - 1.0;
            vec4 bk_orm = texture(tex_array, vec3(buv, 17.0));
            float root_wet = (1.0 - smoothstep(0.0, 0.85, v_world.y)) * (0.28 + 0.35 * global_wet);
            albedo = pow(bk_a.rgb, vec3(2.2)) * mix(vec3(1.0), albedo * 3.4, 0.35) * (1.0 - root_wet);
            baked_ao *= bk_orm.r;
            rough = clamp(bk_orm.g - root_wet * 0.22, 0.58, 0.96);
            baked_ts_nrm = normalize(vec3(bk_n.xy * 0.85, max(bk_n.z, 0.35)));
            use_baked_nrm = true;
            bump_str = 0.0;
        } else if (proc_id == 22) {
            // Voyager V5 High-Contrast Mipmapped 1024^2 Pacific-Northwest Forest Floor (granular pebbles, twig/bark litter, pine needles & emerald moss!)
            vec2 fuv1 = v_world.xz * 1.15;
            vec2 fuv2 = v_world.xz * 2.95 + vec2(0.37, 0.61);
            vec2 fuv3 = v_world.xz * 0.52 + vec2(0.19, -0.44);
            vec4 g1_a = texture(tex_array, vec3(fuv1, 9.0));
            vec3 g1_n = texture(tex_array, vec3(fuv1, 10.0)).xyz * 2.0 - 1.0;
            vec4 g1_o = texture(tex_array, vec3(fuv1, 11.0));
            vec4 g2_a = texture(tex_array, vec3(fuv2, 9.0));
            vec3 g2_n = texture(tex_array, vec3(fuv2, 10.0)).xyz * 2.0 - 1.0;
            vec4 bk_l = texture(tex_array, vec3(fuv3, 15.0));
            vec3 bk_n = texture(tex_array, vec3(fuv3, 16.0)).xyz * 2.0 - 1.0;
            float grain = clamp(g1_a.a * 0.52 + g2_a.a * 0.48, 0.0, 1.0);
            float n1 = fbm2(v_world.xz * 0.28);
            float n2 = fbm2(v_world.xz * 1.55);
            float n3 = fbm2(v_world.xz * 5.8);
            vec3 soil = mix(vec3(0.020, 0.015, 0.011), vec3(0.068, 0.048, 0.028), grain * (0.65 + 0.70 * bk_l.r));
            vec3 needles = mix(vec3(0.070, 0.042, 0.018), vec3(0.165, 0.102, 0.040), grain * (0.55 + 0.65 * bk_l.g));
            vec3 moss = mix(vec3(0.018, 0.072, 0.016), vec3(0.068, 0.148, 0.032), grain * (0.55 + 0.55 * n3));
            vec3 gnd = mix(soil, needles, smoothstep(0.28, 0.66, n2 * 0.58 + n3 * 0.42));
            gnd = mix(gnd, moss, smoothstep(0.38, 0.72, n1 * 0.56 + n3 * 0.48));
            float peb = smoothstep(0.66, 0.84, g2_a.a);
            gnd = mix(gnd, vec3(0.145, 0.148, 0.138) * (0.55 + 0.85 * g1_a.r), peb * 0.78);
            albedo = gnd * (0.38 + 1.28 * grain);
            baked_ao *= clamp(g1_o.r * (0.48 + 0.52 * n3), 0.22, 1.0);
            rough = clamp(0.84 - global_wet * 0.14 + (1.0 - grain) * 0.16, 0.54, 0.96);
            vec3 mix_n = normalize(vec3((g1_n.xy * 2.35 + g2_n.xy * 1.85 + bk_n.xy * 1.45), max(g1_n.z * g2_n.z, 0.22)));
            baked_ts_nrm = mix_n;
            use_baked_nrm = true;
            bump_str = 0.0;
        } else if (proc_id == 23) {
            // Clear Reflective Water Surface (animated dual-wave normals + mirror SSR/PMREM!)
            rough = 0.025;
            metal = 0.0;
            clearcoat = 1.0;
            coat_rough = 0.02;
            puddle_mask = 1.0;
            bump_str = 0.0;
        } else if (proc_id == 25) {
            // Weathered Italian Travertine / Limestone Ashlar Blocks (soft natural mortar — zero harsh cartoon outlines!)
            vec2 uv = (abs(N0.x) > 0.65) ? sample_p.zy : (abs(N0.y) > 0.65 ? sample_p.xz : sample_p.xy);
            vec2 st = uv * vec2(1.15, 2.2);
            st.x += mod(floor(st.y), 2.0) * 0.5;
            vec2 cell = floor(st);
            vec2 f = fract(st);
            float joint = smoothstep(0.015, 0.045, f.x) * (1.0 - smoothstep(0.955, 0.985, f.x))
                        * smoothstep(0.025, 0.065, f.y) * (1.0 - smoothstep(0.935, 0.975, f.y));
            float cv = 0.88 + hash21(cell) * 0.22;
            float weather_v = 0.86 + 0.24 * fbm2(vec2(uv.x * 1.4, uv.y * 0.35));
            albedo = mix(albedo * 0.68, albedo * cv * (0.90 + 0.18 * noise3(sample_p * 7.0)) * weather_v, joint);
            baked_ao *= mix(0.86, 1.0, joint);
            rough = mix(0.92, 0.74 + hash21(cell) * 0.14, joint);
            bump_str = 0.056;
        } else if (proc_id == 26) {
            // Veined Polished Carrara Marble with crisp grey mineral veins & physical fountain meniscus wetting!
            float vein1 = sin(sample_p.x * 3.4 + fbm2(sample_p.xz * 1.8 + sample_p.y * 1.6) * 6.5);
            float vein2 = sin(sample_p.z * 5.2 - fbm2(sample_p.xy * 2.4) * 5.0);
            float v_mask = clamp(pow(1.0 - abs(vein1), 5.0) * 0.85 + pow(1.0 - abs(vein2), 8.0) * 0.45, 0.0, 1.0);
            albedo = mix(albedo * (0.94 + 0.10 * fbm2(sample_p.xz * 2.2)), albedo * vec3(0.42, 0.42, 0.44), v_mask * 0.68);
            float men1 = (1.0 - smoothstep(0.02, 0.30, abs(v_world.y - 0.58))) * (1.0 - smoothstep(1.75, 2.55, length(v_world.xz)));
            float men2 = (1.0 - smoothstep(0.02, 0.24, abs(v_world.y - 2.12))) * (1.0 - smoothstep(0.60, 1.18, length(v_world.xz)));
            float wet_rim = clamp(max(men1, men2), 0.0, 1.0);
            // 16 subtle radial carved coping joints on the smooth beveled Carrara marble fountain rim!
            float rim_r = length(v_world.xz);
            float on_rim = smoothstep(0.62, 0.70, v_world.y) * (1.0 - smoothstep(0.84, 0.92, v_world.y)) * smoothstep(1.92, 2.04, rim_r) * (1.0 - smoothstep(2.65, 2.75, rim_r));
            float ang_r = atan(v_world.z, v_world.x);
            float joint_s = (1.0 - smoothstep(0.012, 0.032, abs(fract(ang_r * (16.0 / 6.2831853)) - 0.5))) * on_rim;
            albedo *= (1.0 - wet_rim * 0.38) * (1.0 - joint_s * 0.48);
            baked_ao *= (1.0 - joint_s * 0.35);
            rough = mix(clamp(rough + v_mask * 0.08 + joint_s * 0.25, 0.08, 0.42), 0.03, wet_rim);
            clearcoat = max(clearcoat, 0.72 + wet_rim * 0.28);
            coat_rough = mix(0.08, 0.018, wet_rim);
            bump_str = 0.010;
        } else if (proc_id == 30) {
            // Physical Automotive / Lantern Optical Reflector Bowl (scale-independent sin(theta) aperture -> dark rim, chrome dish, halogen bulb!)
            float ndv = clamp(abs(dot(N0, V)), 0.0, 1.0);
            float sin_t = sqrt(max(0.0, 1.0 - ndv * ndv)); // 0.0 at optical center -> 1.0 at circular lens rim!
            float bulb_core = exp(-sin_t * sin_t * 28.0);
            float chrome_dish = (1.0 - smoothstep(0.62, 0.78, sin_t)) * smoothstep(0.24, 0.40, sin_t);
            float concentric = 0.38 + 0.62 * cos(sin_t * 42.0);
            float flutes = 0.62 + 0.38 * sin(v_world.x * 240.0 + v_world.z * 90.0);
            float em_len = length(emissive_hdr);
            if (em_len > 0.05) {
                // Dark smoked lens bezel -> crisp vertical fluted parabolic chrome reflector + LED halo ring -> hot pinpoint filament!
                float pin_core = exp(-sin_t * sin_t * 88.0);
                float halo_ring = exp(-pow(sin_t - 0.56, 2.0) * 240.0);
                vec3 edge_col = vec3(0.008, 0.010, 0.014);
                vec3 dish_col = vec3(0.55, 0.60, 0.66) * (0.28 + 0.96 * concentric) * flutes;
                albedo = mix(edge_col, mix(dish_col, albedo, max(pin_core, halo_ring * 0.55)), 1.0 - smoothstep(0.70, 0.86, sin_t));
                metal = mix(0.98, 0.10, max(pin_core, halo_ring * 0.5));
                emissive_hdr = emissive_hdr * (0.018 + 0.14 * chrome_dish * concentric * flutes + 0.64 * halo_ring + 3.8 * pin_core);
                rough = clamp(mix(0.10, 0.02, pin_core) + (1.0 - flutes) * 0.05, 0.02, 0.18);
                clearcoat = max(clearcoat, 0.98);
                coat_rough = 0.010;
                bump_str = 0.024;
            } else {
                // Sleek Glossy Obsidian-Tinted Automotive Laminated Glass (real hardware depth + SSR + dual-lobe clearcoat + WRC top sun-strip!)
                float sun_strip = smoothstep(0.16, 0.21, -v_local.z) * smoothstep(0.32, 0.68, abs(N0.y));
                albedo = mix(vec3(0.008, 0.011, 0.016), vec3(0.004, 0.004, 0.006), sun_strip);
                rough = mix(0.016, 0.14, sun_strip);
                metal = 0.04;
                clearcoat = mix(1.0, 0.45, sun_strip);
                coat_rough = mix(0.012, 0.08, sun_strip);
                baked_ts_nrm = normalize(vec3(clamp(v_local.x * 0.38, -0.30, 0.30), clamp(v_local.z * 0.24, -0.18, 0.18), 1.0));
                use_baked_nrm = true;
                bump_str = 0.0;
            }
        } else if (proc_id == 28) {
            // First-Principles 3D Raycast Interior Mapping for ALL Ground-Floor Café/Bakery/Gelateria Storefronts & Upper Windows!
            // Expects [0..1] face UV (sign_board mesh): v_uv_matid.y=0 is top (+1), v_uv_matid.y=1 is bottom (-1)!
            vec2 ro_xy = clamp(vec2(v_uv_matid.x * 2.0 - 1.0, (1.0 - v_uv_matid.y) * 2.0 - 1.0), vec2(-0.98), vec2(0.98));
            bool is_wide_shop = (v_world.y < 2.65);
            float mull_x  = is_wide_shop ? 1.0 : smoothstep(0.028, 0.052, abs(ro_xy.x));
            float mull_y  = is_wide_shop ? 1.0 : smoothstep(0.028, 0.052, abs(ro_xy.y));
            float frame_b = is_wide_shop ? 1.0 : ((1.0 - smoothstep(0.92, 0.96, abs(ro_xy.x))) * (1.0 - smoothstep(0.92, 0.96, abs(ro_xy.y))));
            float glass_m = mull_x * mull_y * frame_b;

            // World-up-aligned orthonormal frame (100% immune to sign_board UV bitangent flip!)
            vec3 w_up = normalize(vec3(0.0, 1.0, 0.0) - N0 * N0.y);
            vec3 w_rt = normalize(cross(w_up, N0));
            vec3 v_in = normalize(vec3(dot(-V, w_rt), dot(-V, w_up), min(dot(-V, N0), -0.24)));
            float room_d = is_wide_shop ? 1.55 : 1.35;
            float rx = 1.06;
            float ry = 1.04;
            float tx = ((v_in.x > 0.0 ? rx : -rx) - ro_xy.x) / (abs(v_in.x) > 0.001 ? v_in.x : 0.001);
            float ty = ((v_in.y > 0.0 ? ry : -ry) - ro_xy.y) / (abs(v_in.y) > 0.001 ? v_in.y : 0.001);
            float tz = -room_d / min(v_in.z, -0.001);
            float t_hit = min(tz, min(max(tx, 0.01), max(ty, 0.01)));
            vec3 hp = vec3(ro_xy, 0.0) + v_in * t_hit;

            // Per-shop seed: deep dark espresso-walnut interior cavity so glowing brass pendants & pastry case read with real 3D depth!
            float shop_id = fract(sin(floor(v_world.x * 0.30 + v_world.z * 0.25) * 91.7) * 43758.5);
            vec3 wall_warm = mix(vec3(0.036, 0.015, 0.006), vec3(0.052, 0.022, 0.009), shop_id);
            vec3 room_rad = vec3(0.0);

            float lamp_att = 1.0 / (0.42 + dot(hp - vec3(0.0, 0.10, -0.52), hp - vec3(0.0, 0.10, -0.52)) * 1.05);
            if (t_hit >= tz - 0.005) {
                // BACK WALL: dark cozy espresso plaster + chalkboard menu + walnut shelves + glowing warm pastry/gelato case!
                vec2 buv = hp.xy * 0.5 + 0.5;
                float plaster_v = 0.78 + 0.32 * fbm2(buv * 6.0 + vec2(shop_id * 5.0, 1.3));
                vec3 col_b = wall_warm * plaster_v * (0.35 + 1.05 * lamp_att);
                // Framed charcoal slate chalkboard menu with crisp chalk text lines
                float menu_box = smoothstep(0.12, 0.14, buv.x) * (1.0 - smoothstep(0.46, 0.48, buv.x))
                               * smoothstep(0.44, 0.46, buv.y) * (1.0 - smoothstep(0.80, 0.82, buv.y));
                float chalk_lines = smoothstep(0.32, 0.66, sin(buv.y * 96.0)) * smoothstep(0.24, 0.78, fbm2(buv * vec2(18.0, 42.0)));
                col_b = mix(col_b, vec3(0.008, 0.009, 0.011) + vec3(0.55, 0.46, 0.28) * chalk_lines * 0.55, menu_box * 0.96);
                // Silhouetted dark walnut shelves + colorful wine/coffee jars
                float shelf_y = fract(buv.y * 3.8);
                float shelf_bar = (1.0 - smoothstep(0.04, 0.09, shelf_y)) * step(0.34, buv.y) * step(buv.y, 0.84);
                float jar_cell = floor(buv.x * 12.0 + shop_id * 7.0);
                float jar_h = 0.28 + 0.46 * hash21(vec2(jar_cell, floor(buv.y * 3.8)));
                float jar_x = abs(fract(buv.x * 12.0 + shop_id * 7.0) - 0.5);
                float jar_m = (1.0 - smoothstep(0.18, 0.25, jar_x)) * smoothstep(0.05, 0.09, shelf_y) * (1.0 - smoothstep(jar_h, jar_h + 0.06, shelf_y))
                            * step(0.34, buv.y) * step(buv.y, 0.82) * (1.0 - menu_box);
                vec3 jar_col = mix(vec3(0.03, 0.012, 0.006), vec3(0.38, 0.14, 0.03), hash21(vec2(jar_cell + 3.0, 9.1)));
                col_b = mix(col_b, jar_col * (0.65 + 0.85 * lamp_att), jar_m * 0.92);
                col_b = mix(col_b, vec3(0.025, 0.012, 0.006), shelf_bar * 0.95);
                // Warm backlit glass pastry/gelato display counter with visible golden croissant/cake silhouettes!
                float counter_m = 1.0 - smoothstep(0.33, 0.36, buv.y);
                float case_win = smoothstep(0.14, 0.17, buv.y) * (1.0 - smoothstep(0.30, 0.33, buv.y));
                float pastry_bump = smoothstep(0.28, 0.72, sin(buv.x * 38.0 + shop_id * 6.0) * 0.5 + 0.5);
                vec3 pastry_col = mix(vec3(0.95, 0.46, 0.10), vec3(1.65, 0.92, 0.26), pastry_bump);
                col_b = mix(col_b, vec3(0.035, 0.016, 0.008), counter_m);
                col_b = mix(col_b, pastry_col, case_win * 0.94);
                room_rad = col_b;
            } else if (ty < tx) {
                if (v_in.y > 0.0) {
                    // CEILING: dark timber beams + warm tungsten recessed downlights
                    float beam = 1.0 - smoothstep(0.06, 0.12, abs(fract(hp.z * 2.2) - 0.5));
                    vec3 ceil_c = mix(vec3(0.06, 0.032, 0.014), vec3(0.018, 0.009, 0.004), beam) * (0.40 + 0.65 * lamp_att);
                    float d_dl = length(fract(hp.xz * 1.1 + 0.5) - 0.5);
                    float downlight = 1.0 - smoothstep(0.07, 0.16, d_dl);
                    room_rad = ceil_c + vec3(5.2, 2.5, 0.60) * downlight;
                } else {
                    // FLOOR: dark walnut/terracotta Tuscan checker tiles
                    vec2 f_id = floor(hp.xz * 3.2);
                    float chk = mod(f_id.x + f_id.y, 2.0);
                    vec3 fl_c = mix(vec3(0.035, 0.016, 0.008), vec3(0.11, 0.062, 0.028), chk);
                    room_rad = fl_c * (0.45 + 0.85 * lamp_att);
                }
            } else {
                // SIDE WALLS: dark espresso timber wainscot + cozy plaster receding into warm tungsten pools
                float wainscot = 1.0 - smoothstep(-0.35, -0.25, hp.y);
                vec3 sw_c = mix(wall_warm * 0.85, vec3(0.024, 0.012, 0.006), wainscot);
                room_rad = sw_c * (0.40 + 0.85 * lamp_att);
            }

            // Mid-plane hanging spun-brass Edison café pendants suspended CLEANLY BELOW the striped awning valance!
            vec2 p_uv = ro_xy + v_in.xy * (-0.32 / min(v_in.z, -0.08));
            int n_pends = is_wide_shop ? 3 : 2;
            float pend_y = is_wide_shop ? -0.02 : 0.18;
            for (int li = 0; li < 3; li++) {
                if (li >= n_pends) break;
                float lx = is_wide_shop ? (-0.54 + float(li) * 0.54) : ((li == 0) ? -0.42 : 0.42);
                vec2 q = p_uv - vec2(lx, pend_y);
                float cord = (1.0 - smoothstep(0.009, 0.018, abs(q.x))) * smoothstep(0.09, 0.11, q.y);
                float shade_t = clamp((q.y - 0.0) / 0.14, 0.0, 1.0);
                float shade_r = mix(0.17, 0.042, shade_t * shade_t);
                float in_y = smoothstep(-0.006, 0.010, q.y) * (1.0 - smoothstep(0.13, 0.15, q.y));
                float shade = (1.0 - smoothstep(shade_r - 0.018, shade_r + 0.010, abs(q.x))) * in_y;
                float r_bulb = length(q - vec2(0.0, -0.045));
                float bulb = 1.0 - smoothstep(0.040, 0.075, r_bulb);
                float glow = exp(-r_bulb * r_bulb * 14.0) * 1.15;
                room_rad = mix(room_rad, vec3(0.012, 0.009, 0.007), cord * 0.94);
                room_rad = mix(room_rad, vec3(0.88, 0.48, 0.10), shade * 0.96);
                room_rad += vec3(12.5, 6.2, 1.35) * bulb + vec3(1.55, 0.68, 0.12) * glow;
            }

            // Anti-reflective café plate glass: keeps subtle sky sheen while ZERO SSR cobblestone wash obscures the cozy interior!
            float nv_win = clamp(abs(dot(N0, V)), 0.0, 1.0);
            float f_win = 0.04 + 0.96 * pow(1.0 - nv_win, 5.0);
            vec3 wood_col = vec3(0.042, 0.024, 0.012);
            vec3 glass_bg = vec3(0.002, 0.002, 0.002);
            albedo = mix(wood_col, glass_bg, glass_m);
            emissive_hdr = glass_m * room_rad * (1.35 - f_win * 0.35);
            rough = mix(0.64, is_wide_shop ? 0.30 : 0.18, glass_m);
            metal = 0.0;
            clearcoat = 0.0;
            coat_rough = 0.12;
            baked_ao = mix(baked_ao, 0.35, glass_m);
            bump_str = mix(0.04, 0.0, glass_m);
        } else if (proc_id == 2) {
            // Weathered Galvanized Steel / Carbon Trim (zinc mottling, bolt-line rust streaks, road-spray lower-post mud!)
            float n = noise3(sample_p * 18.0);
            float fine = noise3(sample_p * 52.0);
            float zinc = fbm2(v_world.xz * 3.8 + v_world.y * 2.2);
            albedo = albedo * (0.76 + 0.30 * zinc + 0.14 * n + 0.08 * fine);
            vec3 a = abs(v_local);
            float edge_w = smoothstep(0.88, 0.98, max(max(min(a.x, a.y), min(a.y, a.z)), min(a.x, a.z)));
            albedo = mix(albedo, vec3(0.58, 0.60, 0.63), edge_w * 0.34);
            // Road-edge mud & oxidation strictly on outdoor highway posts/rails (brighter steel, not dark car trim)
            float is_galv = smoothstep(0.28, 0.48, dot(albedo, vec3(0.33)));
            float rust_m = smoothstep(0.60, 0.84, fbm2(v_world.xz * 2.4 + vec2(v_world.y * 1.8, -1.3))) * is_galv;
            float mud_m  = (1.0 - smoothstep(0.05, 0.48, v_world.y)) * smoothstep(0.34, 0.72, zinc) * is_galv;
            albedo = mix(albedo, vec3(0.22, 0.09, 0.035), rust_m * 0.55);
            albedo = mix(albedo, vec3(0.08, 0.062, 0.042), mud_m * 0.72);
            rough = clamp(rough + (n - 0.5) * 0.18 - edge_w * 0.12 + rust_m * 0.38 + mud_m * 0.42, 0.14, 0.92);
            metal = clamp(metal * (1.0 - rust_m * 0.78) * (1.0 - mud_m * 0.90), 0.06, 0.97);
            bump_str = 0.042 + rust_m * 0.045;
        } else if (proc_id == 3 || proc_id == 24) {
            vec2 uv = (abs(N0.y) > 0.7) ? sample_p.xz : ((abs(N0.x) > 0.7) ? sample_p.zy : sample_p.xy);
            float grain = noise2(vec2(uv.x * 3.5, uv.y * 28.0));
            float fy = fract(uv.y * 5.2);
            float plank = smoothstep(0.0, 0.07, fy) * (1.0 - smoothstep(0.93, 1.0, fy));
            albedo = albedo * (0.78 + 0.32 * grain) * mix(0.52, 1.0, plank);
            rough = clamp(rough + (grain - 0.5) * 0.12, 0.38, 0.92);
            bump_str = 0.048;
        } else if (proc_id == 4) {
            // Weathered military steel hazard drum (Metal-safe ascending smoothstep!)
            float band = 1.0 - smoothstep(0.21, 0.24, abs(v_local.y));
            float ang = atan(v_local.z, v_local.x);
            float stripe = step(0.5, fract((ang * 1.9 + v_local.y * 3.0)));
            vec3 haz = mix(vec3(0.04, 0.04, 0.04), vec3(0.76, 0.52, 0.04), stripe);
            float wear = noise3(sample_p * 14.0);
            float grime = (1.0 - smoothstep(0.0, 0.65, v_world.y)) * 0.45;
            albedo = mix(albedo * vec3(0.72, 0.68, 0.66) * (0.82 + 0.24 * wear), haz, band);
            float chime = smoothstep(0.88, 0.96, abs(v_local.y));
            albedo = mix(albedo, vec3(0.46, 0.48, 0.50), chime * 0.58);
            albedo = mix(albedo, vec3(0.16, 0.12, 0.08), grime);
            rough = clamp(0.58 + wear * 0.22 + grime * 0.20 - chime * 0.24, 0.34, 0.92);
            metal = mix(0.18, 0.86, chime);
            bump_str = 0.072;
        } else if (proc_id == 5) {
            // Authentic Dead-Matte NATO CARC Olive Armor with chipped bare-steel bevels & lower-hull battlefield dust/mud!
            float camo = fbm2(sample_p.xz * 1.2 + sample_p.y * 0.8);
            float micro = noise3(sample_p * 26.0);
            albedo = mix(albedo, albedo * vec3(0.72, 0.76, 0.64), smoothstep(0.44, 0.68, camo) * 0.42) * (0.88 + 0.20 * micro);
            vec3 a = abs(v_local);
            float edge_w = smoothstep(0.88, 0.98, max(max(min(a.x, a.y), min(a.y, a.z)), min(a.x, a.z)));
            albedo = mix(albedo, vec3(0.44, 0.46, 0.48), edge_w * 0.45);
            float mud = (1.0 - smoothstep(0.35, 1.38, v_world.y)) * smoothstep(0.36, 0.76, noise3(v_world * 3.8));
            albedo = mix(albedo, vec3(0.19, 0.15, 0.11), mud * 0.72);
            rough = clamp(mix(0.76 + (micro - 0.5) * 0.14, 0.32, edge_w * 0.65) + mud * 0.18, 0.28, 0.96);
            metal = clamp(mix(0.08, 0.86, edge_w * 0.70) * (1.0 - mud * 0.85), 0.04, 0.88);
            clearcoat = 0.0;
            bump_str = 0.048;
        } else if (proc_id == 6) {
            // Pure Deep Cool-Black Matte Vulcanized WRC Tarmac Racing Tire (ZERO warm tan sheen on shoulders!)
            float micro_r = noise3(sample_p * 32.0);
            albedo = vec3(0.008, 0.009, 0.012) * (0.88 + 0.24 * micro_r);
            rough = clamp(0.76 + (micro_r - 0.5) * 0.12, 0.68, 0.88);
            clearcoat = 0.0;
            coat_rough = 0.60;
            metal = 0.0;
            bump_str = 0.014;
        } else if (proc_id == 9) {
            // Deep Boreal Pine Needle / Organic Leaf Canopy Detail + Dark Core Occlusion (zero chalky mint!)
            float n1 = noise3(sample_p * 5.2);
            float n2 = noise3(sample_p * 18.0);
            float n3 = noise3(sample_p * 48.0);
            float needle_ao = 0.48 + 0.52 * clamp(n1 * 0.55 + n2 * 0.45, 0.0, 1.0);
            vec3 deep_leaf = albedo * vec3(0.32, 0.44, 0.34);
            vec3 tip_leaf  = albedo * vec3(1.06, 1.12, 0.76);
            albedo = mix(deep_leaf, tip_leaf, clamp(n1 * 0.50 + n2 * 0.30 + n3 * 0.20, 0.0, 1.0));
            if (!is_custom) {
                // Grounded Breach grass blades: blend warm olive-ochre root AO so tufts sit naturally in dirt!
                float root_g = smoothstep(-0.95, 0.35, v_local.y);
                albedo = mix(albedo * vec3(0.52, 0.46, 0.32), albedo * vec3(0.84, 0.86, 0.62), root_g);
                baked_ao *= mix(0.52, 1.0, root_g);
            }
            baked_ao *= needle_ao;
            rough = clamp(rough + (n3 - 0.5) * 0.20, 0.68, 0.96);
            metal = 0.0;
            bump_str = 0.14;
        } else if (proc_id == 11) {
            // Weathered Matte Painted Corrugated Military ISO Shipping Container (rotation-invariant local ribs + deep crease AO + rain streaks + rust!)
            float on_top = step(0.86, abs(v_local.y));
            float rib_u = (on_top > 0.5) ? (v_local.z * 3.05) : ((abs(v_local.x) > abs(v_local.z)) ? (v_local.z * 3.05) : (v_local.x * 1.24));
            float rib = smoothstep(-0.35, 0.35, sin(rib_u * 24.0));
            float rain_streak = fbm2(vec2(rib_u * 4.5, v_local.y * 0.9));
            float dust_bot = (1.0 - smoothstep(0.05, 1.15, v_world.y)) * (0.45 + 0.55 * fbm2(sample_p.xz * 2.2));
            float rust = smoothstep(0.52, 0.82, fbm2(sample_p.xz * 2.1 + sample_p.y * 1.6)) * (1.0 - smoothstep(0.05, 1.85, v_world.y));
            vec3 a_loc = abs(v_local);
            float edge_chip = smoothstep(0.91, 0.985, max(max(min(a_loc.x, a_loc.y), min(a_loc.y, a_loc.z)), min(a_loc.x, a_loc.z)));
            albedo = albedo * (0.56 + 0.54 * rib) * (0.80 + 0.28 * rain_streak);
            albedo = mix(albedo, vec3(0.24, 0.19, 0.14), dust_bot * 0.48);
            albedo = mix(albedo, vec3(0.22, 0.09, 0.035), rust * 0.74);
            albedo = mix(albedo, vec3(0.38, 0.40, 0.42), edge_chip * 0.42);
            baked_ao *= (0.48 + 0.52 * rib);
            rough = clamp(mix(0.78, 0.94, max(rust, dust_bot)) - edge_chip * 0.24, 0.48, 0.96);
            metal = clamp(mix(0.08, 0.52, edge_chip) * (1.0 - rust * 0.8), 0.03, 0.58);
            clearcoat = 0.0;
            bump_str = 0.24;
        } else if (proc_id == 12) {
            // Stratified Fractured Mossy Pacific-Northwest Basalt Boulder (true smooth triplanar 1024^2 rock normals — ZERO stretched striations!)
            vec3 smooth_up = normalize(v_local + vec3(0.0001));
            vec3 tri_w = pow(abs(N0), vec3(4.0));
            tri_w /= max(tri_w.x + tri_w.y + tri_w.z, 0.001);
            vec3 rn_x = texture(tex_array, vec3(v_world.zy * 1.15, 10.0)).xyz * 2.0 - 1.0;
            vec3 rn_y = texture(tex_array, vec3(v_world.xz * 1.15, 10.0)).xyz * 2.0 - 1.0;
            vec3 rn_z = texture(tex_array, vec3(v_world.xy * 1.15, 10.0)).xyz * 2.0 - 1.0;
            vec3 rn1 = rn_x * tri_w.x + rn_y * tri_w.y + rn_z * tri_w.z;
            float st = fbm2(sample_p.xz * 2.1 + sample_p.y * 3.8);
            float cleft1 = smoothstep(0.010, 0.11, abs(fbm2(sample_p.xy * 3.8 + sample_p.z * 2.9) - 0.5));
            float cleft2 = smoothstep(0.010, 0.10, abs(fbm2(sample_p.zy * 5.2 - sample_p.x * 2.6) - 0.48));
            float cleft = cleft1 * (0.38 + 0.62 * cleft2);
            float fine = noise3(sample_p * 32.0) * 0.50 + noise3(sample_p * 84.0) * 0.50;
            vec3 rock = mix(albedo * 0.22, albedo * 1.24, st) * (0.56 + 0.64 * fine) * (0.28 + 0.72 * cleft);
            float lichen = smoothstep(0.72, 0.88, noise3(sample_p * 18.0 + vec3(4.1, 1.7, 8.3))) * smoothstep(0.20, 0.72, smooth_up.y);
            rock = mix(rock, vec3(0.18, 0.21, 0.14), lichen * 0.42);
            float moss_n = fbm2(v_world.xz * 2.8) * 0.55 + fbm2(v_world.xz * 9.5) * 0.45;
            float moss = smoothstep(0.40, 0.78, smooth_up.y) * smoothstep(0.38, 0.74, moss_n);
            albedo = mix(rock, vec3(0.024, 0.082, 0.020) * (0.72 + 0.56 * fine), moss * 0.80);
            float wet_rock = smoothstep(0.25, 0.80, global_wet) * (1.0 - moss);
            albedo *= (1.0 - wet_rock * 0.28);
            baked_ao *= (0.40 + 0.60 * cleft);
            // Natural damp porous basalt roughness (0.52..0.90 — NEVER glossy clay plastic!)
            rough = mix(clamp(0.76 + (1.0 - fine) * 0.18 - wet_rock * 0.20, 0.50, 0.96), 0.95, moss);
            clearcoat = max(clearcoat, wet_rock * 0.14 * smoothstep(0.35, 0.85, N0.y));
            coat_rough = 0.28;
            baked_ts_nrm = normalize(vec3(rn1.xy * 1.45, max(rn1.z, 0.34)));
            use_baked_nrm = true;
            bump_str = 0.20;
        } else if (proc_id == 27) {
            // Tactile Pixar CRITTERZ plush fur groom vs glossy wet cornea + warm luminous amber-hazel iris & brass bell!
            float v_luma = dot(base, vec3(0.299, 0.587, 0.114));
            float is_pupil = 1.0 - smoothstep(0.008, 0.030, v_luma);
            float is_iris  = (1.0 - smoothstep(0.030, 0.16, v_luma)) * smoothstep(0.008, 0.022, v_luma) * smoothstep(0.02, 0.08, base.r - base.b);
            float is_glossy_eye = max(is_pupil, is_iris);
            float is_brass = smoothstep(0.55, 0.78, base.r) * smoothstep(0.32, 0.52, base.g) * (1.0 - smoothstep(0.10, 0.24, base.b));
            float tuft = fbm2(vec2(sample_p.x * 26.0 + sample_p.z * 26.0, sample_p.y * 46.0));
            float strand = noise3(vec3(sample_p.x * 84.0, sample_p.y * 30.0, sample_p.z * 84.0));
            float micro_f = noise3(sample_p * 145.0);
            float rim_fuzz = pow(1.0 - clamp(abs(dot(N0, V)), 0.0, 1.0), 2.0);
            vec3 root_c = albedo * vec3(0.64, 0.56, 0.50);
            vec3 tip_c  = albedo * vec3(1.26, 1.18, 1.06);
            float fur_k = clamp(tuft * 0.48 + strand * 0.36 + micro_f * 0.16, 0.0, 1.0);
            vec3 fur_alb = mix(root_c, tip_c, fur_k);
            fur_alb = mix(fur_alb, tip_c * vec3(1.28, 1.14, 0.98), rim_fuzz * 0.48);
            vec3 eye_alb = mix(vec3(0.006, 0.006, 0.008), vec3(0.56, 0.24, 0.04), is_iris);
            albedo = mix(fur_alb, mix(eye_alb, albedo, is_brass), max(is_glossy_eye, is_brass));
            emissive_hdr += vec3(0.38, 0.16, 0.02) * is_iris; // Warm internal corneal scattering so amber iris gleams in shade!
            baked_ao *= mix(0.70 + 0.30 * tuft, 1.0, max(is_glossy_eye, is_brass));
            rough = mix(clamp(0.86 + (strand - 0.5) * 0.18, 0.70, 0.98), mix(0.03, 0.18, is_brass), max(is_glossy_eye, is_brass));
            metal = mix(metal, 0.90, is_brass);
            clearcoat = max(clearcoat, is_glossy_eye * 1.0);
            coat_rough = mix(coat_rough, 0.012, is_glossy_eye);
            sss_str = mix(max(sss_str, 0.65), 0.0, max(is_glossy_eye, is_brass));
            sheen = mix(max(sheen, 0.98), 0.0, max(is_glossy_eye, is_brass));
            bump_str = mix(0.125, 0.002, max(is_glossy_eye, is_brass));
        } else if (proc_id == 0) {
            vec2 uv = (abs(N0.y) > 0.7) ? sample_p.xz : ((abs(N0.x) > 0.7) ? sample_p.zy : sample_p.xy);
            float stain = fbm2(vec2(uv.x * 1.6, uv.y * 0.30));
            float grain = noise3(sample_p * 6.5) * 0.16 + noise3(sample_p * 18.0) * 0.09;
            vec2 form = abs(fract(uv * 0.65) - 0.5);
            float seam = smoothstep(0.47, 0.498, max(form.x, form.y));
            albedo = albedo * (0.84 + grain - stain * 0.18) * (1.0 - seam * 0.28);
            float damp = (1.0 - smoothstep(0.0, 1.2, v_world.y)) * 0.30;
            albedo *= (1.0 - damp);
            // Dynamic structural battle-damage cracks, spalled aggregate & exposed dark steel rebar mesh!
            if (damage > 0.04) {
                float cf1 = abs(fbm2(uv * 3.2 + vec2(1.4, -0.9)) - 0.5);
                float crack_d = (1.0 - smoothstep(0.008, 0.045 + damage * 0.08, cf1)) * smoothstep(0.04, 0.35, damage);
                float spall_d = smoothstep(0.42, 0.72, fbm2(uv * 2.4 + vec2(-2.1, 1.7))) * smoothstep(0.25, 0.85, damage);
                vec2 rb = abs(fract(uv * 5.2) - 0.5);
                float rebar = (1.0 - smoothstep(0.04, 0.09, min(rb.x, rb.y))) * spall_d;
                albedo = mix(albedo, vec3(0.04, 0.036, 0.034), crack_d * 0.85);
                albedo = mix(albedo, vec3(0.16, 0.15, 0.14) * (0.65 + 0.70 * noise3(sample_p * 28.0)), spall_d * 0.72);
                albedo = mix(albedo, vec3(0.12, 0.06, 0.04), rebar * 0.85);
                metal = mix(metal, 0.78, rebar * 0.85);
                baked_ao *= (1.0 - crack_d * 0.55 - spall_d * 0.25);
            }
            rough = clamp(rough + (grain - 0.12) * 0.22 - damp * 0.16 + damage * 0.14, 0.46, 0.96);
            bump_str = 0.068 + damage * 0.09;
        }

        // Breach palette overrides are relative to the original procedural
        // surface. MeshInstance materials keep their UV scale and wear.
        if (!is_custom && mat_id <= 12) {
            rough = clamp(rough + (m_ar.w - m_mb.z), 0.04, 1.0);
            metal = clamp(metal + (m_mb.x - m_mb.w), 0.0, 1.0);
        }

        // Compute 3D Cluster Grid address ONCE for both Clustered Decals (512) & Clustered Lights (1,024)!
        bool use_cluster = (cluster_cfg.y > 0.5);
        uint c_base = 0u;
        if (use_cluster) {
            vec2 c_ndc = v_curr_clip.xy / max(abs(v_curr_clip.w), 0.0001) - jitter_info.xy;
            int cx = clamp(int((c_ndc.x * 0.5 + 0.5) * 16.0), 0, 15);
            int cy = clamp(int((c_ndc.y * 0.5 + 0.5) * 9.0), 0, 8);
            float zn = max(0.05, cam_fwd_z.w);
            float zf = max(zn + 1.0, cluster_cfg.x);
            float zv = clamp(dot(v_world - eye_pos.xyz, cam_fwd_z.xyz), zn, zf);
            float lz = log(zv / zn) / max(0.001, log(zf / zn));
            int cz = clamp(int(lz * 24.0), 0, 23);
            c_base = uint((cz * 9 + cy) * 16 + cx) * 96u;
        }

        // World-space Clustered Decal Projection (bullet craters, blast scorch, oil stains — up to 512 decals)
        int dcount = min(int(decal_info.x + 0.5), 512);
        int d_iter = (use_cluster && dcount > 0) ? int(min(cluster_data[c_base + 64u], 31u)) : dcount;
        float decal_vis = 0.0;
        for (int dk_i = 0; dk_i < d_iter; dk_i++) {
            int di = use_cluster ? int(cluster_data[c_base + 65u + uint(dk_i)]) : dk_i;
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
                float hole = 1.0 - smoothstep(0.16, 0.42, r + (n_edge - 0.5) * 0.18);
                float halo = (1.0 - smoothstep(0.35, 0.95, r)) * (1.0 - hole);
                albedo = mix(albedo, vec3(0.03, 0.03, 0.03), hole * 0.92);
                albedo = mix(albedo, albedo * 0.62 + vec3(0.18, 0.17, 0.15), halo * 0.55);
                rough = mix(rough, 0.96, max(hole, halo * 0.5));
                decal_vis = max(decal_vis, max(hole, halo));
            } else if (dk < 1.5) {
                // Deep charred blast scorch crater + subtle smoldering hot ember cracks at core!
                float scorch = (1.0 - smoothstep(0.08, 1.0, r + (n_edge - 0.5) * 0.34)) * smoothstep(0.22, 0.60, align);
                float ember_c = (1.0 - smoothstep(0.04, 0.36, r)) * smoothstep(0.66, 0.88, n_edge) * smoothstep(0.35, 0.70, align);
                albedo = mix(albedo, vec3(0.014, 0.012, 0.011), scorch * 0.94);
                emissive_hdr += vec3(3.4, 0.72, 0.08) * ember_c;
                rough = mix(rough, 0.98, scorch * 0.9);
                decal_vis = max(decal_vis, scorch);
            } else {
                float stain = 1.0 - smoothstep(0.20, 1.0, r + (n_edge - 0.5) * 0.25);
                albedo *= (1.0 - stain * 0.58);
                rough = mix(rough, 0.10, stain * 0.78);
                clearcoat = max(clearcoat, stain * 0.7);
                decal_vis = max(decal_vis, stain);
            }
        }

        // Global weather wetness (rain slicks metal/stone/concrete; NEVER overrides proc_id 16 road shoulder or bark/foliage/paint/glass!)
        if (global_wet > 0.01 && proc_id != 7 && proc_id != 9 && proc_id != 16 && proc_id != 17 && proc_id != 21 && proc_id != 23 && proc_id != 27 && proc_id != 29 && proc_id != 30 && !(proc_id >= 32 && proc_id <= 34)) {
            float exp_wet = global_wet * m_sss.z * (0.35 + 0.65 * clamp(N0.y * 0.5 + 0.5, 0.0, 1.0));
            albedo *= mix(1.0, 0.72, exp_wet);
            if (proc_id == 14 || proc_id == 22) {
                float min_t_r = (proc_id == 22) ? 0.72 : mix(0.48, 0.03, puddle_mask);
                rough = mix(rough, max(min_t_r, rough * mix(0.72, 0.25, puddle_mask)), exp_wet);
            } else if (proc_id == 12) {
                rough = mix(rough, max(0.56, rough * 0.72), exp_wet);
                clearcoat = max(clearcoat, exp_wet * 0.12);
            } else {
                rough = min(rough, mix(rough, max(0.12, rough * 0.42), exp_wet));
                clearcoat = max(clearcoat, exp_wet * 0.55);
            }
        }

        // Structural damage charring & crisp fracture dust/soot (no low-res camo blotches!)
        if (proc_id != 14 && damage > 0.01) {
            float soot_n = fbm2(sample_p.xy * 1.8 + sample_p.z * 1.3) * 0.6 + noise3(sample_p * 14.0) * 0.4;
            float micro_c = smoothstep(0.66 - damage * 0.18, 0.78 - damage * 0.14, noise3(sample_p * 18.0));
            float soot_m = clamp(damage * (0.45 + 0.55 * soot_n), 0.0, 0.88);
            albedo = mix(albedo, vec3(0.055, 0.052, 0.050), soot_m * 0.78);
            albedo = mix(albedo, vec3(0.24, 0.22, 0.20), micro_c * damage * 0.32);
            baked_ao *= (1.0 - micro_c * damage * 0.45);
            rough = clamp(rough + damage * 0.22, 0.18, 0.98);
            metal = clamp(metal * (1.0 - damage * 0.65), 0.0, 1.0);
        }

        // Compute final shading normal (GPU-Baked Mipmapped Normal Map OR Procedural Relief + Water/Puddle Ripples + Specular AA)
        float cam_dist = length(eye_pos.xyz - v_world);
        float bump_fade = (proc_id == 14 || proc_id == 22) ? (1.0 - smoothstep(28.0, 88.0, cam_dist))
                                                           : (1.0 - smoothstep(45.0, 120.0, cam_dist));
        vec3 N = N0;
        if (m_tex.y >= 0.0) {
            vec3 nm = texture(tex_array, vec3(uv_tex, m_tex.y)).xyz * 2.0 - 1.0;
            nm.xy *= (0.5 + bump_str * 10.0) * bump_fade;
            N = normalize(TBN * nm);
        } else if (use_baked_nrm) {
            vec3 nm = baked_ts_nrm;
            nm.xy *= bump_fade;
            N = normalize(TBN * nm);
        } else {
            N = perturb_normal(N0, sample_p, v_local, uv_tex, proc_id, damage, bump_str * bump_fade);
        }
        if (proc_id == 23) {
            // Animated multi-wave clear water surface ripples!
            float w1 = sin(v_world.x * 3.8 + time_sec * 2.2) * cos(v_world.z * 4.2 - time_sec * 1.9);
            float w2 = sin((v_world.x + v_world.z) * 8.5 - time_sec * 3.4) * 0.5;
            N = normalize(vec3((w1 + w2) * 0.025, 1.0, (w2 - w1) * 0.025));
        } else if (puddle_mask > 0.03) {
            float rip = sin(v_world.x * 11.5 + time_sec * 3.0) * cos(v_world.z * 11.5 - time_sec * 2.6);
            float r_amp = (weather == 1) ? 0.0065 : 0.0028;
            vec3 flat_n = normalize(vec3(rip * r_amp, 1.0, -rip * r_amp));
            // Keep subtle crushed-granite micro-texture showing through shallow wet tarmac puddles (kills smooth headlight blobs!)
            N = normalize(mix(N, flat_n, clamp(puddle_mask * 0.74, 0.0, 0.82)));
        }

        // Evaluate derivatives before selecting the material's AA model.
        vec4 grad_sq = surface_gradients(v_normal, sample_p, v_curr_clip.w);
        vec3 map_dx = dFdx(N);
        vec3 map_dy = dFdy(N);
        float n_var = dot(map_dx, map_dx) + dot(map_dy, map_dy);
        if (m_tex.y < 0.0 && !use_baked_nrm && proc_id != 23 && puddle_mask <= 0.03) {
            // Procedural relief is sampled in object/world units. Estimate
            // its angular variance locally, avoiding derivatives of divergent
            // heightfield branches in uncovered helper lanes. Independent
            // neighboring slopes contribute twice their variance per axis.
            float eps = (proc_id == 14) ? 0.042 : 0.014;
            vec3 slope = N - N0;
            float footprint = min(1.0, grad_sq.z / (eps * eps))
                            + min(1.0, grad_sq.w / (eps * eps));
            n_var = grad_sq.x + grad_sq.y + 2.0 * dot(slope, slope) * footprint;
        }
        n_var = clamp(n_var, 0.0, 0.45);
        float min_r = (proc_id == 7 || proc_id == 17 || proc_id == 23 || proc_id == 28 || proc_id == 29 || proc_id == 30 || puddle_mask > 0.25) ? 0.02 : 0.14;
        float aa_k  = (proc_id == 7 || proc_id == 17 || proc_id == 29 || proc_id == 30) ? 0.14 : 0.48;
        rough = clamp(sqrt(rough * rough + n_var * aa_k), min_r, 0.98);

        // Compute true per-pixel screen-space velocity (curr_uv - prev_uv, unjittered!)
        vec2 curr_ndc = v_curr_clip.xy / max(abs(v_curr_clip.w), 0.0001) - jitter_info.xy;
        vec2 prev_ndc = v_prev_clip.xy / max(abs(v_prev_clip.w), 0.0001) - jitter_info.zw;
        vec2 vel = vec2((curr_ndc.x - prev_ndc.x) * 0.5, -(curr_ndc.y - prev_ndc.y) * 0.5);

        // Always write G-Buffer MRT targets 1..3 cleanly!
        out_norm_rough   = vec4(N, rough);
        out_albedo_metal = vec4(albedo, metal);
        out_vel_extra    = vec4(vel, clamp(clearcoat, 0.0, 1.0), baked_ao);

        // Direct 3-Cascade PCSS Sun Shadow (uses GEOMETRIC normal N0; grass tufts use 0.0 lift to stay cleanly shadowed!)
        float sh_nrm_scale = (!is_custom && proc_id == 9) ? 0.0 : 1.0;
        float shadow = sample_csm3(v_world, N0, L, sh_nrm_scale);

        // Diagnostic overrides (pass directly into out_hdr)
        if (dbg == 3) { out_hdr = vec4(vec3(shadow), 1.0); return; }
        if (dbg == 7) { out_hdr = vec4(mix(albedo * 0.25, vec3(1.2, 0.35, 0.12), decal_vis), 1.0); return; }

        // Weather-calibrated direct sunlight radiance (high cinematic key-to-sky contrast!)
        float golden = clamp(1.0 - (clamp(L.y, 0.08, 1.0) - 0.14) * 1.5, 0.0, 1.0);
        vec3 sun_col = mix(vec3(5.4, 4.9, 4.2), vec3(6.2, 3.8, 2.0), golden);
        if (weather == 1) sun_col = vec3(0.95, 1.12, 1.30) + vec3(4.2, 4.8, 6.0) * lightning;
        else if (weather == 2) sun_col = vec3(2.2, 0.68, 0.26);
        else if (weather == 3) sun_col = vec3(4.5, 4.4, 4.1);
        else if (weather == 4) sun_col = vec3(6.8, 5.8, 4.4);
        else if (weather == 5) sun_col = vec3(3.6, 3.5, 3.3);
        sun_col *= max(decal_info.y, 0.2);

        vec3 color = eval_principled_brdf(N, V, L, albedo, rough, metal, clearcoat, coat_rough, sheen, sun_col * shadow);

        // UE5.5 Substrate Optical Specular Lobes (proc_id 133 Thin-Film / 134 Anisotropic GGX / 135 Micro-Flake Glint)
        if (proc_id == 133) {
            vec3 H_tf = normalize(V + L);
            float nh_tf = max(dot(N, H_tf), 0.0);
            float vh_tf = clamp(dot(V, H_tf), 0.0, 1.0);
            vec3 irid = 0.5 + 0.5 * cos((1.0 - vh_tf) * 14.0 * vec3(1.0, 1.22, 1.48) + vec3(0.0, 2.094, 4.188));
            float spec_tf = pow(nh_tf, 48.0) * max(dot(N, L), 0.0);
            color += irid * sun_col * shadow * spec_tf * 1.45;
        } else if (proc_id == 134) {
            vec3 H_an = normalize(V + L);
            float nl_an = max(dot(N, L), 0.0);
            float nv_an = max(dot(N, V), 0.001);
            float nh_an = max(dot(N, H_an), 0.0);
            float ht_an = dot(H_an, T0);
            float hb_an = dot(H_an, B0);
            float ax = clamp(rough * 1.85, 0.08, 0.98);
            float ay = clamp(rough * 0.24, 0.03, 0.65);
            float denom = (ht_an * ht_an) / (ax * ax) + (hb_an * hb_an) / (ay * ay) + nh_an * nh_an;
            float d_aniso = 1.0 / max(3.14159265 * ax * ay * denom * denom, 0.001);
            vec3 f0_an = mix(vec3(0.04), albedo, metal);
            vec3 f_an = f0_an + (1.0 - f0_an) * pow(1.0 - max(dot(H_an, V), 0.0), 5.0);
            float g_an = 0.25 / max(nl_an * nv_an + 0.25, 0.01);
            color += d_aniso * f_an * g_an * sun_col * shadow * nl_an * 0.55;
        } else if (proc_id == 135) {
            vec3 fl_cell = floor(v_world * 85.0);
            float h1 = hash21(fl_cell.xy + fl_cell.z * 19.3);
            float h2 = hash21(fl_cell.yz + fl_cell.x * 31.7);
            float h3 = hash21(fl_cell.zx + fl_cell.y * 47.1);
            vec3 fl_n = normalize(N + T0 * ((h1 - 0.5) * 0.65) + B0 * ((h2 - 0.5) * 0.65));
            vec3 H_fl = normalize(V + L);
            float glint = pow(max(dot(fl_n, H_fl), 0.0), 96.0) * smoothstep(0.62, 0.96, h3);
            color += mix(vec3(1.0), albedo * 1.6, 0.5) * sun_col * shadow * glint * 3.8;
        }

        // Wrapped + Two-Sided Backlit Subsurface Scattering (SSS) for porous pine/oak/fern foliage & stylized characters!
        if (sss_str > 0.01) {
            float wrap_l = max(0.0, (dot(N, L) + 0.42) / 1.42);
            float back = pow(max(dot(-V, L), 0.0), 3.2);
            bool is_leaf = (proc_id == 9 || (proc_id >= 32 && proc_id <= 34));
            vec3 sss_tint = is_leaf ? (albedo * vec3(0.95, 1.32, 0.58)) : (albedo * vec3(1.25, 0.85, 0.70));
            float back_w = (proc_id == 32) ? 0.14 : (is_leaf ? 0.32 : 0.32);
            float sh_sss = is_leaf ? (0.06 + 0.94 * shadow) : (0.22 + 0.78 * shadow);
            color += sss_tint * sun_col * (back * sss_str * back_w + wrap_l * sss_str * 0.14) * sh_sss;
        }

        // 3D Clustered Forward+ Lighting (up to 1,024 dynamic point & spot lights via 16x9x24 compute grid!)
        int lcount = min(int(weather_info.w + 0.5), 1024);
        int spot_sh_idx = int(decal_info.w + 0.5);
        int iter_n = (use_cluster && lcount > 0) ? int(min(cluster_data[c_base], 63u)) : lcount;
        for (int k = 0; k < iter_n; k++) {
            int i = use_cluster ? int(cluster_data[c_base + 1u + uint(k)]) : k;
            vec4 l_pr = light_data[i * 3 + 0];
            float r = max(l_pr.w, 1.0);
            vec3 to_l = l_pr.xyz - v_world;
            float d2 = dot(to_l, to_l);
            if (d2 >= r * r) continue;
            vec4 l_ck = light_data[i * 3 + 1];
            float lkind = l_ck.w;
            if (lkind < 0.5) continue;
            float d = sqrt(d2);
            vec3 ld = to_l / max(d, 0.001);
            float att = pow(1.0 - d / r, 1.75) / (1.0 + d2 * ((lkind > 1.5) ? 0.016 : 0.065));
            if (lkind > 1.5) {
                vec4 l_dc = light_data[i * 3 + 2];
                float cone = smoothstep(l_dc.w, min(0.985, l_dc.w + 0.22), dot(-ld, normalize(l_dc.xyz)));
                if (cone <= 0.001) continue;
                att *= cone;
                if (att > 0.001 && i == spot_sh_idx) {
                    att *= sample_spot_shadow(v_world, N0);
                }
            }
            if (att > 0.001) {
                color += eval_principled_brdf(N, V, ld, albedo, rough, metal, clearcoat, coat_rough, sheen, l_ck.rgb * att);
            }
        }

        color += emissive_hdr;
        out_hdr = vec4(color, 1.0);
    }
""";

// --- 4. Dedicated Transparent / Refractive Water & Glass Pass ---
let TRANS_FS = """
    layout(location = 0) in vec3 v_world;
    layout(location = 1) in vec3 v_normal;
    layout(location = 2) in vec4 v_tangent;
    layout(location = 3) in vec4 v_color;
    layout(location = 4) in vec4 v_mat;
    layout(location = 5) in vec4 v_uv_matid;
    layout(location = 6) in vec3 v_local;
    layout(location = 7) in vec3 v_obj_pos;
    layout(location = 8) in vec4 v_curr_clip;
    layout(location = 9) in vec4 v_prev_clip;

    layout(location = 0) out vec4 out_hdr;

    layout(set = 2, binding = 0) uniform sampler2D opaque_hdr;
    layout(set = 2, binding = 1) uniform sampler2D opaque_depth;
    layout(set = 2, binding = 2) uniform samplerCube prefilter_cube;
    layout(set = 2, binding = 3) uniform sampler2DArray decal_array;
    layout(set = 2, binding = 4) readonly buffer MaterialTable {
        vec4 mat_data[];
    };

    layout(set = 3, binding = 0) uniform TransUBO {
        vec4 eye_pos;   // xyz: eye, w: time_sec
        vec4 sun_dir;   // xyz: sun, w: near_z
        vec4 screen_sz; // x: 1/w, y: 1/h, z: far_z, w: sun_intensity
    };

    float lin_depth(float d, float n, float f) {
        return (d >= 0.9999) ? f : (n * f) / max(f - d * (f - n), 0.0001);
    }

    void main() {
        vec3 N = normalize(v_normal);
        vec3 V = normalize(eye_pos.xyz - v_world);
        if (dot(N, V) < 0.0) N = -N;
        vec3 L = normalize(sun_dir.xyz);
        float t = eye_pos.w;
        int mat_id = clamp(int(v_uv_matid.z + 0.5), 0, 255);
        int m_idx = mat_id * 6;
        vec4 m_ar = mat_data[m_idx + 0];
        vec4 m_sss = mat_data[m_idx + 2];
        vec4 m_et = mat_data[m_idx + 4];
        vec4 m_tex = mat_data[m_idx + 5];
        int proc_id = int(m_sss.w + 0.5);

        if (proc_id == 23) {
            // 4-Octave Capillary Wave + Per-Jet Concentric Impact Ripple Surface Normals!
            float w1 = sin(v_world.x * 4.8 + v_world.z * 1.9 + t * 2.2) * cos(v_world.z * 5.4 - t * 1.8);
            float w2 = sin((v_world.x - v_world.z) * 10.5 + t * 3.4) * 0.52;
            float w3 = cos((v_world.x * 1.3 + v_world.z * 0.9) * 19.0 - t * 4.6) * 0.28;
            float w4 = sin((v_world.x * 0.7 - v_world.z * 1.4) * 33.0 + t * 5.5) * 0.14;
            float r_w = length(v_world.xz);
            float ang_w = atan(v_world.z, v_world.x);
            float sec_w = floor((ang_w + 0.392699) / 0.785398) * 0.785398;
            vec2 j_rel = v_world.xz - vec2(cos(sec_w), sin(sec_w)) * 1.32;
            float j_d = length(j_rel);
            vec2 j_dir = (j_d > 0.005) ? (j_rel / j_d) : vec2(1.0, 0.0);
            float on_basin = 1.0 - smoothstep(0.02, 0.22, abs(v_world.y - 0.60));
            float j_rip = cos(j_d * 42.0 - t * 11.0) * exp(-j_d * 3.4) * on_basin * 0.16;
            vec2 r_dir = (r_w > 0.01) ? (v_world.xz / r_w) : vec2(1.0, 0.0);
            float c_rip = cos(r_w * 26.0 - t * 7.2) * exp(-abs(r_w - 0.55) * 1.8) * on_basin * 0.06;
            N = normalize(N + vec3((w1 + w2 + w3 + w4) * 0.042 + j_dir.x * j_rip + r_dir.x * c_rip,
                                   0.0,
                                   (w2 - w1 + w3 - w4) * 0.042 + j_dir.y * j_rip + r_dir.y * c_rip));
        }

        vec2 suv = gl_FragCoord.xy * screen_sz.xy;
        float NdotV = max(dot(N, V), 0.001);
        float ior = clamp(m_tex.w, 1.05, 2.2);
        float f0 = pow((ior - 1.0) / (ior + 1.0), 2.0);
        float fresnel = f0 + (1.0 - f0) * pow(1.0 - NdotV, 5.0);

        // Screen-space Snell refraction offset + Beer-Lambert depth absorption + dual-layer optical caustics!
        vec2 refract_off = N.xz * ((proc_id == 23) ? 0.030 : 0.010);
        vec2 ruv = clamp(suv + refract_off, vec2(0.002), vec2(0.998));
        float bg_z = lin_depth(textureLod(opaque_depth, ruv, 0.0).r, sun_dir.w, screen_sz.z);
        float fg_z = lin_depth(gl_FragCoord.z, sun_dir.w, screen_sz.z);
        float thick = clamp(bg_z - fg_z, 0.0, 4.0);
        vec3 bg_col = textureLod(opaque_hdr, ruv, 0.0).rgb;

        vec3 tint = pow(clamp(v_color.rgb, vec3(0.0), vec3(1.0)), vec3(2.2)) * m_ar.rgb;
        vec3 refracted = bg_col;
        float top_foam = 0.0;
        bool is_spray = (proc_id == 23) && (m_ar.r > 0.45);
        if (proc_id == 23 && is_spray) {
            // Aerated Sparkling White-Water Fountain Streams & Frothy Droplet Breakup (ZERO rigid solid tubes!)
            float turb_u = v_uv_matid.x * 26.0 + sin(v_uv_matid.y * 16.0 - t * 18.0) * 2.6;
            float flow1 = 0.5 + 0.5 * sin(turb_u + v_uv_matid.y * 9.0 - t * 22.0);
            float flow2 = 0.5 + 0.5 * cos(v_world.x * 42.0 - v_world.z * 39.0 + v_world.y * 28.0 - t * 26.0);
            float drops = pow(clamp(0.5 + 0.5 * sin(v_world.y * 62.0 + v_uv_matid.x * 38.0 - t * 32.0), 0.0, 1.0), 2.2);
            float streak = pow(clamp(flow1 * 0.52 + flow2 * 0.48, 0.0, 1.0), 1.35);
            float splash_crown = 1.0 - smoothstep(0.60, 0.88, v_world.y);
            float glint_sp = pow(clamp(flow1 * flow2 + drops * 0.45, 0.0, 1.0), 3.0) * 11.0;
            float edge_rim = pow(1.0 - clamp(NdotV, 0.0, 1.0), 1.35);
            vec3 crystal_bg = bg_col * vec3(0.90, 0.99, 1.05) + vec3(0.42, 0.62, 0.72);
            vec3 frothy_white = vec3(3.45, 3.70, 3.95) + vec3(glint_sp);
            float foam_mix = clamp(0.42 + streak * 0.52 + drops * 0.45 + splash_crown * 0.72, 0.38, 1.0);
            refracted = mix(crystal_bg, frothy_white, foam_mix);
            vec3 R_s = reflect(-V, N);
            vec3 env_s = textureLod(prefilter_cube, R_s, 0.0).rgb * 1.25;
            vec3 H_s = normalize(V + L);
            float spec_s = pow(max(dot(N, H_s), 0.0), 110.0) * 13.0 * screen_sz.w;
            vec3 col_s = mix(refracted, env_s, clamp(fresnel * 0.22 + 0.04, 0.04, 0.26)) + vec3(spec_s);
            float a_s = clamp(streak * 0.68 + drops * 0.52 + edge_rim * 0.16 + splash_crown * 0.70, 0.0, 0.96);
            if (a_s < 0.22) discard;
            out_hdr = vec4(col_s, a_s);
            return;
        } else if (proc_id == 23) {
            // Physically Optical Clear Mediterranean Fountain Pool:
            // Beer-Lambert turquoise depth absorption + refracted natural stone basin + dual-layer optical caustics + Fresnel sky/arch reflection!
            vec3 absorb = exp(-max(thick, 0.16) * vec3(0.42, 0.13, 0.075));
            // Crisp dual-octave optical caustic network projected onto submerged floor (zero flat checkerboard grid!)
            vec2 wp = v_world.xz + N.xz * 0.45;
            float ca1 = abs(sin(wp.x * 7.8 + sin(wp.y * 6.4 + t * 2.1) * 1.45) + cos(wp.y * 8.4 - cos(wp.x * 7.2 - t * 1.8) * 1.45));
            float ca2 = abs(sin((wp.x - wp.y) * 11.2 - t * 2.6) + cos((wp.x + wp.y) * 10.6 + t * 2.2));
            float net1 = pow(clamp(1.0 - ca1 * 0.48, 0.0, 1.0), 3.2);
            float net2 = pow(clamp(1.0 - ca2 * 0.52, 0.0, 1.0), 3.6);
            float caust = (net1 * 0.65 + net2 * 0.55) * exp(-thick * 0.35);

            // Subtle aged natural Italian slate & travertine basin floor (fine muted stonework, NOT loud neon grid!)
            float r_p = length(v_world.xz);
            float ang_p = atan(v_world.z, v_world.x);
            vec2 st_uv = wp * 4.8;
            vec2 st_c = floor(st_uv);
            vec2 st_f = abs(fract(st_uv) - 0.5);
            float st_joint = 1.0 - smoothstep(0.43, 0.48, max(st_f.x, st_f.y));
            float st_h = fract(sin(dot(st_c, vec2(127.1, 311.7))) * 43758.5453);
            vec3 basin_stone = mix(vec3(0.07, 0.20, 0.24), vec3(0.14, 0.32, 0.36), st_h);
            basin_stone = mix(vec3(0.04, 0.10, 0.13), basin_stone, st_joint);
            // Tiny realistic sunlit bronze/gold coin glints (~1.4cm, subtle, never giant yellow circles!)
            vec2 cg = wp * 6.5;
            vec2 cc = floor(cg);
            float ch = fract(sin(dot(cc, vec2(269.5, 183.3))) * 43758.5453);
            vec2 coff = vec2(fract(ch * 13.7) - 0.5, fract(ch * 29.3) - 0.5) * 0.40;
            float coin_m = (ch > 0.86 && r_p > 0.65 && r_p < 1.75) ? (1.0 - smoothstep(0.055, 0.085, length(fract(cg) - 0.5 - coff))) : 0.0;
            basin_stone = mix(basin_stone, vec3(1.45, 1.12, 0.40), coin_m * 0.82);

            // Organic frothy splash-impact foam & aerated bubble rings around all 8 fountain jets (r=1.34m!)
            float sector_a = floor((ang_p + 0.392699) / 0.785398) * 0.785398;
            vec2 jet_pt = vec2(cos(sector_a), sin(sector_a)) * 1.34;
            float turb = (sin(v_world.x * 15.0 + cos(v_world.z * 13.0 + t * 1.4) * 2.1) * cos(v_world.z * 16.0 - sin(v_world.x * 14.0 - t) * 1.9)) * 0.075;
            float d_jet = length(v_world.xz - jet_pt) + turb;
            float bub_raw = 0.5 + 0.28 * sin(v_world.x * 42.0 + cos(v_world.z * 38.0 + t * 2.2) * 2.4)
                          + 0.22 * cos(v_world.z * 56.0 - sin(v_world.x * 50.0 - t * 1.9) * 2.1);
            float bub = smoothstep(0.16, 0.68, bub_raw);
            float splash_core = exp(-d_jet * d_jet * 28.0) * (1.25 + 0.95 * bub);
            float lace_ring = exp(-pow(abs(d_jet - 0.36), 2.0) * 140.0) * 1.05 * bub;
            float mist_halo = exp(-d_jet * d_jet * 7.5) * 0.55 * bub;
            float on_pool = 1.0 - smoothstep(0.02, 0.24, abs(v_world.y - 0.60));
            top_foam = clamp((splash_core + lace_ring + mist_halo) * on_pool, 0.0, 0.98);

            vec3 under_lit = mix(bg_col, basin_stone, 0.58) * (0.95 + 2.85 * caust);
            refracted = under_lit * absorb + vec3(0.85, 1.28, 1.38) * caust * 1.55;
        } else {
            // Physical Compound-Curved Crystal-Clear Dark-Smoked Laminated Automotive Glass!
            // High-contrast crisp sky/tree Fresnel reflections (ZERO cloudy frosted milkiness!) + clear dark cabin depth!
            vec3 N_g = normalize(N + vec3(clamp(v_local.x * 0.14, -0.12, 0.12), 0.0, clamp(v_local.z * 0.10, -0.08, 0.08)));
            float nv_g = max(dot(N_g, V), 0.001);
            float f_g = f0 + (1.0 - f0) * pow(1.0 - nv_g, 5.0);
            vec3 R_g = reflect(-V, N_g);
            vec3 env_raw = max(textureLod(prefilter_cube, R_g, 0.0).rgb, vec3(0.0));
            // Contrast-shaped crisp specular reflection (dark forest trees reflect deep black, bright sky breaks glint cleanly!)
            vec3 env_g = min(pow(env_raw, vec3(1.38)) * 0.72, vec3(2.4));
            vec3 H_g = normalize(V + L);
            float spec_g = min(pow(max(dot(N_g, H_g), 0.0), 420.0) * 3.8 * screen_sz.w, 3.2);
            float trans_amt = clamp(m_et.w, 0.15, 0.85);
            float refl_w = clamp(0.03 + f_g * 0.72, 0.03, 0.75);
            float vis_t = clamp((1.0 - refl_w) * trans_amt * 0.78, 0.18, 0.72);
            vec3 tint_body = vec3(0.003, 0.005, 0.008);
            vec3 surf_add = env_g * refl_w + tint_body + vec3(spec_g) + m_et.rgb;
            float alpha_g = clamp(1.0 - vis_t, 0.24, 0.80);
            if (m_tex.x >= 100.0 && v_uv_matid.y < 0.22) {
                vec2 buv = vec2(clamp(v_uv_matid.x, 0.004, 0.996), clamp(v_uv_matid.y / 0.22, 0.004, 0.996));
                vec3 bcol = pow(texture(decal_array, vec3(buv, m_tex.x - 100.0)).rgb, vec3(2.2));
                surf_add = bcol * (0.48 + 0.62 * max(dot(N_g, L), 0.22)) + env_g * 0.08 + vec3(spec_g * 0.20);
                alpha_g = 0.99;
            }
            out_hdr = vec4(surf_add / max(alpha_g, 0.26), alpha_g);
            return;
        }

        // Crisp PMREM environment reflection (physical Fresnel!) + solar specular sparkle + TOP-LAYER splash foam!
        vec3 R = reflect(-V, N);
        vec3 env_refl = textureLod(prefilter_cube, R, m_ar.w * 1.2).rgb * 1.38;
        vec3 H = normalize(V + L);
        float spec = pow(max(dot(N, H), 0.0), is_spray ? 110.0 : 360.0) * (is_spray ? 4.8 : 9.2) * screen_sz.w;
        float refl_w = is_spray ? clamp(fresnel * 0.58 + 0.10, 0.10, 0.64)
                                : clamp(fresnel * 0.92 + 0.10, 0.10, 0.94);
        vec3 base_water = mix(refracted, env_refl, refl_w * (1.0 - top_foam * 0.92));
        vec3 final_col = mix(base_water, vec3(4.15, 4.45, 4.75), top_foam) + vec3(spec) + m_et.rgb;
        float alpha = is_spray ? clamp(0.46 + fresnel * 0.36, 0.42, 0.84)
                               : clamp(0.90 + fresnel * 0.09 + top_foam * 0.10, 0.88, 0.99);
        out_hdr = vec4(final_col, alpha);
    }
""";

// --- 4b. Real 6-Face 3D Scene Local Reflection Probe Forward Shader (captured into env_cube!) ---
let PROBE_FS = """
    layout(location = 0) in vec3 v_world;
    layout(location = 1) in vec3 v_normal;
    layout(location = 2) in vec4 v_tangent;
    layout(location = 3) in vec4 v_color;
    layout(location = 4) in vec4 v_mat;
    layout(location = 5) in vec4 v_uv_matid;
    layout(location = 6) in vec3 v_local;
    layout(location = 7) in vec3 v_obj_pos;
    layout(location = 8) in vec4 v_curr_clip;
    layout(location = 9) in vec4 v_prev_clip;

    layout(location = 0) out vec4 out_cube;

    layout(set = 2, binding = 0) uniform sampler2DArray tex_array;
    layout(set = 2, binding = 1) uniform sampler2DArray decal_array;
    layout(set = 2, binding = 2) readonly buffer MaterialTable {
        vec4 mat_data[];
    };

    layout(set = 3, binding = 0) uniform ProbeUBO {
        vec4 sun_dir;      // xyz: sun, w: sun_intensity
        vec4 probe_pos;    // xyz: probe center, w: hero exclude radius
        vec4 weather_info; // x: weather, y: fog_density, z: fog_height, w: time_sec
    };

    void main() {
        // Exclude the hero vehicle/prop surrounding the probe while keeping the ground plane (y <= 0.14) intact!
        if (probe_pos.w > 0.05 && v_world.y > 0.14 && length(v_world - probe_pos.xyz) < probe_pos.w) {
            discard;
        }
        int mat_id = clamp(int(v_uv_matid.z + 0.5), 0, 255);
        int m_idx = mat_id * 6;
        vec4 m_ar  = mat_data[m_idx + 0];
        vec4 m_mb  = mat_data[m_idx + 1];
        vec4 m_sss = mat_data[m_idx + 2];
        vec4 m_et  = mat_data[m_idx + 4];
        vec4 m_tex = mat_data[m_idx + 5];
        int proc_id = int(m_sss.w + 0.5);

        vec3 base = pow(clamp(v_color.rgb, vec3(0.0), vec3(1.0)), vec3(2.2));
        vec3 albedo = base * m_ar.rgb;
        if (v_uv_matid.w < 0.5 && (mat_id == 13 || mat_id == 15)) {
            albedo = base;
            proc_id = -1;
            m_tex.x = -1.0;
        }

        if (proc_id >= 32 && proc_id <= 34) {
            float base_l = (proc_id == 32) ? 0.0 : ((proc_id == 33) ? 3.0 : 6.0);
            vec4 fa = texture(tex_array, vec3(clamp(v_uv_matid.xy, vec2(0.0), vec2(1.0)), base_l));
            if (fa.a < 0.36) discard;
            albedo = pow(fa.rgb, vec3(2.2)) * m_ar.rgb * base;
            if (proc_id == 32) albedo *= vec3(0.18, 0.30, 0.20); // deep high-contrast PNW spruce silhouettes for crisp clearcoat reflection!
        } else if (m_tex.x >= 100.0) {
            vec3 dc = pow(texture(decal_array, vec3(clamp(v_uv_matid.xy, vec2(0.002), vec2(0.998)), m_tex.x - 100.0)).rgb, vec3(2.2));
            albedo *= dc;
        } else if (proc_id == 16) {
            albedo *= vec3(0.18, 0.19, 0.21); // wet charcoal asphalt
        } else if (proc_id == 19) {
            albedo = vec3(0.32, 0.10, 0.045) * base; // Tuscan terracotta barrel tiles
        } else if (proc_id == 20) {
            albedo *= vec3(0.62, 0.59, 0.54); // sunlit Italian cobblestones
        } else if (proc_id == 21) {
            albedo *= vec3(0.45, 0.34, 0.26); // conifer bark
        } else if (proc_id == 22) {
            albedo *= vec3(0.36, 0.44, 0.24); // mossy forest floor
        }

        vec3 N = normalize(v_normal);
        vec3 V = normalize(probe_pos.xyz - v_world);
        if (dot(N, V) < 0.0) N = -N;
        vec3 L = normalize(sun_dir.xyz);
        int weather = int(weather_info.x + 0.5);
        float sun_i = max(sun_dir.w, 0.25);

        vec3 sun_col = (weather == 3) ? vec3(1.85, 1.72, 1.50) * sun_i
                     : (weather == 4) ? vec3(3.10, 2.75, 2.20) * sun_i
                     : (weather == 2) ? vec3(2.20, 0.85, 0.38) * sun_i
                     : vec3(2.60, 2.25, 1.80) * sun_i;
        vec3 sky_amb = (weather == 3) ? vec3(0.20, 0.28, 0.34)
                     : (weather == 4) ? vec3(0.34, 0.48, 0.72)
                     : (weather == 2) ? vec3(0.12, 0.14, 0.24)
                     : vec3(0.24, 0.32, 0.46);
        vec3 gnd_amb = (weather == 3) ? vec3(0.03, 0.045, 0.03)
                     : (weather == 4) ? vec3(0.22, 0.19, 0.14)
                     : vec3(0.10, 0.09, 0.07);

        float ndotl = max(dot(N, L), 0.0);
        float wrap_sss = (m_sss.x > 0.1) ? max(0.0, dot(-N, L)) * m_sss.x * 0.28 : 0.0;
        vec3 hemi = mix(gnd_amb, sky_amb, clamp(N.y * 0.5 + 0.5, 0.0, 1.0));
        vec3 lit = albedo * (hemi + sun_col * (ndotl * 0.45 + wrap_sss)) + m_et.rgb * m_sss.y;

        // Crisp low-mist probe fog so nearby dark spruce trees reflect vividly across wet car lacquer!
        float dist = length(v_world - probe_pos.xyz);
        float fog_f = 1.0 - exp(-dist * max(weather_info.y, 0.0005) * ((weather == 3) ? 0.52 : 0.45));
        vec3 fog_c = (weather == 3) ? vec3(0.26, 0.34, 0.40)
                   : (weather == 4) ? vec3(0.46, 0.62, 0.82)
                   : vec3(0.32, 0.40, 0.52);
        lit = mix(lit, fog_c, clamp(fog_f, 0.0, 0.82));
        out_cube = vec4(clamp(lit, vec3(0.0), vec3(14.0)), 1.0);
    }
""";

// --- 5. Soft-Depth Volumetric FBM Fireballs, Sun-Lit Smoke Plumes & Shockwaves ---
let PART_VS = """
    layout(location = 0) in vec2 a_corner;
    layout(location = 1) in vec4 i_pos_size;
    layout(location = 2) in vec4 i_color;
    layout(location = 3) in vec4 i_extra;
    layout(set = 1, binding = 0) uniform PartScene {
        mat4 view_proj;
        vec4 cam_right;
        vec4 cam_up;
        vec4 sun_dir;
    };
    layout(location = 0) out vec2 v_uv;
    layout(location = 1) out vec4 v_color;
    layout(location = 2) out vec4 v_extra;
    layout(location = 3) out vec4 v_world_sz;
    void main() {
        float ang = i_extra.y * 6.283185 + i_extra.z * 0.85;
        float ca = cos(ang), sa = sin(ang);
        vec2 rc = (i_extra.x > 0.5 && i_extra.x < 1.5)
                ? a_corner
                : vec2(a_corner.x * ca - a_corner.y * sa, a_corner.x * sa + a_corner.y * ca);
        vec3 world = i_pos_size.xyz
                   + cam_right.xyz * (rc.x * i_pos_size.w)
                   + cam_up.xyz    * (rc.y * i_pos_size.w);
        v_uv = a_corner;
        v_color = i_color;
        v_extra = i_extra;
        v_world_sz = vec4(world, max(i_pos_size.w, 0.20));
        gl_Position = view_proj * vec4(world, 1.0);
    }
""";

let PART_FS = """
    layout(location = 0) in vec2 v_uv;
    layout(location = 1) in vec4 v_color;
    layout(location = 2) in vec4 v_extra;
    layout(location = 3) in vec4 v_world_sz;
    layout(location = 0) out vec4 out_col;

    layout(set = 2, binding = 0) uniform sampler2D scene_depth;
    layout(set = 3, binding = 0) uniform PartFrag {
        vec4 screen_sz; // x: 1/w, y: 1/h, z: near_z, w: far_z
        vec4 sun_cfg;   // xyz: sun_dir, w: sun_intensity
    };

    float lin_d(float d) {
        float n = screen_sz.z;
        float f = screen_sz.w;
        return (d >= 0.9999) ? f : (n * f) / max(f - d * (f - n), 0.0001);
    }

    float phash(vec2 p) {
        p = fract(p * vec2(127.1, 311.7));
        p += dot(p, p + 34.5);
        return fract(p.x * p.y);
    }
    float pnoise(vec2 p) {
        vec2 i = floor(p);
        vec2 f = fract(p);
        f = f * f * (3.0 - 2.0 * f);
        return mix(mix(phash(i), phash(i + vec2(1, 0)), f.x),
                   mix(phash(i + vec2(0, 1)), phash(i + vec2(1, 1)), f.x), f.y);
    }
    float pfbm(vec2 p) {
        float v = 0.0, a = 0.5;
        for (int i = 0; i < 4; i++) {
            v += a * pnoise(p);
            p = p * 2.12 + vec2(7.3, 19.1);
            a *= 0.5;
        }
        return v;
    }

    void main() {
        float r = length(v_uv);
        if (r > 1.0) discard;
        int kind = int(v_extra.x + 0.5);
        float seed = v_extra.y;
        float age = v_extra.z;
        float t = v_extra.w;

        // Hardware soft-particle depth fade (silky ground/wall feathering without washing out low-altitude smoke!)
        vec2 suv = clamp(gl_FragCoord.xy * screen_sz.xy, vec2(0.001), vec2(0.999));
        float scene_z = lin_d(textureLod(scene_depth, suv, 0.0).r);
        float frag_z  = lin_d(gl_FragCoord.z);
        float soft_w  = (kind == 1) ? 1.0 : smoothstep(0.0, 1.0, clamp((scene_z - frag_z) / clamp(v_world_sz.w * 0.28, 0.28, 0.85), 0.0, 1.0));
        if (soft_w < 0.005) discard;

        vec3 sun_L = normalize(sun_cfg.xyz);

        if (kind == 4) {
            // KIND_RING: turbulent broken ground-hug dirt shockwave
            float rn = pfbm(v_uv * 4.8 + vec2(seed * 17.0, t * 1.6));
            float ring = exp(-pow((r - 0.72 + (rn - 0.5) * 0.30) * 8.5, 2.0));
            float a = ring * v_color.a * (1.0 - r * 0.42) * smoothstep(0.28, 0.78, rn) * soft_w;
            if (a < 0.008) discard;
            out_col = vec4(v_color.rgb * (0.75 + 0.85 * rn), a);
            return;
        }
        if (kind == 1) {
            // KIND_SPARK (CPU + GPU compute): white-hot molten metallic spark streak with amber tail!
            float streak = exp(-v_uv.x * v_uv.x * 18.0 - v_uv.y * v_uv.y * 2.0);
            float a = streak * v_color.a;
            if (a < 0.01) discard;
            vec3 sc = mix(v_color.rgb, vec3(12.0, 8.5, 3.8), pow(streak, 2.2));
            out_col = vec4(sc * (0.90 + streak * 1.35), a);
            return;
        }
        if (kind == 0) {
            // KIND_FIRE: Fiercely eroded turbulent plasma tongues (ZERO spherical peach cotton balls!)
            vec2 warp = vec2(pfbm(v_uv * 3.4 + vec2(seed * 13.0, -t * 2.8)),
                             pfbm(v_uv * 3.4 + vec2(-seed * 9.0,  t * 3.1))) - 0.5;
            vec2 p = v_uv + warp * 0.42;
            float n1 = pfbm(p * 4.4 + vec2(seed * 19.0, -t * 3.6));
            float n2 = pfbm(p * 11.2 - vec2(seed * 11.0,  t * 5.4));
            float n  = n1 * 0.50 + n2 * 0.50;
            float radial = max(0.0, 1.0 - length(p) * 1.22);
            float shape = radial + (n - 0.50) * 0.92;
            float mask = smoothstep(0.18, 0.58, shape) * (1.0 - smoothstep(0.72, 0.98, r));
            float heat = pow(clamp(shape * 1.32 + (n2 - 0.44) * 0.52, 0.0, 1.0), 1.65) * (1.0 - age * 0.58);
            vec3 c_ember = vec3(1.45, 0.11, 0.008);
            vec3 c_flame = vec3(4.20, 0.88, 0.05);
            vec3 c_core  = vec3(7.80, 4.10, 0.85);
            vec3 col = mix(c_ember, c_flame, smoothstep(0.14, 0.52, heat));
            col = mix(col, c_core, smoothstep(0.58, 0.92, heat));
            float a = clamp(mask * v_color.a * soft_w * 0.82, 0.0, 0.88);
            if (a < 0.015) discard;
            out_col = vec4(col, a);
            return;
        }
        if (kind == 3) {
            // KIND_DUST: sunlit billowing concrete & limestone demolition dust clouds with soft depth fade!
            float dn = pfbm(v_uv * 3.6 + vec2(seed * 29.0, -age * 0.9)) * 0.58 + pfbm(v_uv * 8.4 + vec2(seed * 13.0, age * 0.6)) * 0.42;
            float shape_d = (1.0 - r * 1.04) + (dn - 0.44) * 0.98;
            float billow_d = smoothstep(0.08, 0.46, shape_d) * (1.0 - smoothstep(0.80, 1.0, r));
            vec3 nrm_d = normalize(vec3(v_uv.x * 0.78 + (dn - 0.5) * 0.88, -v_uv.y * 0.78 + (dn - 0.5) * 0.78, sqrt(max(0.10, 1.0 - r * r))));
            float sun_wrap = clamp(dot(nrm_d, sun_L) * 0.55 + 0.45, 0.0, 1.0);
            float rim_sc = pow(1.0 - clamp(nrm_d.z, 0.0, 1.0), 2.0) * 0.42;
            vec3 dust_col = v_color.rgb * mix(0.28, 2.25, sun_wrap) * vec3(1.14, 1.04, 0.90) + vec3(0.14, 0.11, 0.08) * rim_sc;
            float a = clamp(billow_d * v_color.a * soft_w * 1.18, 0.0, 0.92);
            if (a < 0.010) discard;
            out_col = vec4(dust_col, a);
            return;
        }
        // KIND_SMOKE (kind == 2): Dense Frostbite billowing charcoal-soot smoke columns with sunlit crests & fiery blast under-lit core!
        vec2 sw = vec2(pfbm(v_uv * 2.8 + vec2(seed * 15.0, -age * 0.7)),
                       pfbm(v_uv * 2.8 + vec2(-seed * 8.0,  age * 0.5))) - 0.5;
        vec2 sp = v_uv + sw * 0.24;
        float n1 = pfbm(sp * 3.6 + vec2(seed * 23.0, -age * 1.1));
        float n2 = pfbm(sp * 8.8 + vec2(seed * 7.0,   age * 0.8));
        float n  = n1 * 0.56 + n2 * 0.44;
        float shape_s = (1.0 - length(sp) * 0.98) + (n - 0.40) * 0.98;
        float billow = smoothstep(0.06, 0.40, shape_s) * (1.0 - smoothstep(0.82, 1.0, r));
        // Frostbite 3D Sculptural Volumetric Charcoal Smoke:
        // Hemisphere sky fill + sunlit/backlit silver-gold rim + warm internal fire-core transmission (ZERO pitch-black ink blobs!)
        vec3 nrm = normalize(vec3(v_uv.x * 0.85 + (n - 0.5) * 0.96, -v_uv.y * 0.85 + (n - 0.5) * 0.85, sqrt(max(0.10, 1.0 - r * r))));
        float sun_wrap = clamp(dot(nrm, sun_L) * 0.45 + 0.55, 0.0, 1.0);
        float top_hemi = clamp(-v_uv.y * 0.5 + 0.5 + (n - 0.5) * 0.45, 0.0, 1.0);
        float rim_back = pow(1.0 - clamp(nrm.z, 0.0, 1.0), 1.75) * (0.45 + 0.55 * top_hemi);
        float core_soot = smoothstep(0.18, 0.72, shape_s);
        vec3 charcoal_sh = vec3(0.042, 0.041, 0.045);
        vec3 sunlit_ash  = vec3(0.30, 0.26, 0.22);
        vec3 base_sm = mix(charcoal_sh, sunlit_ash, clamp(top_hemi * 0.58 + sun_wrap * 0.42, 0.0, 1.0)) * mix(1.0, 0.58, core_soot);
        base_sm += vec3(0.32, 0.26, 0.20) * rim_back;
        // Internal blast-core fire transmission glowing warmly through turbulent fissures of young smoke!
        float inner_tr = exp(-r * r * 2.1) * smoothstep(0.30, 0.78, n2) * max(0.0, 1.0 - age * 2.6);
        vec3 col = base_sm + vec3(3.4, 0.95, 0.14) * inner_tr;
        float a = clamp(billow * v_color.a * soft_w * 1.08, 0.0, 0.88);
        if (a < 0.010) discard;
        out_col = vec4(col, a);
    }
""";
