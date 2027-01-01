// Pure-K frame-context domain for the multi-core render pipeline.
//
// Three fixed contexts provide bounded 3-in-flight Game/Render/GPU overlap
// (Game recording N+1, Render encoding N, GPU retiring N-1). Scalar predicates
// carry native SMT contracts, while reference mutators are covered by
// FramePipeline.tla and the live frame benchmark.
namespace frame_pipeline;

import std;

let FRAME_CONTEXT_COUNT:   i64 = 3;
let MAX_FRAME_INSTANCES:   i64 = 100000;
let MAX_FRAME_CHUNKS:      i64 = 100000;
let FRAME_STATE_FREE:      i32 = 0;
let FRAME_STATE_RECORDING: i32 = 1;
let FRAME_STATE_SUBMITTED: i32 = 2;
let MAX_FRAME_SERIAL:      i64 = 9000000000000000000;

fn valid_instance_count(count: i64) -> bool
    ensures result == (count >= 0 && count <= MAX_FRAME_INSTANCES)
{
    return count >= 0 && count <= MAX_FRAME_INSTANCES;
}

fn clamp_instance_count(count: i64) -> i64
    ensures result >= 0 && result <= MAX_FRAME_INSTANCES
{
    if count < 0 { return 0; }
    if count > MAX_FRAME_INSTANCES { return MAX_FRAME_INSTANCES; }
    return count;
}

fn valid_chunk_size(chunk_size: i64) -> bool
    ensures result == (chunk_size >= 1 && chunk_size <= MAX_FRAME_INSTANCES)
{
    return chunk_size >= 1 && chunk_size <= MAX_FRAME_INSTANCES;
}

fn valid_work_item_count(count: i64) -> bool
    ensures result == (count >= 0 && count <= MAX_FRAME_INSTANCES)
{
    return count >= 0 && count <= MAX_FRAME_INSTANCES;
}

fn frame_chunk_count(instance_count: i64, chunk_size: i64) -> i64 {
    if instance_count <= 0 { return 0; }
    return (instance_count + chunk_size - 1) / chunk_size;
}

fn valid_context_index(index: i64) -> bool
    ensures result == (index >= 0 && index < FRAME_CONTEXT_COUNT)
{
    return index >= 0 && index < FRAME_CONTEXT_COUNT;
}

fn valid_frame_state(state: i32) -> bool
    ensures result == (state >= FRAME_STATE_FREE && state <= FRAME_STATE_SUBMITTED)
{
    return state >= FRAME_STATE_FREE && state <= FRAME_STATE_SUBMITTED;
}

fn can_begin(active: i64, state0: i32, state1: i32) -> bool
    requires active >= -1 && active < FRAME_CONTEXT_COUNT
    requires state0 >= FRAME_STATE_FREE && state0 <= FRAME_STATE_SUBMITTED
    requires state1 >= FRAME_STATE_FREE && state1 <= FRAME_STATE_SUBMITTED
    ensures result == (active == -1 &&
        (state0 == FRAME_STATE_FREE || state1 == FRAME_STATE_FREE))
{
    return active == -1 &&
        (state0 == FRAME_STATE_FREE || state1 == FRAME_STATE_FREE);
}

fn can_begin3(active: i64, state0: i32, state1: i32, state2: i32) -> bool
    requires active >= -1 && active < FRAME_CONTEXT_COUNT
    requires state0 >= FRAME_STATE_FREE && state0 <= FRAME_STATE_SUBMITTED
    requires state1 >= FRAME_STATE_FREE && state1 <= FRAME_STATE_SUBMITTED
    requires state2 >= FRAME_STATE_FREE && state2 <= FRAME_STATE_SUBMITTED
    ensures result == (active == -1 &&
        (state0 == FRAME_STATE_FREE || state1 == FRAME_STATE_FREE || state2 == FRAME_STATE_FREE))
{
    return active == -1 &&
        (state0 == FRAME_STATE_FREE || state1 == FRAME_STATE_FREE || state2 == FRAME_STATE_FREE);
}

