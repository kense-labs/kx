// Real GPU Transient Texture Pool Runtime backed by Pure-K `rdg_graph::RdgSchedule`.
// Allocates ONLY `sched.phys_count` physical `gfx::Texture` objects for all transient RTs,
// aliases non-overlapping passes onto shared VRAM slots, rolls back cleanly on allocation failure,
// and guarantees zero leaked handles on resize or shutdown.
namespace rdg_runtime;

import std;
import gfx;
import engine.domain.rdg_graph;

struct RdgPool {
    phys_tex:   gfx::Texture[48]       = [gfx::Texture { 0 }; 48],
    phys_count: i32                    = 0,
    sched:      rdg_graph::RdgSchedule = rdg_graph::RdgSchedule { .. },
    // Retained state-transition and Graphics/AsyncCompute ownership plan.
    // SDL_GPU applies transitions at pass boundaries, while this plan keeps
    // explicit queue synchronization attached to the live pool.
    width:       i32  = 0,
    height:      i32  = 0,
    quality_bit: i32  = rdg_graph::QUALITY_DESKTOP,
    ready:       bool = false,
    // K root structs own dynamic storage and cannot be nested. The producer
    // uses RdgBarrierList, then copies its bounded contents into this array.
    sync_items:       rdg_graph::RdgBarrier[128] = [rdg_graph::RdgBarrier { .. }; 128],
    sync_count:       i64                        = 0,
    sync_fence_count: i64                        = 0,
}

fn shutdown(pool: RdgPool&) {
    for i in 48 {
        if pool.phys_tex[i].id != 0 {
            gfx::release(pool.phys_tex[i]);
            pool.phys_tex[i] = gfx::Texture { 0 };
        }
    }
    pool.phys_count = 0;
    pool.sched = rdg_graph::RdgSchedule { .. };
    pool.sync_items = [rdg_graph::RdgBarrier { .. }; 128];
    pool.sync_count = 0;
    pool.sync_fence_count = 0;
    pool.width = 0;
    pool.height = 0;
    pool.ready = false;
}

fn live_handles(pool: const RdgPool&) -> i64 {
    var n: i64 = 0;
    for i in 48 {
        if pool.phys_tex[i].id != 0 { n += 1; }
    }
    return n;
}

fn compile_and_allocate(pool: RdgPool&, g: const rdg_graph::RdgGraph&,
                        root_res: i32, w: i32, h: i32,
                        quality_bit: i32 = rdg_graph::QUALITY_DESKTOP) -> bool {
    shutdown(pool);
    var sc = rdg_graph::RdgSchedule { .. };
    if !rdg_graph::compile(g, root_res, quality_bit, sc) { return false; }
    if !rdg_graph::verify_no_aliasing_conflicts(sc, g.resources.len) { return false; }
    // Build the synchronization plan before allocating physical resources.
    // A malformed plan fails the rebuild without publishing a partial pool.
    var sync = rdg_graph::RdgBarrierList { .. };
    let sync_count = rdg_graph::emit_barriers_and_fences(g, sc, sync);
    if sync_count < 0 || sync_count > rdg_graph::MAX_RDG_BARRIERS ||
       sync.fence_count < 0 || sync.fence_count > sync_count { return false; }

    for s in sc.phys_count {
        let rep_id = sc.phys_res_rep[s];
        if rep_id < 0 || rep_id >= g.resources.len as i32 {
            shutdown(pool);
            return false;
        }
        let r = g.resources[rep_id];
        let tex = gfx::texture(gfx::TextureDesc {
            kind:   gfx::TEXTURE_2D,
            format: r.format,
            usage:  r.usage,
            width:  r.w,
            height: r.h,
            mips:   r.mips,
            ..
        });
        if tex.id == 0 {
            shutdown(pool);
            return false;
        }
        pool.phys_tex[s] = tex;
        pool.phys_count = s + 1;
    }
    pool.sched = sc;
    if sync.items.len > 128 { shutdown(pool); return false; }
    for i in sync.items.len { pool.sync_items[i] = sync.items[i]; }
    pool.sync_count = sync.items.len;
    pool.sync_fence_count = sync.fence_count;
    pool.width = w;
    pool.height = h;
    pool.quality_bit = quality_bit;
    pool.ready = true;
    return true;
}

