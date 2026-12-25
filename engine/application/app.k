namespace app;

import engine.domain.ecs;

let PRE_STARTUP:       i64 = 0;
let STARTUP:           i64 = 1;
let POST_STARTUP:      i64 = 2;
let FIRST:             i64 = 3;
let PRE_UPDATE:        i64 = 4;
let FIXED_FIRST:       i64 = 5;
let FIXED_PRE_UPDATE:  i64 = 6;
let FIXED_UPDATE:      i64 = 7;
let FIXED_POST_UPDATE: i64 = 8;
let FIXED_LAST:        i64 = 9;
let UPDATE:            i64 = 10;
let SPAWN_SCENE:       i64 = 11;
let POST_UPDATE:       i64 = 12;
let LAST:              i64 = 13;
let EXTRACT:           i64 = 14;
let PREPARE:           i64 = 15;
let RENDER:            i64 = 16;

struct System {
    stage:      i64         = 0,
    key:        i64         = 0,
    state:      i64         = -1,
    read_mask:  ecs::Sig128 = ecs::Sig128 { .. },
    write_mask: ecs::Sig128 = ecs::Sig128 { .. },
    wave:       i64         = 0,
}

// Two systems conflict iff either writes a component read or written by the other.
fn systems_conflict(a: System, b: System) -> bool {
    return ecs::sig_overlaps(a.write_mask, b.write_mask)
        || ecs::sig_overlaps(a.write_mask, b.read_mask)
        || ecs::sig_overlaps(a.read_mask, b.write_mask);
}

struct Edge {
    before: i64,
    after:  i64,
}

root struct App {
    systems:   System[>..] = [],
    order:     System[>..] = [],
    plugins:   i64[>..]    = [],
    edges:     Edge[>..]   = [],
    offsets:   i64[>..]    = [],
    state:     i64         = 0,
    max_steps: i64         = 8,
    ready:     bool        = false,
    started:   bool        = false,
    elapsed:   i64         = 0,
    fixed_ms:  i64         = 16,
}

fn plugin<Build: fn(App&)>(a: App&, key: i64) -> bool {
    if a.ready { return false; }
    for p in a.plugins { if p == key { return false; } }
    a.plugins.push(key);
    Build(a);
    return true;
}

fn depends(a: App&, key: i64, prerequisite: i64) {
    assert(!a.ready);
    a.edges.push(Edge { before: prerequisite, after: key });
}

fn add(a: App&, stage: i64, key: i64, after: i64 = 0, state: i64 = -1) {
    assert(!a.ready);
    a.systems.push(System { stage: stage, key: key, state: state, .. });
    if after != 0 { depends(a, key, after); }
}

// Register a system with explicit read/write component access for conflict-free parallel wave grouping.
fn add_rw(a: App&, stage: i64, key: i64, read_mask: ecs::Sig128, write_mask: ecs::Sig128,
          after: i64 = 0, state: i64 = -1) {
    assert(!a.ready);
    a.systems.push(System {
        stage: stage, key: key, state: state,
        read_mask: read_mask, write_mask: write_mask, wave: 0,
    });
    if after != 0 { depends(a, key, after); }
}

fn index(a: const App&, key: i64) -> i64 {
    for i in a.systems.len { if a.systems[i].key == key { return i; } }
    return -1;
}

// Stable topological order. Registration order breaks ties.
fn compile_schedule(a: App&) -> bool {
    if a.ready { return true; }
    if a.fixed_ms <= 0 || a.max_steps <= 0 { return false; }
    a.order.clear();
    a.offsets.clear();
    var incoming: i64[>..] = [];
    for i in a.systems.len {
        let s = a.systems[i];
        if s.stage < 0 || s.stage > RENDER || s.key <= 0 || index(a, s.key) != i { return false; }
        incoming.push(0);
    }
    for edge in a.edges {
        let first = index(a, edge.before);
        let last = index(a, edge.after);
        if first < 0 || last < 0 || a.systems[first].stage != a.systems[last].stage { return false; }
        incoming[last] += 1;
    }
    for stage in RENDER + 1 {
        a.offsets.push(a.order.len);
        while true {
            var next: i64 = -1;
            for i in a.systems.len {
                if a.systems[i].stage == stage && incoming[i] == 0 { next = i; break; }
            }
            if next < 0 { break; }
            let system = a.systems[next];
            a.order.push(system);
            incoming[next] = -1;
            for edge in a.edges {
                if edge.before == system.key { incoming[index(a, edge.after)] -= 1; }
            }
        }
    }
    a.offsets.push(a.order.len);
    a.ready = a.order.len == a.systems.len;
    if a.ready {
        // Assign deterministic conflict-free parallel wave indices within each stage.
        for stage in RENDER + 1 {
            let s0 = a.offsets[stage];
            let s1 = a.offsets[stage + 1];
            for i in s0..s1 {
                var wv: i64 = 0;
                let cur = a.order[i];
                for j in s0..i {
                    let prev = a.order[j];
                    var must_follow = systems_conflict(prev, cur);
                    if !must_follow {
                        for edge in a.edges {
                            if edge.before == prev.key && edge.after == cur.key {
                                must_follow = true;
                                break;
                            }
                        }
                    }
                    if must_follow && prev.wave >= wv { wv = prev.wave + 1; }
                }
                a.order[i].wave = wv;
            }
        }
    }
    return a.ready;
}

fn wave_count(a: const App&, stage: i64) -> i64 {
    if !a.ready || stage < 0 || stage > RENDER { return 0; }
    let s0 = a.offsets[stage];
    let s1 = a.offsets[stage + 1];
    if s0 >= s1 { return 0; }
    var max_w: i64 = 0;
    for i in s0..s1 {
        if a.order[i].wave > max_w { max_w = a.order[i].wave; }
    }
    return max_w + 1;
}

fn stage_run<Run: fn(i64, ecs::World&, ecs::World&)>(a: App&, w: ecs::World&, r: ecs::World&, stage: i64) {
    for i in a.offsets[stage]..a.offsets[stage + 1] {
        let s = a.order[i];
        if s.state == -1 || s.state == a.state { Run(s.key, w, r); }
    }
    ecs::flush(w);
    ecs::flush(r);
}

fn frame<Run: fn(i64, ecs::World&, ecs::World&)>(a: App&, w: ecs::World&, r: ecs::World&, dt_ms: i64) {
    assert(a.ready && dt_ms >= 0 && a.fixed_ms > 0);
    w.messages.clear();
    r.messages.clear();
    if !a.started {
        for i in POST_STARTUP + 1 { stage_run(a, w, r, i, Run); }
        a.started = true;
    }
    stage_run(a, w, r, FIRST, Run);
    stage_run(a, w, r, PRE_UPDATE, Run);
    a.elapsed += dt_ms;
    // Bound catch-up work without losing deterministic elapsed time.
    var steps: i64 = 0;
    while a.elapsed >= a.fixed_ms && steps < a.max_steps {
        steps += 1;
        a.elapsed -= a.fixed_ms;
        w.tick += 1;
        for i in FIXED_LAST - FIXED_FIRST + 1 { stage_run(a, w, r, FIXED_FIRST + i, Run); }
    }
    for i in RENDER - UPDATE + 1 { stage_run(a, w, r, UPDATE + i, Run); }
}
