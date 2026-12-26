// Render the same bodies that agents observe. Nothing in this module steps physics.
namespace studio;

import std;
import vec;
import math;
import gfx;
import physics;
import engine.application.render3d;
import engine.application.robotics;
import engine.domain.machine;
import engine.domain.culling;
import engine.application.shaders_pbr;
import engine.application.shaders_studio;
import engine.domain.terrain;

// The optional photographic look is owned by the robot viewer. Its pipelines
// use the engine's ordinary geometry, camera, depth buffer and two shadow maps.
root struct Photo {
    surface: gfx::Pipeline = gfx::Pipeline { 0 },
    occlusion: gfx::Pipeline = gfx::Pipeline { 0 },
    backdrop: gfx::Pipeline = gfx::Pipeline { 0 },
}

let BACKDROP_FS = """
    layout(location = 0) in vec2 v_uv;
    layout(location = 0) out vec4 out_hdr;
    layout(set = 3, binding = 0) uniform Sky {
        vec4 image;
    };
    void main() {
        // A continuous photographic sweep without a false floor or horizon.
        vec2 p = (v_uv - vec2(0.47, 0.42)) * vec2(image.x, 1.5);
        float t = exp(-1.8 * dot(p,p));
        vec3 colour = mix(vec3(0.106,0.140,0.178), vec3(0.53,0.61,0.67), t);
        out_hdr = vec4(colour,1.0);
    }
""";

let SURFACE_VS = """
    layout(location = 0) out vec3 world;
    layout(location = 1) out vec3 normal;
    layout(location = 2) out vec4 colour;
    layout(location = 3) out vec4 finish;
    layout(location = 4) out vec4 near_clip;
    layout(location = 5) out vec4 far_clip;
    layout(location = 6) out vec3 local;
    layout(location = 7) out vec3 extent;
    layout(location = 8) out vec4 orientation;
    void main() {
        world = world_corner();
        normal = a_normal;
        colour = i_color;
        finish = i_material;
        near_clip = light_near_vp * vec4(world, 1.0);
        far_clip = light_far_vp * vec4(world, 1.0);
        local = a_pos;
        extent = i_half;
        orientation = i_rotation;
        gl_Position = view_proj * vec4(world, 1.0);
    }
""";