// Validate the retained ownership plan immediately before a live frame.
// This is fail-closed for backends that expose explicit queues and remains
// cheap for SDL_GPU backends whose pass boundaries perform the transitions.
fn validate_sync_plan(pool: const RdgPool&) -> bool {
    if !pool.ready || !pool.sched.ok { return false; }
    if pool.sync_count < 0 || pool.sync_count > rdg_graph::MAX_RDG_BARRIERS ||
       pool.sync_fence_count < 0 ||
       pool.sync_fence_count > pool.sync_count { return false; }
    var fences: i64 = 0;
    for i in pool.sync_count {
        let b = pool.sync_items[i];
        if b.exec_step < 0 || b.exec_step >= pool.sched.exec_count { return false; }
        if b.res_id < 0 || b.res_id >= rdg_graph::MAX_RDG_RES { return false; }
        if !rdg_graph::valid_queue_id(b.src_queue) || !rdg_graph::valid_queue_id(b.dst_queue) { return false; }
        if b.cross_fence {
            if b.src_queue == b.dst_queue { return false; }
            fences += 1;
        }
    }
    return fences == pool.sync_fence_count;
}

fn sync_barrier_count(pool: const RdgPool&) -> i64 {
    return pool.sync_count;
}

fn sync_fence_count(pool: const RdgPool&) -> i64 {
    return pool.sync_fence_count;
}

fn get_texture(pool: const RdgPool&, res_id: i32) -> gfx::Texture {
    if !pool.ready || res_id < 0 || res_id >= 48 { return gfx::Texture { 0 }; }
    let slot = pool.sched.phys_slot[res_id];
    if slot < 0 || slot >= pool.phys_count { return gfx::Texture { 0 }; }
    return pool.phys_tex[slot];
}

fn savings_pct(pool: const RdgPool&) -> i64 {
    if !pool.ready { return 0; }
    return rdg_graph::aliasing_savings_pct(pool.sched.bytes_logical, pool.sched.bytes_physical);
}

