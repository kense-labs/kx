import std;
import gfx;
import engine.application.rdg_runtime;

fn main() {
    assert(gfx::open_headless(64, 64));
    defer gfx::close();
    gfx::flush();
    assert(gfx::backend_kind() == gfx::BACKEND_VULKAN);
    let native = gfx::native_rhi_device(gfx::caps(), gfx::backend_kind());
    assert(native.caps.has_heap_aliasing && !native.caps.has_bindless);
    assert(!gfx::native_swapchain_available(native));
    assert(!gfx::native_operation_supported(gfx::NATIVE_OP_RENDER_ENCODER));
    assert(rdg_runtime::probe_vulkan_compute(native));
    assert(gfx::native_recover(native, 64, 64));
    assert(rdg_runtime::probe_vulkan_compute(native));
    print("ok KX Vulkan SPIR-V interleave and recovery");
}
