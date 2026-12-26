// Pure-K UE5 GPU Niagara Compute Particle Simulator (Global SDF Collision + Indirect Draw)
// + Camera-Facing / Velocity-Stretched Billboard & Ribbon Renderer.
namespace shaders_niagara;

let MAX_GPU_PARTICLES: i64 = 16384;
let VF_NX: i64             = 16;
let VF_NY: i64             = 8;
let VF_NZ: i64             = 16;
let VF_CELLS: i64          = 2048;

// GPU Niagara Compute Pass:
// Simulates up to 16,384 programmable particles with 3D divergence-free curl-noise, gravity, drag,
// 16x8x16 3D Vector Field volume steering (S3),
// AND real-time collision + elastic bounce against Software Lumen's 64x32x64 Global SDF Atlas!
// Atomically emits `IndirectDrawCmd` ([alive * 6, 1, 0, 0]) for zero-CPU-readback rendering!
let NIAGARA_SIM_CS = """
    layout(local_size_x = 64, local_size_y = 1, local_size_z = 1) in;

    layout(set = 0, binding = 0) uniform sampler2D u_sdf_atlas;
    layout(set = 0, binding = 1) readonly buffer VectorFieldBuf {
        vec4 vf_cells[]; // 16x8x16 = 2,048 3D velocity cells (xyz = force/vel, w = weight)
    };
    layout(set = 1, binding = 0) buffer NiagaraParticles {
        vec4 p_data[]; // 3 vec4s per particle: [pos.xyz, age], [vel.xyz, max_age], [color.rgba]
    };
    layout(set = 1, binding = 1) buffer NiagaraDrawCmd {
        uint draw_cmd[]; // [0]=vert_count(alive*6), [1]=1, [2]=0, [3]=0, [4]=alive_cnt, [5]=bounce_cnt
    };
    layout(set = 1, binding = 2) buffer NiagaraAliveIdx {
        uint alive_ids[];
    };
    layout(set = 2, binding = 0) uniform NiagaraSimUBO {
        vec4 origin_dt;     // xyz: emitter origin, w: dt
        vec4 params0;       // x: count, y: gravity, z: curl_strength, w: drag
        vec4 params1;       // x: bounce_rest, y: ground_y, z: init_speed, w: time_sec
        vec4 vol_origin_vs; // xyz: Lumen SDF clipmap origin, w: voxel_size (0 = disable SDF collision)
        vec4 col_start;     // rgba
        vec4 col_end;       // rgba
        vec4 vf_min_str;    // xyz: 3D Vector Field world min, w: field strength (0 = disabled)
        vec4 vf_inv_size;   // xyz: 1.0 / world size, w: tightness (0..1)
    };

    vec3 vf_cell(int x, int y, int z) {
        int cx = clamp(x, 0, 15);
        int cy = clamp(y, 0, 7);
        int cz = clamp(z, 0, 15);
        return vf_cells[uint((cz * 8 + cy) * 16 + cx)].xyz;
    }

    vec3 sample_vector_field(vec3 wp) {
        vec3 uvw = (wp - vf_min_str.xyz) * vf_inv_size.xyz;
        if (any(lessThan(uvw, vec3(0.0))) || any(greaterThan(uvw, vec3(1.0)))) return vec3(0.0);
        vec3 g = uvw * vec3(15.0, 7.0, 15.0);
        ivec3 i0 = ivec3(floor(g));
        vec3 f = fract(g);
        vec3 c000 = vf_cell(i0.x,     i0.y,     i0.z);
        vec3 c100 = vf_cell(i0.x + 1, i0.y,     i0.z);
        vec3 c010 = vf_cell(i0.x,     i0.y + 1, i0.z);
        vec3 c110 = vf_cell(i0.x + 1, i0.y + 1, i0.z);
        vec3 c001 = vf_cell(i0.x,     i0.y,     i0.z + 1);
        vec3 c101 = vf_cell(i0.x + 1, i0.y,     i0.z + 1);
        vec3 c011 = vf_cell(i0.x,     i0.y + 1, i0.z + 1);
        vec3 c111 = vf_cell(i0.x + 1, i0.y + 1, i0.z + 1);
        vec3 c00 = mix(c000, c100, f.x);
        vec3 c10 = mix(c010, c110, f.x);
        vec3 c01 = mix(c001, c101, f.x);
        vec3 c11 = mix(c011, c111, f.x);
        return mix(mix(c00, c10, f.y), mix(c01, c11, f.y), f.z);
    }

    vec2 atlas_uv_slice(vec3 uvw, int z) {
        int cz = clamp(z, 0, 63);
        int tx = cz & 7;
        int ty = cz >> 3;
        vec2 local = clamp(uvw.xy, vec2(0.5 / 64.0, 0.5 / 32.0), vec2(63.5 / 64.0, 31.5 / 32.0));
        return vec2((float(tx) + local.x) / 8.0, (float(ty) + local.y) / 8.0);
    }

    float sample_sdf(vec3 wp) {
        float vs = vol_origin_vs.w;
        if (vs <= 0.01) return 64.0;
        vec3 uvw = (wp - vol_origin_vs.xyz) / (vec3(64.0, 32.0, 64.0) * vs);
        if (any(lessThan(uvw, vec3(0.0))) || any(greaterThan(uvw, vec3(1.0)))) return 64.0;
        float zf = clamp(uvw.z * 64.0 - 0.5, 0.0, 62.999);
        int z0 = int(floor(zf));
        float fz = fract(zf);
        float d0 = textureLod(u_sdf_atlas, atlas_uv_slice(uvw, z0), 0.0).r;
        float d1 = textureLod(u_sdf_atlas, atlas_uv_slice(uvw, z0 + 1), 0.0).r;
        return mix(d0, d1, fz);
    }

    float hash1(uint x) {
        x ^= x >> 16u;
        x *= 0x7feb352du;
        x ^= x >> 15u;
        x *= 0x846ca68bu;
        x ^= x >> 16u;
        return float(x & 0x00FFFFFFu) / 16777215.0;
    }

    void main() {
        uint id = gl_GlobalInvocationID.x;
        uint count = uint(params0.x + 0.5);
        if (id >= count) return;

        uint base = id * 3u;
        vec4 pa = p_data[base + 0u];
        vec4 vm = p_data[base + 1u];
        float dt = clamp(origin_dt.w, 0.001, 0.05);

        // Respawn expired or uninitialized particles deterministically from emitter origin
        if (vm.w <= 0.01 || pa.w >= vm.w) {
            uint seed = id * 747796405u + uint(params1.w * 1000.0) * 2891336453u + 1337u;
            float a = hash1(seed) * 6.2831853;
            float sp = 0.35 + hash1(seed + 1u) * 0.65;
            float up_s = 0.55 + hash1(seed + 2u) * 0.75;
            float life = 0.8 + hash1(seed + 3u) * 1.8;
            pa = vec4(origin_dt.xyz + vec3(cos(a), 0.0, sin(a)) * 0.15, hash1(seed + 4u) * 0.15);
            vm = vec4(cos(a) * params1.z * sp, params1.z * up_s, sin(a) * params1.z * sp, life);
        } else {
            pa.w += dt;
            vec3 p = pa.xyz;
            vec3 v = vm.xyz;
            float cs = params0.z;
            vec3 curl = vec3(
                sin(p.y * 1.7 + p.z * 0.9 + params1.w) * cs,
                cos(p.z * 1.3 + p.x * 1.1) * cs * 0.4,
                cos(p.x * 1.5 - p.y * 0.8 + params1.w) * cs
            );
            v += (curl + vec3(0.0, params0.y, 0.0)) * dt;
            if (vf_min_str.w > 0.001) {
                vec3 vf = sample_vector_field(p);
                v += vf * vf_min_str.w * dt;
                float tight = clamp(vf_inv_size.w * dt * 2.5, 0.0, 0.45);
                if (dot(vf, vf) > 0.0001 && tight > 0.001) {
                    v = mix(v, vf, tight);
                }
            }
            v *= max(0.0, 1.0 - params0.w * dt);
            vec3 np = p + v * dt;

            // Ground plane bounce
            if (np.y < params1.y) {
                np.y = params1.y;
                if (v.y < -0.1) {
                    v.y = -v.y * clamp(params1.x, 0.0, 0.95);
                    v.xz *= 0.82;
                    atomicAdd(draw_cmd[5u], 1u);
                } else {
                    v.y = 0.0;
                }
            }

            // World-space Software Lumen Global SDF collision & elastic reflection!
            if (vol_origin_vs.w > 0.01) {
                float sd = sample_sdf(np);
                if (sd < 0.12) {
                    float eps = max(0.25, vol_origin_vs.w * 0.6);
                    vec3 gn = vec3(
                        sample_sdf(np + vec3(eps, 0.0, 0.0)) - sample_sdf(np - vec3(eps, 0.0, 0.0)),
                        sample_sdf(np + vec3(0.0, eps, 0.0)) - sample_sdf(np - vec3(0.0, eps, 0.0)),
                        sample_sdf(np + vec3(0.0, 0.0, eps)) - sample_sdf(np - vec3(0.0, 0.0, eps))
                    );
                    float gl = length(gn);
                    vec3 n = (gl > 0.0001) ? (gn / gl) : vec3(0.0, 1.0, 0.0);
                    np += n * (0.14 - sd);
                    float vn = dot(v, n);
                    if (vn < 0.0) {
                        v -= (1.0 + clamp(params1.x, 0.0, 0.95)) * vn * n;
                        atomicAdd(draw_cmd[5u], 1u);
                    }
                }
            }
            pa.xyz = np;
            vm.xyz = v;
        }

        float life_t = clamp(pa.w / max(0.05, vm.w), 0.0, 1.0);
        vec4 col = mix(col_start, col_end, life_t);
        p_data[base + 0u] = pa;
        p_data[base + 1u] = vm;
        p_data[base + 2u] = col;

        uint slot = atomicAdd(draw_cmd[4u], 1u);
        if (slot < 16384u) {
            alive_ids[slot] = id;
            atomicMax(draw_cmd[0u], (slot + 1u) * 6u);
            draw_cmd[1u] = 1u;
        }
    }
""";

