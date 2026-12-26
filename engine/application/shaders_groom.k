// UE5-Class Groom Strand-Based Hair & Fur Shader (Marschner R + TRT Dual-Lobe Anisotropic Specular, Q1).
// Expands guide-strand endpoint pairs from SSBO into camera-facing physical ribbons on the GPU!
namespace shaders_groom;

let GROOM_HAIR_VS = """
    layout(set = 0, binding = 0) readonly buffer StrandSegs {
        vec4 seg_pts[]; // 2 vec4s per segment: [2*s] = (p0.xyz, w0), [2*s+1] = (p1.xyz, w1)
    };
    layout(set = 1, binding = 0) uniform GroomVertUBO {
        mat4 view_proj;
        vec4 eye_cnt; // xyz: eye, w: seg_count
    };

    layout(location = 0) out vec3 v_world;
    layout(location = 1) out vec3 v_tangent;
    layout(location = 2) out vec2 v_uv;

    void main() {
        int seg = gl_VertexIndex / 6;
        int c   = gl_VertexIndex - seg * 6;
        int end_i = (c == 2 || c == 3 || c == 4) ? 1 : 0;
        float side = (c == 1 || c == 2 || c == 4) ? 1.0 : -1.0;

        vec4 a = seg_pts[seg * 2 + 0];
        vec4 b = seg_pts[seg * 2 + 1];
        vec3 p = (end_i == 0) ? a.xyz : b.xyz;
        float w = (end_i == 0) ? a.w : b.w;

        vec3 tang = normalize(b.xyz - a.xyz + vec3(0.0, 0.0001, 0.0));
        vec3 view_dir = normalize(eye_cnt.xyz - p);
        vec3 right = normalize(cross(view_dir, tang) + vec3(0.0001, 0.0, 0.0));
        vec3 wp = p + right * (side * max(0.002, w));

        gl_Position = view_proj * vec4(wp, 1.0);
        v_world = wp;
        v_tangent = tang;
        v_uv = vec2(side * 0.5 + 0.5, float(end_i));
    }
""";

// Physical Marschner Dual-Lobe Hair Shading (Primary Surface Reflection R + Transmitted Internal TRT with Shift!)
let GROOM_HAIR_FS = """
    layout(location = 0) in vec3 v_world;
    layout(location = 1) in vec3 v_tangent;
    layout(location = 2) in vec2 v_uv;

    layout(location = 0) out vec4 out_hdr;

    layout(set = 3, binding = 0) uniform GroomFragUBO {
        vec4 eye_pos;   // xyz: eye, w: roughness
        vec4 sun_dir;   // xyz: sun, w: shift_r
        vec4 base_tint; // rgb: hair melanin albedo, a: scatter_str
    };

    float hair_spec_lobe(vec3 T, vec3 V, vec3 L, float shift, float exp_p) {
        vec3 H = normalize(V + L);
        float tdh = clamp(dot(T, H) + shift, -1.0, 1.0);
        float sin_th = sqrt(max(0.0, 1.0 - tdh * tdh));
        return pow(sin_th, exp_p);
    }

    void main() {
        vec3 T = normalize(v_tangent);
        vec3 V = normalize(eye_pos.xyz - v_world);
        vec3 L = normalize(sun_dir.xyz);

        // Kajiya-Kay / Marschner diffuse wrapped around hair cylinder
        float tdl = dot(T, L);
        float sin_tl = sqrt(max(0.0, 1.0 - tdl * tdl));
        vec3 diff = base_tint.rgb * (0.28 + 0.72 * sin_tl);

        // Primary R lobe (uncolored crisp sheen shifted toward root) + Secondary TRT lobe (pigment-tinted shifted toward tip)
        float r_lobe   = hair_spec_lobe(T, V, L, sun_dir.w, 64.0) * 0.55;
        float trt_lobe = hair_spec_lobe(T, V, L, -sun_dir.w * 1.5, 22.0) * 0.42;
        vec3 spec_col  = vec3(0.95, 0.92, 0.88) * r_lobe + base_tint.rgb * vec3(1.6, 1.25, 0.95) * trt_lobe;

        // Soft cylinder cross-section edge anti-aliasing
        float cyl = 1.0 - abs(v_uv.x * 2.0 - 1.0);
        vec3 hdr = (diff + spec_col * max(0.25, base_tint.a)) * (0.75 + 0.25 * cyl);
        out_hdr = vec4(hdr, 1.0);
    }
""";