let SURFACE_FS = """
    layout(location = 0) in vec3 world;
    layout(location = 1) in vec3 normal;
    layout(location = 2) in vec4 colour;
    layout(location = 3) in vec4 finish;
    layout(location = 4) in vec4 near_clip;
    layout(location = 5) in vec4 far_clip;
    layout(location = 6) in vec3 local;
    layout(location = 7) in vec3 extent;
    layout(location = 8) in vec4 orientation;
    layout(location = 0) out vec4 out_hdr;
    layout(set = 2, binding = 0) uniform sampler2DShadow near_map;
    layout(set = 2, binding = 1) uniform sampler2DShadow far_map;
    layout(set = 3, binding = 0) uniform Light {
        vec4 sun_dir; vec4 eye_pos; vec4 style;
    };

    float soft_shadow(sampler2DShadow map, vec3 p, float width) {
        // A deterministic, area-weighted PCF kernel. Shadow depth and
        // receivers come from the same transforms as the visible bodies.
        vec2 uv = p.xy * vec2(0.5,-0.5) + 0.5;
        float result = texture(map,vec3(uv,p.z))*2.0;
        vec2 tap = vec2(1.0,0.0);
        for (int i = 0; i < 28; i++) {
            float r = (float(i)+0.5)/28.0;
            result += texture(map,vec3(uv + tap * (width*sqrt(r)),p.z)) * (1.5-r);
            tap = mat2(-0.73737,0.67549,-0.67549,-0.73737) * tap;
        }
        return result / 30.0;
    }

    float visibility() {
        vec3 p = near_clip.xyz / near_clip.w;
        float edge = max(abs(p.x),abs(p.y));
        if (edge < 0.94) return soft_shadow(near_map,p,4.5/2048.0);
        vec3 f = far_clip.xyz / far_clip.w;
        float v = max(abs(f.x),abs(f.y)) < 0.99 ? soft_shadow(far_map,f,1.1/2048.0) : 1.0;
        if (edge >= 0.99) return v;
        return mix(soft_shadow(near_map,p,4.5/2048.0),v,smoothstep(0.94,0.99,edge));
    }

    float grain(vec3 p) {
        p = fract(p * vec3(0.1031,0.1030,0.0973));
        p += dot(p,p.yzx+33.33);
        return fract((p.x+p.y)*p.z);
    }

    // A narrow normal bevel catches the edge of the light panels. The mesh,
    // silhouette, collision shape and the depth of every fragment stay fixed.
    vec3 surface_normal(int kind, vec3 metric, float pixel) {
        float radius = min(0.18 * min(extent.x,min(extent.y,extent.z)),clamp(1.9*pixel,0.004,0.012));
        vec3 n = normal;
        if (kind == 1) {
            vec3 dist = extent - abs(metric);
            n = sign(local) * max(vec3(0.0),vec3(radius) - dist);
        } else if (kind == 2) {
            float radial = length(metric.xz);
            float u = max(0.0,radius - (extent.x - radial)) / max(radial,0.0001);
            n = vec3(metric.x*u,sign(local.y)*max(0.0,radius - (extent.y-abs(metric.y))),metric.z*u);
        }
        if (dot(n,n)<1e-10) n=normal;
        vec3 t = 2.0*cross(orientation.xyz,n);
        return normalize(n + orientation.w*t + cross(orientation.xyz,t));
    }

    // Anti-aliased surface details in object space. Only the fixtures receive
    // machined edges. No object identity, mass, or task state is used here.
    float grid_line(float distance, float width, float pixel) {
        return 1.0 - smoothstep(width-pixel,width+pixel,abs(distance));
    }

    vec3 finish_coat(vec3 base, vec3 p, float pixel) {
        float px = clamp(pixel * 0.58,0.00025,0.008);
        if (colour.a > 0.91) {
            vec2 edge = abs(fract(p.xz+0.5)-0.5);
            float seam = grid_line(min(edge.x,edge.y),0.0018,px);
            float joint = grid_line(length(edge)-0.013,0.002,px);
            vec3 coating = mix(base,vec3(0.082,0.104,0.132),0.72);
            return coating*(1.0-0.21*seam-0.18*joint);
        }
        if (finish.w == 0.0) return base;
        if (finish.z == 2.0) {
            float d = length(local.xz);
            float t = abs(normal.y) > 0.9 ? d : abs(local.y);
            float ring = grid_line(t-0.78,0.041,px / max(0.01,extent.x));
            return base * (1.0-0.48*ring);
        }
        if (finish.z != 1.0) return base;
        vec2 uv = p.xy;
        vec2 half_size = extent.xy;
        if (abs(normal.y) > 0.9) { uv = p.xz; half_size = extent.xz; }
        if (abs(normal.x) > 0.9) { uv = p.yz; half_size = extent.yz; }
        if (half_size.y > half_size.x) { uv = uv.yx; half_size = half_size.yx; }
        float w = half_size.y;
        if (w < 0.037) return base;
        vec2 edge = half_size-abs(uv);
        float bevel = min(edge.x,edge.y);
        float rim = min(w*0.19,0.024);
        float inset = grid_line(bevel-rim,0.0016,px);
        vec3 pigment = base;
        if (half_size.x > w*4.0) {
            // Grooved extrusion with a satin highlight on each channel.
            float t = abs(uv.y);
            float channel = grid_line(t-0.58*w,0.045*w,px);
            float glint = grid_line(t-0.66*w,0.018*w,px);
            pigment = mix(base,base*0.23,channel)+vec3(0.052)*glint;
        } else if (w > 0.15) {
            // Recessed border on a work surface or large housing.
            pigment *= 1.0-inset*0.46;
            pigment += vec3(0.07)*grid_line(bevel-rim-0.005,0.0014,px);
        }
        if (w > 0.054) {
            float d = min(0.021,w*0.27);
            vec2 q = edge-vec2(d);
            float r = d*0.43;
            float disc = 1.0-smoothstep(r-px,r+px,length(q));
            float shade = clamp(0.56+dot(q,vec2(-0.6,0.35))/r,0.12,0.95);
            vec3 hardware = vec3(0.23,0.26,0.29)*shade;
            hardware *= 1.0-0.85*grid_line(length(q),0.43*r,px);
            pigment = mix(pigment,hardware,disc);
        }
        return pigment;
    }

    void main() {
        vec3 metric = local * extent;
        float pixel = max(length(dFdx(world)),length(dFdy(world)));
        int kind = int(finish.z + 0.5);
        bool floor_panel = colour.a > 0.91;
        vec3 N = surface_normal(kind,metric,pixel);
        vec3 V = normalize(eye_pos.xyz-world);
        vec3 L = normalize(sun_dir.xyz);
        vec3 R = reflect(-V,N);
        float NV = clamp(dot(N,V),0.0,1.0);
        float shadow = visibility();
        vec3 paint = pow(colour.rgb,vec3(2.2));
        if (style.x < 0.5 && floor_panel && local.y > 0.999) {
            vec2 uv = metric.xz * 2.0;
            vec2 fw = max(fwidth(uv), vec2(0.00001));
            vec2 delta = abs(fract(uv + 0.5) - 0.5);
            vec2 grid = (1.0 - smoothstep(vec2(0.0), fw, delta))
                      * (1.0 - smoothstep(vec2(0.08), vec2(0.32), fw));
            paint = mix(paint,vec3(0.48,0.65,0.78),0.37*max(grid.x,grid.y));
        }
        float rough = finish.x; float metal = finish.y;
        if (kind != 0) {
            paint = finish_coat(paint,metric,pixel);
            float chroma = max(colour.r,max(colour.g,colour.b))-min(colour.r,min(colour.g,colour.b));
            float satin = (1.0-smoothstep(0.08,0.25,chroma))*smoothstep(0.22,0.67,colour.g);
            rough = mix(0.43,0.28,satin);
            metal = mix(0.07,0.62,satin);
            // Object-space grain stays fixed to each moving surface.
            float speckle = grain(floor(metric*180.0))-0.5;
            paint *= 1.0 + 0.054*speckle*(1.0-smoothstep(0.003,0.012,pixel));
            if (floor_panel) {
                rough=0.75;
                metal=0.03;
            }
        }
        vec3 base = mix(vec3(0.04),paint,metal);
        float top = N.y*0.5+0.5;
        vec3 fill = mix(vec3(0.23,0.235,0.253),vec3(0.79,0.85,0.92),top);
        fill += vec3(0.43,0.455,0.50) * max(0.0,dot(N,normalize(vec3(2.7,1.77,2.8)-world)));
        vec3 key = vec3(0.97,0.93,0.88) * max(dot(N,L),0.0) * shadow;
        float pool = exp(-0.092*dot(world.xz,world.xz));
        vec3 shade = (fill * (0.53+0.29*shadow) + key) * (0.66+0.33*pool);
        // Broad softbox reflections and narrow edge strips around the set.
        float r = clamp(rough,0.05,1.0);
        float softbox = pow(max(0.0,dot(R,normalize(vec3(-1.6,3.45,2.55)-world))),12.0/(0.3+r));
        float strip = pow(max(0.0,dot(R,normalize(vec3(3.2,2.67,-1.8)-world))),29.0/(0.2+r));
        float side = pow(max(0.0,dot(R,normalize(vec3(-2.6,1.46,-1.85)-world))),9.0/(0.3+r));
        vec3 studio = vec3(0.10,0.125,0.15)+vec3(0.18,0.22,0.26)*max(0.0,R.y);
        studio += (1.0-r*0.77)*(vec3(2.4,2.3,2.1)*softbox + vec3(1.8,2.0,2.3)*strip + vec3(1.0)*side);
        vec3 panel = normalize(vec3(0.5,4.3,-2.1) - world);
        float edge = smoothstep(0.72,0.99,dot(panel,R));
        studio += vec3(0.75,0.84,0.92) * edge * (1.0-r);
        vec3 fresnel = base + (max(vec3(1.0-r),base)-base)*pow(1.0-NV,5.0);
        vec3 result = paint * (1.0-metal) * shade + fresnel*studio*(0.71+0.29*shadow);
        if (style.x < 0.5) result += paint * finish.w * 6.0;
        out_hdr = vec4(result,1.0);
    }
""";

