// Pure-K Godot-inspired Hierarchical SceneTree, Generational NodeId/RID Handles,
// NodePath Resolution, Groups, Signals, ProcessMode Pause Inheritance, Deferred queue_free(),
// Cached Dirty-Flag Global Transform3D Propagation, and Area3D Trigger Volumes (KRun-safe).
namespace scene_tree;

import std;
import vec;
import math;

let MAX_GROUPS_PER_NODE: i64 = 4;
let MAX_SIGNALS:         i64 = 256;
let MAX_SIGNAL_QUEUE:    i64 = 256;
let MAX_AREAS:           i64 = 64;

// Godot Node::ProcessMode equivalents
let PROCESS_INHERIT:     i32 = 0;
let PROCESS_PAUSABLE:    i32 = 1;
let PROCESS_WHEN_PAUSED: i32 = 2;
let PROCESS_ALWAYS:      i32 = 3;
let PROCESS_DISABLED:    i32 = 4;

// Built-in Area3D trigger signal names
let SIG_BODY_ENTERED: const u8[:] = "body_entered";
let SIG_BODY_EXITED:  const u8[:] = "body_exited";
let SIG_AREA_ENTERED: const u8[:] = "area_entered";
let SIG_AREA_EXITED:  const u8[:] = "area_exited";

// Godot Node lifecycle notifications (top-down enter, ready, bottom-up exit)
let NOTIF_ENTER_TREE: i32 = 1;
let NOTIF_READY:      i32 = 2;
let NOTIF_EXIT_TREE:  i32 = 3;

// Area3D shape kinds
let AREA_SPHERE: i32 = 0;
let AREA_BOX:    i32 = 1;

struct NodeId {
    slot: i32 = -1,
    gen:  u32 = 0,
}

let INVALID_NODE: NodeId = NodeId { slot: -1, gen: 0 };

struct Transform3D {
    pos:   float3 = float3 { 0.0, 0.0, 0.0 },
    rot:   float4 = float4 { 0.0, 0.0, 0.0, 1.0 }, // xyzw unit quaternion
    scale: float3 = float3 { 1.0, 1.0, 1.0 },
}

struct Node {
    alive:          bool        = false,
    queued_free:    bool        = false,
    dirty_global:   bool        = true,
    visible:        bool        = true,
    unique_name:    bool        = false,
    gen:            u32         = 1,
    name:           u8[32]      = [0; 32],
    name_len:       i64         = 0,
    parent:         i32         = -1,
    first_child:    i32         = -1,
    next_sibling:   i32         = -1,
    depth:          i32         = 0,
    process_mode:   i32         = PROCESS_INHERIT,
    world_node_idx: i32         = -1, // optional link back to world_ir::World.nodes[idx]
    rid:            i64         = 0,  // opaque server resource id (Render/Physics/Audio)
    local:          Transform3D = Transform3D { .. },
    global:         Transform3D = Transform3D { .. },
    group_hashes:   u64[4]      = [0; 4],
    group_count:    i32         = 0,
}

struct SignalConn {
    active:     bool   = false,
    emitter:    NodeId = INVALID_NODE,
    sig_hash:   u64    = 0,
    target:     NodeId = INVALID_NODE,
    handler:    i64    = 0,
    one_shot:   bool   = false,
}

struct SignalEvent {
    emitter:  NodeId = INVALID_NODE,
    target:   NodeId = INVALID_NODE,
    sig_hash: u64    = 0,
    handler:  i64    = 0,
    arg_i64:  i64    = 0,
    arg_f32:  f32    = 0.0,
    arg_vec:  float3 = float3 { 0.0, 0.0, 0.0 },
}

struct Notification {
    kind: i32    = 0,
    node: NodeId = INVALID_NODE,
}

struct Area3D {
    active:            bool   = false,
    node:              NodeId = INVALID_NODE,
    shape:             i32    = AREA_SPHERE,
    radius:            f32    = 1.5,
    half_extents:      float3 = float3 { 1.0, 1.0, 1.0 },
    collision_layer:   u32    = 1,
    collision_mask:    u32    = 0xFFFFFFFF,
    inside_mask:       u64    = 0, // bitmask over tracked trigger subjects (0..63)
    area_overlap_mask: u64    = 0, // bitmask over overlapping Area3Ds (0..63)
}