// Build the standard KX Voyager/UE5 frame pass graph (supports Desktop Ultra & Mobile RDG profiles)
// and verify dead-pass culling + transient aliasing across non-overlapping scratch targets.
fn build_standard_frame_graph(g: rdg_graph::RdgGraph&, w: i32, h: i32,
                              enable_volumetric: bool = true,
                              enable_dof: bool = true) -> i32 {
    rdg_graph::clear(g);
    let hw = max(1, w / 2);
    let hh = max(1, h / 2);
    let rt_u = gfx::SAMPLED | gfx::COLOR_TARGET;
    let cs_u = gfx::SAMPLED | gfx::COLOR_TARGET | gfx::COMPUTE_WRITE;

    let r_depth = rdg_graph::add_resource(g, "scene_depth", w, h, gfx::R32F, rt_u, 4, true);
    let r_gbuf = rdg_graph::add_resource(g, "gbuffer", w, h, gfx::RGBA16F, rt_u, 8, false);
    let r_gtao = rdg_graph::add_resource(g, "gtao_raw", hw, hh, gfx::RGBA16F, cs_u, 8, false);
    let r_ssgi = rdg_graph::add_resource(g, "ssgi_raw", hw, hh, gfx::RGBA16F, cs_u, 8, false);
    let r_ssr = rdg_graph::add_resource(g, "ssr_raw", hw, hh, gfx::RGBA16F, cs_u, 8, false);
    let r_lit_hdr = rdg_graph::add_resource(g, "lit_hdr", w, h, gfx::RGBA16F, rt_u, 8, false);
    let r_vol_fog = rdg_graph::add_resource(g, "vol_fog", hw, hh, gfx::RGBA16F, cs_u, 8, false);
    let r_bloom_a = rdg_graph::add_resource(g, "bloom_a", hw, hh, gfx::RGBA16F, cs_u, 8, false);
    let r_bloom_b = rdg_graph::add_resource(g, "bloom_b", hw, hh, gfx::RGBA16F, cs_u, 8, false);
    let r_dof_tmp = rdg_graph::add_resource(g, "dof_tmp", w, h, gfx::RGBA16F, rt_u, 8, false);
    let r_debug_aov = rdg_graph::add_resource(g, "unused_aov", w, h, gfx::RGBA16F, rt_u, 8, false);
    let r_swap = rdg_graph::add_resource(g, "swapchain", w, h, gfx::RGBA8, rt_u, 4, true);

    let p_gbuf = rdg_graph::add_pass(g, "gbuffer", rdg_graph::QUALITY_ALL);
    let _ = rdg_graph::pass_read(g, p_gbuf, r_depth);
    let _ = rdg_graph::pass_write(g, p_gbuf, r_gbuf);

    let p_gtao = rdg_graph::add_pass(g, "gtao", rdg_graph::QUALITY_DESKTOP);
    let _ = rdg_graph::pass_read(g, p_gtao, r_depth);
    let _ = rdg_graph::pass_write(g, p_gtao, r_gtao);

    let p_ssgi = rdg_graph::add_pass(g, "ssgi", rdg_graph::QUALITY_DESKTOP);
    let _ = rdg_graph::pass_read(g, p_ssgi, r_gbuf);
    let _ = rdg_graph::pass_write(g, p_ssgi, r_ssgi);

    let p_ssr = rdg_graph::add_pass(g, "ssr", rdg_graph::QUALITY_DESKTOP);
    let _ = rdg_graph::pass_read(g, p_ssr, r_gbuf);
    let _ = rdg_graph::pass_write(g, p_ssr, r_ssr);

    let p_lit = rdg_graph::add_pass(g, "deferred_lit", rdg_graph::QUALITY_ALL);
    let _ = rdg_graph::pass_read(g, p_lit, r_gbuf);
    let _ = rdg_graph::pass_read(g, p_lit, r_gtao);
    let _ = rdg_graph::pass_read(g, p_lit, r_ssgi);
    let _ = rdg_graph::pass_read(g, p_lit, r_ssr);
    let _ = rdg_graph::pass_write(g, p_lit, r_lit_hdr);

    // Non-overlapping post passes reuse the freed half-res (gtao/ssgi/ssr) & full-res (gbuf) physical slots!
    let p_vol = rdg_graph::add_pass(g, "volumetric", rdg_graph::QUALITY_DESKTOP);
    let _ = rdg_graph::pass_read(g, p_vol, r_depth);
    let _ = rdg_graph::pass_write(g, p_vol, r_vol_fog);

    let p_bloom1 = rdg_graph::add_pass(g, "bloom_down", rdg_graph::QUALITY_ALL);
    let _ = rdg_graph::pass_read(g, p_bloom1, r_lit_hdr);
    let _ = rdg_graph::pass_write(g, p_bloom1, r_bloom_a);

    let p_bloom2 = rdg_graph::add_pass(g, "bloom_up", rdg_graph::QUALITY_ALL);
    let _ = rdg_graph::pass_read(g, p_bloom2, r_bloom_a);
    let _ = rdg_graph::pass_write(g, p_bloom2, r_bloom_b);

    let p_dof = rdg_graph::add_pass(g, "bokeh_dof", rdg_graph::QUALITY_DESKTOP);
    let _ = rdg_graph::pass_read(g, p_dof, r_lit_hdr);
    let _ = rdg_graph::pass_write(g, p_dof, r_dof_tmp);

    // Dead pass producing unused_aov (must be culled automatically by reverse BFS!).
    let p_dead = rdg_graph::add_pass(g, "dead_debug_aov", rdg_graph::QUALITY_ALL);
    let _ = rdg_graph::pass_read(g, p_dead, r_lit_hdr);
    let _ = rdg_graph::pass_write(g, p_dead, r_debug_aov);

    let p_tonemap = rdg_graph::add_pass(g, "tonemap", rdg_graph::QUALITY_ALL);
    let _ = rdg_graph::pass_read(g, p_tonemap, r_lit_hdr);
    let _ = rdg_graph::pass_read(g, p_tonemap, r_bloom_b);
    if enable_volumetric { let _ = rdg_graph::pass_read(g, p_tonemap, r_vol_fog); }
    if enable_dof { let _ = rdg_graph::pass_read(g, p_tonemap, r_dof_tmp); }
    let _ = rdg_graph::pass_write(g, p_tonemap, r_swap);

    return r_swap;
}

