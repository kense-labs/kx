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

fn learn(q: Table&, state: i64, action: i64, reward: i64, next: i64, terminal: bool) {
    assert(action >= 1 && action <= q.actions);
    var target = reward;
    if !terminal {
        target += q.values[next * q.actions + best(q, next) - 1];
    }
    q.values[state * q.actions + action - 1] = target;
}