root struct Tree {
    nodes:          Node[>..]         = [],
    free_slots:     i32[>..]          = [],
    root_id:        NodeId            = INVALID_NODE,
    paused:         bool              = false,
    conns:          SignalConn[>..]   = [],
    sig_queue:      SignalEvent[>..]  = [],
    notifs:         Notification[>..] = [],
    free_queue:     NodeId[>..]       = [],
    areas:          Area3D[>..]       = [],
    next_rid:       i64               = 1,
    live_count:     i64               = 0,
}

fn fnv1a(s: const u8[:]) -> u64 {
    var h: u64 = 14695981039346656037;
    for c in s {
        h ^= c;
        h *= 1099511628211;
    }
    return h;
}

// Formal node name length clamp (native K SMT target).
fn clamp_name_len(src_len: i64) -> i64
    requires src_len >= 0
    ensures result >= 0 && result <= 32 && result <= src_len
{
    if src_len > 32 { return 32; }
    return src_len;
}

// Formal process mode & slot bounds guards (native K compiler + SMT verified).
fn checked_process_mode(mode: i32) -> i32
    ensures result == -1 || (result >= PROCESS_INHERIT && result <= PROCESS_DISABLED)
{
    if mode < PROCESS_INHERIT || mode > PROCESS_DISABLED { return -1; }
    return mode;
}

fn checked_slot_index(slot: i64, pool_len: i64) -> i64
    requires pool_len >= 0
    ensures result == -1 || (result >= 0 && result < pool_len)
{
    if slot < 0 || slot >= pool_len { return -1; }
    return slot;
}

fn copy_name(src: const u8[:], dst: u8[32]&) -> i64 {
    let n = clamp_name_len(src.len);
    for i in n { dst[i] = src[i]; }
    for i in n..32 { dst[i] = 0; }
    return n;
}

fn name_eq(buf: const u8[32]&, len: i64, s: const u8[:]) -> bool {
    if len != s.len { return false; }
    for i in len { if buf[i] != s[i] { return false; } }
    return true;
}

fn quat_mul(a: float4, b: float4) -> float4 {
    return float4 {
        a.w * b.x + a.x * b.w + a.y * b.z - a.z * b.y,
        a.w * b.y - a.x * b.z + a.y * b.w + a.z * b.x,
        a.w * b.z + a.x * b.y - a.y * b.x + a.z * b.w,
        a.w * b.w - a.x * b.x - a.y * b.y - a.z * b.z,
    };
}

fn quat_rotate(q: float4, v: float3) -> float3 {
    let u = float3 { q.x, q.y, q.z };
    let t = cross(u, v) * float3 { 2.0, 2.0, 2.0 };
    return v + t * float3 { q.w, q.w, q.w } + cross(u, t);
}

fn compose_tf(parent: Transform3D, local: Transform3D) -> Transform3D {
    let sp = float3 { local.pos.x * parent.scale.x, local.pos.y * parent.scale.y, local.pos.z * parent.scale.z };
    return Transform3D {
        pos:   parent.pos + quat_rotate(parent.rot, sp),
        rot:   quat_mul(parent.rot, local.rot),
        scale: float3 { parent.scale.x * local.scale.x, parent.scale.y * local.scale.y, parent.scale.z * local.scale.z },
    };
}

fn alloc_rid(t: Tree&) -> i64 {
    let id = t.next_rid;
    t.next_rid += 1;
    return id;
}

// Pure generational handle validator (native K + CBMC Rule R9 + TLA+ SceneTreeLifecycle anchor).
// Guarantees zero OOB slot reads and strict ABA stale-generation rejection.
fn validate_slot_gen(slot: i64, gen: u32, pool_len: i64, alive: bool, slot_gen: u32) -> bool {
    if pool_len <= 0 || checked_slot_index(slot, pool_len) < 0 { return false; }
    if !alive || gen == 0 { return false; }
    return slot_gen == gen;
}

fn is_valid(t: const Tree&, id: NodeId) -> bool {
    if id.slot < 0 || id.slot >= t.nodes.len { return false; }
    let nd = t.nodes[id.slot];
    return validate_slot_gen(id.slot, id.gen, t.nodes.len, nd.alive, nd.gen);
}

fn id_eq(a: NodeId, b: NodeId) -> bool {
    return a.slot == b.slot && a.gen == b.gen;
}