struct FramePipeline {
    active_context:         i64  = -1,
    next_generation:        i64  = 1,
    next_serial:            i64  = 1,
    completed_serial:       i64  = 0,
    frames_started:         i64  = 0,
    frames_submitted:       i64  = 0,
    last_begin_ok:          bool = false,
    retire_count:           i64  = 0,
    retire_rejects:         i64  = 0,
    last_retire_serial:     i64  = 0,
    context0_state:         i32  = FRAME_STATE_FREE,
    context0_generation:    i64  = 0,
    context0_instances:     i64  = 0,
    context0_chunks:        i64  = 0,
    context0_checksum:      u64  = 0,
    context0_serial:        i64  = 0,
    context0_draw_items:    i64  = 0,
    context0_cull_items:    i64  = 0,
    context0_sort_items:    i64  = 0,
    context0_uniform_items: i64  = 0,
    context0_work_checksum: u64  = 0,
    context1_state:         i32  = FRAME_STATE_FREE,
    context1_generation:    i64  = 0,
    context1_instances:     i64  = 0,
    context1_chunks:        i64  = 0,
    context1_checksum:      u64  = 0,
    context1_serial:        i64  = 0,
    context1_draw_items:    i64  = 0,
    context1_cull_items:    i64  = 0,
    context1_sort_items:    i64  = 0,
    context1_uniform_items: i64  = 0,
    context1_work_checksum: u64  = 0,
    context2_state:         i32  = FRAME_STATE_FREE,
    context2_generation:    i64  = 0,
    context2_instances:     i64  = 0,
    context2_chunks:        i64  = 0,
    context2_checksum:      u64  = 0,
    context2_serial:        i64  = 0,
    context2_draw_items:    i64  = 0,
    context2_cull_items:    i64  = 0,
    context2_sort_items:    i64  = 0,
    context2_uniform_items: i64  = 0,
    context2_work_checksum: u64  = 0,
}

fn reset(p: FramePipeline&) {
    p.active_context = -1;
    p.next_generation = 1;
    p.next_serial = 1;
    p.completed_serial = 0;
    p.frames_started = 0;
    p.frames_submitted = 0;
    p.last_begin_ok = false;
    p.retire_count = 0;
    p.retire_rejects = 0;
    p.last_retire_serial = 0;
    p.context0_state = FRAME_STATE_FREE;
    p.context0_generation = 0;
    p.context0_instances = 0;
    p.context0_chunks = 0;
    p.context0_checksum = 0;
    p.context0_serial = 0;
    p.context0_draw_items = 0;
    p.context0_cull_items = 0;
    p.context0_sort_items = 0;
    p.context0_uniform_items = 0;
    p.context0_work_checksum = 0;
    p.context1_state = FRAME_STATE_FREE;
    p.context1_generation = 0;
    p.context1_instances = 0;
    p.context1_chunks = 0;
    p.context1_checksum = 0;
    p.context1_serial = 0;
    p.context1_draw_items = 0;
    p.context1_cull_items = 0;
    p.context1_sort_items = 0;
    p.context1_uniform_items = 0;
    p.context1_work_checksum = 0;
    p.context2_state = FRAME_STATE_FREE;
    p.context2_generation = 0;
    p.context2_instances = 0;
    p.context2_chunks = 0;
    p.context2_checksum = 0;
    p.context2_serial = 0;
    p.context2_draw_items = 0;
    p.context2_cull_items = 0;
    p.context2_sort_items = 0;
    p.context2_uniform_items = 0;
    p.context2_work_checksum = 0;
}

fn begin_frame(p: FramePipeline&, instance_count: i64, chunk_size: i64 = 1024) -> bool
    requires instance_count >= 0 && instance_count <= MAX_FRAME_INSTANCES
    requires chunk_size >= 1 && chunk_size <= MAX_FRAME_INSTANCES
    requires p.active_context >= -1 && p.active_context < FRAME_CONTEXT_COUNT
    requires p.context0_state >= FRAME_STATE_FREE && p.context0_state <= FRAME_STATE_SUBMITTED
    requires p.context1_state >= FRAME_STATE_FREE && p.context1_state <= FRAME_STATE_SUBMITTED
    requires p.context2_state >= FRAME_STATE_FREE && p.context2_state <= FRAME_STATE_SUBMITTED
    requires p.next_generation >= 1 && p.next_generation < MAX_FRAME_SERIAL
    requires p.frames_started >= 0 && p.frames_started < MAX_FRAME_SERIAL
{
    p.last_begin_ok = false;
    if p.next_generation <= 0 || p.next_generation >= MAX_FRAME_SERIAL || p.frames_started < 0 { return false; }
    if !can_begin3(p.active_context, p.context0_state, p.context1_state, p.context2_state) { return false; }
    let chunks = frame_chunk_count(instance_count, chunk_size);
    var idx: i64 = -1;
    if p.context0_state == FRAME_STATE_FREE { idx = 0; }
    else if p.context1_state == FRAME_STATE_FREE { idx = 1; }
    else if p.context2_state == FRAME_STATE_FREE { idx = 2; }
    else { return false; }
    if idx == 0 {
        p.context0_state = FRAME_STATE_RECORDING;
        p.context0_generation = p.next_generation;
        p.context0_instances = instance_count;
        p.context0_chunks = chunks;
        p.context0_checksum = 0;
        p.context0_serial = 0;
        p.context0_draw_items = 0;
        p.context0_cull_items = 0;
        p.context0_sort_items = 0;
        p.context0_uniform_items = 0;
        p.context0_work_checksum = 0;
    } else if idx == 1 {
        p.context1_state = FRAME_STATE_RECORDING;
        p.context1_generation = p.next_generation;
        p.context1_instances = instance_count;
        p.context1_chunks = chunks;
        p.context1_checksum = 0;
        p.context1_serial = 0;
        p.context1_draw_items = 0;
        p.context1_cull_items = 0;
        p.context1_sort_items = 0;
        p.context1_uniform_items = 0;
        p.context1_work_checksum = 0;
    } else {
        p.context2_state = FRAME_STATE_RECORDING;
        p.context2_generation = p.next_generation;
        p.context2_instances = instance_count;
        p.context2_chunks = chunks;
        p.context2_checksum = 0;
        p.context2_serial = 0;
        p.context2_draw_items = 0;
        p.context2_cull_items = 0;
        p.context2_sort_items = 0;
        p.context2_uniform_items = 0;
        p.context2_work_checksum = 0;
    }
    p.next_generation += 1;
    p.active_context = idx;
    p.frames_started += 1;
    p.last_begin_ok = true;
    return true;
}