// Unified UE5.5-aligned AAA frame graph combining Async Compute passes
// (Instance Hi-Z, Nanite Cluster DAG Cull, Lumen Surface Cache Dirty Update,
// SVT Feedback) with Graphics passes (VSM 16k, G-Buffer, Deferred Lit, Post).
// Emits explicit cross-queue fences verified by `validate_sync_plan`.
fn build_ue5_aaa_frame_graph(g: rdg_graph::RdgGraph&, w: i32, h: i32,
                             enable_nanite: bool = true,
                             enable_lumen: bool = true,
                             enable_vsm: bool = true,
                             enable_svt: bool = true) -> i32 {
    rdg_graph::clear(g);
    let hw = max(1, w / 2);
    let hh = max(1, h / 2);
    let rt_u = gfx::SAMPLED | gfx::COLOR_TARGET;
    let cs_u = gfx::SAMPLED | gfx::COLOR_TARGET | gfx::COMPUTE_WRITE;

    let r_depth    = rdg_graph::add_resource(g, "scene_depth", w, h, gfx::R32F, rt_u, 4, true);
    let r_hiz      = rdg_graph::add_resource(g, "hiz_pyramid", hw, hh, gfx::R32F, cs_u, 4, false);
    let r_visbuf   = rdg_graph::add_resource(g, "nanite_visbuf", w, h, gfx::RGBA16F, cs_u, 8, false);
    let r_vsm_mask = rdg_graph::add_resource(g, "vsm_shadow_mask", w, h, gfx::R8, cs_u, 1, false);
    let r_lumen_gi = rdg_graph::add_resource(g, "lumen_radiance", hw, hh, gfx::RGBA16F, cs_u, 8, false);
    let r_svt_fb   = rdg_graph::add_resource(g, "svt_feedback", hw, hh, gfx::RGBA8, cs_u, 4, false);
    let r_gbuf     = rdg_graph::add_resource(g, "gbuffer", w, h, gfx::RGBA16F, rt_u, 8, false);
    let r_lit_hdr  = rdg_graph::add_resource(g, "lit_hdr", w, h, gfx::RGBA16F, rt_u, 8, false);
    let r_bloom    = rdg_graph::add_resource(g, "bloom_scratch", hw, hh, gfx::RGBA16F, cs_u, 8, false);
    let r_swap     = rdg_graph::add_resource(g, "swapchain", w, h, gfx::RGBA8, rt_u, 4, true);

    // Async Compute: Instance Hi-Z pyramid from previous/current depth.
    let p_hiz = rdg_graph::add_pass(g, "hiz_build", rdg_graph::QUALITY_ALL, false, rdg_graph::QUEUE_ASYNC_COMPUTE);
    let _ = rdg_graph::pass_read(g, p_hiz, r_depth);
    let _ = rdg_graph::pass_write(g, p_hiz, r_hiz);

    // Async Compute: Nanite Cluster DAG Cull + Visibility Buffer.
    let p_nanite = rdg_graph::add_pass(g, "nanite_cluster_cull", rdg_graph::QUALITY_DESKTOP, false, rdg_graph::QUEUE_ASYNC_COMPUTE);
    let _ = rdg_graph::pass_read(g, p_nanite, r_hiz);
    let _ = rdg_graph::pass_write(g, p_nanite, r_visbuf);

    // Graphics: G-Buffer resolve (consumes Nanite VisBuffer across queue fence when enabled).
    let p_gbuf = rdg_graph::add_pass(g, "gbuffer", rdg_graph::QUALITY_ALL, false, rdg_graph::QUEUE_GRAPHICS);
    let _ = rdg_graph::pass_read(g, p_gbuf, r_depth);
    if enable_nanite { let _ = rdg_graph::pass_read(g, p_gbuf, r_visbuf); }
    let _ = rdg_graph::pass_write(g, p_gbuf, r_gbuf);

    // Graphics: 16k VSM Shadow Mask.
    let p_vsm = rdg_graph::add_pass(g, "vsm_shade", rdg_graph::QUALITY_DESKTOP, false, rdg_graph::QUEUE_GRAPHICS);
    let _ = rdg_graph::pass_read(g, p_vsm, r_depth);
    let _ = rdg_graph::pass_write(g, p_vsm, r_vsm_mask);

    // Async Compute: Lumen Surface Cache Dirty Update + Multi-Bounce Radiance.
    let p_lumen = rdg_graph::add_pass(g, "lumen_radiance", rdg_graph::QUALITY_DESKTOP, false, rdg_graph::QUEUE_ASYNC_COMPUTE);
    let _ = rdg_graph::pass_read(g, p_lumen, r_gbuf);
    let _ = rdg_graph::pass_read(g, p_lumen, r_hiz);
    let _ = rdg_graph::pass_write(g, p_lumen, r_lumen_gi);

    // Async Compute: SVT Feedback Tile Residency.
    let p_svt = rdg_graph::add_pass(g, "svt_feedback", rdg_graph::QUALITY_DESKTOP, false, rdg_graph::QUEUE_ASYNC_COMPUTE);
    let _ = rdg_graph::pass_read(g, p_svt, r_gbuf);
    let _ = rdg_graph::pass_write(g, p_svt, r_svt_fb);

    // Graphics: Deferred Lighting (joins GBuffer + VSM + Lumen + SVT across queue fences).
    let p_lit = rdg_graph::add_pass(g, "deferred_lit", rdg_graph::QUALITY_ALL, false, rdg_graph::QUEUE_GRAPHICS);
    let _ = rdg_graph::pass_read(g, p_lit, r_gbuf);
    if enable_vsm { let _ = rdg_graph::pass_read(g, p_lit, r_vsm_mask); }
    if enable_lumen { let _ = rdg_graph::pass_read(g, p_lit, r_lumen_gi); }
    if enable_svt { let _ = rdg_graph::pass_read(g, p_lit, r_svt_fb); }
    let _ = rdg_graph::pass_write(g, p_lit, r_lit_hdr);

    // Graphics: Bloom + Tonemap to Swapchain.
    let p_bloom = rdg_graph::add_pass(g, "bloom", rdg_graph::QUALITY_ALL, false, rdg_graph::QUEUE_GRAPHICS);
    let _ = rdg_graph::pass_read(g, p_bloom, r_lit_hdr);
    let _ = rdg_graph::pass_write(g, p_bloom, r_bloom);

    let p_tone = rdg_graph::add_pass(g, "tonemap", rdg_graph::QUALITY_ALL, false, rdg_graph::QUEUE_GRAPHICS);
    let _ = rdg_graph::pass_read(g, p_tone, r_lit_hdr);
    let _ = rdg_graph::pass_read(g, p_tone, r_bloom);
    let _ = rdg_graph::pass_write(g, p_tone, r_swap);

    return r_swap;
}