fn reset(t: Tree&) {
    t.nodes.clear();
    t.free_slots.clear();
    t.conns.clear();
    t.sig_queue.clear();
    t.notifs.clear();
    t.free_queue.clear();
    t.areas.clear();
    t.paused = false;
    t.next_rid = 1;
    t.live_count = 0;
    t.root_id = INVALID_NODE;
    // Always create Godot-style "/root" node at slot 0.
    var r = Node { alive: true, dirty_global: false, gen: 1, parent: -1, depth: 0, process_mode: PROCESS_PAUSABLE, .. };
    r.name_len = copy_name("root", r.name);
    r.rid = alloc_rid(t);
    t.nodes.push(r);
    t.root_id = NodeId { slot: 0, gen: 1 };
    t.live_count = 1;
}

recursive fn mark_dirty_recursive(t: Tree&, slot: i32) {
    if slot < 0 || slot >= t.nodes.len || !t.nodes[slot].alive { return; }
    t.nodes[slot].dirty_global = true;
    var ch = t.nodes[slot].first_child;
    while ch >= 0 {
        mark_dirty_recursive(t, ch);
        ch = t.nodes[ch].next_sibling;
    }
}

fn attach_child_raw(t: Tree&, parent_slot: i32, child_slot: i32) {
    t.nodes[child_slot].parent = parent_slot;
    t.nodes[child_slot].depth = t.nodes[parent_slot].depth + 1;
    t.nodes[child_slot].next_sibling = -1;
    if t.nodes[parent_slot].first_child < 0 {
        t.nodes[parent_slot].first_child = child_slot;
    } else {
        var cur = t.nodes[parent_slot].first_child;
        while t.nodes[cur].next_sibling >= 0 { cur = t.nodes[cur].next_sibling; }
        t.nodes[cur].next_sibling = child_slot;
    }
    mark_dirty_recursive(t, child_slot);
}

fn detach_child_raw(t: Tree&, child_slot: i32) {
    let p = t.nodes[child_slot].parent;
    if p < 0 || p >= t.nodes.len { return; }
    if t.nodes[p].first_child == child_slot {
        t.nodes[p].first_child = t.nodes[child_slot].next_sibling;
    } else {
        var cur = t.nodes[p].first_child;
        while cur >= 0 {
            if t.nodes[cur].next_sibling == child_slot {
                t.nodes[cur].next_sibling = t.nodes[child_slot].next_sibling;
                break;
            }
            cur = t.nodes[cur].next_sibling;
        }
    }
    t.nodes[child_slot].parent = -1;
    t.nodes[child_slot].next_sibling = -1;
}

fn add_node(t: Tree&, parent: NodeId, name: const u8[:],
            local: Transform3D = Transform3D { .. },
            world_node_idx: i32 = -1,
            process_mode: i32 = PROCESS_INHERIT) -> NodeId {
    if t.nodes.len == 0 { reset(t); }
    let p_id = if is_valid(t, parent) { parent } else { t.root_id };
    var slot: i32 = -1;
    var gen: u32 = 1;
    if t.free_slots.len > 0 {
        slot = t.free_slots[t.free_slots.len - 1];
        t.free_slots.pop();
        gen = t.nodes[slot].gen + 1;
        if gen == 0 { gen = 1; }
    } else {
        slot = t.nodes.len as i32;
        t.nodes.push(Node { .. });
    }
    var nd = Node {
        alive: true,
        queued_free: false,
        dirty_global: true,
        visible: true,
        gen: gen,
        parent: -1,
        first_child: -1,
        next_sibling: -1,
        depth: 0,
        process_mode: process_mode,
        world_node_idx: world_node_idx,
        rid: alloc_rid(t),
        local: local,
        global: local,
        ..
    };
    nd.name_len = copy_name(name, nd.name);
    t.nodes[slot] = nd;
    attach_child_raw(t, p_id.slot, slot);
    t.live_count += 1;
    let nid = NodeId { slot: slot, gen: gen };
    if t.notifs.len < MAX_SIGNAL_QUEUE {
        t.notifs.push(Notification { kind: NOTIF_ENTER_TREE, node: nid });
        t.notifs.push(Notification { kind: NOTIF_READY, node: nid });
    }
    return nid;
}

fn set_unique_name(t: Tree&, id: NodeId, enabled: bool) {
    if !is_valid(t, id) { return; }
    t.nodes[id.slot].unique_name = enabled;
}

fn clear_notifications(t: Tree&) {
    t.notifs.clear();
}