// Local occlusion for tabletop-scale clearances. Reconstruct the normal
// from the closer neighbour on each axis to avoid bridging depth edges.
let CONTACT_FS = """
    layout(location = 0) in vec2 v_uv;
    layout(location = 0) out vec4 out_ao;
    layout(set = 2, binding = 0) uniform sampler2D depth_tex;
    layout(set = 3, binding = 0) uniform Ssao { vec4 params; };
    vec3 camera_point(vec2 uv) {
        // The half-resolution pixel falls between full-resolution texels.
        // Sample a consistent texel centre even on tilted flat surfaces.
        uv += 0.25*params.xy;
        float raw = texture(depth_tex,uv).r;
        float z = (params.z * params.w) / (params.w - raw * (params.w-params.z));
        // Robot cameras use machine::CAMERA_FOV (0.96 radians).
        vec2 plane = (uv-0.5)*2.0*tan(0.48)*vec2(params.y/params.x,1.0);
        return vec3(plane*z,z);
    }
    void main() {
        float raw = texture(depth_tex,v_uv+0.25*params.xy).r;
        if (raw >= 0.9999) { out_ao = vec4(1.0); return; }
        vec2 h = vec2(params.x,0.0);
        vec2 v = vec2(0.0,params.y);
        vec3 center = camera_point(v_uv);
        vec3 a = center - camera_point(v_uv-h);
        vec3 b = camera_point(v_uv+h) - center;
        vec3 c = center - camera_point(v_uv-v);
        vec3 d = camera_point(v_uv+v) - center;
        vec3 dx = abs(a.z) < abs(b.z) ? a : b;
        vec3 dy = abs(c.z) < abs(d.z) ? c : d;
        vec3 N = normalize(cross(dy,dx));
        float radius = clamp(0.18/(2.0*tan(0.48)*params.y*center.z),3.0,36.0);
        float angle = fract(dot(gl_FragCoord.xy,vec2(0.3247,0.7162)))*6.283185;
        vec2 tap = vec2(cos(angle),sin(angle));
        float occ = 0.0;
        for (int i=0;i<24;i++) {
            float r = 1.0 + radius * ((float(i)+0.5)/24.0);
            vec2 uv = clamp(v_uv + round(tap*r)*params.xy,vec2(0.001),vec2(0.999));
            vec3 delta = camera_point(uv)-center;
            float dist = max(0.0001,length(delta));
            occ += max(0.0,dot(N,delta)/dist-0.046)*(1.0-smoothstep(0.02,0.23,dist));
            tap = mat2(-0.73737,0.67549,-0.67549,-0.73737)*tap;
        }
        out_ao = vec4(max(0.18,1.0-occ*0.17),raw,0.0,1.0);
    }
""";

