// Pure-K, KRun-safe Deterministic Fuel-Bounded Blueprint Event-Graph Bytecode VM (UE5 Blueprint-aligned).
// Executes zero-recompile gameplay event graphs (OnTick, OnTrigger, OnPerceive, OnDamage) wired to
// GAS tags/attributes, dynamic world nodes, fracture triggers, and signal emission with strict termination.
namespace blueprint_vm;

import std;
import math;
import engine.domain.gameplay_tags;

let MAX_BP_INSTS:   i64 = 64;
let MAX_BP_REGS:    i64 = 16;
let MAX_BP_FUEL:    i64 = 64;
let MAX_BP_ACTIONS: i64 = 16;
let MAX_BP_GRAPHS_FRAME: i64 = 128;

// Event entry kinds
let EVENT_ON_TICK:     i32 = 0;
let EVENT_ON_TRIGGER:  i32 = 1;
let EVENT_ON_PERCEIVE: i32 = 2;
let EVENT_ON_DAMAGE:   i32 = 3;

// Deterministic Bytecode Opcodes (0..13)
let OP_HALT:          i32 = 0;
let OP_LOAD_CONST:    i32 = 1;  // reg[dst] = imm
let OP_ADD:           i32 = 2;  // reg[dst] = reg[a] + reg[b]
let OP_SUB:           i32 = 3;  // reg[dst] = reg[a] - reg[b]
let OP_MUL:           i32 = 4;  // reg[dst] = reg[a] * reg[b]
let OP_CMP_GT:        i32 = 5;  // reg[dst] = (reg[a] > reg[b]) ? 1.0 : 0.0
let OP_JZ:            i32 = 6;  // if reg[a] == 0.0 -> pc = dst
let OP_JMP:           i32 = 7;  // pc = dst
let OP_ADD_TAG:       i32 = 8;  // gas.base_tags |= bit(dst)
let OP_HAS_TAG:       i32 = 9;  // reg[dst] = has_tag(gas.eff_tags, a) ? 1.0 : 0.0
let OP_GAS_MOD_ADD:   i32 = 10; // apply additive GAS modifier to attr `dst`, magnitude `imm`, grant_tag `a`
let OP_SET_NODE_Y:    i32 = 11; // emit ACT_SET_NODE_Y(node_idx=dst, val=reg[a])
let OP_FRACTURE_NODE: i32 = 12; // emit ACT_FRACTURE_NODE(node_idx=dst, speed=imm)
let OP_EMIT_SIGNAL:   i32 = 13; // emit ACT_EMIT_SIGNAL(code=dst, val=reg[a])

// Action kinds emitted by VM for world_runtime to apply cleanly without coupling domain -> application!
let ACT_SET_NODE_Y:    i32 = 1;
let ACT_FRACTURE_NODE: i32 = 2;
let ACT_EMIT_SIGNAL:   i32 = 3;

// --- Native K Formal Verification Contracts (7/7 LIA SMT-Verified) ---

fn valid_bp_pc(pc: i64, count: i64) -> bool
    requires count >= 0 && count <= 64
    ensures result == (pc >= 0 && pc < count)
{
    return pc >= 0 && pc < count;
}

fn valid_bp_reg(r: i64) -> bool
    ensures result == (r >= 0 && r < 16)
{
    return r >= 0 && r < 16;
}

fn valid_bp_opcode(op: i32) -> bool
    ensures result == (op >= 0 && op <= 13)
{
    return op >= 0 && op <= 13;
}

fn valid_bp_event(ev: i32) -> bool
    ensures result == (ev >= 0 && ev <= 3)
{
    return ev >= 0 && ev <= 3;
}

fn clamp_bp_fuel(fuel: i64) -> i64
    ensures result >= 1 && result <= 64
{
    if fuel < 1 { return 1; }
    if fuel > 64 { return 64; }
    return fuel;
}

fn consume_fuel(rem: i64) -> i64
    requires rem >= 1 && rem <= 64
    ensures result == rem - 1 && result >= 0 && result < rem
{
    return rem - 1;
}

// Per-frame Blueprint event-graph dispatch cap (bounds scripted gameplay tick spikes).
fn frame_bp_exec_budget(active_graphs: i64, max_graphs: i64) -> i64
    ensures result >= 0 && result <= MAX_BP_GRAPHS_FRAME
{
    if active_graphs <= 0 || max_graphs <= 0 { return 0; }
    let a = if active_graphs > MAX_BP_GRAPHS_FRAME { MAX_BP_GRAPHS_FRAME } else { active_graphs };
    let m = if max_graphs > MAX_BP_GRAPHS_FRAME { MAX_BP_GRAPHS_FRAME } else { max_graphs };
    if a <= m { return a; }
    return m;
}

struct Inst {
    op:  i32 = OP_HALT,
    dst: i32 = 0,
    a:   i32 = 0,
    b:   i32 = 0,
    imm: f32 = 0.0,
}

struct Program {
    event_kind: i32      = EVENT_ON_TICK,
    insts:      Inst[64] = [Inst { .. }; 64],
    inst_count: i64      = 0,
    valid:      bool     = false,
}

struct EmittedAction {
    kind:     i32 = 0,
    target:   i32 = 0,
    value:    f32 = 0.0,
}

struct ExecResult {
    halted_ok:    bool              = false,
    out_of_fuel:  bool              = false,
    faulted:      bool              = false,
    steps:        i64               = 0,
    action_count: i64               = 0,
    actions:      EmittedAction[16] = [EmittedAction { .. }; 16],
}

