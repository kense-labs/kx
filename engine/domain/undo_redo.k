// Pure-K Godot-faithful UndoRedo Transaction History (KRun-safe):
// Mergeable action commits (`MERGE_DISABLE`, `MERGE_ENDS`, `MERGE_ALL`), bounded ring
// eviction, forward redo-branch truncation on new commit, and exact state reversibility.
// Cursor transitions are formally verified by TLA+ `UndoRedoTransaction.tla` and CBMC Rule R12.
namespace undo_redo;

import std;
import vec;
import math;

let MAX_HISTORY: i64 = 64;

let MERGE_DISABLE: i32 = 0;
let MERGE_ENDS:    i32 = 1;
let MERGE_ALL:     i32 = 2;

let OP_COMMIT: i64 = 0;
let OP_UNDO:   i64 = 1;
let OP_REDO:   i64 = 2;
let OP_CLEAR:  i64 = 3;

struct Entry {
    action_id:  i32    = 0,
    merge_mode: i32    = MERGE_DISABLE,
    node_idx:   i64    = -1,
    old_pos:    float3 = float3 { 0.0, 0.0, 0.0 },
    old_rot:    float3 = float3 { 0.0, 0.0, 0.0 },
    old_scale:  float3 = float3 { 1.0, 1.0, 1.0 },
    new_pos:    float3 = float3 { 0.0, 0.0, 0.0 },
    new_rot:    float3 = float3 { 0.0, 0.0, 0.0 },
    new_scale:  float3 = float3 { 1.0, 1.0, 1.0 },
    tag:        u8[32] = [0; 32],
    tag_len:    i64    = 0,
}

struct History {
    entries: Entry[64] = [Entry { .. }; 64],
    cursor:  i64       = 0, // number of applied entries [0..count]
    count:   i64       = 0, // total valid entries including redo branch [cursor..cap]
    cap:     i64       = MAX_HISTORY,
}

// Formal tag-length clamp & capacity/cursor guards (native K compiler + SMT verified).
fn clamp_tag_len(src_len: i64) -> i64
    requires src_len >= 0
    ensures result >= 0 && result <= 32 && result <= src_len
{
    if src_len > 32 { return 32; }
    return src_len;
}

fn clamp_history_cap(cap: i64) -> i64
    ensures result >= 1 && result <= MAX_HISTORY
{
    if cap < 1 { return 1; }
    if cap > MAX_HISTORY { return MAX_HISTORY; }
    return cap;
}

fn copy_tag(src: const u8[:], dst: u8[32]&) -> i64 {
    let n = clamp_tag_len(src.len);
    for i in n { dst[i] = src[i]; }
    for i in n..32 { dst[i] = 0; }
    return n;
}

// Pure cursor/count state machine transition (native K SMT + CBMC Rule R12 + TLA+ UndoRedoTransaction).
// Guarantees 0 <= cursor <= count <= cap and strict forward-redo truncation on OP_COMMIT.
fn step_cursor(cursor: i64, count: i64, cap: i64, op: i64) -> i64, i64, bool
    ensures result_0 >= 0 && result_1 >= result_0 && result_1 <= MAX_HISTORY
{
    if cap <= 0 || cap > MAX_HISTORY { return 0, 0, false; }
    if cursor < 0 || count < 0 || cursor > count || count > cap { return 0, 0, false; }
    if op == OP_CLEAR { return 0, 0, true; }
    if op == OP_UNDO {
        if cursor <= 0 { return cursor, count, false; }
        return cursor - 1, count, true;
    }
    if op == OP_REDO {
        if cursor >= count { return cursor, count, false; }
        return cursor + 1, count, true;
    }
    if op == OP_COMMIT {
        if cursor < cap { return cursor + 1, cursor + 1, true; }
        return cap, cap, true;
    }
    return cursor, count, false;
}

fn init(h: History&, cap: i64 = MAX_HISTORY) {
    h.cap = clamp_history_cap(cap);
    h.cursor = 0;
    h.count = 0;
    for i in MAX_HISTORY { h.entries[i] = Entry { .. }; }
}

fn clear(h: History&) {
    let nc, nt, _ = step_cursor(h.cursor, h.count, h.cap, OP_CLEAR);
    h.cursor = nc;
    h.count = nt;
}

fn can_undo(h: const History&) -> bool {
    return h.cursor > 0;
}

fn can_redo(h: const History&) -> bool {
    return h.cursor < h.count;
}

fn undo_depth(h: const History&) -> i64 {
    return h.cursor;
}

fn redo_depth(h: const History&) -> i64 {
    return max(0, h.count - h.cursor);
}

fn commit(h: History&, e: Entry, label: const u8[:] = "") -> bool {
    if h.cap <= 0 || h.cap > MAX_HISTORY { h.cap = MAX_HISTORY; }
    var item = e;
    if label.len > 0 { item.tag_len = copy_tag(label, item.tag); }
    // Godot MERGE_ENDS / MERGE_ALL: coalesce repeated edits on same action_id & node_idx at history head
    if item.merge_mode != MERGE_DISABLE && h.cursor > 0 && h.cursor == h.count {
        let top = h.cursor - 1;
        if h.entries[top].action_id == item.action_id && h.entries[top].node_idx == item.node_idx {
            h.entries[top].new_pos   = item.new_pos;
            h.entries[top].new_rot   = item.new_rot;
            h.entries[top].new_scale = item.new_scale;
            if item.tag_len > 0 { h.entries[top].tag = item.tag; h.entries[top].tag_len = item.tag_len; }
            return true;
        }
    }
    let was_full = h.cursor >= h.cap;
    let nc, nt, ok = step_cursor(h.cursor, h.count, h.cap, OP_COMMIT);
    if !ok { return false; }
    if was_full {
        // Shift ring left by 1, dropping oldest entry
        for i in 0..(h.cap - 1) {
            h.entries[i] = h.entries[i + 1];
        }
        h.entries[h.cap - 1] = item;
    } else {
        h.entries[nc - 1] = item;
    }
    h.cursor = nc;
    h.count = nt;
    return true;
}

fn undo(h: History&) -> Entry, bool {
    let nc, nt, ok = step_cursor(h.cursor, h.count, h.cap, OP_UNDO);
    if !ok { return Entry { .. }, false; }
    let e = h.entries[nc];
    h.cursor = nc;
    h.count = nt;
    return e, true;
}

fn redo(h: History&) -> Entry, bool {
    let nc, nt, ok = step_cursor(h.cursor, h.count, h.cap, OP_REDO);
    if !ok { return Entry { .. }, false; }
    let e = h.entries[nc - 1];
    h.cursor = nc;
    h.count = nt;
    return e, true;
}