struct SceneUBO {
    view_proj:     gfx::mat4,
    light_near_vp: gfx::mat4,
    light_far_vp:  gfx::mat4,
    env_time:      float4,
}

struct LightUBO {
    sun_dir: float4,
    eye_pos: float4,
    style:   float4,
}

struct ImageUBO { params: float4 }

// Viewer-only targets reuse Renderer3D's lifetime management. There is no
// reason to allocate a world texture array, reflection probe or history here.
fn resize(r: render3d::Renderer3D&, w: i64, h: i64) -> bool {
    if w < 1 || h < 1 { return false; }
    if r.rt_w == w && r.rt_h == h { return true; }
    render3d::release_tex(r.hdr_direct);
    render3d::release_tex(r.hdr_depth);
    render3d::release_tex(r.gtao_tex);
    render3d::release_tex(r.gtao_tmp);
    render3d::release_tex(r.bloom_0);
    render3d::release_tex(r.bloom_1);
    let hw = max(1,w/2) as i32;
    let hh = max(1,h/2) as i32;
    r.hdr_direct = render3d::mk_rt(w as i32,h as i32);
    r.hdr_depth = gfx::depth_target(w,h);
    r.gtao_tex = render3d::mk_rt(hw,hh);
    r.gtao_tmp = render3d::mk_rt(hw,hh);
    r.bloom_0 = render3d::mk_rt(hw,hh);
    r.bloom_1 = render3d::mk_rt(hw,hh);
    if r.hdr_direct.id == 0 || r.hdr_depth.id == 0 || r.gtao_tex.id == 0 || r.gtao_tmp.id == 0
        || r.bloom_0.id == 0 || r.bloom_1.id == 0 { r.rt_w = 0; return false; }
    r.rt_w = w; r.rt_h = h;
    return true;
}

