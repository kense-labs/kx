// Keep the production draw call reachable without the renderer's thread pool.
import std;
import gfx;
import engine.application.rdg_runtime;

fn main() {
    assert(gfx::open("KX indexed draw", 64, 64, gfx::WINDOW_ONLY | gfx::WINDOW_HIDDEN));
    defer gfx::close();
    let backend = gfx::backend_kind();
    assert(backend == gfx::BACKEND_METAL || backend == gfx::BACKEND_D3D12 || backend == gfx::BACKEND_VULKAN);
    let device = gfx::native_rhi_device(gfx::caps(), backend);
    assert(gfx::native_swapchain_available(device));
    let owner: i64 = 0x4B585F44524157;
    assert(gfx::native_owner_acquire(device, owner) == 1);
    let vertices: f32[36] = [
        -1, -1, 0, 1, 1, 1, 1, 1, 0, 0, 0, 0,
        -1,  3, 0, 1, 1, 1, 1, 1, 0, 1, 0, 0,
         3, -1, 0, 1, 1, 1, 1, 1, 1, 0, 0, 0,
    ];
    let indices: u32[6] = [0, 0, 0, 0, 1, 2];
    let materials: f32[32] = [
        0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
        1, 1, 1, 1, 0, 0, 0, 0, 0, 0, -1, 0, -1, 0, 0, 0,
    ];
    let desc = gfx::SamplerDesc { min_filter: gfx::LINEAR, mag_filter: gfx::LINEAR,
        mip_filter: gfx::LINEAR, wrap_u: gfx::REPEAT, wrap_v: gfx::REPEAT, max_anisotropy: 1.0, .. };
    var mesh = rdg_runtime::MeshBindings {
        pipeline: gfx::native_pipeline_create(device, gfx::NATIVE_PIPELINE_MESH_TEXTURED, owner),
        vertices: gfx::native_resource_create(device, gfx::NATIVE_RESOURCE_BUFFER, bytes_of(vertices).len, owner),
        indices: gfx::native_resource_create(device, gfx::NATIVE_RESOURCE_INDEX_BUFFER, bytes_of(indices).len, owner),
        srgb: gfx::native_texture_array_create_ex(device, 1, 1, 1, 1, true, owner),
        linear: gfx::native_texture_array_create(device, 1, 1, 1, owner),
        materials: gfx::native_resource_create(device, gfx::NATIVE_RESOURCE_MATERIAL_BUFFER, bytes_of(materials).len, owner),
        sampler: gfx::native_sampler_create(device, desc, owner), owner: owner,
    };
    assert(gfx::native_resource_upload(device, mesh.vertices, 0, bytes_of(vertices), owner) == 1);
    assert(gfx::native_resource_upload(device, mesh.indices, 0, bytes_of(indices), owner) == 1);
    assert(gfx::native_resource_upload(device, mesh.materials, 0, bytes_of(materials), owner) == 1);
    let texel: u8[4] = [255, 0, 255, 255];
    assert(gfx::native_texture_array_upload(device, mesh.srgb, 0, texel[..], owner) == 1);
    assert(gfx::native_texture_array_upload(device, mesh.linear, 0, texel[..], owner) == 1);
    let target = gfx::native_swapchain_acquire(device, 64, 64, owner);
    assert(gfx::native_command_begin(device, gfx::QUEUE_GRAPHICS, 0, 1, owner) == 1);
    assert(gfx::native_render_encoder_begin(device, target, owner) == 1);
    assert(!rdg_runtime::draw_indexed(device, mesh, 4294967299, 3, 1));
    assert(!rdg_runtime::draw_indexed(device, mesh, 3, 3, 4294967297));
    assert(!rdg_runtime::draw_indexed(device, mesh, 2147483646, 3, 1));
    mesh.owner = owner + 4294967296;
    assert(!rdg_runtime::draw_indexed(device, mesh, 3, 3, 1));
    mesh.owner = owner;
    assert(rdg_runtime::draw_indexed(device, mesh, 3, 3, 1));
    assert(gfx::native_encoder_end(device) == 1);
    assert(gfx::native_swapchain_present(device, target, owner));
    assert(gfx::native_command_end(device) == 1);
    assert(gfx::native_fence_wait(device, gfx::QUEUE_GRAPHICS, 1) == 1);
    assert(gfx::native_resource_release(device, target, owner));
    assert(gfx::native_resource_release(device, mesh.vertices, owner));
    assert(gfx::native_resource_release(device, mesh.indices, owner));
    assert(gfx::native_resource_release(device, mesh.materials, owner));
    assert(gfx::native_resource_release(device, mesh.srgb, owner));
    assert(gfx::native_resource_release(device, mesh.linear, owner));
    assert(gfx::native_sampler_release(device, mesh.sampler, owner));
    assert(gfx::native_pipeline_release(device, mesh.pipeline, owner));
    assert(gfx::native_owner_release(device, owner) == 1);
    print("ok KX indexed draw backend=", backend);
}