// Resource IDs for the live `render3d.k` transient target pool (single-source-of-truth RDG VRAM aliasing!).
struct LiveRender3dIds {
    gtao_tex:   i32 = -1,
    gtao_tmp:   i32 = -1,
    gi_raw:     i32 = -1,
    ssr_raw:    i32 = -1,
    gi_tmp:     i32 = -1,
    ssr_tmp:    i32 = -1,
    hdr_lit:    i32 = -1,
    dof_tex:    i32 = -1,
    bloom_0:    i32 = -1,
    bloom_1:    i32 = -1,
    bloom_2:    i32 = -1,
    bloom_3:    i32 = -1,
    bloom_4:    i32 = -1,
    bloom_up_3: i32 = -1,
    bloom_up_2: i32 = -1,
    bloom_up_1: i32 = -1,
    bloom_up_0: i32 = -1,
}

// Compile & physically allocate the live `render3d` transient pool.
// Non-overlapping passes (gtao_tmp, gi_raw, gi_tmp, ssr_raw, ssr_tmp, hdr_lit, dof_tex, bloom_0, bloom_up_0)
// share physical `gfx::Texture` slots automatically (~46% real transient VRAM savings at native scale!).
fn compile_live_render3d_pool(pool: RdgPool&, wi: i32, hi: i32, iwi: i32, ihi: i32,
                              ids: LiveRender3dIds&,
                              quality_bit: i32 = rdg_graph::QUALITY_DESKTOP) -> bool {
    var g = rdg_graph::RdgGraph { .. };
    let ihw = max(1, iwi / 2); let ihh = max(1, ihi / 2);
    let hw = max(1, wi / 2);   let hh = max(1, hi / 2);
    let qw = max(1, wi / 4);   let qh = max(1, hi / 4);
    let w8 = max(1, wi / 8);   let h8 = max(1, hi / 8);
    let w16 = max(1, wi / 16); let h16 = max(1, hi / 16);
    let w32 = max(1, wi / 32); let h32 = max(1, hi / 32);
    let rt_u = gfx::SAMPLED | gfx::COLOR_TARGET;

    let r_hist = rdg_graph::add_resource(g, "ext_hist", iwi, ihi, gfx::RGBA16F, rt_u, 8, true);
    let r_swap = rdg_graph::add_resource(g, "ext_swap", wi, hi, gfx::RGBA8, rt_u, 4, true);

    ids.gtao_tex = rdg_graph::add_resource(g, "gtao_tex", ihw, ihh, gfx::RGBA16F, rt_u, 8, false);
    ids.gtao_tmp = rdg_graph::add_resource(g, "gtao_tmp", ihw, ihh, gfx::RGBA16F, rt_u, 8, false);
    ids.gi_raw = rdg_graph::add_resource(g, "gi_raw", iwi, ihi, gfx::RGBA16F, rt_u, 8, false);
    ids.ssr_raw = rdg_graph::add_resource(g, "ssr_raw", iwi, ihi, gfx::RGBA16F, rt_u, 8, false);
    ids.gi_tmp = rdg_graph::add_resource(g, "gi_tmp", iwi, ihi, gfx::RGBA16F, rt_u, 8, false);
    ids.ssr_tmp = rdg_graph::add_resource(g, "ssr_tmp", iwi, ihi, gfx::RGBA16F, rt_u, 8, false);
    ids.hdr_lit = rdg_graph::add_resource(g, "hdr_lit", iwi, ihi, gfx::RGBA16F, rt_u, 8, false);
    ids.dof_tex = rdg_graph::add_resource(g, "dof_tex", wi, hi, gfx::RGBA16F, rt_u, 8, false);
    ids.bloom_0 = rdg_graph::add_resource(g, "bloom_0", hw, hh, gfx::RGBA16F, rt_u, 8, false);
    ids.bloom_1 = rdg_graph::add_resource(g, "bloom_1", qw, qh, gfx::RGBA16F, rt_u, 8, false);
    ids.bloom_2 = rdg_graph::add_resource(g, "bloom_2", w8, h8, gfx::RGBA16F, rt_u, 8, false);
    ids.bloom_3 = rdg_graph::add_resource(g, "bloom_3", w16, h16, gfx::RGBA16F, rt_u, 8, false);
    ids.bloom_4 = rdg_graph::add_resource(g, "bloom_4", w32, h32, gfx::RGBA16F, rt_u, 8, false);
    ids.bloom_up_3 = rdg_graph::add_resource(g, "bloom_up_3", w16, h16, gfx::RGBA16F, rt_u, 8, false);
    ids.bloom_up_2 = rdg_graph::add_resource(g, "bloom_up_2", w8, h8, gfx::RGBA16F, rt_u, 8, false);
    ids.bloom_up_1 = rdg_graph::add_resource(g, "bloom_up_1", qw, qh, gfx::RGBA16F, rt_u, 8, false);
    ids.bloom_up_0 = rdg_graph::add_resource(g, "bloom_up_0", hw, hh, gfx::RGBA16F, rt_u, 8, false);

    // Exact lifetime DAG mirroring render3d::render_frame() passes (zero overlap guaranteed!):
    let p_gtao = rdg_graph::add_pass(g, "gtao", rdg_graph::QUALITY_ALL, false, rdg_graph::QUEUE_ASYNC_COMPUTE);
    let _ = rdg_graph::pass_write(g, p_gtao, ids.gtao_tex);
    let p_gtao_h = rdg_graph::add_pass(g, "gtao_h", rdg_graph::QUALITY_ALL);
    let _ = rdg_graph::pass_read(g, p_gtao_h, ids.gtao_tex);
    let _ = rdg_graph::pass_write(g, p_gtao_h, ids.gtao_tmp);
    let p_gtao_v = rdg_graph::add_pass(g, "gtao_v", rdg_graph::QUALITY_ALL);
    let _ = rdg_graph::pass_read(g, p_gtao_v, ids.gtao_tmp);
    let _ = rdg_graph::pass_write(g, p_gtao_v, ids.gtao_tex);

    let p_gissr = rdg_graph::add_pass(g, "gissr", rdg_graph::QUALITY_ALL, false, rdg_graph::QUEUE_ASYNC_COMPUTE);
    let _ = rdg_graph::pass_write(g, p_gissr, ids.gi_raw);
    let _ = rdg_graph::pass_write(g, p_gissr, ids.ssr_raw);
    let p_gi_h = rdg_graph::add_pass(g, "gi_h", rdg_graph::QUALITY_ALL);
    let _ = rdg_graph::pass_read(g, p_gi_h, ids.gi_raw);
    let _ = rdg_graph::pass_write(g, p_gi_h, ids.gi_tmp);
    let p_gi_v = rdg_graph::add_pass(g, "gi_v", rdg_graph::QUALITY_ALL);
    let _ = rdg_graph::pass_read(g, p_gi_v, ids.gi_tmp);
    let _ = rdg_graph::pass_write(g, p_gi_v, r_hist);

    let p_ssr_h = rdg_graph::add_pass(g, "ssr_h", rdg_graph::QUALITY_ALL);
    let _ = rdg_graph::pass_read(g, p_ssr_h, ids.ssr_raw);
    let _ = rdg_graph::pass_write(g, p_ssr_h, ids.ssr_tmp);
    let p_ssr_v = rdg_graph::add_pass(g, "ssr_v", rdg_graph::QUALITY_ALL);
    let _ = rdg_graph::pass_read(g, p_ssr_v, ids.ssr_tmp);
    let _ = rdg_graph::pass_write(g, p_ssr_v, r_hist);

    let p_def = rdg_graph::add_pass(g, "deferred", rdg_graph::QUALITY_ALL);
    let _ = rdg_graph::pass_read(g, p_def, ids.gtao_tex);
    let _ = rdg_graph::pass_read(g, p_def, r_hist);
    let _ = rdg_graph::pass_write(g, p_def, ids.hdr_lit);

    let p_dof = rdg_graph::add_pass(g, "trans_dof", rdg_graph::QUALITY_ALL);
    let _ = rdg_graph::pass_read(g, p_dof, ids.hdr_lit);
    let _ = rdg_graph::pass_write(g, p_dof, ids.dof_tex);

    let p_bd0 = rdg_graph::add_pass(g, "bloom_d0", rdg_graph::QUALITY_ALL);
    let _ = rdg_graph::pass_read(g, p_bd0, ids.hdr_lit);
    let _ = rdg_graph::pass_read(g, p_bd0, ids.dof_tex);
    let _ = rdg_graph::pass_write(g, p_bd0, ids.bloom_0);
    let p_bd1 = rdg_graph::add_pass(g, "bloom_d1", rdg_graph::QUALITY_ALL);
    let _ = rdg_graph::pass_read(g, p_bd1, ids.bloom_0);
    let _ = rdg_graph::pass_write(g, p_bd1, ids.bloom_1);
    let p_bd2 = rdg_graph::add_pass(g, "bloom_d2", rdg_graph::QUALITY_ALL);
    let _ = rdg_graph::pass_read(g, p_bd2, ids.bloom_1);
    let _ = rdg_graph::pass_write(g, p_bd2, ids.bloom_2);
    let p_bd3 = rdg_graph::add_pass(g, "bloom_d3", rdg_graph::QUALITY_ALL);
    let _ = rdg_graph::pass_read(g, p_bd3, ids.bloom_2);
    let _ = rdg_graph::pass_write(g, p_bd3, ids.bloom_3);
    let p_bd4 = rdg_graph::add_pass(g, "bloom_d4", rdg_graph::QUALITY_ALL);
    let _ = rdg_graph::pass_read(g, p_bd4, ids.bloom_3);
    let _ = rdg_graph::pass_write(g, p_bd4, ids.bloom_4);

    let p_bu3 = rdg_graph::add_pass(g, "bloom_u3", rdg_graph::QUALITY_ALL);
    let _ = rdg_graph::pass_read(g, p_bu3, ids.bloom_4);
    let _ = rdg_graph::pass_read(g, p_bu3, ids.bloom_3);
    let _ = rdg_graph::pass_write(g, p_bu3, ids.bloom_up_3);
    let p_bu2 = rdg_graph::add_pass(g, "bloom_u2", rdg_graph::QUALITY_ALL);
    let _ = rdg_graph::pass_read(g, p_bu2, ids.bloom_up_3);
    let _ = rdg_graph::pass_read(g, p_bu2, ids.bloom_2);
    let _ = rdg_graph::pass_write(g, p_bu2, ids.bloom_up_2);
    let p_bu1 = rdg_graph::add_pass(g, "bloom_u1", rdg_graph::QUALITY_ALL);
    let _ = rdg_graph::pass_read(g, p_bu1, ids.bloom_up_2);
    let _ = rdg_graph::pass_read(g, p_bu1, ids.bloom_1);
    let _ = rdg_graph::pass_write(g, p_bu1, ids.bloom_up_1);
    let p_bu0 = rdg_graph::add_pass(g, "bloom_u0", rdg_graph::QUALITY_ALL);
    let _ = rdg_graph::pass_read(g, p_bu0, ids.bloom_up_1);
    let _ = rdg_graph::pass_read(g, p_bu0, ids.bloom_0);
    let _ = rdg_graph::pass_write(g, p_bu0, ids.bloom_up_0);

    let p_tm = rdg_graph::add_pass(g, "tonemap", rdg_graph::QUALITY_ALL);
    let _ = rdg_graph::pass_read(g, p_tm, ids.hdr_lit);
    let _ = rdg_graph::pass_read(g, p_tm, ids.dof_tex);
    let _ = rdg_graph::pass_read(g, p_tm, ids.bloom_up_0);
    let _ = rdg_graph::pass_write(g, p_tm, r_swap);

    return compile_and_allocate(pool, g, r_swap, wi, hi, quality_bit);
}

