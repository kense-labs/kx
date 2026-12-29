// KX native Metal/D3D12/Vulkan scene-frame E2E. The regular window path is enabled by
// K_GFX_NATIVE_SWAPCHAIN=1. Without that opt-in the test verifies fallback.
import std;
import vec;
import math;
import gfx;
import engine.domain.particles;
import engine.domain.frame_pipeline;
import engine.domain.terrain;
import engine.domain.geometry;
import engine.domain.gltf;
import engine.application.render3d;

fn main() {
    assert(gfx::open("KX native scene frame E2E", 640, 360, gfx::WINDOW_HIDDEN));
    var r = render3d::Renderer3D { .. };
    render3d::init(r);
    let native = gfx::native_rhi_device(r.rhi_caps, r.rhi_backend_kind);
    if r.rhi_native_swapchain_available {
        assert(r.rhi_native_probe_ok);
        if r.rhi_backend_kind == gfx::BACKEND_VULKAN {
            assert(r.rhi_native_operation_mask == 131063);
            assert(!render3d::vulkan_frame_supported(65751, true, false));
            assert(!render3d::vulkan_frame_supported(131063, false, false));
            assert(!render3d::vulkan_frame_supported(131063, true, true));
        }
        if r.rhi_backend_kind == gfx::BACKEND_D3D12 || r.rhi_backend_kind == gfx::BACKEND_VULKAN {
            assert((r.rhi_native_operation_mask & 65536) != 0);
            assert((r.rhi_native_operation_mask & 8) == 0 && !r.rhi_caps.has_bindless);
        }
        assert(r.rhi_native_frame_path);
        assert(r.native_scene_ready);
        assert(render3d::create_subviewport(r, 64, 64) == -1);
        assert(!render3d::compile_rdg_pool(r, 64, 64));
        assert(r.native_scene_pipeline != 0 && r.native_scene_compute_pipeline != 0);
        assert(r.native_scene_mesh_pipeline != 0 && r.native_scene_post_pipeline != 0);
        assert(r.native_scene_index_buffer != 0 && r.native_scene_material_buffer != 0);
        assert(r.native_scene_texture != 0 && r.native_scene_linear_texture != 0 &&
               r.native_scene_sampler != 0 && r.native_scene_target != 0);
        assert(r.native_scene_texture_width == 1 && r.native_scene_texture_height == 1 &&
               r.native_scene_texture_mips == 1 && r.native_scene_linear_texture_width == 1 &&
               r.native_scene_linear_texture_height == 1 && r.native_scene_linear_texture_mips == 1);
        assert(gfx::native_resource_info(native, r.native_scene_texture, gfx::NATIVE_RESOURCE_INFO_SRGB) == 1);
        assert(gfx::native_resource_info(native, r.native_scene_linear_texture, gfx::NATIVE_RESOURCE_INFO_SRGB) == 0);
    } else {
        assert(r.rhi_native_failure_code == gfx::NATIVE_FAILURE_INVALID);
        assert(!r.ready && !r.rhi_native_frame_path && r.rhi_fallback_active);
    }
    var boxes: render3d::BoxInstance[1] = [render3d::BoxInstance {
        position: float3 { 0.0, 0.0, 0.0 },
        half: float3 { 1.0, 1.0, 1.0 },
        rotation: float4 { 0.0, 0.0, 0.0, 1.0 },
        color: [80, 180, 255, 255],
        material: float4 { 0.0, 0.0, 0.0, 0.0 },
    }];
    var empty_b: render3d::BoxInstance[>..] = [];
    var pines: render3d::BoxInstance[1] = [render3d::BoxInstance {
        position: float3 { 2.0, 0.0, -1.0 },
        half: float3 { 0.8, 1.0, 0.8 },
        rotation: float4 { 0.0, 0.0, 0.0, 1.0 },
        color: [60, 220, 90, 255],
        material: float4 { 0.0, 0.0, 0.0, 0.0 },
    }];
    var cooked = geometry::MeshData { .. };
    cooked.verts.push(geometry::MeshVertex {
        pos: float3 { -0.8, -0.8, 0.0 }, normal: float3 { 0.0, 0.0, 1.0 },
        uv: float2 { 0.0, 0.0 }, ..
    });
    cooked.verts.push(geometry::MeshVertex {
        pos: float3 { 0.8, -0.8, 0.0 }, normal: float3 { 0.0, 0.0, 1.0 },
        uv: float2 { 1.0, 0.0 }, ..
    });
    cooked.verts.push(geometry::MeshVertex {
        pos: float3 { 0.0, 0.8, 0.0 }, normal: float3 { 0.0, 0.0, 1.0 },
        uv: float2 { 0.5, 1.0 }, ..
    });
    cooked.indices.push(0); cooked.indices.push(1); cooked.indices.push(2);
    geometry::compute_bounds(cooked);
    let cooked_mesh_id = render3d::register_mesh(r, cooked);
    assert(cooked_mesh_id >= 0);
    var mesh_insts: render3d::MeshInstance[1] = [render3d::MeshInstance {
        position: float3 { -2.0, 0.0, -1.0 },
        scale: float3 { 1.0, 1.0, 1.0 },
        color: [220, 160, 80, 255],
        ..
    }];
    var mesh_batches: render3d::MeshDrawBatch[1] = [render3d::MeshDrawBatch {
        mesh_id: cooked_mesh_id,
        material_id: 0,
        count: 1,
        ..
    }];
    var empty_l: render3d::GpuLight[>..] = [];
    var tf = terrain::Field { .. };
    terrain::init(tf);
    tf.heights[terrain::cell_index(24, 24)] = 1.0;
    var pool = particles::Pool { .. };
    let cfg = render3d::RenderSettings { .. };
    render3d::render_frame(r, boxes[..], empty_b[..], empty_b[..], empty_b[..],
                           pines[..], empty_b[..], empty_b[..], mesh_insts[..], mesh_batches[..],
                           tf, pool, float3 { 0.0, 2.0, 5.0 }, float3 { 0.0, 0.0, 0.0 },
                           0.0, 0.016, empty_l[..], cfg);
    gfx::flush();
    if r.rhi_native_swapchain_available {
        assert(r.rhi_native_frame_path);
        assert(r.last_draw_calls == 5 && r.last_drawn == 3);
        assert(r.last_gpu_stats.compute_dispatches == 1 && r.last_gpu_stats.bytes_uploaded > 0);
        assert(r.native_scene_pass_mask == 31);
        assert(r.native_scene_pass_count == 5);
        assert(r.native_scene_vertex_count > 0);
        assert(r.native_scene_depth_target != 0 && r.native_scene_texture_layers == 8);
        assert(r.native_scene_material_slots >= 3);
        assert(r.native_scene_cooked_index_count == 3);

        // Exercise the cooked glTF image payload through the same native
        // texture-array owner and Fence path used by uploaded scene assets.
        let material_doc = "{\"asset\":{\"version\":\"2.0\"},\"buffers\":[{\"byteLength\":470,\"uri\":\"data:application/octet-stream;base64,iVBORw0KGgoAAAANSUhEUgAAAAQAAAACCAYAAAB/qH1jAAAAJUlEQVR42g3BAQEAMAjDMKRMyqQg5ULrpTwZG+uaVajjl8RXLHhh5BVfqw+R0wAAAABJRU5ErkJggolQTkcNChoKAAAADUlIRFIAAAAEAAAAAggGAAAAf6h9YwAAACVJREFUeNoNwQEBADAIwzCkTMqkIOVC66U8GRvrmlWo45fEVyx4YeQVX6sPkdMAAAAASUVORK5CYIKJUE5HDQoaCgAAAA1JSERSAAAABAAAAAIIBgAAAH+ofWMAAAAlSURBVHjaDcEBAQAwCMMwpEzKpCDlQuulPBkb65pVqOOXxFcseGHkFV+rD5HTAAAAAElFTkSuQmCCiVBORw0KGgoAAAANSUhEUgAAAAQAAAACCAYAAAB/qH1jAAAAJUlEQVR42g3BAQEAMAjDMKRMyqQg5ULrpTwZG+uaVajjl8RXLHhh5BVfqw+R0wAAAABJRU5ErkJggolQTkcNChoKAAAADUlIRFIAAAAEAAAAAggGAAAAf6h9YwAAACVJREFUeNoNwQEBADAIwzCkTMqkIOVC66U8GRvrmlWo45fEVyx4YeQVX6sPkdMAAAAASUVORK5CYII=\"}],\"bufferViews\":[{\"buffer\":0,\"byteOffset\":0,\"byteLength\":94},{\"buffer\":0,\"byteOffset\":94,\"byteLength\":94},{\"buffer\":0,\"byteOffset\":188,\"byteLength\":94},{\"buffer\":0,\"byteOffset\":282,\"byteLength\":94},{\"buffer\":0,\"byteOffset\":376,\"byteLength\":94}],\"images\":[{\"bufferView\":0,\"mimeType\":\"image/png\"},{\"bufferView\":1,\"mimeType\":\"image/png\"},{\"bufferView\":2,\"mimeType\":\"image/png\"},{\"bufferView\":3,\"mimeType\":\"image/png\"},{\"bufferView\":4,\"mimeType\":\"image/png\"}],\"textures\":[{\"source\":0},{\"source\":1},{\"source\":2},{\"source\":3},{\"source\":4}],\"materials\":[{\"pbrMetallicRoughness\":{\"baseColorTexture\":{\"index\":0},\"metallicRoughnessTexture\":{\"index\":1}},\"normalTexture\":{\"index\":2},\"occlusionTexture\":{\"index\":3},\"emissiveTexture\":{\"index\":4}}]}";
        var material_asset = gltf::Asset { .. };
        assert(gltf::parse_asset(material_doc, material_asset));
        assert(material_asset.materials.len == 1 &&
               material_asset.materials[0].base_color_texture == 0 &&
               material_asset.materials[0].roughness_texture == 1 &&
               material_asset.materials[0].metallic_texture == 1 &&
               material_asset.materials[0].normal_texture == 2 &&
               material_asset.materials[0].occlusion_texture == 3 &&
               material_asset.materials[0].emissive_texture == 4);
        assert(material_asset.images.len == 5 && material_asset.image_bytes.len == 470 &&
               material_asset.buffer_bytes.len == 470);
        assert(render3d::native_scene_upload_asset_textures(r, material_asset));
        assert(r.native_scene_texture_width == 4 && r.native_scene_texture_height == 2 &&
               r.native_scene_texture_mips == 3 &&
               r.native_scene_linear_texture_width == 4 && r.native_scene_linear_texture_height == 2 &&
               r.native_scene_linear_texture_mips == 3);
        assert(gfx::native_resource_info(native, r.native_scene_texture, gfx::NATIVE_RESOURCE_INFO_SRGB) == 1);
        assert(gfx::native_resource_info(native, r.native_scene_linear_texture, gfx::NATIVE_RESOURCE_INFO_SRGB) == 0);
        assert(r.native_material_count == 1 && r.native_material_layers[0] == 0 &&
               r.native_material_roughness_layers[0] == 1 &&
               r.native_material_layers[0] >= 0 &&
               r.native_material_metallic_layers[0] == 1 &&
               r.native_material_normal_layers[0] == 2 &&
               r.native_material_ao_layers[0] == 3 &&
               r.native_material_emissive_layers[0] == 4);
        assert(r.native_uploaded_image_layers == 5);
        var mapped_vertices: render3d::NativeSceneVertex[>..] = [];
        var mapped_indices: u32[>..] = [];
        var mapped_materials: render3d::NativeSceneMaterial[>..] = [];
        var mapped_ranges: render3d::NativeSceneRange[>..] = [];
        assert(render3d::native_scene_emit_cooked_meshes(r, mapped_vertices, mapped_indices,
                                                         mapped_materials, mapped_ranges,
                                                         mesh_insts[..], mesh_batches[..]) == 3);
        assert(mapped_materials.len == 1 && mapped_ranges.len == 1);
        assert(mapped_materials[0].params.z == 0.0 &&
               mapped_materials[0].texture_layers0.x == 2.0 &&
               mapped_materials[0].texture_layers0.y == 1.0 &&
               mapped_materials[0].texture_layers0.z == 1.0 &&
               mapped_materials[0].texture_layers0.w == 3.0 &&
               mapped_materials[0].texture_layers1.x == 4.0);
        let old_color = r.native_scene_target;
        let old_depth = r.native_scene_depth_target;
        let old_serial = r.native_scene_serial;
        assert(render3d::native_scene_frame(r, boxes[..], empty_b[..], empty_b[..], empty_b[..],
                                            pines[..], empty_b[..], empty_b[..], mesh_insts[..], mesh_batches[..],
                                            tf, cfg, 800, 450));
        assert(r.native_scene_serial > old_serial);
        assert(render3d::live_handles(r) == 12);
        assert(r.custom_meshes[cooked_mesh_id].vb.id == 0 && r.custom_meshes[cooked_mesh_id].ib.id == 0);
        assert(r.native_scene_target != old_color && r.native_scene_depth_target != old_depth);
        assert(gfx::native_resource_info(native, old_color, gfx::NATIVE_RESOURCE_INFO_WIDTH) == 0);
        assert(gfx::native_resource_info(native, old_depth, gfx::NATIVE_RESOURCE_INFO_HEIGHT) == 0);
        assert(r.native_scene_target_width == 800 && r.native_scene_target_height == 450);
        assert(r.native_scene_depth_target != 0 && r.rhi_native_frame_path);
        assert(r.native_scene_texture_width == 4 && r.native_scene_texture_height == 2 && r.native_scene_texture_mips == 3);
        assert(r.native_scene_linear_texture_width == 4 && r.native_scene_linear_texture_height == 2 && r.native_scene_linear_texture_mips == 3);
        assert(r.native_uploaded_image_layers == 5);

        print("native backend=", r.rhi_backend_kind, " draws=", r.last_draw_calls,
              " dispatches=", r.last_gpu_stats.compute_dispatches, " vertices=", r.native_scene_vertex_count,
              " cpu_us=", r.last_frame_cpu_us, " fence_wait_us=", r.last_gpu_finish_us, " upload_bytes=", r.last_gpu_stats.bytes_uploaded,
              " handles=", r.last_handle_count, " serial=", r.native_scene_serial);
        // A truncated cooked payload must fail closed, then a fresh native
        // lifecycle must recover through probe, ownership and Fence setup.
        var broken_asset = material_asset;
        broken_asset.images[3].byte_length = 69;
        assert(!render3d::native_scene_upload_asset_textures(r, broken_asset));
        render3d::native_scene_asset_failure(r);
        assert(r.rhi_native_failure_code == gfx::NATIVE_FAILURE_INVALID);
        assert(!r.ready && !r.rhi_native_frame_path && r.rhi_fallback_active);
        assert(!r.rhi_native_probe_ok && r.rhi_native_operation_mask == 0);
        assert(!r.rhi_caps.has_async_compute && !r.rhi_caps.has_heap_aliasing && !r.rhi_caps.has_bindless);
        render3d::shutdown(r);
        assert(render3d::live_handles(r) == 0);
        var recovered = render3d::Renderer3D { .. };
        render3d::init(recovered);
        assert(recovered.rhi_native_swapchain_available);
        assert(recovered.rhi_native_frame_path && recovered.native_scene_ready);
        assert(render3d::native_scene_frame(recovered, boxes[..], empty_b[..], empty_b[..], empty_b[..],
                                            pines[..], empty_b[..], empty_b[..], mesh_insts[0..0],
                                            mesh_batches[0..0], tf, cfg, 640, 360));
        assert(recovered.native_scene_serial > old_serial && recovered.last_draw_calls > 0);
        assert(render3d::live_handles(recovered) == 12);
        if recovered.rhi_backend_kind == gfx::BACKEND_VULKAN {
            print("ok Vulkan recovered scene serial=", recovered.native_scene_serial);
        } else {
            print("ok native recovered scene serial=", recovered.native_scene_serial);
        }
        // Exercise both context slots repeatedly after recovery. A completed
        // native frame must retire its own logical serial before slot reuse.
        for i in 64 {
            let previous = recovered.native_scene_serial;
            assert(render3d::native_scene_frame(recovered, boxes[..], empty_b[..], empty_b[..], empty_b[..],
                                                pines[..], empty_b[..], empty_b[..], mesh_insts[0..0],
                                                mesh_batches[0..0], tf, cfg, 640, 360));
            assert(recovered.native_scene_serial > previous);
            assert(recovered.frame_pipeline.frames_submitted == i + 2);
            assert(recovered.frame_pipeline.completed_serial == recovered.frame_pipeline.next_serial - 1);
            assert(frame_pipeline::live_context_count(recovered.frame_pipeline) == 0);
            assert(render3d::live_handles(recovered) == 12);
        }
        print("ok native retirement serial=", recovered.native_scene_serial);
        render3d::shutdown(recovered);
        assert(render3d::live_handles(recovered) == 0);
        gfx::close();
        print("ok KX native scene frame E2E");
        return;
    }
    render3d::shutdown(r);
    gfx::close();
    print("ok KX fallback scene frame E2E");
}
