namespace observation;

import engine.domain.ecs;
import fixtures.relay.application.relay;
import fixtures.relay.application.render;
import fixtures.relay.domain.grid;

fn observe(w: const ecs::World&, r: const ecs::World&, out: u8[>..]&) {
    let id = ecs::query(w, 0, ecs::bit(grid::AGENT));
    let p = ecs::get(w, id, grid::POSITION);
    let result = ecs::get(w, 0, grid::RESULT);
    let size = ecs::get(r, 0, grid::SIZE);
    format(out, "{\"v\":1,\"tick\":", w.tick, ",\"agent\":", id, ",\"x\":", p.x, ",\"y\":", p.y);
    format(out, ",\"action\":", ecs::get(w, id, grid::AGENT).x, ",\"reward\":", result.x);
    format(out, ",\"status\":", result.y, ",\"done\":", relay::done(w), ",\"map\":[");
    for y in size.y {
        if y > 0 { out.push(','); }
        out.push('"');
        render::row(r, y, out);
        out.push('"');
    }
    out.append("]}");
}

fn present(r: const ecs::World&) {
    let size = ecs::get(r, 0, grid::SIZE);
    for y in size.y {
        var line: u8[>..] = [];
        render::row(r, y, line);
        print(line);
    }
}
