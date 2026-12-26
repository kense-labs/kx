// Pure-K UE5 Visual Node-Graph Editor Canvas (Material / Blueprint / Niagara Graph UI, Wave 10 U2).
// Supports 2D draggable nodes, typed pin layout/hit-testing, cubic Bezier wire routing,
// BFS DAG cycle prevention, and direct compilation into `material_graph::Graph` for live GPU VM upload!
namespace node_graph_ui;

import std;
import vec;
import math;
import engine.domain.material_graph;

let MAX_NG_NODES: i64 = 64;
let MAX_NG_WIRES: i64 = 96;
let MAX_NG_PINS:  i64 = 4;

// --- Native K Formal Verification Contracts (6 LIA SMT obligations) ---

fn valid_ng_node(idx: i64, count: i64) -> bool
    requires count >= 0 && count <= MAX_NG_NODES
    ensures result == (idx >= 0 && idx < count)
{
    return idx >= 0 && idx < count;
}

fn valid_ng_node_count(count: i64) -> bool
    ensures result == (count >= 0 && count <= MAX_NG_NODES)
{
    return count >= 0 && count <= MAX_NG_NODES;
}

fn valid_ng_wire(idx: i64, count: i64) -> bool
    requires count >= 0 && count <= MAX_NG_WIRES
    ensures result == (idx >= 0 && idx < count)
{
    return idx >= 0 && idx < count;
}

fn valid_ng_wire_count(count: i64) -> bool
    ensures result == (count >= 0 && count <= MAX_NG_WIRES)
{
    return count >= 0 && count <= MAX_NG_WIRES;
}

fn valid_ng_pin(pin: i64) -> bool
    ensures result == (pin >= 0 && pin < MAX_NG_PINS)
{
    return pin >= 0 && pin < MAX_NG_PINS;
}

fn ng_wire_not_self(from_node: i64, to_node: i64) -> bool
    ensures result == (from_node != to_node)
{
    return from_node != to_node;
}

struct CanvasNode {
    opcode:   i32    = material_graph::OP_CONST_VEC3,
    x:        f32    = 0.0,
    y:        f32    = 0.0,
    w:        f32    = 140.0,
    h:        f32    = 72.0,
    in_pins:  i64    = 2,
    out_pins: i64    = 1,
    p0:       f32    = 0.0,
    p1:       f32    = 0.0,
    p2:       f32    = 0.0,
    selected: bool   = false,
}

struct CanvasWire {
    from_node: i64  = -1,
    from_pin:  i64  = 0,
    to_node:   i64  = -1,
    to_pin:    i64  = 0,
    active:    bool = false,
}

struct Canvas {
    nodes:      CanvasNode[64] = [CanvasNode { .. }; 64],
    node_count: i64            = 0,
    wires:      CanvasWire[96] = [CanvasWire { .. }; 96],
    wire_count: i64            = 0,
    pan:        float2         = float2 { 0.0, 0.0 },
    zoom:       f32            = 1.0,
}

fn add_node(cv: Canvas&, opcode: i32, x: f32, y: f32,
            p0: f32 = 0.0, p1: f32 = 0.0, p2: f32 = 0.0,
            in_pins: i64 = 2, out_pins: i64 = 1) -> i64 {
    if !valid_ng_node_count(cv.node_count) || cv.node_count >= MAX_NG_NODES { return -1; }
    let idx = cv.node_count;
    cv.nodes[idx] = CanvasNode {
        opcode: opcode, x: x, y: y, w: 144.0, h: 76.0,
        in_pins: clamp(in_pins, 0, MAX_NG_PINS),
        out_pins: clamp(out_pins, 0, MAX_NG_PINS),
        p0: p0, p1: p1, p2: p2, selected: false,
    };
    cv.node_count += 1;
    return idx;
}

fn move_node(cv: Canvas&, idx: i64, dx: f32, dy: f32) -> bool {
    if !valid_ng_node_count(cv.node_count) || !valid_ng_node(idx, cv.node_count) { return false; }
    cv.nodes[idx].x += dx;
    cv.nodes[idx].y += dy;
    return true;
}

fn pin_screen_pos(cv: const Canvas&, node_idx: i64, pin_idx: i64, is_output: bool) -> float2 {
    if !valid_ng_node_count(cv.node_count) || !valid_ng_node(node_idx, cv.node_count) || !valid_ng_pin(pin_idx) {
        return float2 { 0.0, 0.0 };
    }
    let nd = cv.nodes[node_idx];
    let z = clamp(cv.zoom, 0.25, 4.0);
    let px = if is_output { nd.x + nd.w } else { nd.x };
    let pf: f32 = pin_idx;
    let py = nd.y + 22.0 + pf * 18.0;
    return float2 { (px + cv.pan.x) * z, (py + cv.pan.y) * z };
}

