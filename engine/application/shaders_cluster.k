// 3D Clustered Forward+ Light & Decal Culling Compute Shader (16 x 9 x 24 = 3,456 frustum clusters).
// Assigns up to 1,024 dynamic point/spot lights AND up to 512 world decals to view-space frustum clusters in O(1) GPU dispatch!
namespace shaders_cluster;

let CLUSTER_X:      i64 = 16;
let CLUSTER_Y:      i64 = 9;
let CLUSTER_Z:      i64 = 24;
let CLUSTER_COUNT:  i64 = 3456; // 16 * 9 * 24
let CLUSTER_STRIDE: i64 = 96;   // [0]=lcnt (0..63), [1..63]=lights, [64]=dcnt (0..31), [65..95]=decals
let CLUSTER_UINTS:  i64 = 331776; // 3456 * 96

let CLUSTER_LIGHTS_CS = """
    layout(local_size_x = 8, local_size_y = 8, local_size_z = 1) in;

    layout(set = 0, binding = 0) readonly buffer LightList {
        vec4 light_data[]; // 3 vec4s per light (up to 1024 lights)
    };
    layout(set = 0, binding = 1) readonly buffer DecalList {
        vec4 decal_data[]; // 2 vec4s per decal (up to 512 decals)
    };
    layout(set = 1, binding = 0) buffer ClusterGrid {
        uint cluster_data[]; // 48 uints per cluster
    };
    layout(set = 2, binding = 0) uniform ClusterUBO {
        vec4 eye_pos;   // xyz: eye, w: near_z
        vec4 cam_fwd;   // xyz: fwd, w: tan_half_fov
        vec4 cam_right; // xyz: right, w: aspect
        vec4 cam_up;    // xyz: up, w: far_z
        vec4 params;    // x: light_count, y: decal_count, z: unused, w: unused
    };

    void main() {
        uint gx = gl_GlobalInvocationID.x;
        uint gy = gl_GlobalInvocationID.y;
        uint gz = gl_GlobalInvocationID.z;
        if (gx >= 16u || gy >= 9u || gz >= 24u) return;

        uint cid = (gz * 9u + gy) * 16u + gx;
        uint base = cid * 96u;

        float z_near = max(0.05, eye_pos.w);
        float z_far  = max(z_near + 1.0, cam_up.w);
        float ratio  = z_far / z_near;
        float z0 = z_near * pow(ratio, float(gz) / 24.0);
        float z1 = z_near * pow(ratio, float(gz + 1u) / 24.0);

        float tan_hf = cam_fwd.w;
        float aspect = cam_right.w;
        float nx0 = (float(gx) / 16.0) * 2.0 - 1.0;
        float nx1 = (float(gx + 1u) / 16.0) * 2.0 - 1.0;
        float ny0 = (float(gy) / 9.0) * 2.0 - 1.0;
        float ny1 = (float(gy + 1u) / 9.0) * 2.0 - 1.0;

        float hx0 = nx0 * tan_hf * aspect;
        float hx1 = nx1 * tan_hf * aspect;
        float hy0 = ny0 * tan_hf;
        float hy1 = ny1 * tan_hf;

        // Exact view-space AABB enclosing the frustum cluster cell
        vec3 bmin = vec3(min(hx0 * z0, hx0 * z1), min(hy0 * z0, hy0 * z1), z0);
        vec3 bmax = vec3(max(hx1 * z0, hx1 * z1), max(hy1 * z0, hy1 * z1), z1);

        uint lcount = min(uint(params.x + 0.5), 1024u);
        uint cnt = 0u;
        for (uint i = 0u; i < lcount; i++) {
            vec4 l_pr = light_data[i * 3u + 0u];
            vec4 l_ck = light_data[i * 3u + 1u];
            if (l_ck.w < 0.5) continue;
            float r = max(l_pr.w, 1.0);
            vec3 rel = l_pr.xyz - eye_pos.xyz;
            vec3 vp = vec3(dot(rel, cam_right.xyz), dot(rel, cam_up.xyz), dot(rel, cam_fwd.xyz));
            vec3 clamped = clamp(vp, bmin, bmax);
            vec3 diff = vp - clamped;
            if (dot(diff, diff) <= r * r) {
                if (cnt < 63u) {
                    cluster_data[base + 1u + cnt] = i;
                    cnt += 1u;
                }
            }
        }
        cluster_data[base] = cnt;

        uint dcount = min(uint(params.y + 0.5), 512u);
        uint dcnt = 0u;
        for (uint di = 0u; di < dcount; di++) {
            vec4 dp = decal_data[di * 2u + 0u];
            if (dp.w <= 0.001) continue;
            float dr = dp.w;
            vec3 rel = dp.xyz - eye_pos.xyz;
            vec3 vp = vec3(dot(rel, cam_right.xyz), dot(rel, cam_up.xyz), dot(rel, cam_fwd.xyz));
            vec3 clamped = clamp(vp, bmin, bmax);
            vec3 diff = vp - clamped;
            if (dot(diff, diff) <= dr * dr) {
                if (dcnt < 31u) {
                    cluster_data[base + 65u + dcnt] = di;
                    dcnt += 1u;
                }
            }
        }
        cluster_data[base + 64u] = dcnt;
    }
""";
