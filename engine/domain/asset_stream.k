// Async Asset & Nanite Cluster Residency Streaming Pager with Strict VRAM/IO Budgets (Wave 16 AB2).
namespace asset_stream;

import std;

const MAX_STREAM_PAGES: i64 = 128;
const PAGE_UNLOADED:    i64 = 0;
const PAGE_LOADING:     i64 = 1;
const PAGE_RESIDENT:    i64 = 2;

fn valid_page_idx(idx: i64, count: i64) -> bool
    requires count >= 0 && count <= MAX_STREAM_PAGES
    ensures result == (idx >= 0 && idx < count)
{
    return idx >= 0 && idx < count;
}

fn valid_page_state(st: i64) -> bool
    ensures result == (st >= PAGE_UNLOADED && st <= PAGE_RESIDENT)
{
    return st >= PAGE_UNLOADED && st <= PAGE_RESIDENT;
}

fn vram_within_budget(used_kb: i64, add_kb: i64, max_kb: i64) -> bool
    requires used_kb >= 0 && add_kb >= 0 && used_kb <= 100000000 && add_kb <= 100000000 && max_kb >= 0
    ensures result == (used_kb + add_kb <= max_kb)
{
    return used_kb + add_kb <= max_kb;
}

fn io_within_budget(used_io: i64, add_io: i64, max_io: i64) -> bool
    requires used_io >= 0 && add_io >= 0 && used_io <= 100000000 && add_io <= 100000000 && max_io >= 0
    ensures result == (used_io + add_io <= max_io)
{
    return used_io + add_io <= max_io;
}

fn can_evict_page(state: i64, pin_count: i64) -> bool
    requires pin_count >= 0
    ensures result == (state == PAGE_RESIDENT && pin_count == 0)
{
    return state == PAGE_RESIDENT && pin_count == 0;
}

fn priority_score_bounded(p: i64) -> i64
    ensures result >= 0 && result <= 1000
{
    if p < 0 { return 0; }
    if p > 1000 { return 1000; }
    return p;
}

struct StreamPage {
    asset_id:   i64 = 0,
    size_kb:    i64 = 64,
    state:      i64 = PAGE_UNLOADED,
    pin_count:  i64 = 0,
    priority:   i64 = 0,
    last_tick:  i64 = 0,
    requested:  bool = false,
}

struct StreamPager {
    pages:         StreamPage[128] = [StreamPage { .. }; 128],
    page_count:    i64             = 0,
    max_vram_kb:   i64             = 1024,
    used_vram_kb:  i64             = 0,
    max_io_kb:     i64             = 512,
    evictions:     i64             = 0,
    loads_done:    i64             = 0,
}

fn register_page(pg: StreamPager&, asset_id: i64, size_kb: i64) -> i64 {
    if pg.page_count >= MAX_STREAM_PAGES || size_kb <= 0 || size_kb > 1000000 { return -1; }
    let idx = pg.page_count;
    pg.pages[idx] = StreamPage { asset_id: asset_id, size_kb: size_kb, state: PAGE_UNLOADED, .. };
    pg.page_count += 1;
    return idx;
}

fn request_page(pg: StreamPager&, idx: i64, prio: i64, tick: i64) -> bool {
    let n = min(pg.page_count, MAX_STREAM_PAGES);
    if !valid_page_idx(idx, n) { return false; }
    pg.pages[idx].priority = priority_score_bounded(prio);
    pg.pages[idx].last_tick = tick;
    if pg.pages[idx].state == PAGE_UNLOADED { pg.pages[idx].requested = true; }
    return true;
}

fn pin_page(pg: StreamPager&, idx: i64) -> bool {
    let n = min(pg.page_count, MAX_STREAM_PAGES);
    if !valid_page_idx(idx, n) || pg.pages[idx].state != PAGE_RESIDENT { return false; }
    pg.pages[idx].pin_count += 1;
    return true;
}

fn unpin_page(pg: StreamPager&, idx: i64) -> bool {
    let n = min(pg.page_count, MAX_STREAM_PAGES);
    if !valid_page_idx(idx, n) || pg.pages[idx].pin_count <= 0 { return false; }
    pg.pages[idx].pin_count -= 1;
    return true;
}

fn evict_one_lru(pg: StreamPager&, exclude_idx: i64) -> bool {
    let n = min(pg.page_count, MAX_STREAM_PAGES);
    var victim: i64 = -1;
    var best_tick: i64 = 1000000000;
    for i in n {
        if i == exclude_idx { continue; }
        let p = pg.pages[i];
        if can_evict_page(p.state, max(0, p.pin_count)) && p.last_tick < best_tick {
            best_tick = p.last_tick;
            victim = i;
        }
    }
    if victim < 0 { return false; }
    pg.used_vram_kb = max(0, pg.used_vram_kb - pg.pages[victim].size_kb);
    pg.pages[victim].state = PAGE_UNLOADED;
    pg.pages[victim].requested = false;
    pg.evictions += 1;
    return true;
}

// Execute one streaming frame: service highest-priority requests within IO & VRAM budgets (evicting unpinned LRU pages!).
fn step_streaming(pg: StreamPager&, tick: i64) -> i64 {
    let n = min(pg.page_count, MAX_STREAM_PAGES);
    var frame_io: i64 = 0;
    var loaded_now: i64 = 0;

    for _ in n {
        var best: i64 = -1;
        var best_p: i64 = -1;
        for i in n {
            if pg.pages[i].state == PAGE_UNLOADED && pg.pages[i].requested && pg.pages[i].priority > best_p {
                best_p = pg.pages[i].priority;
                best = i;
            }
        }
        if best < 0 { break; }
        let sz = pg.pages[best].size_kb;
        if !io_within_budget(frame_io, sz, pg.max_io_kb) { break; }

        while !vram_within_budget(pg.used_vram_kb, sz, pg.max_vram_kb) {
            if !evict_one_lru(pg, best) { break; }
        }
        if !vram_within_budget(pg.used_vram_kb, sz, pg.max_vram_kb) { break; }

        pg.pages[best].state = PAGE_RESIDENT;
        pg.pages[best].requested = false;
        pg.pages[best].last_tick = tick;
        pg.used_vram_kb += sz;
        frame_io += sz;
        pg.loads_done += 1;
        loaded_now += 1;
    }
    return loaded_now;
}
