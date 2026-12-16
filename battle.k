import examples.arena.domain.duel;
import os;
import src.application.app;
import src.domain.ecs;
import examples.arena.interfaces.wire;
import examples.arena.application.combat;

fn main() {
    let argv = args();
    var values: i64[>..] = [];
    assert(argv.len == 2 && wire::numbers(argv[1], values) && values.len == duel::STATE_SIZE + 2);
    var a = app::App { .. };
    var w = ecs::World { .. };
    var r = ecs::World { .. };
    wire::restore(w, values[..duel::STATE_SIZE]);
    assert(app::plugin(a, 1, combat::install));
    assert(app::compile_schedule(a));
    combat::step(a, w, r, values[duel::STATE_SIZE], values[duel::STATE_SIZE + 1]);
    var out: u8[>..] = [];
    wire::encode(w, out);
    write_stdout(out);
}