fn hit_test_pin(cv: const Canvas&, mouse: float2, is_output: bool, radius: f32 = 10.0) -> i64, i64 {
    let r2 = radius * radius;
    let nc = min(cv.node_count, MAX_NG_NODES);
    for ni in nc {
        let pcnt = if is_output { cv.nodes[ni].out_pins } else { cv.nodes[ni].in_pins };
        for pi in min(pcnt, MAX_NG_PINS) {
            let pp = pin_screen_pos(cv, ni, pi, is_output);
            let d = mouse - pp;
            if (d.x * d.x + d.y * d.y) <= r2 { return ni, pi; }
        }
    }
    return -1, -1;
}

// Cubic Bezier wire curve point at `t` in [0..1] between output pin `p0` and input pin `p3`.
fn eval_bezier_wire(p0: float2, p3: float2, t_in: f32) -> float2 {
    let t = clamp(t_in, 0.0, 1.0);
    let u = 1.0 - t;
    let tang = max(40.0, abs(p3.x - p0.x) * 0.45);
    let p1 = float2 { p0.x + tang, p0.y };
    let p2 = float2 { p3.x - tang, p3.y };
    let w0 = u * u * u;
    let w1 = 3.0 * u * u * t;
    let w2 = 3.0 * u * t * t;
    let w3 = t * t * t;
    return float2 {
        p0.x * w0 + p1.x * w1 + p2.x * w2 + p3.x * w3,
        p0.y * w0 + p1.y * w1 + p2.y * w2 + p3.y * w3,
    };
}

// BFS reachability check: returns true if connecting `from_node -> to_node` would create a cycle!
fn would_create_cycle(cv: const Canvas&, from_node: i64, to_node: i64) -> bool {
    if !ng_wire_not_self(from_node, to_node) { return true; }
    let nc = min(cv.node_count, MAX_NG_NODES);
    let wc = min(cv.wire_count, MAX_NG_WIRES);
    var vis: bool[64] = [false; 64];
    var q: i64[64] = [0; 64];
    var head: i64 = 0;
    var tail: i64 = 0;
    if !valid_ng_node(to_node, nc) { return true; }
    vis[to_node] = true;
    q[tail] = to_node;
    tail += 1;
    while head < tail {
        let cur = q[head];
        head += 1;
        for wi in wc {
            let w = cv.wires[wi];
            if !w.active || w.from_node != cur { continue; }
            if w.to_node == from_node { return true; }
            if valid_ng_node(w.to_node, nc) && !vis[w.to_node] {
                vis[w.to_node] = true;
                if tail < MAX_NG_NODES { q[tail] = w.to_node; tail += 1; }
            }
        }
    }
    return false;
}

// Connect wire with strict DAG acyclicity + bounds enforcement!
fn connect_wire(cv: Canvas&, from_node: i64, from_pin: i64, to_node: i64, to_pin: i64) -> bool {
    if !valid_ng_node_count(cv.node_count) || !valid_ng_wire_count(cv.wire_count) { return false; }
    if cv.wire_count >= MAX_NG_WIRES { return false; }
    if !valid_ng_node(from_node, cv.node_count) || !valid_ng_node(to_node, cv.node_count) { return false; }
    if !valid_ng_pin(from_pin) || !valid_ng_pin(to_pin) { return false; }
    if would_create_cycle(cv, from_node, to_node) { return false; }
    // Replace any existing wire feeding the same (to_node, to_pin) input slot
    for wi in cv.wire_count {
        if cv.wires[wi].active && cv.wires[wi].to_node == to_node && cv.wires[wi].to_pin == to_pin {
            cv.wires[wi].from_node = from_node;
            cv.wires[wi].from_pin  = from_pin;
            return true;
        }
    }
    cv.wires[cv.wire_count] = CanvasWire {
        from_node: from_node, from_pin: from_pin, to_node: to_node, to_pin: to_pin, active: true,
    };
    cv.wire_count += 1;
    return true;
}

// Compile visual node canvas directly into `material_graph::Graph` for live GPU Material VM hot-reload!
fn compile_canvas_to_material_graph(cv: const Canvas&, out_g: material_graph::Graph&) -> bool {
    out_g.nodes.clear();
    let nc = min(cv.node_count, MAX_NG_NODES);
    let wc = min(cv.wire_count, MAX_NG_WIRES);
    if nc <= 0 { return false; }
    for ni in nc {
        let nd = cv.nodes[ni];
        var in0: i32 = -1;
        var in1: i32 = -1;
        var in2: i32 = -1;
        for wi in wc {
            let w = cv.wires[wi];
            if !w.active || w.to_node != ni { continue; }
            if w.to_pin == 0 { in0 = w.from_node as i32; }
            else if w.to_pin == 1 { in1 = w.from_node as i32; }
            else if w.to_pin == 2 { in2 = w.from_node as i32; }
        }
        let id = material_graph::add_node(out_g, nd.opcode, in0, in1, in2, nd.p0, nd.p1, nd.p2);
        if id < 0 { return false; }
    }
    return true;
}
