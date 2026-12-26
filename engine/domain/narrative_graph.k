// Pure-K UE5 Dialogue Tree & Multi-Objective Quest DAG State Machine (Wave 11 V4).
// Conditional dialogue choices gated by blackboard/GAS flags, side-effect mutations,
// and prerequisite-checked monotonic Quest Objective DAG progression!
namespace narrative_graph;

import std;

let MAX_DLG_NODES: i64   = 64;
let MAX_DLG_CHOICES: i64 = 4;
let MAX_QUEST_OBJS: i64  = 32;

let OBJ_LOCKED: i64    = 0;
let OBJ_ACTIVE: i64    = 1;
let OBJ_COMPLETED: i64 = 2;
let OBJ_FAILED: i64    = 3;

// --- Native K Formal Verification Contracts (6 LIA SMT obligations) ---

fn valid_dlg_node(idx: i64, count: i64) -> bool
    requires count >= 0 && count <= MAX_DLG_NODES
    ensures result == (idx >= 0 && idx < count)
{
    return idx >= 0 && idx < count;
}

fn valid_dlg_choice(idx: i64, count: i64) -> bool
    requires count >= 0 && count <= MAX_DLG_CHOICES
    ensures result == (idx >= 0 && idx < count)
{
    return idx >= 0 && idx < count;
}

fn valid_quest_obj(idx: i64, count: i64) -> bool
    requires count >= 0 && count <= MAX_QUEST_OBJS
    ensures result == (idx >= 0 && idx < count)
{
    return idx >= 0 && idx < count;
}

fn valid_quest_state(state: i64) -> bool
    ensures result == (state >= OBJ_LOCKED && state <= OBJ_FAILED)
{
    return state >= OBJ_LOCKED && state <= OBJ_FAILED;
}

fn quest_is_terminal(state: i64) -> bool
    requires state >= OBJ_LOCKED && state <= OBJ_FAILED
    ensures result == (state == OBJ_COMPLETED || state == OBJ_FAILED)
{
    return state == OBJ_COMPLETED || state == OBJ_FAILED;
}

fn quest_prereq_met(prereq_idx: i64, prereq_state: i64) -> bool
    requires prereq_state >= OBJ_LOCKED && prereq_state <= OBJ_FAILED
    ensures result == (prereq_idx < 0 || prereq_state == OBJ_COMPLETED)
{
    return prereq_idx < 0 || prereq_state == OBJ_COMPLETED;
}

struct DialogueChoice {
    req_flags:    u64 = 0,
    forbid_flags: u64 = 0,
    set_flags:    u64 = 0,
    next_node:    i64 = -1, // -1 ends dialogue
    complete_obj: i64 = -1, // optional quest objective index to complete
}

struct DialogueNode {
    speaker_id:   i64               = 0,
    line_id:      i64               = 0,
    choices:      DialogueChoice[4] = [DialogueChoice { .. }; 4],
    choice_count: i64               = 0,
}

struct QuestObjective {
    obj_id:     i64 = 0,
    prereq_idx: i64 = -1, // -1 = root objective
    state:      i64 = OBJ_LOCKED,
    req_count:  i64 = 1,
    cur_count:  i64 = 0,
}

struct NarrativeState {
    nodes:         DialogueNode[64]   = [DialogueNode { .. }; 64],
    node_count:    i64                = 0,
    objs:          QuestObjective[32] = [QuestObjective { .. }; 32],
    obj_count:     i64                = 0,
    flags:         u64                = 0,
    cur_dlg_node:  i64                = -1,
    choices_taken: i64                = 0,
}

fn add_dialogue_node(st: NarrativeState&, speaker_id: i64, line_id: i64) -> i64 {
    if st.node_count >= MAX_DLG_NODES { return -1; }
    let idx = st.node_count;
    st.nodes[idx] = DialogueNode { speaker_id: speaker_id, line_id: line_id, choice_count: 0, .. };
    st.node_count += 1;
    return idx;
}

