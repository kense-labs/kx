// Pure-K UE5 Virtual Shadow Maps (VSM) Physical Shadow Page Pool & LRU Allocator.
// Maps up to 64 dynamic lights (directional clipmaps + local spotlights) onto a fixed 4096x4096
// DEPTH32F physical shadow pool (32x32 = 1,024 physical 128x128 pages) with cross-frame caching!
namespace vsm_pages;

import std;
import vec;

let VSM_PHYS_TILES_X: i64 = 32;
let VSM_PHYS_TILES_Y: i64 = 32;
let VSM_PHYS_PAGES:   i64 = 1024; // 32 * 32
let VSM_TILE_PX:      i64 = 128;  // 32 * 128 = 4096 px
let VSM_ATLAS_PX:     i64 = 4096;
let VSM_MAX_LIGHTS:   i64 = 64;
let VSM_VIRT_DIM:     i64 = 16;   // 16 x 16 virtual pages per light
let VSM_VIRT_SLOTS:   i64 = 16384; // 64 * 16 * 16
let VSM_CLIPMAP_16K_PX: i64 = 16384;
let PAGE_KIND_STATIC:   i64 = 0;
let PAGE_KIND_DYNAMIC:  i64 = 1;

// Formal physical page index validator (native K SMT target).
fn valid_phys_page(page_id: i64) -> bool
    ensures result == (page_id >= 0 && page_id < 1024)
{
    return page_id >= 0 && page_id < 1024;
}

// Formal physical tile pixel origin proof: guaranteed strictly inside [0, 4096 - 128] (native K SMT target).
fn phys_tile_x(page_id: i64) -> i64
    requires page_id >= 0 && page_id < 1024
    ensures result >= 0 && result <= 3968
{
    let tx = page_id - (page_id / 32) * 32;
    return tx * 128;
}

fn phys_tile_y(page_id: i64) -> i64
    requires page_id >= 0 && page_id < 1024
    ensures result >= 0 && result <= 3968
{
    let ty = page_id / 32;
    return ty * 128;
}

// Formal virtual page key bijection into [0, 16384) (native K SMT target).
fn virtual_key(light_id: i64, vx: i64, vy: i64) -> i64
    requires light_id >= 0 && light_id < 64 && vx >= 0 && vx < 16 && vy >= 0 && vy < 16
    ensures result >= 0 && result < 16384
{
    return (light_id * 16 + vy) * 16 + vx;
}

struct PhysPage {
    allocated:      bool = false,
    dirty:          bool = true,
    kind:           i64  = PAGE_KIND_STATIC,
    virt_key:       i32  = -1,
    last_frame:     i64  = 0,
    rendered_frame: i64  = 0,
}

struct Pool {
    pages:                 PhysPage[1024] = [PhysPage { .. }; 1024],
    virt_to_phys:          i32[16384]     = [-1; 16384],
    frame_idx:             i64            = 0,
    cache_hits:            i64            = 0,
    cache_miss:            i64            = 0,
    evictions:             i64            = 0,
    static_budget:         i64            = 768,
    dynamic_budget:        i64            = 256,
    dynamic_invalidations: i64            = 0,
}

fn reset(p: Pool&) {
    for i in VSM_PHYS_PAGES { p.pages[i] = PhysPage { .. }; }
    for i in VSM_VIRT_SLOTS { p.virt_to_phys[i] = -1; }
    p.frame_idx = 0;
    p.cache_hits = 0;
    p.cache_miss = 0;
    p.evictions = 0;
}

fn begin_frame(p: Pool&) {
    p.frame_idx += 1;
    p.cache_hits = 0;
    p.cache_miss = 0;
}

// Request a physical 128x128 shadow page for (light_id, vx, vy).
// Returns (phys_page_id, needs_render). Static untouched pages hit cache with needs_render=false!
fn request_page(p: Pool&, light_id: i64, vx: i64, vy: i64) -> i64, bool {
    if light_id < 0 || light_id >= VSM_MAX_LIGHTS || vx < 0 || vx >= VSM_VIRT_DIM || vy < 0 || vy >= VSM_VIRT_DIM {
        return -1, false;
    }
    let vk = virtual_key(light_id, vx, vy);
    let existing = p.virt_to_phys[vk] as i64;
    if valid_phys_page(existing) && p.pages[existing].allocated && p.pages[existing].virt_key == (vk as i32) {
        p.pages[existing].last_frame = p.frame_idx;
        let need = p.pages[existing].dirty;
        p.pages[existing].dirty = false;
        if !need {
            p.cache_hits += 1;
        } else {
            p.pages[existing].rendered_frame = p.frame_idx;
            p.cache_miss += 1;
        }
        return existing, need;
    }

    // Allocate free physical page, or evict LRU page from an older frame
    var chosen: i64 = -1;
    var oldest_f: i64 = p.frame_idx + 1;
    for i in VSM_PHYS_PAGES {
        if !p.pages[i].allocated {
            chosen = i;
            break;
        }
        if p.pages[i].last_frame < oldest_f {
            oldest_f = p.pages[i].last_frame;
            chosen = i;
        }
    }
    if !valid_phys_page(chosen) { return -1, false; }

    if p.pages[chosen].allocated {
        let old_vk = p.pages[chosen].virt_key as i64;
        if old_vk >= 0 && old_vk < VSM_VIRT_SLOTS {
            p.virt_to_phys[old_vk] = -1;
        }
        p.evictions += 1;
    }
    p.pages[chosen] = PhysPage {
        allocated: true,
        dirty: false,
        virt_key: vk as i32,
        last_frame: p.frame_idx,
        rendered_frame: p.frame_idx,
    };
    p.virt_to_phys[vk] = chosen as i32;
    p.cache_miss += 1;
    return chosen, true;
}

