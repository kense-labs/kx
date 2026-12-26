// Pure-K UE5 Reference GPU Compute Path Tracer (SAH Linear BVH + Iterative Stack + 3-Bounce Monte Carlo, S1).
// Compiles via GLSL -> SPIR-V -> Metal/Vulkan/D3D12 with ZERO hardware RT extension dependency!
namespace shaders_pathtrace;

let PATH_TRACE_CS = """
    layout(local_size_x = 8, local_size_y = 8, local_size_z = 1) in;

    layout(set = 0, binding = 0) uniform sampler2D u_prev_accum;
    layout(set = 0, binding = 1) readonly buffer BvhNodes {
        vec4 bvh_nodes[]; // 2 vec4s/node: [0]=bmin.xyz + left_or_first, [1]=bmax.xyz + tri_count
    };
    layout(set = 0, binding = 2) readonly buffer BvhTris {
        vec4 bvh_tris[];  // 4 vec4s/tri: [0]=v0.xyz+emit, [1]=e1.xyz+rough, [2]=e2.xyz+metal, [3]=albedo.rgb+1
    };
    layout(set = 0, binding = 3) readonly buffer TlasInsts {
        vec4 tlas_insts[]; // 7 vec4s/inst: [0]=wmin+root, [1]=wmax+ncnt, [2..4]=3x4 inv_M, [5]=tint+emit, [6]=met+rgh+0+toff
    };
    layout(rgba16f, set = 1, binding = 0) writeonly uniform image2D u_out_hdr;
    layout(set = 2, binding = 0) uniform PathTraceUBO {
        vec4 cam_fwd;     // xyz: fwd, w: tan_half_fov
        vec4 cam_right;   // xyz: right, w: aspect
        vec4 cam_up;      // xyz: up, w: max_bounces
        vec4 eye_frame;   // xyz: eye, w: accum_frame_idx (0 = reset)
        vec4 screen_cfg;  // x: w, y: h, z: node_count, w: tri_count
        vec4 sun_dir_int; // xyz: sun_dir, w: sun_intensity
        vec4 tlas_cfg;    // x: tlas_count (0 = single-level BLAS, >0 = Two-Level TLAS->BLAS)
    };

    uint pcg_next(inout uint s) {
        s = s * 747796405u + 2891336453u;
        uint w = ((s >> ((s >> 28u) + 4u)) ^ s) * 277803737u;
        return (w >> 22u) ^ w;
    }

    float rand01(inout uint s) {
        return float(pcg_next(s) & 0x00FFFFFFu) / 16777216.0;
    }

    vec3 cosine_hemisphere(vec3 n, inout uint seed) {
        float u1 = rand01(seed);
        float u2 = rand01(seed);
        float r = sqrt(u1);
        float phi = 6.2831853 * u2;
        float x = r * cos(phi);
        float y = r * sin(phi);
        float z = sqrt(max(0.0, 1.0 - u1));
        vec3 up_v = (abs(n.y) < 0.99) ? vec3(0.0, 1.0, 0.0) : vec3(1.0, 0.0, 0.0);
        vec3 t = normalize(cross(up_v, n));
        vec3 b = cross(n, t);
        return normalize(t * x + b * y + n * z);
    }

    vec3 eval_sky(vec3 rd, vec3 sun_d, float sun_i) {
        float up = clamp(rd.y * 0.5 + 0.5, 0.0, 1.0);
        vec3 sky = mix(vec3(0.68, 0.78, 0.92), vec3(0.18, 0.42, 0.85), pow(up, 0.65));
        float sun_dot = max(0.0, dot(rd, sun_d));
        sky += vec3(1.0, 0.92, 0.78) * pow(sun_dot, 96.0) * sun_i * 6.0;
        sky += vec3(0.95, 0.86, 0.72) * pow(sun_dot, 8.0) * 0.25;
        return sky;
    }

    bool hit_aabb(vec3 ro, vec3 inv_d, vec3 bmin, vec3 bmax, float t_best) {
        vec3 t0 = (bmin - ro) * inv_d;
        vec3 t1 = (bmax - ro) * inv_d;
        vec3 tmin_v = min(t0, t1);
        vec3 tmax_v = max(t0, t1);
        float tmin = max(max(tmin_v.x, tmin_v.y), tmin_v.z);
        float tmax = min(min(tmax_v.x, tmax_v.y), tmax_v.z);
        return tmax >= max(0.0001, tmin) && tmin < t_best;
    }

    bool trace_blas(vec3 ro, vec3 rd, int root_node, int node_cnt, int tri_cnt,
                    inout float out_t, out int out_tri, out vec3 out_n) {
        out_tri = -1;
        out_n = vec3(0.0, 1.0, 0.0);
        if (root_node < 0 || root_node >= node_cnt || tri_cnt <= 0) return false;

        vec3 inv_d = vec3(
            abs(rd.x) > 1.0e-6 ? 1.0 / rd.x : 1.0e6,
            abs(rd.y) > 1.0e-6 ? 1.0 / rd.y : 1.0e6,
            abs(rd.z) > 1.0e-6 ? 1.0 / rd.z : 1.0e6
        );

        int stack[32];
        int sp = 0;
        stack[sp++] = root_node;

        for (int iter = 0; iter < 512 && sp > 0; iter++) {
            int ni = stack[--sp];
            if (ni < 0 || ni >= node_cnt) continue;
            vec4 n0 = bvh_nodes[uint(ni) * 2u + 0u];
            vec4 n1 = bvh_nodes[uint(ni) * 2u + 1u];
            if (!hit_aabb(ro, inv_d, n0.xyz, n1.xyz, out_t)) continue;

            int cnt = int(n1.w + 0.5);
            int lf  = int(n0.w + 0.5);
            if (cnt > 0) {
                for (int k = 0; k < cnt; k++) {
                    int ti = lf + k;
                    if (ti < 0 || ti >= tri_cnt) continue;
                    vec3 v0 = bvh_tris[uint(ti) * 4u + 0u].xyz;
                    vec3 e1 = bvh_tris[uint(ti) * 4u + 1u].xyz;
                    vec3 e2 = bvh_tris[uint(ti) * 4u + 2u].xyz;
                    vec3 h = cross(rd, e2);
                    float a = dot(e1, h);
                    if (abs(a) < 1.0e-6) continue;
                    float f = 1.0 / a;
                    vec3 s = ro - v0;
                    float u = f * dot(s, h);
                    if (u < 0.0 || u > 1.0) continue;
                    vec3 q = cross(s, e1);
                    float v = f * dot(rd, q);
                    if (v < 0.0 || (u + v) > 1.0) continue;
                    float dist = f * dot(e2, q);
                    if (dist > 0.0005 && dist < out_t) {
                        out_t = dist;
                        out_tri = ti;
                        vec3 gn = normalize(cross(e1, e2));
                        out_n = (dot(gn, rd) < 0.0) ? gn : -gn;
                    }
                }
            } else if (sp + 2 <= 32) {
                stack[sp++] = lf + 1;
                stack[sp++] = lf;
            }
        }
        return out_tri >= 0;
    }

    bool trace_scene(vec3 ro, vec3 rd, int node_cnt, int tri_cnt, int tlas_cnt,
                     out float out_t, out int out_tri, out vec3 out_n, out int out_inst) {
        out_t = 1.0e9;
        out_tri = -1;
        out_n = vec3(0.0, 1.0, 0.0);
        out_inst = -1;
        if (tlas_cnt <= 0) {
            return trace_blas(ro, rd, 0, node_cnt, tri_cnt, out_t, out_tri, out_n);
        }
        vec3 inv_w = vec3(
            abs(rd.x) > 1.0e-6 ? 1.0 / rd.x : 1.0e6,
            abs(rd.y) > 1.0e-6 ? 1.0 / rd.y : 1.0e6,
            abs(rd.z) > 1.0e-6 ? 1.0 / rd.z : 1.0e6
        );
        int lim = min(tlas_cnt, 128);
        for (int ii = 0; ii < lim; ii++) {
            uint ib = uint(ii) * 7u;
            vec4 i0 = tlas_insts[ib + 0u];
            vec4 i1 = tlas_insts[ib + 1u];
            if (!hit_aabb(ro, inv_w, i0.xyz, i1.xyz, out_t)) continue;
            vec4 r0 = tlas_insts[ib + 2u];
            vec4 r1 = tlas_insts[ib + 3u];
            vec4 r2 = tlas_insts[ib + 4u];
            vec3 lro = vec3(dot(r0.xyz, ro) + r0.w, dot(r1.xyz, ro) + r1.w, dot(r2.xyz, ro) + r2.w);
            vec3 lrd = vec3(dot(r0.xyz, rd), dot(r1.xyz, rd), dot(r2.xyz, rd));
            int cand_tri;
            vec3 cand_n;
            if (trace_blas(lro, lrd, int(i0.w + 0.5), node_cnt, tri_cnt, out_t, cand_tri, cand_n)) {
                out_tri = cand_tri;
                // Exact world normal via inverse-transpose: transpose(M_inv_3x3) * local_n
                vec3 wn = vec3(
                    r0.x * cand_n.x + r1.x * cand_n.y + r2.x * cand_n.z,
                    r0.y * cand_n.x + r1.y * cand_n.y + r2.y * cand_n.z,
                    r0.z * cand_n.x + r1.z * cand_n.y + r2.z * cand_n.z
                );
                out_n = normalize(wn);
                out_inst = ii;
            }
        }
        return out_tri >= 0;
    }

    void main() {
        ivec2 px = ivec2(gl_GlobalInvocationID.xy);
        int w = int(screen_cfg.x + 0.5);
        int h = int(screen_cfg.y + 0.5);
        if (px.x >= w || px.y >= h) return;

        int frame_i = int(eye_frame.w + 0.5);
        int max_bounces = clamp(int(cam_up.w + 0.5), 1, 6);
        int node_cnt = int(screen_cfg.z + 0.5);
        int tri_cnt  = int(screen_cfg.w + 0.5);
        int tlas_cnt = int(tlas_cfg.x + 0.5);
        vec3 sun_d   = normalize(sun_dir_int.xyz);
        float sun_i  = max(0.5, sun_dir_int.w);

        uint seed = uint(px.x) * 1973u + uint(px.y) * 9277u + uint(frame_i + 1) * 26699u + 911u;
        vec2 jitter = vec2(rand01(seed) - 0.5, rand01(seed) - 0.5);
        vec2 uv = (vec2(px) + 0.5 + jitter) / vec2(float(w), float(h));
        vec2 ndc = vec2(uv.x * 2.0 - 1.0, 1.0 - uv.y * 2.0);

        vec3 ro = eye_frame.xyz;
        vec3 rd = normalize(cam_fwd.xyz + cam_right.xyz * (ndc.x * cam_fwd.w * cam_right.w) + cam_up.xyz * (ndc.y * cam_fwd.w));

        vec3 rad = vec3(0.0);
        vec3 throughput = vec3(1.0);

        for (int b = 0; b <= max_bounces; b++) {
            float hit_t;
            int hit_tri;
            vec3 n;
            int hit_inst;
            if (!trace_scene(ro, rd, node_cnt, tri_cnt, tlas_cnt, hit_t, hit_tri, n, hit_inst)) {
                rad += throughput * eval_sky(rd, sun_d, sun_i);
                break;
            }

            vec4 t0 = bvh_tris[uint(hit_tri) * 4u + 0u];
            vec4 t1 = bvh_tris[uint(hit_tri) * 4u + 1u];
            vec4 t2 = bvh_tris[uint(hit_tri) * 4u + 2u];
            vec4 t3 = bvh_tris[uint(hit_tri) * 4u + 3u];
            vec3 alb   = t3.rgb;
            float emit = t0.w;
            float rgh  = clamp(t1.w, 0.04, 0.99);
            float met  = clamp(t2.w, 0.0, 1.0);
            if (hit_inst >= 0) {
                uint ib = uint(hit_inst) * 7u;
                vec4 i5 = tlas_insts[ib + 5u];
                vec4 i6 = tlas_insts[ib + 6u];
                alb *= i5.rgb;
                emit += i5.w;
                if (i6.x >= 0.0) met = clamp(i6.x, 0.0, 1.0);
                if (i6.y >= 0.0) rgh = clamp(i6.y, 0.04, 0.99);
            }
            vec3 hp = ro + rd * hit_t;

            if (emit > 0.001) {
                rad += throughput * alb * emit;
            }

            // Wave 16 AB1: Soft-Shadow Cone-Jittered Sun Disc NEE (0.008 rad angular penumbra, 0 new handles!)
            vec3 sun_up = (abs(sun_d.y) < 0.98) ? vec3(0.0, 1.0, 0.0) : vec3(1.0, 0.0, 0.0);
            vec3 sun_t = normalize(cross(sun_up, sun_d));
            vec3 sun_b = cross(sun_d, sun_t);
            float sa = 6.2831853 * rand01(seed);
            float sr = 0.008 * sqrt(rand01(seed));
            vec3 sun_sample = normalize(sun_d + (sun_t * cos(sa) + sun_b * sin(sa)) * sr);
            float ndl = max(0.0, dot(n, sun_sample));
            if (ndl > 0.001) {
                float sh_t; int sh_tri; vec3 sh_n; int sh_inst;
                if (!trace_scene(hp + n * 0.002, sun_sample, node_cnt, tri_cnt, tlas_cnt, sh_t, sh_tri, sh_n, sh_inst)) {
                    rad += throughput * alb * (1.0 - met * 0.65) * vec3(1.0, 0.94, 0.84) * (sun_i * 1.8 * ndl / 3.14159265);
                }
            }

            // Bounce direction: metallic/glossy reflection vs cosine hemisphere diffuse
            vec3 diff_dir = cosine_hemisphere(n, seed);
            vec3 spec_dir = normalize(mix(reflect(rd, n), diff_dir, rgh * rgh));
            float spec_prob = clamp(0.12 + met * 0.78 + (1.0 - rgh) * 0.35, 0.05, 0.95);
            if (rand01(seed) < spec_prob && dot(spec_dir, n) > 0.001) {
                rd = spec_dir;
                throughput *= mix(vec3(0.95), alb, met);
            } else {
                rd = diff_dir;
                throughput *= alb;
            }
            ro = hp + n * 0.002;
            float max_tp = max(throughput.r, max(throughput.g, throughput.b));
            if (max_tp < 0.01) break;
            // Unbiased Russian Roulette termination after bounce 2
            if (b >= 2) {
                float p_surv = clamp(max_tp, 0.12, 0.95);
                if (rand01(seed) > p_surv) break;
                throughput /= p_surv;
            }
        }

        // Progressive unbiased temporal accumulation with single-sample firefly clamp
        rad = clamp(rad, vec3(0.0), vec3(24.0));
        vec2 uv_center = (vec2(px) + 0.5) / vec2(float(w), float(h));
        vec3 accum = rad;
        if (frame_i > 0) {
            vec3 prev = textureLod(u_prev_accum, uv_center, 0.0).rgb;
            float w_new = 1.0 / float(frame_i + 1);
            accum = mix(prev, rad, w_new);
        }
        imageStore(u_out_hdr, px, vec4(clamp(accum, vec3(0.0), vec3(64.0)), 1.0));
    }
""";
