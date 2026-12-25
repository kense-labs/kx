// Pure-K, KRun-safe Godot-Aligned SceneTree Lifecycle, Groups & Prefab Instantiation Runtime.
// Enforces top-down `_enter_tree`, bottom-up `_ready` (children strictly before parent),
// O(1) 32-group membership bitmasks, Pause-Mode aware stepping, and live Prefab instantiation.
namespace scene_runtime;

import std;
import vec;
import engine.domain.scene_tree;
import engine.domain.scene_inherit;
import engine.domain.signal_bus;

let MAX_RUNTIME_NODES: i64 = 256;
let MAX_GROUPS:        i32 = 32;

let PHASE_NEW:     i32 = 0;
let PHASE_ENTERED: i32 = 1;
let PHASE_READY:   i32 = 2;
let PHASE_EXITED:  i32 = 3;

// Bounds-checked group bit validator (native K formal verification target).
fn valid_group_bit(group_id: i32) -> bool
    ensures result == (group_id >= 0 && group_id < 32)
{
    return group_id >= 0 && group_id < 32;
}

// Monotonic lifecycle phase transition validator (native K formal verification target).
fn valid_phase_transition(from_p: i32, to_p: i32) -> bool
    requires from_p >= 0 && from_p <= 3 && to_p >= 0 && to_p <= 3
    ensures result == ((from_p == 0 && to_p == 1) || (from_p == 1 && to_p == 2) || (from_p < 3 && to_p == 3))
{
    return (from_p == 0 && to_p == 1) || (from_p == 1 && to_p == 2) || (from_p < 3 && to_p == 3);
}

struct NodeMeta {
    alive:          bool   = false,
    parent:         i32    = -1,
    children:       i32[16] = [-1; 16],
    child_count:    i32    = 0,
    phase:          i32    = PHASE_NEW,
    process_mode:   i32    = scene_tree::PROCESS_INHERIT,
    group_mask:     u32    = 0,
    layer_mask:     u32    = 0xFFFFFFFF,
    template_idx:   i64    = -1,
    mesh_id:        i64    = -1,
    mat_id:         i64    = 0,
    pos:            float3 = float3 { 0.0, 0.0, 0.0 },
    rot:            float4 = float4 { 0.0, 0.0, 0.0, 1.0 },
    scale:          float3 = float3 { 1.0, 1.0, 1.0 },
    name:           u8[32] = [0; 32],
    name_len:       i64    = 0,
    physics_ticks:  i64    = 0,
    process_ticks:  i64    = 0,
}

root struct Runtime {
    nodes:         NodeMeta[>..] = [],
    ready_order:   i32[256]      = [-1; 256],
    ready_count:   i64           = 0,
    paused:        bool          = false,
}

fn copy32(src: const u8[:], dst: u8[32]&) -> i64 {
    let n = if src.len < 32 { src.len } else { 32 };
    for i in n { dst[i] = src[i]; }
    for i in n..32 { dst[i] = 0; }
    return n;
}

fn reset(rt: Runtime&) -> i32 {
    rt.nodes.clear();
    rt.ready_count = 0;
    rt.paused = false;
    var root = NodeMeta {
        alive: true, parent: -1, phase: PHASE_ENTERED,
        process_mode: scene_tree::PROCESS_PAUSABLE, ..
    };
    root.name_len = copy32("root", root.name);
    rt.nodes.push(root);
    return 0;
}

fn spawn_node(rt: Runtime&, bus: signal_bus::Bus&, parent_id: i32, name: const u8[:],
              process_mode: i32 = scene_tree::PROCESS_INHERIT) -> i32 {
    if rt.nodes.len == 0 { let _ = reset(rt); }
    if rt.nodes.len >= MAX_RUNTIME_NODES { return -1; }
    if parent_id < 0 || parent_id >= rt.nodes.len || !rt.nodes[parent_id].alive { return -1; }
    let cc = rt.nodes[parent_id].child_count;
    if cc < 0 || cc >= 16 { return -1; }
    var n = NodeMeta {
        alive: true, parent: parent_id, phase: PHASE_ENTERED,
        process_mode: process_mode, ..
    };
    n.name_len = copy32(name, n.name);
    let idx = rt.nodes.len as i32;
    rt.nodes.push(n);
    rt.nodes[parent_id].children[cc] = idx;
    rt.nodes[parent_id].child_count = cc + 1;
    let _ = signal_bus::emit(bus, signal_bus::SIG_NODE_ENTERED, signal_bus::SignalPayload { sender_id: idx, .. });
    return idx;
}

fn instantiate_prefab(rt: Runtime&, bus: signal_bus::Bus&, lib: const scene_inherit::Library&,
                      template_idx: i64, inst_ov: scene_inherit::DeltaOverride,
                      parent_id: i32, name: const u8[:]) -> i32 {
    let props, ok = scene_inherit::resolve(lib, template_idx, inst_ov);
    if !ok { return -1; }
    let id = spawn_node(rt, bus, parent_id, name);
    if id < 0 { return -1; }
    rt.nodes[id].template_idx = template_idx;
    rt.nodes[id].pos = props.pos;
    rt.nodes[id].rot = props.rot;
    rt.nodes[id].scale = props.scale;
    rt.nodes[id].mesh_id = props.mesh_id;
    rt.nodes[id].mat_id = props.mat_id;
    rt.nodes[id].layer_mask = props.layer_mask;
    return id;
}