fn reparent(t: Tree&, child: NodeId, new_parent: NodeId) -> bool {
    if !is_valid(t, child) || !is_valid(t, new_parent) || child.slot == 0 || id_eq(child, new_parent) { return false; }
    // Prevent cycle: new_parent cannot be a descendant of child
    var walk = new_parent.slot;
    while walk >= 0 {
        if walk == child.slot { return false; }
        walk = t.nodes[walk].parent;
    }
    detach_child_raw(t, child.slot);
    attach_child_raw(t, new_parent.slot, child.slot);
    return true;
}

fn set_local(t: Tree&, id: NodeId, tf: Transform3D) {
    if !is_valid(t, id) { return; }
    t.nodes[id.slot].local = tf;
    mark_dirty_recursive(t, id.slot);
}

recursive fn update_global_recursive(t: Tree&, slot: i32, parent_tf: Transform3D, parent_dirty: bool) {
    if slot < 0 || slot >= t.nodes.len || !t.nodes[slot].alive { return; }
    let dirty = parent_dirty || t.nodes[slot].dirty_global;
    if dirty {
        if t.nodes[slot].parent < 0 {
            t.nodes[slot].global = t.nodes[slot].local;
        } else {
            t.nodes[slot].global = compose_tf(parent_tf, t.nodes[slot].local);
        }
        t.nodes[slot].dirty_global = false;
    }
    let my_g = t.nodes[slot].global;
    var ch = t.nodes[slot].first_child;
    while ch >= 0 {
        update_global_recursive(t, ch, my_g, dirty);
        ch = t.nodes[ch].next_sibling;
    }
}

fn propagate_transforms(t: Tree&) {
    if t.nodes.len == 0 || !t.nodes[0].alive { return; }
    update_global_recursive(t, 0, Transform3D { .. }, false);
}

fn get_global(t: Tree&, id: NodeId) -> Transform3D {
    if !is_valid(t, id) { return Transform3D { .. }; }
    if t.nodes[id.slot].dirty_global { propagate_transforms(t); }
    return t.nodes[id.slot].global;
}

// Godot ProcessMode pause inheritance check!
fn can_process(t: const Tree&, id: NodeId) -> bool {
    if !is_valid(t, id) { return false; }
    var cur = id.slot;
    var mode = PROCESS_PAUSABLE;
    while cur >= 0 {
        let pm = t.nodes[cur].process_mode;
        if pm != PROCESS_INHERIT {
            mode = pm;
            break;
        }
        cur = t.nodes[cur].parent;
    }
    if mode == PROCESS_DISABLED { return false; }
    if mode == PROCESS_ALWAYS { return true; }
    if mode == PROCESS_WHEN_PAUSED { return t.paused; }
    return !t.paused;
}

// Godot NodePath resolver: supports "/root/A/B", "Child/Sub", "../Sibling", ".", AND "%UniqueName"!
fn get_node(t: const Tree&, from: NodeId, path: const u8[:]) -> NodeId {
    if t.nodes.len == 0 || path.len == 0 { return INVALID_NODE; }
    if path[0] == '%' {
        let uname = path[1..];
        for i in t.nodes.len {
            if t.nodes[i].alive && t.nodes[i].unique_name && name_eq(t.nodes[i].name, t.nodes[i].name_len, uname) {
                return NodeId { slot: i as i32, gen: t.nodes[i].gen };
            }
        }
        return INVALID_NODE;
    }
    var cur: i32 = if is_valid(t, from) { from.slot } else { 0 };
    var p: i64 = 0;
    if path[0] == '/' {
        cur = 0;
        p = 1;
        // Skip optional leading "root" or "root/"
        if p + 4 <= path.len && path[p..p + 4] == "root" && (p + 4 == path.len || path[p + 4] == '/') {
            p += 4;
            if p < path.len && path[p] == '/' { p += 1; }
        }
    }
    while p < path.len {
        var seg_end = p;
        while seg_end < path.len && path[seg_end] != '/' { seg_end += 1; }
        let seg = path[p..seg_end];
        if seg.len > 0 && seg != "." {
            if seg == ".." {
                if t.nodes[cur].parent < 0 { return INVALID_NODE; }
                cur = t.nodes[cur].parent;
            } else {
                var found: i32 = -1;
                var ch = t.nodes[cur].first_child;
                while ch >= 0 {
                    if t.nodes[ch].alive && name_eq(t.nodes[ch].name, t.nodes[ch].name_len, seg) {
                        found = ch;
                        break;
                    }
                    ch = t.nodes[ch].next_sibling;
                }
                if found < 0 { return INVALID_NODE; }
                cur = found;
            }
        }
        p = seg_end + 1;
    }
    if cur >= 0 && cur < t.nodes.len && t.nodes[cur].alive {
        return NodeId { slot: cur, gen: t.nodes[cur].gen };
    }
    return INVALID_NODE;
}

