import engine.application.app;
import engine.domain.ecs;
import engine.domain.learning;
import fixtures.relay.application.relay;
import fixtures.relay.domain.grid;

fn state(w: const ecs::World&) -> i64 {
    let id = ecs::query(w, 0, ecs::bit(grid::AGENT));
    return grid::index(ecs::get(w, 0, grid::SIZE), ecs::get(w, id, grid::POSITION));
}

fn main() {
    var a = app::App { .. };
    var w = ecs::World { .. };
    var r = ecs::World { .. };
    var q = learning::Table { .. };
    relay::configure(a, false);
    relay::reset(a, w, r);
    let size = ecs::get(w, 0, grid::SIZE);
    learning::init(q, size.x * size.y, 4);
    // Negative step costs make unvisited actions initially attractive.
    for episode in 80 {
        relay::reset(a, w, r);
        while !relay::done(w) {
            let s = state(w);
            let action = learning::best(q, s);
            assert(relay::step(a, w, r, action));
            let feedback = ecs::get(w, 0, grid::RESULT);
            learning::learn(q, s, action, feedback.x, state(w), feedback.y == 1);
        }
    }
    // Frozen policy evaluation, without the planner or renderer.
    relay::reset(a, w, r);
    while !relay::done(w) {
        let action = learning::best(q, state(w));
        assert(relay::step(a, w, r, action));
    }
    let result = ecs::get(w, 0, grid::RESULT);
    print("{\"episodes\":80,\"eval_steps\":", w.tick, ",\"success\":", result.y == 1, "}");
    assert(result.y == 1);
}