fn init_viewer(r: render3d::Renderer3D&) {
    if r.ready { render3d::shutdown(r); }
    render3d::init_shapes(r,true);
    var desc = gfx::PipelineDesc {
        cull: gfx::CULL_FRONT, depth_test: true, depth_write: true, instance_location: 2,
        depth_bias: 0.45, depth_bias_slope: 1.05,
    };
    desc.formats[5] = gfx::VERTEX_UBYTE4_NORM;
    r.box_shadow_p = gfx::pipeline(embed_shader("vert", shaders_pbr::BOX_SHADOW_VS),
                                   embed_shader("frag", "void main() { }"),desc);
    let full = embed_shader("vert", shaders_studio::FULLSCREEN_VS);
    let post = gfx::PipelineDesc { cull: gfx::CULL_NONE, depth_test: false, depth_write: false };
    var surface = gfx::PipelineDesc {
        cull: gfx::CULL_BACK, depth_test: true, depth_write: true, instance_location: 2,
    };
    surface.formats[5] = gfx::VERTEX_UBYTE4_NORM;
    r.pbr_pipe = gfx::pipeline(embed_shader("vert",shaders_studio::BOX_INPUT_VS,SURFACE_VS),
                               embed_shader("frag",SURFACE_FS),surface);
    r.sky_pipe = gfx::pipeline(full,embed_shader("frag",shaders_studio::NEUTRAL_FS),post);
    r.gtao_pipe = gfx::pipeline(full,embed_shader("frag",shaders_studio::SSAO_FS),post);
    r.denoise_pipe = gfx::pipeline(full,embed_shader("frag",shaders_studio::SSAO_BLUR_FS),post);
    r.bloom_down_pipe = gfx::pipeline(full,embed_shader("frag",shaders_studio::BLOOM_EXTRACT_FS),post);
    r.bloom_up_pipe = gfx::pipeline(full,embed_shader("frag",shaders_studio::BLOOM_BLUR_FS),post);
    r.tonemap_pipe = gfx::pipeline(full,embed_shader("frag",shaders_studio::TONEMAP_FS),post);
    r.csm_c0 = gfx::depth_target(render3d::SHADOW_SIZE,render3d::SHADOW_SIZE);
    r.csm_c1 = gfx::depth_target(render3d::SHADOW_SIZE,render3d::SHADOW_SIZE);
    r.linear_repeat = gfx::shadow_sampler();
    r.nearest_clamp = gfx::sampler(gfx::NEAREST,gfx::CLAMP);
    r.linear_clamp = gfx::sampler(gfx::LINEAR,gfx::CLAMP);
    let sz = gfx::screen_size();
    r.ready = r.cube_vb.id != 0 && r.cube_ib.id != 0 && r.cyl_vb.id != 0 && r.cyl_ib.id != 0
           && r.inst_vb.id != 0 && r.cyl_inst_vb.id != 0 && r.box_shadow_p.id != 0 && r.pbr_pipe.id != 0
           && r.sky_pipe.id != 0 && r.gtao_pipe.id != 0 && r.denoise_pipe.id != 0
           && r.bloom_down_pipe.id != 0 && r.bloom_up_pipe.id != 0 && r.tonemap_pipe.id != 0
           && r.csm_c0.id != 0 && r.csm_c1.id != 0 && r.linear_repeat.id != 0
           && r.linear_clamp.id != 0 && r.nearest_clamp.id != 0 && resize(r,sz.x,sz.y);
}

fn filter(dst: gfx::Texture, src: gfx::Texture, samp: gfx::Sampler,
          pipe: gfx::Pipeline, params: float4) {
    gfx::begin_pass(dst,gfx::Texture { 0 },float4 { 0,0,0,1 });
    gfx::bind(pipe);
    gfx::bind_texture(gfx::FRAGMENT,0,src,samp);
    gfx::uniforms(gfx::FRAGMENT,0,ImageUBO { params });
    gfx::draw(3);
    gfx::end_pass();
}

