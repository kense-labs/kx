import games.arena.application.snapshot;
import os;
import engine.application.app;
import engine.domain.ecs;
import games.arena.interfaces.wire;
import games.arena.application.combat;

fn main() {
    let argv = args();
    var values: i64[>..] = [];
    assert(argv.len == 2 && wire::numbers(argv[1], values) && values.len == match_state::STATE_SIZE + 2);
    var a = app::App { .. };
    var w = ecs::World { .. };
    var r = ecs::World { .. };
    match_state::restore(w, values[..match_state::STATE_SIZE]);
    assert(app::plugin(a, 1, combat::install));
    assert(app::compile_schedule(a));
    combat::step(a, w, r, values[match_state::STATE_SIZE], values[match_state::STATE_SIZE + 1]);
    var out: u8[>..] = [];
    wire::encode(w, out);
    write_stdout(out);
}
