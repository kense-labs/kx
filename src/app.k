namespace app;

import src.ecs;

let PRE_STARTUP: i64 = 0;
let STARTUP: i64 = 1;
let POST_STARTUP: i64 = 2;
let FIRST: i64 = 3;
let PRE_UPDATE: i64 = 4;
let FIXED_FIRST: i64 = 5;
let FIXED_PRE_UPDATE: i64 = 6;
let FIXED_UPDATE: i64 = 7;
let FIXED_POST_UPDATE: i64 = 8;
let FIXED_LAST: i64 = 9;
let UPDATE: i64 = 10;
let SPAWN_SCENE: i64 = 11;
let POST_UPDATE: i64 = 12;
let LAST: i64 = 13;
let EXTRACT: i64 = 14;
let PREPARE: i64 = 15;
let RENDER: i64 = 16;

struct System {
    stage: i64,
    key: i64,
    after: i64,
}

root struct App {
    systems: System[>..] = [],
    order: System[>..] = [],
    plugins: i64[>..] = [],
    ready: bool = false,
    started: bool = false,
    elapsed: i64 = 0,
    fixed_ms: i64 = 16,
}

fn plugin<Build: fn(App&)>(a: App&, key: i64) -> bool {
    if a.ready { return false; }
    for p in a.plugins { if p == key { return false; } }
    a.plugins.push(key);
    Build(a);
    return true;
}

fn add(a: App&, stage: i64, key: i64, after: i64 = 0) {
    assert(!a.ready);
    a.systems.push(System { stage: stage, key: key, after: after });
}

// Stable topological order. Dependencies must already run in this stage.
fn compile_schedule(a: App&) -> bool {
    if a.ready { return true; }
    if a.fixed_ms <= 0 { return false; }
    a.order.clear();
    for i in a.systems.len {
        let s = a.systems[i];
        if s.stage < PRE_STARTUP || s.stage > RENDER || s.key <= 0 { return false; }
        for j in i { if a.systems[j].key == s.key { return false; } }
    }
    for stage in RENDER + 1 {
        while true {
            var progress = false;
            for i in a.systems.len {
                let s = a.systems[i];
                if s.stage != stage { continue; }
                var found = false;
                var allowed = s.after == 0;
                for prev in a.order {
                    if prev.key == s.key { found = true; }
                    if prev.stage == stage && prev.key == s.after { allowed = true; }
                }
                if !found && allowed {
                    a.order.push(s);
                    progress = true;
                    break;
                }
            }
            if !progress { break; }
        }
    }
    a.ready = a.order.len == a.systems.len;
    return a.ready;
}

fn stage_run<Run: fn(i64, ecs::World&, ecs::World&)>(a: App&, w: ecs::World&, r: ecs::World&, stage: i64) {
    for i in a.order.len {
        let s = a.order[i];
        if s.stage == stage { Run(s.key, w, r); }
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
    while a.elapsed >= a.fixed_ms {
        a.elapsed -= a.fixed_ms;
        w.tick += 1;
        for i in FIXED_LAST - FIXED_FIRST + 1 { stage_run(a, w, r, FIXED_FIRST + i, Run); }
    }
    for i in RENDER - UPDATE + 1 { stage_run(a, w, r, UPDATE + i, Run); }
}
