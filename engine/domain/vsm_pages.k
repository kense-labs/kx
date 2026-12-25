// Pure-K UE5 Virtual Shadow Maps (VSM) Physical Shadow Page Pool & LRU Allocator.
// Maps up to 64 dynamic lights (directional clipmaps + local spotlights) onto a fixed 4096x4096
// DEPTH32F physical shadow pool (32x32 = 1,024 physical 128x128 pages) with cross-frame caching!
namespace vsm_pages;

import std;

let VSM_PHYS_TILES_X: i64 = 32;
let VSM_PHYS_TILES_Y: i64 = 32;
let VSM_PHYS_PAGES:   i64 = 1024; // 32 * 32
let VSM_TILE_PX:      i64 = 128;  // 32 * 128 = 4096 px
let VSM_ATLAS_PX:     i64 = 4096;
let VSM_MAX_LIGHTS:   i64 = 64;
let VSM_VIRT_DIM:     i64 = 16;   // 16 x 16 virtual pages per light
let VSM_VIRT_SLOTS:   i64 = 16384; // 64 * 16 * 16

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
    allocated:   bool = false,
    dirty:       bool = true,
    virt_key:    i32  = -1,
    last_frame:  i64  = 0,
}

struct Pool {
    pages:       PhysPage[1024] = [PhysPage { .. }; 1024],
    virt_to_phys: i32[16384]    = [-1; 16384],
    frame_idx:   i64            = 0,
    cache_hits:  i64            = 0,
    cache_miss:  i64            = 0,
    evictions:   i64            = 0,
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
        if !need { p.cache_hits += 1; } else { p.cache_miss += 1; }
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
