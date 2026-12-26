// UE5-Class Weighted Blended Order-Independent Transparency (McGuire-Bavoil OIT, R2).
// Renders intersecting transparent glass/shields/smoke in ANY draw order with zero sorting pop!
namespace shaders_oit;

let OIT_ACCUM_VS = """
    layout(set = 0, binding = 0) readonly buffer OitQuads {
        vec4 qdata[]; // 2 vec4s/quad: [0]=center.xyz+scale, [1]=color.rgba
    };
    layout(set = 1, binding = 0) uniform OitVertUBO {
        mat4 view_proj;
        vec4 cam_right; // xyz: right, w: quad_count
        vec4 cam_up;    // xyz: up, w: time_sec
    };

    layout(location = 0) out vec4 v_color;
    layout(location = 1) out vec2 v_uv;
    layout(location = 2) out float v_depth;

    void main() {
        int qi = gl_VertexIndex / 6;
        int c  = gl_VertexIndex - qi * 6;
        vec2 off = vec2(-1.0, -1.0);
        if (c == 1) off = vec2( 1.0, -1.0);
        else if (c == 2 || c == 3) off = vec2( 1.0,  1.0);
        else if (c == 4) off = vec2(-1.0,  1.0);
        if (c == 3) off = vec2(-1.0, -1.0);
        if (c == 4) off = vec2( 1.0,  1.0);
        if (c == 5) off = vec2(-1.0,  1.0);

        vec4 q0 = qdata[qi * 2 + 0];
        vec4 q1 = qdata[qi * 2 + 1];
        vec3 wp = q0.xyz + cam_right.xyz * (off.x * q0.w) + cam_up.xyz * (off.y * q0.w);
        vec4 cp = view_proj * vec4(wp, 1.0);
        gl_Position = cp;
        v_color = q1;
        v_uv = off * 0.5 + 0.5;
        v_depth = max(0.05, cp.w);
    }
""";

// Accumulates premultiplied depth-weighted color (MRT0) and transmittance revealage (MRT1)!
let OIT_ACCUM_FS = """
    layout(location = 0) in vec4 v_color;
    layout(location = 1) in vec2 v_uv;
    layout(location = 2) in float v_depth;

    layout(location = 0) out vec4 out_accum;
    layout(location = 1) out vec4 out_reveal;

    void main() {
        vec2 d = v_uv * 2.0 - 1.0;
        float r2 = dot(d, d);
        if (r2 > 1.0) discard;
        float edge = 1.0 - smoothstep(0.65, 1.0, r2);
        float a = clamp(v_color.a * edge, 0.02, 0.95);
        // McGuire-Bavoil depth weight function w(z, a)
        float w = clamp(pow(min(1.0, a * 10.0) + 0.01, 3.0) * 1e2 * pow(1.0 - clamp(v_depth / 80.0, 0.0, 0.99), 3.0), 0.01, 3000.0);
        out_accum  = vec4(v_color.rgb * a, a) * w;
        out_reveal = vec4(a, a, a, a);
    }
""";

// Composite OIT accum/reveal buffers cleanly onto the lit HDR target!
let OIT_RESOLVE_CS = """
    layout(local_size_x = 8, local_size_y = 8, local_size_z = 1) in;

    layout(set = 0, binding = 0) uniform sampler2D u_hdr_in;
    layout(set = 0, binding = 1) uniform sampler2D u_accum;
    layout(set = 0, binding = 2) uniform sampler2D u_reveal;
    layout(rgba16f, set = 1, binding = 0) writeonly uniform image2D u_hdr_out;
    layout(set = 2, binding = 0) uniform OitResUBO {
        vec4 dims; // x: w, y: h, zw: unused
    };

    void main() {
        ivec2 px = ivec2(gl_GlobalInvocationID.xy);
        int w = int(dims.x + 0.5);
        int h = int(dims.y + 0.5);
        if (px.x >= w || px.y >= h) return;

        vec2 uv = (vec2(px) + 0.5) / vec2(float(w), float(h));
        vec4 bg = textureLod(u_hdr_in, uv, 0.0);
        vec4 ac = textureLod(u_accum, uv, 0.0);
        float rev_sum = max(0.0, textureLod(u_reveal, uv, 0.0).r);
        if (ac.a < 0.0001) {
            imageStore(u_hdr_out, px, bg);
            return;
        }
        vec3 avg = ac.rgb / max(ac.a, 0.0001);
        float alpha = clamp(1.0 - exp(-rev_sum), 0.0, 0.96);
        imageStore(u_hdr_out, px, vec4(mix(bg.rgb, avg, alpha), bg.a));
    }
""";