fn add_choice(st: NarrativeState&, node_idx: i64, ch: DialogueChoice) -> bool {
    if st.node_count < 0 || st.node_count > MAX_DLG_NODES || !valid_dlg_node(node_idx, st.node_count) { return false; }
    let cc = st.nodes[node_idx].choice_count;
    if cc < 0 || cc >= MAX_DLG_CHOICES { return false; }
    st.nodes[node_idx].choices[cc] = ch;
    st.nodes[node_idx].choice_count += 1;
    return true;
}

fn add_quest_objective(st: NarrativeState&, obj_id: i64, prereq_idx: i64 = -1, req_count: i64 = 1) -> i64 {
    if st.obj_count >= MAX_QUEST_OBJS { return -1; }
    let idx = st.obj_count;
    let init_st = if prereq_idx < 0 { OBJ_ACTIVE } else { OBJ_LOCKED };
    st.objs[idx] = QuestObjective {
        obj_id: obj_id,
        prereq_idx: prereq_idx,
        state: init_st,
        req_count: max(1, req_count),
        cur_count: 0,
    };
    st.obj_count += 1;
    return idx;
}

// Refresh unlocked objectives whose prerequisite has reached OBJ_COMPLETED.
fn refresh_quest_unlocks(st: NarrativeState&) {
    let oc = min(st.obj_count, MAX_QUEST_OBJS);
    for i in oc {
        if st.objs[i].state == OBJ_LOCKED {
            let pre = st.objs[i].prereq_idx;
            let pre_st = if pre >= 0 && pre < oc { st.objs[pre].state } else { OBJ_COMPLETED };
            if quest_prereq_met(pre, pre_st) {
                st.objs[i].state = OBJ_ACTIVE;
            }
        }
    }
}

// Advance an objective strictly respecting prerequisite & terminal state monotonicity!
fn advance_objective(st: NarrativeState&, obj_idx: i64, delta: i64 = 1) -> bool {
    if st.obj_count < 0 || st.obj_count > MAX_QUEST_OBJS || !valid_quest_obj(obj_idx, st.obj_count) { return false; }
    refresh_quest_unlocks(st);
    let cur_st = st.objs[obj_idx].state;
    if !valid_quest_state(cur_st) || quest_is_terminal(cur_st) || cur_st != OBJ_ACTIVE { return false; }
    let pre = st.objs[obj_idx].prereq_idx;
    let pre_st = if pre >= 0 && pre < st.obj_count { st.objs[pre].state } else { OBJ_COMPLETED };
    if !quest_prereq_met(pre, pre_st) { return false; }
    st.objs[obj_idx].cur_count += max(1, delta);
    if st.objs[obj_idx].cur_count >= st.objs[obj_idx].req_count {
        st.objs[obj_idx].state = OBJ_COMPLETED;
        refresh_quest_unlocks(st);
    }
    return true;
}

fn fail_objective(st: NarrativeState&, obj_idx: i64) -> bool {
    if st.obj_count < 0 || st.obj_count > MAX_QUEST_OBJS || !valid_quest_obj(obj_idx, st.obj_count) { return false; }
    if quest_is_terminal(st.objs[obj_idx].state) { return false; }
    st.objs[obj_idx].state = OBJ_FAILED;
    return true;
}

fn start_dialogue(st: NarrativeState&, root_idx: i64) -> bool {
    if st.node_count < 0 || st.node_count > MAX_DLG_NODES || !valid_dlg_node(root_idx, st.node_count) { return false; }
    st.cur_dlg_node = root_idx;
    return true;
}

fn select_choice(st: NarrativeState&, choice_idx: i64) -> bool {
    if st.node_count < 0 || st.node_count > MAX_DLG_NODES || !valid_dlg_node(st.cur_dlg_node, st.node_count) { return false; }
    let nd = st.nodes[st.cur_dlg_node];
    if nd.choice_count < 0 || nd.choice_count > MAX_DLG_CHOICES || !valid_dlg_choice(choice_idx, nd.choice_count) { return false; }
    let ch = nd.choices[choice_idx];
    if (st.flags & ch.req_flags) != ch.req_flags { return false; }
    if (st.flags & ch.forbid_flags) != 0 { return false; }
    st.flags = st.flags | ch.set_flags;
    if ch.complete_obj >= 0 { let _ = advance_objective(st, ch.complete_obj, 999); }
    st.cur_dlg_node = ch.next_node;
    st.choices_taken += 1;
    return true;
}
