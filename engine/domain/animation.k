namespace animation;

import engine.domain.ecs;

let CLIP:     i64 = 22; // first frame and signed length (negative loops)
let CLOCK:    i64 = 23; // ticks per frame and age
let FRAME:    i64 = 24;
let FINISHED: i64 = 601;
let ADVANCE:  i64 = 602;

// Formal frame-offset & positive-tick bounds (native K compiler + SMT verified).
fn checked_positive(v: i64) -> i64
    ensures result == -1 || result >= 1
{
    if v <= 0 { return -1; }
    return v;
}

fn frame_offset(age: i64, ticks_per_frame: i64, count: i64) -> i64
    requires age >= 0 && ticks_per_frame >= 1 && ticks_per_frame <= 10000 && count >= 1 && count <= 10000 && age < count * ticks_per_frame
    ensures result >= 0 && result < count
{
    let idx = age / ticks_per_frame;
    if idx < 0 { return 0; }
    if idx >= count { return count - 1; }
    return idx;
}

fn play(w: ecs::World&, id: i64, first: i64, count: i64, ticks: i64, repeat: bool) {
    assert(checked_positive(count) > 0 && checked_positive(ticks) > 0);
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
        if clock.x <= 0 { continue; }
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
        let off = if age >= 0 && clock.x <= 10000 && count >= 1 && count <= 10000 && age < count * clock.x {
            frame_offset(age, clock.x, count)
        } else {
            age / clock.x
        };
        let frame = clip.x + off;
        if ecs::get(w, id, FRAME).x != frame { ecs::put(w, id, FRAME, frame); }
    }
}