// Godot exact bottom-up `_ready()` traversal: every child finishes `_ready` strictly before its parent!
recursive fn ready_dfs(rt: Runtime&, bus: signal_bus::Bus&, id: i32, depth: i64) -> i64 {
    if id < 0 || id >= rt.nodes.len || !rt.nodes[id].alive || depth >= 16 { return 0; }
    var cnt: i64 = 0;
    let cc = rt.nodes[id].child_count;
    for i in cc {
        cnt += ready_dfs(rt, bus, rt.nodes[id].children[i], depth + 1);
    }
    if rt.nodes[id].phase == PHASE_ENTERED && valid_phase_transition(PHASE_ENTERED, PHASE_READY) {
        rt.nodes[id].phase = PHASE_READY;
        if rt.ready_count < MAX_RUNTIME_NODES {
            rt.ready_order[rt.ready_count] = id;
            rt.ready_count += 1;
        }
        let _ = signal_bus::emit(bus, signal_bus::SIG_NODE_READY, signal_bus::SignalPayload { sender_id: id, .. });
        cnt += 1;
    }
    return cnt;
}

fn flush_ready(rt: Runtime&, bus: signal_bus::Bus&) -> i64 {
    if rt.nodes.len == 0 { return 0; }
    return ready_dfs(rt, bus, 0, 0);
}

recursive fn exit_subtree(rt: Runtime&, bus: signal_bus::Bus&, id: i32, depth: i64) -> i64 {
    if id < 0 || id >= rt.nodes.len || !rt.nodes[id].alive || depth >= 16 { return 0; }
    var cnt: i64 = 0;
    let cc = rt.nodes[id].child_count;
    for i in cc {
        cnt += exit_subtree(rt, bus, rt.nodes[id].children[i], depth + 1);
    }
    rt.nodes[id].phase = PHASE_EXITED;
    rt.nodes[id].alive = false;
    let _ = signal_bus::disconnect_receiver(bus, id);
    let _ = signal_bus::emit(bus, signal_bus::SIG_NODE_EXITED, signal_bus::SignalPayload { sender_id: id, .. });
    return cnt + 1;
}

fn add_to_group(rt: Runtime&, id: i32, group_id: i32) -> bool {
    if id < 0 || id >= rt.nodes.len || !rt.nodes[id].alive || !valid_group_bit(group_id) { return false; }
    rt.nodes[id].group_mask |= (1 as u32) << (group_id as u32);
    return true;
}

fn remove_from_group(rt: Runtime&, id: i32, group_id: i32) -> bool {
    if id < 0 || id >= rt.nodes.len || !valid_group_bit(group_id) { return false; }
    rt.nodes[id].group_mask &= ~((1 as u32) << (group_id as u32));
    return true;
}

fn in_group(rt: const Runtime&, id: i32, group_id: i32) -> bool {
    if id < 0 || id >= rt.nodes.len || !rt.nodes[id].alive || !valid_group_bit(group_id) { return false; }
    return (rt.nodes[id].group_mask & ((1 as u32) << (group_id as u32))) != 0;
}

fn call_group(rt: const Runtime&, bus: signal_bus::Bus&, group_id: i32, int_arg: i64) -> i64 {
    if !valid_group_bit(group_id) { return 0; }
    var hits: i64 = 0;
    for i in rt.nodes.len {
        if in_group(rt, i as i32, group_id) {
            let _ = signal_bus::emit(bus, signal_bus::SIG_GROUP_CALL, signal_bus::SignalPayload {
                sender_id: i, int_arg: int_arg, ..
            });
            hits += 1;
        }
    }
    return hits;
}

fn effective_process_mode(rt: const Runtime&, id: i32) -> i32 {
    var cur = id;
    var steps: i64 = 0;
    while cur >= 0 && cur < rt.nodes.len && steps < 16 {
        let pm = rt.nodes[cur].process_mode;
        if pm != scene_tree::PROCESS_INHERIT { return pm; }
        cur = rt.nodes[cur].parent;
        steps += 1;
    }
    return scene_tree::PROCESS_PAUSABLE;
}

fn should_process(rt: const Runtime&, id: i32) -> bool {
    if id < 0 || id >= rt.nodes.len || !rt.nodes[id].alive || rt.nodes[id].phase != PHASE_READY { return false; }
    let pm = effective_process_mode(rt, id);
    if pm == scene_tree::PROCESS_DISABLED { return false; }
    if pm == scene_tree::PROCESS_ALWAYS { return true; }
    if pm == scene_tree::PROCESS_WHEN_PAUSED { return rt.paused; }
    return !rt.paused;
}

fn step_lifecycle(rt: Runtime&, bus: signal_bus::Bus&, run_physics: bool) -> i64 {
    let _ = flush_ready(rt, bus);
    var stepped: i64 = 0;
    for i in rt.nodes.len {
        if should_process(rt, i as i32) {
            if run_physics { rt.nodes[i].physics_ticks += 1; }
            rt.nodes[i].process_ticks += 1;
            stepped += 1;
        }
    }
    let _ = signal_bus::flush_deferred(bus);
    return stepped;
}
