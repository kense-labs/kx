namespace animation;

import src.app;
import src.ecs;

let CLIP: i64 = 22;  // first frame and signed length (negative loops)
let CLOCK: i64 = 23; // ticks per frame and age
let FRAME: i64 = 24;
let FINISHED: i64 = 601;
let ADVANCE: i64 = 602;

fn install(a: app::App&) { app::add(a, app::FIXED_LAST, ADVANCE); }

fn play(w: ecs::World&, id: i64, first: i64, count: i64, ticks: i64, repeat: bool) {
    assert(count > 0 && ticks > 0);
    ecs::put(w, id, CLIP, first, if repeat { -count } else { count });
    ecs::put(w, id, CLOCK, ticks, 0);
    ecs::put(w, id, FRAME, first);
}

fn advance(w: ecs::World&) {
    var id: i64 = 0;
    while true {
        id = ecs::query(w, id, ecs::bit(CLIP) | ecs::bit(CLOCK));
        if id == 0 { break; }
        let clip = ecs::get(w, id, CLIP);
        let clock = ecs::get(w, id, CLOCK);
        let count = if clip.y < 0 { -clip.y } else { clip.y };
        var age = clock.y + 1;
        if age >= count * clock.x {
            if clip.y > 0 {
                ecs::remove(w, id, CLOCK);
                ecs::emit(w, FINISHED, id, clip);
                continue;
            }
            age = 0;
        }
        ecs::put(w, id, CLOCK, clock.x, age);
        let frame = clip.x + age / clock.x;
        if ecs::get(w, id, FRAME).x != frame { ecs::put(w, id, FRAME, frame); }
    }
}
