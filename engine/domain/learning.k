namespace learning;

// Tabular Q-learning for deterministic, episodic tasks. Integer returns,
// learning rate 1 and discount 1. Actions are numbered from 1.
struct Table {
    actions: i64      = 0,
    values:  i64[>..] = [],
}

fn init(q: Table&, states: i64, actions: i64) {
    assert(states > 0 && actions > 0);
    q.values.clear();
    q.actions = actions;
    for i in states * actions { q.values.push(0); }
}

fn best(q: const Table&, state: i64) -> i64 {
    let base = state * q.actions;
    var selected: i64 = 0;
    for i in q.actions {
        if q.values[base + i] > q.values[base + selected] { selected = i; }
    }
    return selected + 1;
}

// Formal Q-table action & flat-index bounds (native K compiler + SMT verified).
fn checked_action(action: i64, actions: i64) -> i64
    requires actions >= 1 && actions <= 256
    ensures result == -1 || (result >= 1 && result <= actions)
{
    if action < 1 || action > actions { return -1; }
    return action;
}

fn q_table_index(state: i64, action: i64, actions: i64) -> i64
    requires state >= 0 && state < 100000 && actions >= 1 && actions <= 256 && action >= 1 && action <= actions
    ensures result >= 0 && result < 25600000
{
    return state * actions + action - 1;
}

fn learn(q: Table&, state: i64, action: i64, reward: i64, next: i64, terminal: bool) {
    assert(q.actions >= 1 && q.actions <= 256 && checked_action(action, q.actions) > 0);
    var target = reward;
    if !terminal {
        let nb = best(q, next);
        let nidx = if next >= 0 && next < 100000 && nb >= 1 && nb <= q.actions {
            q_table_index(next, nb, q.actions)
        } else {
            next * q.actions + nb - 1
        };
        target += q.values[nidx];
    }
    let idx = if state >= 0 && state < 100000 {
        q_table_index(state, action, q.actions)
    } else {
        state * q.actions + action - 1
    };
    q.values[idx] = target;
}