// Zero-CPU-Readback Indirect GPU Niagara Particle Renderer (supports velocity-stretched sparks & glow billboards)
let NIAGARA_DRAW_VS = """
    layout(set = 0, binding = 0) readonly buffer NiagaraParticles { vec4 p_data[]; };
    layout(set = 0, binding = 1) readonly buffer NiagaraAliveIdx  { uint alive_ids[]; };
    layout(set = 1, binding = 0) uniform NiagaraDrawUBO {
        mat4 view_proj;
        vec4 cam_right; // xyz: right, w: size_start
        vec4 cam_up;    // xyz: up, w: size_end
    };

    layout(location = 0) out vec2 v_uv;
    layout(location = 1) out vec4 v_col;

    void main() {
        uint quad_id = uint(gl_VertexIndex) / 6u;
        uint corner  = uint(gl_VertexIndex) % 6u;
        uint pid = alive_ids[quad_id];
        vec4 pa = p_data[pid * 3u + 0u];
        vec4 vm = p_data[pid * 3u + 1u];
        vec4 col = p_data[pid * 3u + 2u];

        vec2 c_pos[6] = vec2[6](
            vec2(-1.0, -1.0), vec2( 1.0, -1.0), vec2( 1.0,  1.0),
            vec2(-1.0, -1.0), vec2( 1.0,  1.0), vec2(-1.0,  1.0)
        );
        vec2 q = c_pos[corner];
        float lt = clamp(pa.w / max(0.05, vm.w), 0.0, 1.0);
        float sz = mix(cam_right.w, abs(cam_up.w), lt);
        // Stretch along velocity: negative cam_up.w enables kinetic Ribbon / Trail mode!
        float vel_stretch = (cam_up.w < 0.0) ? 0.095 : 0.015;
        vec3 wp = pa.xyz + cam_right.xyz * (q.x * sz) + cam_up.xyz * (q.y * sz) + vm.xyz * (q.y * vel_stretch);
        gl_Position = view_proj * vec4(wp, 1.0);
        v_uv = q * 0.5 + 0.5;
        v_col = col;
    }
""";

let NIAGARA_DRAW_FS = """
    layout(location = 0) in vec2 v_uv;
    layout(location = 1) in vec4 v_col;
    layout(location = 0) out vec4 out_col;

    void main() {
        vec2 d = v_uv * 2.0 - 1.0;
        float r2 = dot(d, d);
        if (r2 > 1.0) discard;
        float soft = exp(-r2 * 2.6);
        out_col = vec4(v_col.rgb * soft * 2.4, clamp(v_col.a * soft * 1.8, 0.0, 1.0));
    }
""";