// Find first live node anywhere in the tree matching `name`.
fn find_by_name(t: const Tree&, name: const u8[:]) -> NodeId {
    for i in t.nodes.len {
        if t.nodes[i].alive && name_eq(t.nodes[i].name, t.nodes[i].name_len, name) {
            return NodeId { slot: i as i32, gen: t.nodes[i].gen };
        }
    }
    return INVALID_NODE;
}

// Godot Groups API (`add_to_group`, `remove_from_group`, `is_in_group`, `get_nodes_in_group`)
fn add_to_group(t: Tree&, id: NodeId, group: const u8[:]) -> bool {
    if !is_valid(t, id) || group.len == 0 { return false; }
    let h = fnv1a(group);
    let cnt = t.nodes[id.slot].group_count;
    for i in cnt {
        if t.nodes[id.slot].group_hashes[i] == h { return true; }
    }
    if cnt >= MAX_GROUPS_PER_NODE { return false; }
    t.nodes[id.slot].group_hashes[cnt] = h;
    t.nodes[id.slot].group_count = cnt + 1;
    return true;
}

fn remove_from_group(t: Tree&, id: NodeId, group: const u8[:]) -> bool {
    if !is_valid(t, id) || group.len == 0 { return false; }
    let h = fnv1a(group);
    let cnt = t.nodes[id.slot].group_count;
    for i in cnt {
        if t.nodes[id.slot].group_hashes[i] == h {
            for j in i..(cnt - 1) {
                t.nodes[id.slot].group_hashes[j] = t.nodes[id.slot].group_hashes[j + 1];
            }
            t.nodes[id.slot].group_hashes[cnt - 1] = 0;
            t.nodes[id.slot].group_count = cnt - 1;
            return true;
        }
    }
    return false;
}

fn is_in_group(t: const Tree&, id: NodeId, group: const u8[:]) -> bool {
    if !is_valid(t, id) || group.len == 0 { return false; }
    let h = fnv1a(group);
    let cnt = t.nodes[id.slot].group_count;
    for i in cnt {
        if t.nodes[id.slot].group_hashes[i] == h { return true; }
    }
    return false;
}

fn get_nodes_in_group(t: const Tree&, group: const u8[:], out: NodeId[>..]&) {
    out.clear();
    if group.len == 0 { return; }
    let h = fnv1a(group);
    for i in t.nodes.len {
        let nd = t.nodes[i];
        if !nd.alive { continue; }
        for g in nd.group_count {
            if nd.group_hashes[g] == h {
                out.push(NodeId { slot: i as i32, gen: nd.gen });
                break;
            }
        }
    }
}

// Godot Signal Observer Bus (`connect`, `emit_signal`, `poll_signals`)
fn connect(t: Tree&, emitter: NodeId, signal_name: const u8[:], target: NodeId,
           handler: i64, one_shot: bool = false) -> bool {
    if !is_valid(t, emitter) || !is_valid(t, target) || signal_name.len == 0 { return false; }
    let h = fnv1a(signal_name);
    for c in t.conns {
        if c.active && id_eq(c.emitter, emitter) && c.sig_hash == h && id_eq(c.target, target) && c.handler == handler {
            return true;
        }
    }
    if t.conns.len >= MAX_SIGNALS { return false; }
    t.conns.push(SignalConn {
        active: true, emitter: emitter, sig_hash: h, target: target, handler: handler, one_shot: one_shot,
    });
    return true;
}