fn record_checksum(p: FramePipeline&, checksum: u64) -> bool
    requires p.active_context >= -1 && p.active_context < FRAME_CONTEXT_COUNT
{
    if p.active_context < 0 || p.active_context >= FRAME_CONTEXT_COUNT { return false; }
    if p.active_context == 0 {
        if p.context0_state != FRAME_STATE_RECORDING { return false; }
        p.context0_checksum = checksum;
    } else if p.active_context == 1 {
        if p.context1_state != FRAME_STATE_RECORDING { return false; }
        p.context1_checksum = checksum;
    } else {
        if p.context2_state != FRAME_STATE_RECORDING { return false; }
        p.context2_checksum = checksum;
    }
    return true;
}

fn record_work_profile(p: FramePipeline&, draw_items: i64, cull_items: i64,
                       sort_items: i64, uniform_items: i64,
                       work_checksum: u64) -> bool
    requires draw_items >= 0 && draw_items <= MAX_FRAME_INSTANCES
    requires cull_items >= 0 && cull_items <= MAX_FRAME_INSTANCES
    requires sort_items >= 0 && sort_items <= MAX_FRAME_INSTANCES
    requires uniform_items >= 0 && uniform_items <= MAX_FRAME_INSTANCES
{
    if p.active_context < 0 || p.active_context >= FRAME_CONTEXT_COUNT { return false; }
    if p.active_context == 0 {
        if p.context0_state != FRAME_STATE_RECORDING { return false; }
        p.context0_draw_items = draw_items;
        p.context0_cull_items = cull_items;
        p.context0_sort_items = sort_items;
        p.context0_uniform_items = uniform_items;
        p.context0_work_checksum = work_checksum;
    } else if p.active_context == 1 {
        if p.context1_state != FRAME_STATE_RECORDING { return false; }
        p.context1_draw_items = draw_items;
        p.context1_cull_items = cull_items;
        p.context1_sort_items = sort_items;
        p.context1_uniform_items = uniform_items;
        p.context1_work_checksum = work_checksum;
    } else {
        if p.context2_state != FRAME_STATE_RECORDING { return false; }
        p.context2_draw_items = draw_items;
        p.context2_cull_items = cull_items;
        p.context2_sort_items = sort_items;
        p.context2_uniform_items = uniform_items;
        p.context2_work_checksum = work_checksum;
    }
    return true;
}

fn active_work_item_count(p: const FramePipeline&) -> i64 {
    if p.active_context == 0 {
        return p.context0_draw_items + p.context0_cull_items +
               p.context0_sort_items + p.context0_uniform_items;
    }
    if p.active_context == 1 {
        return p.context1_draw_items + p.context1_cull_items +
               p.context1_sort_items + p.context1_uniform_items;
    }
    if p.active_context == 2 {
        return p.context2_draw_items + p.context2_cull_items +
               p.context2_sort_items + p.context2_uniform_items;
    }
    return 0;
}

fn submit_frame(p: FramePipeline&) -> i64
    requires p.next_serial >= 1 && p.next_serial < MAX_FRAME_SERIAL
    requires p.frames_submitted >= 0 && p.frames_submitted < MAX_FRAME_SERIAL
{
    if p.active_context < 0 || p.active_context >= FRAME_CONTEXT_COUNT { return 0; }
    if p.next_serial <= 0 || p.next_serial >= MAX_FRAME_SERIAL || p.frames_submitted < 0 { return 0; }
    let serial = p.next_serial;
    if p.active_context == 0 {
        if p.context0_state != FRAME_STATE_RECORDING { return 0; }
        p.context0_state = FRAME_STATE_SUBMITTED;
        p.context0_serial = serial;
    } else if p.active_context == 1 {
        if p.context1_state != FRAME_STATE_RECORDING { return 0; }
        p.context1_state = FRAME_STATE_SUBMITTED;
        p.context1_serial = serial;
    } else {
        if p.context2_state != FRAME_STATE_RECORDING { return 0; }
        p.context2_state = FRAME_STATE_SUBMITTED;
        p.context2_serial = serial;
    }
    p.next_serial = serial + 1;
    p.active_context = -1;
    p.frames_submitted += 1;
    return serial;
}