fn expose(r: render3d::Renderer3D&, boxes: const render3d::BoxInstance[:],
          cylinders: const render3d::BoxInstance[:], spheres: const render3d::BoxInstance[:],
          eye: float3, target: float3, up: float3, clock: f32, near: f32, hidden: i64,
          photo: const Photo&, product: bool) -> bool {
    let sz = gfx::screen_size();
    if !r.ready || !resize(r,sz.x,sz.y) { return false; }
    let n = min(boxes.len,render3d::MAX_INSTANCES);
    let nc = min(cylinders.len,render3d::MAX_CYLINDERS);
    let ns = min(spheres.len,render3d::MAX_SPHERES);
    if n > 0 && !gfx::update_buffer(r.inst_vb,bytes_of(boxes[..n])) { return false; }
    if nc > 0 && !gfx::update_buffer(r.cyl_inst_vb,bytes_of(cylinders[..nc])) { return false; }
    if ns > 0 && !gfx::update_buffer(r.cyl_inst_vb,r.sphere_inst_offset,bytes_of(spheres[..ns])) { return false; }
    let aspect = sz.x as f32 / sz.y;
    let camera = render3d::camera_projection(eye,target,up,machine::CAMERA_FOV,aspect,near,280.0);
    let vp = gfx::mul(camera.proj,camera.view);
    let frustum = culling::extract_frustum(vp.c0,vp.c1,vp.c2,vp.c3);
    let elev: f32 = 0.76;
    let azim: f32 = 2.65;
    let sun = normalize(float3 { cos(elev)*cos(azim),sin(elev),cos(elev)*sin(azim) });
    let light = gfx::look_at(sun*float3 {68,68,68},float3 {0,2,0},float3 {0,1,0});
    let close = gfx::mul(gfx::ortho(-6.0,6.0,-6.0,6.0,1.0,145.0),light);
    let far = gfx::mul(gfx::ortho(-68.0,68.0,-68.0,68.0,1.0,175.0),light);
    let env = float4 {clock,0,0,0};
    render3d::draw_shadow_pass(r,r.csm_c0,close,env,n,nc,ns,0,0,0,0,[],false);
    render3d::draw_shadow_pass(r,r.csm_c1,far,env,n,nc,ns,0,0,0,0,[],false);

    gfx::begin_pass(r.hdr_direct,r.hdr_depth,float4 {0,0,0,1});
    gfx::bind(if product { photo.backdrop } else { r.sky_pipe });
    if product {
        gfx::uniforms(gfx::FRAGMENT,0,ImageUBO { float4 {aspect,0,0,0} });
    }
    gfx::draw(3);
    gfx::bind(if product { photo.surface } else { r.pbr_pipe });
    gfx::bind_texture(gfx::FRAGMENT,0,r.csm_c0,r.linear_repeat);
    gfx::bind_texture(gfx::FRAGMENT,1,r.csm_c1,r.linear_repeat);
    gfx::uniforms(gfx::VERTEX,0,SceneUBO {vp,close,far,env});
    gfx::uniforms(gfx::FRAGMENT,0,LightUBO {
        float4 {sun.x,sun.y,sun.z,0},float4 {eye.x,eye.y,eye.z,clock},
        float4 {if product {1.0} else {0.0},0,0,0},
    });
    let _ = render3d::draw_models(r,frustum,false,hidden);
    if n > 0 {
        gfx::bind_vertex_buffer(0,r.cube_vb,0);
        gfx::bind_vertex_buffer(1,r.inst_vb,0);
        gfx::bind_index_buffer(r.cube_ib,2);
        gfx::draw_indexed_instanced(r.cube_indices,n);
    }
    let _ = render3d::draw_round(r,nc,ns);
    gfx::end_pass();

    let w = max(1,sz.x/2) as f32;
    let h = max(1,sz.y/2) as f32;
    filter(r.gtao_tex,r.hdr_depth,r.nearest_clamp,if product { photo.occlusion } else { r.gtao_pipe },
           float4 {1.0/w,1.0/h,near,280.0});
    filter(r.gtao_tmp,r.gtao_tex,r.nearest_clamp,r.denoise_pipe,float4 {1.25/w,0,0,0});
    filter(r.gtao_tex,r.gtao_tmp,r.nearest_clamp,r.denoise_pipe,float4 {0,1.25/h,0,0});
    filter(r.bloom_0,r.hdr_direct,r.linear_clamp,r.bloom_down_pipe,float4 {0,0,1.25,0});
    filter(r.bloom_1,r.bloom_0,r.linear_clamp,r.bloom_up_pipe,float4 {1.35/w,0,0,0});
    filter(r.bloom_0,r.bloom_1,r.linear_clamp,r.bloom_up_pipe,float4 {0,1.35/h,0,0});
    gfx::begin_screen(float4 {0,0,0,1});
    gfx::bind(r.tonemap_pipe);
    gfx::bind_texture(gfx::FRAGMENT,0,r.hdr_direct,r.linear_clamp);
    gfx::bind_texture(gfx::FRAGMENT,1,r.bloom_0,r.linear_clamp);
    gfx::bind_texture(gfx::FRAGMENT,2,r.gtao_tex,r.linear_clamp);
    gfx::uniforms(gfx::FRAGMENT,0,ImageUBO { float4 {1.0/sz.x,1.0/sz.y,0,clock} });
    gfx::draw(3);
    gfx::end_pass();
    return true;
}

fn release(photo: Photo&) {
    if photo.surface.id != 0 { gfx::release(photo.surface); }
    if photo.occlusion.id != 0 { gfx::release(photo.occlusion); }
    photo.occlusion = gfx::Pipeline { 0 };
    if photo.backdrop.id != 0 { gfx::release(photo.backdrop); }
    photo.surface = gfx::Pipeline { 0 }; photo.backdrop = gfx::Pipeline { 0 };
}

fn prepare(photo: Photo&) -> bool {
    release(photo);
    var surface = gfx::PipelineDesc {
        cull: gfx::CULL_BACK, depth_test: true, depth_write: true, instance_location: 2,
    };
    surface.formats[5] = gfx::VERTEX_UBYTE4_NORM;
    let post = gfx::PipelineDesc { cull: gfx::CULL_NONE, depth_test: false, depth_write: false };
    photo.surface = gfx::pipeline(embed_shader("vert",shaders_studio::BOX_INPUT_VS,SURFACE_VS),
                                  embed_shader("frag",SURFACE_FS),surface);
    photo.backdrop = gfx::pipeline(embed_shader("vert",shaders_studio::FULLSCREEN_VS),
                                   embed_shader("frag",BACKDROP_FS),post);
    photo.occlusion = gfx::pipeline(embed_shader("vert",shaders_studio::FULLSCREEN_VS),
                                    embed_shader("frag",CONTACT_FS),post);
    if photo.surface.id == 0 || photo.backdrop.id == 0 || photo.occlusion.id == 0 {
        release(photo);
        return false;
    }
    return true;
}

