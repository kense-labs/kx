import os;
import src.application.app;
import src.domain.ecs;
import examples.arena.interfaces.wire;
import examples.arena.application.combat;

fn main() {
    let argv = args();
    var values: i64[>..] = [];
    assert(argv.len == 2 && wire::numbers(argv[1], values) && values.len == 36);
    var a = app::App { .. };
    var w = ecs::World { .. };
    var r = ecs::World { .. };
    wire::restore(w, values[..34]);
    assert(app::plugin(a, 1, combat::install));
    assert(app::compile_schedule(a));
    combat::step(a, w, r, values[34], values[35]);
    var out: u8[>..] = [];
    wire::encode(w, out);
    write_stdout(out);
}