fn emit_signal(t: Tree&, emitter: NodeId, signal_name: const u8[:],
               arg_i64: i64 = 0, arg_f32: f32 = 0.0, arg_vec: float3 = float3 { 0.0, 0.0, 0.0 }) -> i64 {
    if !is_valid(t, emitter) || signal_name.len == 0 { return 0; }
    let h = fnv1a(signal_name);
    var sent: i64 = 0;
    for i in t.conns.len {
        if !t.conns[i].active { continue; }
        if !id_eq(t.conns[i].emitter, emitter) || t.conns[i].sig_hash != h { continue; }
        if !is_valid(t, t.conns[i].target) {
            t.conns[i].active = false;
            continue;
        }
        if t.sig_queue.len < MAX_SIGNAL_QUEUE {
            t.sig_queue.push(SignalEvent {
                emitter: emitter,
                target: t.conns[i].target,
                sig_hash: h,
                handler: t.conns[i].handler,
                arg_i64: arg_i64,
                arg_f32: arg_f32,
                arg_vec: arg_vec,
            });
            sent += 1;
        }
        if t.conns[i].one_shot { t.conns[i].active = false; }
    }
    return sent;
}

fn clear_signals(t: Tree&) {
    t.sig_queue.clear();
}

// Godot `SceneTree.call_group()`: emit a signal on every live processable node in `group`.
fn call_group(t: Tree&, group: const u8[:], signal_name: const u8[:],
              arg_i64: i64 = 0, arg_f32: f32 = 0.0, arg_vec: float3 = float3 { 0.0, 0.0, 0.0 }) -> i64 {
    var members: NodeId[>..] = [];
    get_nodes_in_group(t, group, members);
    var total: i64 = 0;
    for nid in members {
        if can_process(t, nid) {
            total += emit_signal(t, nid, signal_name, arg_i64, arg_f32, arg_vec);
        }
    }
    return total;
}

// Godot Area3D trigger volumes (Sphere + Box + collision_layer/mask) emitting `body_entered/exited` & `area_entered/exited`!
fn add_area(t: Tree&, node: NodeId, radius: f32, layer: u32 = 1, mask: u32 = 0xFFFFFFFF) -> i64 {
    if !is_valid(t, node) || t.areas.len >= MAX_AREAS { return -1; }
    let idx = t.areas.len;
    t.areas.push(Area3D {
        active: true, node: node, shape: AREA_SPHERE, radius: max(0.05, radius),
        collision_layer: layer, collision_mask: mask, ..
    });
    return idx;
}

fn add_area_box(t: Tree&, node: NodeId, half_extents: float3, layer: u32 = 1, mask: u32 = 0xFFFFFFFF) -> i64 {
    if !is_valid(t, node) || t.areas.len >= MAX_AREAS { return -1; }
    let idx = t.areas.len;
    t.areas.push(Area3D {
        active: true, node: node, shape: AREA_BOX,
        half_extents: float3 { max(0.05, abs(half_extents.x)), max(0.05, abs(half_extents.y)), max(0.05, abs(half_extents.z)) },
        collision_layer: layer, collision_mask: mask, ..
    });
    return idx;
}

fn point_in_area(a: const Area3D&, apos: float3, pt: float3) -> bool {
    let d = pt - apos;
    if a.shape == AREA_BOX {
        return abs(d.x) <= a.half_extents.x && abs(d.y) <= a.half_extents.y && abs(d.z) <= a.half_extents.z;
    }
    return dot(d, d) <= a.radius * a.radius;
}

fn areas_overlap(a: const Area3D&, apos: float3, b: const Area3D&, bpos: float3) -> bool {
    if (a.collision_mask & b.collision_layer) == 0 { return false; }
    let d = bpos - apos;
    if a.shape == AREA_SPHERE && b.shape == AREA_SPHERE {
        let r = a.radius + b.radius;
        return dot(d, d) <= r * r;
    }
    let ha = if a.shape == AREA_BOX { a.half_extents } else { float3 { a.radius, a.radius, a.radius } };
    let hb = if b.shape == AREA_BOX { b.half_extents } else { float3 { b.radius, b.radius, b.radius } };
    return abs(d.x) <= (ha.x + hb.x) && abs(d.y) <= (ha.y + hb.y) && abs(d.z) <= (ha.z + hb.z);
}