fn valid_completion_serial(completed_serial: i64, next_serial: i64) -> bool
    requires completed_serial >= 0 && completed_serial < MAX_FRAME_SERIAL
    requires next_serial >= 1 && next_serial < MAX_FRAME_SERIAL
    ensures result == (completed_serial < next_serial)
{
    return completed_serial < next_serial;
}

fn can_retire(p: const FramePipeline&, completed_serial: i64) -> bool
    requires completed_serial >= 0 && completed_serial < MAX_FRAME_SERIAL
    requires p.completed_serial >= 0 && p.completed_serial < MAX_FRAME_SERIAL
    requires p.next_serial >= 1 && p.next_serial < MAX_FRAME_SERIAL
{
    if completed_serial <= p.completed_serial || completed_serial >= p.next_serial { return false; }
    (p.context0_state == FRAME_STATE_SUBMITTED && p.context0_serial <= completed_serial) ||
    (p.context1_state == FRAME_STATE_SUBMITTED && p.context1_serial <= completed_serial) ||
    (p.context2_state == FRAME_STATE_SUBMITTED && p.context2_serial <= completed_serial)
}

fn retire(p: FramePipeline&, serial: i64) -> bool
    requires serial >= 0 && serial < MAX_FRAME_SERIAL
    requires p.completed_serial >= 0 && p.completed_serial < MAX_FRAME_SERIAL
    requires p.next_serial >= 1 && p.next_serial < MAX_FRAME_SERIAL
{
    if serial <= p.completed_serial || serial >= p.next_serial { return false; }
    var retired = false;
    if p.context0_state == FRAME_STATE_SUBMITTED && p.context0_serial <= serial {
        p.context0_state = FRAME_STATE_FREE;
        p.context0_serial = 0;
        retired = true;
    }
    if p.context1_state == FRAME_STATE_SUBMITTED && p.context1_serial <= serial {
        p.context1_state = FRAME_STATE_FREE;
        p.context1_serial = 0;
        retired = true;
    }
    if p.context2_state == FRAME_STATE_SUBMITTED && p.context2_serial <= serial {
        p.context2_state = FRAME_STATE_FREE;
        p.context2_serial = 0;
        retired = true;
    }
    if retired { p.completed_serial = serial; }
    return retired;
}

fn retire_completed(p: FramePipeline&, completed_serial: i64) -> bool
    requires completed_serial >= 0 && completed_serial < MAX_FRAME_SERIAL
    requires p.completed_serial >= 0 && p.completed_serial < MAX_FRAME_SERIAL
    requires p.next_serial >= 1 && p.next_serial < MAX_FRAME_SERIAL
{
    if !valid_completion_serial(completed_serial, p.next_serial) || completed_serial <= p.completed_serial {
        p.retire_rejects += 1;
        return false;
    }
    let retired = retire(p, completed_serial);
    if retired {
        p.retire_count += 1;
        p.last_retire_serial = completed_serial;
    }
    return retired;
}

fn live_context_count(p: const FramePipeline&) -> i64 {
    var count: i64 = 0;
    if p.context0_state != FRAME_STATE_FREE { count += 1; }
    if p.context1_state != FRAME_STATE_FREE { count += 1; }
    if p.context2_state != FRAME_STATE_FREE { count += 1; }
    return count;
}

fn in_flight_count(p: const FramePipeline&) -> i64 {
    var count: i64 = 0;
    if p.context0_state == FRAME_STATE_SUBMITTED { count += 1; }
    if p.context1_state == FRAME_STATE_SUBMITTED { count += 1; }
    if p.context2_state == FRAME_STATE_SUBMITTED { count += 1; }
    return count;
}

fn active_instance_count(p: const FramePipeline&) -> i64 {
    if p.active_context == 0 { return p.context0_instances; }
    if p.active_context == 1 { return p.context1_instances; }
    if p.active_context == 2 { return p.context2_instances; }
    return 0;
}

fn active_chunk_count(p: const FramePipeline&) -> i64 {
    if p.active_context == 0 { return p.context0_chunks; }
    if p.active_context == 1 { return p.context1_chunks; }
    if p.active_context == 2 { return p.context2_chunks; }
    return 0;
}