fn close(renderer: render3d::Renderer3D&) {
    render3d::shutdown(renderer);
    gfx::close();
}

fn init(renderer: render3d::Renderer3D&, window: bool) -> bool {
    let opened = if window { gfx::open("KX  /  Robot Lab",1152,720) } else { gfx::open_headless(1152,720) };
    if !opened { return false; }
    init_viewer(renderer);
    if !renderer.ready { close(renderer); return false; }
    return true;
}

fn part(p: float3, h: float3, rgb: u8[3], q: physics::Quat = physics::quat_identity,
        tag: u8 = render3d::MAT_TAG_PBR, glow: f32 = 0.0) -> render3d::BoxInstance {
    return render3d::BoxInstance {
        position: p, half: h, rotation: float4 { q.x,q.y,q.z,q.w },
        color: [rgb[0],rgb[1],rgb[2],tag], material: float4 { 0.42,0.24,0.0,glow },
    };
}

fn draw(renderer: render3d::Renderer3D&, ground: terrain::Field&, sim: const robotics::Simulation&, scene: const machine::Scene&,
        camera: i64, mounts: const i64[:], photo: const Photo&) -> bool {
    if !gfx::frame() || gfx::key_pressed("Escape") { return false; }
    var mounted: bool[128] = [false; 128];
    var housing: i64 = -1;
    for link, slot in mounts {
        if link < 0 || link >= scene.links.len || mounted[link] { return false; }
        mounted[link] = true;
        // An imported housing may have no opening at the physical sensor.
        // Keep its shadow, but omit the housing itself from its own RGB feed.
        if camera >= 0 && scene.rays[camera].link == link { housing = slot; }
        let body = physics::transform(sim.bodies[link]);
        let q = float4 { body.q.x,body.q.y,body.q.z,body.q.w };
        if !render3d::pose_model(renderer,slot,body.p,q) { return false; }
    }
    if !render3d::flush_models(renderer) { return false; }
    var boxes: render3d::BoxInstance[>..] = [];
    var cylinders: render3d::BoxInstance[>..] = [];
    var spheres: render3d::BoxInstance[>..] = [];
    let steel: u8[3] = [169,185,194];
    let dark: u8[3] = [29,40,56];
    let cyan: u8[3] = [34,221,213];
    let orange: u8[3] = [255,172,43];
    let spectator = camera < 0;
    let product = spectator && photo.surface.id != 0;
    var mechanism: bool[128] = [false; 128];
    if product {
        for d in scene.drives {
            if d.a >= 0 { mechanism[d.a] = true; }
            if d.b >= 0 { mechanism[d.b] = true; }
        }
    }
    let wheel = physics::quat_axis_angle(float3 { 0,0,1 },1.5707963);
    let clock: f32 = sim.tick / 120.0;
    for link, i in scene.links {
        if mounted[i] { continue; }
        let body = physics::transform(sim.bodies[i]);
        let id = link.name[..];
        for index in link.count {
            let g = scene.shapes[link.first+index];
            let tf = physics::mul(body,robotics::geometry_frame(g));
            let p = tf.p;
            let h = g.half;
            if g.kind == machine::CYLINDER {
                cylinders.push(part(p,h,link.rgb,tf.q));
            } else if g.kind == machine::BALL {
                // Spherical wheel proxies render about the physical axle.
                var axle = wheel;
                var is_wheel = false;
                for d in scene.drives {
                    if link.count == 1 && d.kind == machine::SPIN && d.b == i {
                        let axis = robotics::local_axis(link,d.axis);
                        axle = physics::mul(robotics::alignment(axis,false),physics::quat_axis_angle(float3 { 1,0,0 },1.5707963));
                        is_wheel = true;
                    }
                }
                if is_wheel {
                    let q = physics::mul(body.q,axle);
                    cylinders.push(part(p,float3 { h.x,h.x*0.38,h.x },link.rgb,q,render3d::MAT_TAG_TIRE));
                    cylinders.push(part(p,float3 { h.x*0.55,h.x*0.4,h.x*0.55 },orange,q));
                } else {
                    // Use the sphere's radial normals directly, without stamped armor seams.
                    spheres.push(part(p,h,link.rgb,tf.q,render3d::MAT_TAG_PBR));
                }
            } else {
                var box = part(p,h,link.rgb,tf.q);
                if product && (!link.dynamic || mechanism[i]) { box.material.w = 1; }
                if spectator && id == "floor" {
                    box.color[3] = render3d::MAT_TAG_GRID;
                    box.material = float4 { 0.89,0.02,0,0 };
                }
                boxes.push(box);
            }
            if spectator && !product && (id == "parcel" || id == "crate") && link.count == 1 && g.kind == machine::BOX {
                boxes.push(part(p,float3 { 0.04,h.y+0.003,h.z+0.003 },steel,tf.q));
            }
        }
    }
    // Actuator decorations have no colliders. Keep them and their shadows
    // out of body-mounted observations, including per-command scan views.
    for d, i in scene.drives {
        if !spectator { break; }
        let a = sim.bodies[d.a];
        if d.kind == machine::THRUST && abs(d.axis.y) > 0.999 {
            let tf = physics::transform(a);
            let c = physics::world_point(a,d.anchor+float3 { 0,0.08,0 });
            cylinders.push(part(c,float3 { 0.039,0.039,0.039 },dark,tf.q));
            let thrust = if d.delay_ticks > 0 { sim.delays[i].applied } else { sim.targets[i] };
            let phase = clock * (if i % 2 == 0 { 1 } else { -1 }) * thrust * 5.0;
            boxes.push(part(c+physics::world_vector(a,float3 { 0,0.045,0 }),float3 { 0.183,0.008,0.026 },dark,
                physics::mul(tf.q,physics::quat_axis_angle(float3 { 0,1,0 }, phase))));
        } else if d.kind == machine::HINGE && !d.passive && !mounted[d.b] {
            let frame = physics::transform(a);
            let pos = physics::world_point(a,robotics::local_axis(scene.links[d.a],d.anchor-scene.links[d.a].pos));
            let q = physics::mul(frame.q,physics::mul(robotics::alignment(robotics::local_axis(scene.links[d.a],d.axis),false),physics::quat_axis_angle(float3 { 1,0,0 },1.5707963)));
            let h = scene.shapes[scene.links[d.b].first].half;
            let r = min(0.15,min(h.x,min(h.y,h.z))*1.4);
            cylinders.push(part(pos,float3 { r,r+0.005,r },dark,q));
            cylinders.push(part(pos,float3 { r*0.55,r+0.01,r*0.55 },steel,q));
            if product { cylinders[cylinders.len-1].material.w = 1; }
        } else if d.kind == machine::SLIDE && abs(d.axis.y) > 0.999 {
            let p = physics::position(a);
            let b = physics::position(sim.bodies[d.b]);
            let l = length(p-b);
            if l > 0.01 {
                let q = physics::mul(robotics::alignment(normalize(b-p),false),physics::quat_axis_angle(float3 { 1,0,0 },1.5707963));
                cylinders.push(part((p+b)*0.5,float3 { 0.051,l*0.5,0.051 },steel,q));
            }
        }
    }
    if spectator && !product && scene.goal.link >= 0 {
        let active = if sim.passed < scene.checkpoints.len { scene.checkpoints[sim.passed].goal } else { scene.goal };
        let center = active.point;
        let r = active.radius;
        let thickness = min(0.008,r*0.06);
        let color = if sim.held >= scene.goal.hold { cyan } else { orange };
        for j in 24 {
            let angle: f32 = j * 6.2831853 / 24;
            boxes.push(part(center+float3 { r*sin(angle),0,r*cos(angle) },float3 { r*0.10,thickness*0.75,thickness },color,
                physics::quat_axis_angle(float3 { 0,1,0 },angle),render3d::MAT_TAG_GLASS,1.2));
        }
    }
    var eye = scene.eye;
    var target = scene.look;
    var up = float3 { 0,1,0 };
    if camera >= 0 {
        let cam = robotics::camera(sim,scene.rays[camera]);
        eye = cam.eye;
        target = cam.eye + cam.forward;
        up = cam.up;
    }
    // The initial drone clearance is 5 cm. A cup can approach within millimetres.
    let near_plane: f32 = if spectator { render3d::DEFAULT_NEAR } else { 0.001 };
    if product {
        // Set a primitive kind only on generated instances. Imported meshes
        // use their authored normals and roughness/metalness factors.
        for i in boxes.len { boxes[i].material.z = 1; }
        for i in cylinders.len { cylinders[i].material.z = 2; }
        for i in spheres.len { spheres[i].material.z = 3; }
    }
    return expose(renderer, boxes, cylinders, spheres, eye, target, up, clock, near_plane, housing, photo, product);
}

fn capture(path: const u8[:], window: bool = false) -> bool {
    // Submit the draw separately from the synchronous readback. With only
    // fenced submissions, SDL Metal can reuse a fence before reclaiming its
    // previous render targets. A window already submits on presentation.
    if !window && !gfx::frame() { return false; }
    return gfx::screenshot(path);
}