// Invalidate all cached shadow pages for a light when dynamic geometry moves inside its frustum.
fn invalidate_light(p: Pool&, light_id: i64) -> i64 {
    if light_id < 0 || light_id >= VSM_MAX_LIGHTS { return 0; }
    var count: i64 = 0;
    let base = light_id * VSM_VIRT_DIM * VSM_VIRT_DIM;
    for k in (VSM_VIRT_DIM * VSM_VIRT_DIM) {
        let pid = p.virt_to_phys[base + k] as i64;
        if valid_phys_page(pid) && p.pages[pid].allocated {
            p.pages[pid].dirty = true;
            count += 1;
        }
    }
    return count;
}

fn cache_hit_ratio(p: const Pool&) -> f32 {
    let tot = p.cache_hits + p.cache_miss;
    if tot <= 0 { return 1.0; }
    return (p.cache_hits as f32) / tot;
}

// Formal rectangular virtual page invalidation bounds proof (native K SMT target).
fn valid_page_rect(vx0: i64, vy0: i64, vx1: i64, vy1: i64) -> bool
    ensures result == (vx0 >= 0 && vy0 >= 0 && vx1 < 16 && vy1 < 16 && vx0 <= vx1 && vy0 <= vy1)
{
    return vx0 >= 0 && vy0 >= 0 && vx1 < 16 && vy1 < 16 && vx0 <= vx1 && vy0 <= vy1;
}

// Fine-grained dynamic-object shadow page invalidation: only dirty pages overlapped by moving geometry!
fn invalidate_rect(p: Pool&, light_id: i64, vx0_in: i64, vy0_in: i64, vx1_in: i64, vy1_in: i64) -> i64 {
    if light_id < 0 || light_id >= VSM_MAX_LIGHTS { return 0; }
    let vx0 = clamp(vx0_in, 0, VSM_VIRT_DIM - 1);
    let vy0 = clamp(vy0_in, 0, VSM_VIRT_DIM - 1);
    let vx1 = clamp(vx1_in, vx0, VSM_VIRT_DIM - 1);
    let vy1 = clamp(vy1_in, vy0, VSM_VIRT_DIM - 1);
    if !valid_page_rect(vx0, vy0, vx1, vy1) { return 0; }
    var count: i64 = 0;
    var y = vy0;
    while y <= vy1 {
        var x = vx0;
        while x <= vx1 {
            let vk = virtual_key(light_id, x, y);
            let pid = p.virt_to_phys[vk] as i64;
            if valid_phys_page(pid) && p.pages[pid].allocated {
                p.pages[pid].dirty = true;
                count += 1;
            }
            x += 1;
        }
        y += 1;
    }
    return count;
}

// Process a GPU depth-marking bitset (`512 x u32` = 16,384 virtual page request bits) into physical allocations!
// Appends `(light_id, vx, vy, phys_page)` tuples that actually require rendering (static hits skipped -> 0 draws!).
struct VsmRenderJob {
    light_id:  i32 = 0,
    vx:        i32 = 0,
    vy:        i32 = 0,
    phys_page: i32 = 0,
}

// Formal VSM tile sub-frustum crop bounds validator (native K SMT target).
fn valid_page_crop(vx: i64, vy: i64) -> bool
    ensures result == (vx >= 0 && vx < 16 && vy >= 0 && vy < 16)
{
    return vx >= 0 && vx < 16 && vy >= 0 && vy < 16;
}

// Formal GPU page-table entry packer (native K SMT target):
// Encodes `(valid << 16) | (phys_ty << 8) | phys_tx` strictly within [0, 131072).
fn pack_page_table_entry(phys_tx: i64, phys_ty: i64, valid: i64) -> i64
    requires phys_tx >= 0 && phys_tx < 32 && phys_ty >= 0 && phys_ty < 32 && valid >= 0 && valid <= 1
    ensures result >= 0 && result < 131072
{
    return valid * 65536 + phys_ty * 256 + phys_tx;
}