// Shared by the threaded renderer and the standalone JIT frame test.

struct MeshBindings {
    pipeline: u32,
    vertices: u32,
    indices: u32,
    srgb: u32,
    linear: u32,
    materials: u32,
    sampler: u32,
    owner: i64,
}

// Validate before narrowing the cooked range to the native signed ABI.
fn valid_draw_range(first: i64, count: i64, slot: i64) -> bool
    ensures result == (first >= 0 && count >= 0 && count <= 2147483647 &&
                       first <= 2147483647 - count && slot >= 0 && slot <= 2147483647)
{
    if first < 0 || count < 0 || count > 2147483647 || slot < 0 || slot > 2147483647 {
        return false;
    }
    first <= 2147483647 - count
}

fn draw_indexed(native: const gfx::NativeRhiDevice&, mesh: const MeshBindings&,
           first: i64, count: i64, slot: i64) -> bool {
    if !valid_draw_range(first, count, slot) { return false; }
    if count == 0 { return true; }
    gfx::native_draw_indexed_textures(native, mesh.pipeline, mesh.vertices, mesh.indices,
                                      first as i32, count as i32, mesh.srgb, mesh.linear,
                                      mesh.materials, mesh.sampler, slot as i32, mesh.owner) == 1
}

// The Vulkan adapter exposes bounded indexed SSBOs, not unrestricted bindless
// resources. Keep graphics presentation independent from this compute path.
fn vulkan_compute_mask_valid(mask: u32) -> bool
    ensures result == (mask == 65751)
{
    mask == 1 + 2 + 4 + 16 + 64 + 128 + 65536
}