struct Vm {
    regs:        f32[16] = [0.0; 16],
    total_steps: i64     = 0,
    total_runs:  i64     = 0,
}

fn add_inst(p: Program&, op: i32, dst: i32 = 0, a: i32 = 0, b: i32 = 0, imm: f32 = 0.0) -> i64 {
    if p.inst_count >= MAX_BP_INSTS || !valid_bp_opcode(op) { return -1; }
    let idx = p.inst_count;
    p.insts[idx] = Inst { op: op, dst: dst, a: a, b: b, imm: imm };
    p.inst_count += 1;
    p.valid = true;
    return idx;
}

fn emit_action(res: ExecResult&, kind: i32, target: i32, val: f32) {
    if res.action_count < MAX_BP_ACTIONS {
        res.actions[res.action_count] = EmittedAction { kind: kind, target: target, value: val };
        res.action_count += 1;
    }
}

// Execute a Blueprint Program deterministically with strict fuel termination & GAS integration.
// r0..r3 may be pre-seeded by caller (e.g., r0=dt, r1=awareness, r2=distance, r3=damage).
fn execute(vm: Vm&, prog: const Program&, gas: gameplay_tags::AttributeSet&,
           max_fuel: i64 = 32) -> ExecResult {
    var res = ExecResult { .. };
    if !prog.valid || prog.inst_count <= 0 || prog.inst_count > MAX_BP_INSTS {
        res.faulted = true;
        return res;
    }
    var fuel = clamp_bp_fuel(max_fuel);
    var pc: i64 = 0;
    while fuel > 0 {
        if !valid_bp_pc(pc, prog.inst_count) {
            res.halted_ok = true;
            break;
        }
        let ins = prog.insts[pc];
        if !valid_bp_opcode(ins.op) {
            res.faulted = true;
            return res;
        }
        fuel = consume_fuel(fuel);
        res.steps += 1;
        vm.total_steps += 1;
        pc += 1;

        if ins.op == OP_HALT {
            res.halted_ok = true;
            break;
        } else if ins.op == OP_LOAD_CONST {
            if valid_bp_reg(ins.dst) { vm.regs[ins.dst] = ins.imm; }
        } else if ins.op == OP_ADD {
            if valid_bp_reg(ins.dst) && valid_bp_reg(ins.a) && valid_bp_reg(ins.b) {
                vm.regs[ins.dst] = vm.regs[ins.a] + vm.regs[ins.b];
            }
        } else if ins.op == OP_SUB {
            if valid_bp_reg(ins.dst) && valid_bp_reg(ins.a) && valid_bp_reg(ins.b) {
                vm.regs[ins.dst] = vm.regs[ins.a] - vm.regs[ins.b];
            }
        } else if ins.op == OP_MUL {
            if valid_bp_reg(ins.dst) && valid_bp_reg(ins.a) && valid_bp_reg(ins.b) {
                vm.regs[ins.dst] = vm.regs[ins.a] * vm.regs[ins.b];
            }
        } else if ins.op == OP_CMP_GT {
            if valid_bp_reg(ins.dst) && valid_bp_reg(ins.a) && valid_bp_reg(ins.b) {
                vm.regs[ins.dst] = if vm.regs[ins.a] > vm.regs[ins.b] { 1.0 } else { 0.0 };
            }
        } else if ins.op == OP_JZ {
            if valid_bp_reg(ins.a) && vm.regs[ins.a] == 0.0 {
                if valid_bp_pc(ins.dst, prog.inst_count) { pc = ins.dst; }
                else { res.halted_ok = true; break; }
            }
        } else if ins.op == OP_JMP {
            if valid_bp_pc(ins.dst, prog.inst_count) { pc = ins.dst; }
            else { res.halted_ok = true; break; }
        } else if ins.op == OP_ADD_TAG {
            if gameplay_tags::valid_tag_id(ins.dst) {
                gameplay_tags::add_tag(gas.base_tags, ins.dst);
                gameplay_tags::recompute(gas);
            }
        } else if ins.op == OP_HAS_TAG {
            if valid_bp_reg(ins.dst) {
                vm.regs[ins.dst] = if gameplay_tags::has_tag(gas.eff_tags, ins.a) { 1.0 } else { 0.0 };
            }
        } else if ins.op == OP_GAS_MOD_ADD {
            if gameplay_tags::valid_attr_id(ins.dst) {
                let _ = gameplay_tags::apply_modifier(gas, gameplay_tags::Modifier {
                    attr_id: ins.dst, op: gameplay_tags::MOD_ADD,
                    magnitude: ins.imm, remaining_sec: 5.0, grant_tag: ins.a, ..
                });
            }
        } else if ins.op == OP_SET_NODE_Y {
            let yv = if valid_bp_reg(ins.a) { vm.regs[ins.a] } else { ins.imm };
            emit_action(res, ACT_SET_NODE_Y, ins.dst, yv);
        } else if ins.op == OP_FRACTURE_NODE {
            emit_action(res, ACT_FRACTURE_NODE, ins.dst, max(1.0, ins.imm));
        } else if ins.op == OP_EMIT_SIGNAL {
            let sv = if valid_bp_reg(ins.a) { vm.regs[ins.a] } else { ins.imm };
            emit_action(res, ACT_EMIT_SIGNAL, ins.dst, sv);
        }
    }
    if !res.halted_ok && !res.faulted {
        res.out_of_fuel = true;
    }
    vm.total_runs += 1;
    return res;
}