// Return NDC sub-frustum crop `(sx, sy, ox, oy)` zooming exact 1/16 x 1/16 virtual page (vx, vy)
// to full [-1, 1] clip space so every 128x128 physical tile delivers full 2048x2048 virtual resolution!
fn page_crop_ndc(vx: i64, vy: i64) -> float4 {
    let cx = clamp(vx, 0, VSM_VIRT_DIM - 1) as f32;
    let cy = clamp(vy, 0, VSM_VIRT_DIM - 1) as f32;
    let dim = VSM_VIRT_DIM as f32;
    // UV [cx/dim .. (cx+1)/dim] -> NDC x = 2*u - 1, NDC y = 1 - 2*v
    // Crop maps tile center to (0,0) and scales by `dim`:
    // x' = dim * x - (2*cx + 1 - dim) = dim * x + (dim - 1 - 2*cx)
    // y' = dim * y + (2*cy + 1 - dim)
    return float4 { dim, dim, dim - 1.0 - 2.0 * cx, 2.0 * cy + 1.0 - dim };
}

// Build GPU Page Table (`out_table[vk]` for up to 17 lights * 256 pages = 4352 u32 entries):
// Entry format: `(valid << 16) | (phys_ty << 8) | phys_tx`, plus bit 17 = rendered_this_frame (debug).
fn build_gpu_page_table(p: const Pool&, max_lights: i64, out_table: u32[:]) -> i64 {
    let lcnt = clamp(max_lights, 0, VSM_MAX_LIGHTS);
    let total = min(out_table.len, lcnt * VSM_VIRT_DIM * VSM_VIRT_DIM);
    var mapped: i64 = 0;
    for vk in total {
        let pid = p.virt_to_phys[vk] as i64;
        if valid_phys_page(pid) && p.pages[pid].allocated && !p.pages[pid].dirty {
            let ptx = pid - (pid / VSM_PHYS_TILES_X) * VSM_PHYS_TILES_X;
            let pty = pid / VSM_PHYS_TILES_X;
            let fresh: u32 = if p.pages[pid].rendered_frame == p.frame_idx { 131072 } else { 0 };
            out_table[vk] = (pack_page_table_entry(ptx, pty, 1) as u32) | fresh;
            mapped += 1;
        } else {
            out_table[vk] = 0;
        }
    }
    return mapped;
}

fn process_gpu_request_bitset(p: Pool&, bitset: const u32[:], out_jobs: VsmRenderJob[>..]&) -> i64 {
    out_jobs.clear();
    let max_words = min(bitset.len, VSM_VIRT_SLOTS / 32);
    for wi in max_words {
        var bits = bitset[wi];
        if bits == 0 { continue; }
        for b in 32 {
            if ((bits >> (b as u32)) & 1) == 0 { continue; }
            let vk = wi * 32 + b;
            let light_id = vk / 256;
            let rem = vk - light_id * 256;
            let vy = rem / 16;
            let vx = rem - vy * 16;
            let pid, need = request_page(p, light_id, vx, vy);
            if valid_phys_page(pid) && need {
                out_jobs.push(VsmRenderJob {
                    light_id: light_id as i32, vx: vx as i32, vy: vy as i32, phys_page: pid as i32,
                });
            }
        }
    }
    return out_jobs.len;
}

// --- 16k VSM Static / Dynamic Page Pool Separation ---

fn valid_page_kind(kind: i64) -> bool
    ensures result == (kind == PAGE_KIND_STATIC || kind == PAGE_KIND_DYNAMIC)
{
    return kind == PAGE_KIND_STATIC || kind == PAGE_KIND_DYNAMIC;
}

fn valid_static_dynamic_split(static_cap: i64, dyn_cap: i64) -> bool
    requires static_cap >= 0 && static_cap <= VSM_PHYS_PAGES
    requires dyn_cap >= 0 && dyn_cap <= VSM_PHYS_PAGES
    ensures result == (static_cap + dyn_cap == VSM_PHYS_PAGES)
{
    return static_cap + dyn_cap == VSM_PHYS_PAGES;
}

fn request_typed_page(p: Pool&, light_id: i64, vx: i64, vy: i64, kind: i64) -> i64, bool {
    let k = if valid_page_kind(kind) { kind } else { PAGE_KIND_STATIC };
    let pid, need = request_page(p, light_id, vx, vy);
    if valid_phys_page(pid) {
        p.pages[pid].kind = k;
    }
    return pid, need;
}

// Invalidate only dynamic shadow pages for `light_id`, preserving untouched static cached pages.
fn invalidate_dynamic_pages(p: Pool&, light_id: i64) -> i64 {
    if light_id < 0 || light_id >= VSM_MAX_LIGHTS { return 0; }
    var invalidated: i64 = 0;
    let base_vk = light_id * 256;
    for off in 256 {
        let pid = p.virt_to_phys[base_vk + off] as i64;
        if valid_phys_page(pid) && p.pages[pid].allocated && p.pages[pid].kind == PAGE_KIND_DYNAMIC {
            p.pages[pid].dirty = true;
            invalidated += 1;
        }
    }
    p.dynamic_invalidations += invalidated;
    return invalidated;
}