// Vulkan guarantees at least 65535 groups along X. Each group writes
// 32 words, consuming 64 bytes per source stream.
fn interleave_size_valid(left: i64, right: i64, output: i64) -> bool
    ensures result == (left > 0 && left <= 4194240 && right == left && output == left * 2)
{
    if left <= 0 || left > 65535 * 64 || right != left { return false; }
    output == left * 2
}

fn interleave_streams(device: const gfx::NativeRhiDevice&, left: const u8[:], right: const u8[:],
                      output: u8[:], owner: i64) -> bool {
    if device.backend != gfx::BACKEND_VULKAN || owner <= 0 ||
       !interleave_size_valid(left.len, right.len, output.len) || left.len % 4 != 0 { return false; }
    let signal = gfx::native_next_serial(device);
    if signal <= 0 || gfx::native_owner_acquire(device, owner) != 1 { return false; }
    let table = gfx::native_descriptor_table_create(device, 3);
    let pipeline = gfx::native_pipeline_create(device, gfx::NATIVE_PIPELINE_INTERLEAVE, owner);
    let a = gfx::native_resource_create(device, gfx::NATIVE_RESOURCE_BUFFER, left.len, owner);
    let b = gfx::native_resource_create(device, gfx::NATIVE_RESOURCE_BUFFER, right.len, owner);
    let dst = gfx::native_resource_create(device, gfx::NATIVE_RESOURCE_BUFFER, output.len, owner);
    var ok = table.id != 0 && pipeline != 0 && a != 0 && b != 0 && dst != 0 &&
             gfx::native_resource_upload(device, a, 0, left, owner) == 1 &&
             gfx::native_resource_upload(device, b, 0, right, owner) == 1 &&
             gfx::native_command_begin(device, gfx::QUEUE_GRAPHICS, signal - 1, signal, owner) == 1;
    if ok {
        let groups = ((output.len + 127) / 128) as i32;
        ok = gfx::native_compute_encoder_begin(device, owner) == 1 &&
             gfx::native_bind_interleave(device, a, b, dst, owner) == 1 &&
             gfx::native_dispatch(device, pipeline, groups, 1, 1, owner) == 1 &&
             gfx::native_encoder_end(device) == 1 && gfx::native_command_end(device) == 1;
        if !ok { gfx::native_command_abort(device); }
    }
    if ok {
        var waited = gfx::native_fence_wait(device, gfx::QUEUE_GRAPHICS, signal);
        if waited == 0 && gfx::native_failure_code() == gfx::NATIVE_FAILURE_FENCE_TIMEOUT {
            waited = gfx::native_fence_wait(device, gfx::QUEUE_GRAPHICS, signal);
        }
        ok = waited == 1 && gfx::native_resource_readback(device, dst, output, owner) == 1;
    }
    if dst != 0 && !gfx::native_resource_release(device, dst, owner) { ok = false; }
    if b != 0 && !gfx::native_resource_release(device, b, owner) { ok = false; }
    if a != 0 && !gfx::native_resource_release(device, a, owner) { ok = false; }
    if pipeline != 0 && !gfx::native_pipeline_release(device, pipeline, owner) { ok = false; }
    if table.id != 0 && !gfx::native_descriptor_table_release(device, table) { ok = false; }
    gfx::native_owner_release(device, owner) == 1 && ok
}

fn probe_vulkan_compute(device: const gfx::NativeRhiDevice&) -> bool {
    let left: u8[8] = [1, 2, 3, 4, 9, 10, 11, 12];
    let right: u8[8] = [5, 6, 7, 8, 13, 14, 15, 16];
    var result_bytes: u8[16] = [0; 16];
    if !interleave_streams(device, left[..], right[..], result_bytes[..], 0x4B585F564B) { return false; }
    for i in 0..16 {
        if result_bytes[i] != (i + 1) as u8 { return false; }
    }
    true
}