fn step_areas_masked(t: Tree&, subjects: const NodeId[:], sub_layers: const u32[:]) -> i64 {
    propagate_transforms(t);
    var transitions: i64 = 0;
    let scount = min(subjects.len, 64);
    let acount = min(t.areas.len, 64);
    for ai in acount {
        if !t.areas[ai].active { continue; }
        let an = t.areas[ai].node;
        if !is_valid(t, an) { t.areas[ai].active = false; continue; }
        let apos = t.nodes[an.slot].global.pos;
        let amask = t.areas[ai].collision_mask;
        for si in scount {
            let sub = subjects[si];
            let bit: u64 = 1 << (si as u64);
            let was_in = (t.areas[ai].inside_mask & bit) != 0;
            var now_in = false;
            var spos = float3 { 0.0, 0.0, 0.0 };
            let slayer: u32 = if si < sub_layers.len { sub_layers[si] } else { 1 };
            if is_valid(t, sub) && !id_eq(sub, an) && (amask & slayer) != 0 {
                spos = t.nodes[sub.slot].global.pos;
                now_in = point_in_area(t.areas[ai], apos, spos);
            }
            if now_in && !was_in {
                t.areas[ai].inside_mask |= bit;
                let _ = emit_signal(t, an, SIG_BODY_ENTERED, sub.slot, t.areas[ai].radius, spos);
                transitions += 1;
            } else if !now_in && was_in {
                t.areas[ai].inside_mask &= ~bit;
                let _ = emit_signal(t, an, SIG_BODY_EXITED, sub.slot, t.areas[ai].radius, spos);
                transitions += 1;
            }
        }
        // Area-to-Area overlap tracking (`area_entered` / `area_exited`)
        for bi in acount {
            if bi == ai { continue; }
            let bit: u64 = 1 << (bi as u64);
            let was_ov = (t.areas[ai].area_overlap_mask & bit) != 0;
            var now_ov = false;
            var bpos = float3 { 0.0, 0.0, 0.0 };
            if t.areas[bi].active && is_valid(t, t.areas[bi].node) {
                bpos = t.nodes[t.areas[bi].node.slot].global.pos;
                now_ov = areas_overlap(t.areas[ai], apos, t.areas[bi], bpos);
            }
            if now_ov && !was_ov {
                t.areas[ai].area_overlap_mask |= bit;
                let _ = emit_signal(t, an, SIG_AREA_ENTERED, bi, t.areas[bi].radius, bpos);
                transitions += 1;
            } else if !now_ov && was_ov {
                t.areas[ai].area_overlap_mask &= ~bit;
                let _ = emit_signal(t, an, SIG_AREA_EXITED, bi, t.areas[bi].radius, bpos);
                transitions += 1;
            }
        }
    }
    return transitions;
}

fn step_areas(t: Tree&, subjects: const NodeId[:]) -> i64 {
    let empty_layers: u32[0] = [];
    return step_areas_masked(t, subjects, empty_layers[..]);
}

// Godot deferred `queue_free()` + end-of-frame `flush_freed()` cascading subtree cleanup!
fn queue_free(t: Tree&, id: NodeId) {
    if !is_valid(t, id) || id.slot == 0 { return; }
    if !t.nodes[id.slot].queued_free {
        t.nodes[id.slot].queued_free = true;
        t.free_queue.push(id);
    }
}

recursive fn free_subtree_raw(t: Tree&, slot: i32) -> i64 {
    if slot <= 0 || slot >= t.nodes.len || !t.nodes[slot].alive { return 0; }
    var freed: i64 = 0;
    var ch = t.nodes[slot].first_child;
    while ch >= 0 {
        let nxt = t.nodes[ch].next_sibling;
        freed += free_subtree_raw(t, ch);
        ch = nxt;
    }
    if t.notifs.len < MAX_SIGNAL_QUEUE {
        t.notifs.push(Notification { kind: NOTIF_EXIT_TREE, node: NodeId { slot: slot, gen: t.nodes[slot].gen } });
    }
    t.nodes[slot].alive = false;
    t.nodes[slot].queued_free = false;
    t.nodes[slot].first_child = -1;
    t.nodes[slot].next_sibling = -1;
    t.nodes[slot].parent = -1;
    t.nodes[slot].group_count = 0;
    t.free_slots.push(slot);
    t.live_count -= 1;
    return freed + 1;
}

fn flush_freed(t: Tree&) -> i64 {
    if t.free_queue.len == 0 { return 0; }
    var total: i64 = 0;
    for id in t.free_queue {
        if !is_valid(t, id) || id.slot == 0 { continue; }
        detach_child_raw(t, id.slot);
        total += free_subtree_raw(t, id.slot);
    }
    t.free_queue.clear();
    // Prune dead signal connections cleanly
    var w: i64 = 0;
    for i in t.conns.len {
        let c = t.conns[i];
        if c.active && is_valid(t, c.emitter) && is_valid(t, c.target) {
            t.conns[w] = c;
            w += 1;
        }
    }
    t.conns.resize(w, SignalConn { .. });
    return total;
}
