namespace render;

import src.ecs;
import src.app;
import src.grid;

let COPY: i64 = 301;
let RASTER: i64 = 302;
let PRESENT: i64 = 303;
let PIXEL: i64 = 10;
let SHOW: i64 = 11;

fn install(a: app::App&) {
    app::add(a, app::EXTRACT, COPY);
    app::add(a, app::PREPARE, RASTER);
    app::add(a, app::RENDER, PRESENT);
}

// Rebuild the display list without sharing simulation storage.
fn extract(w: const ecs::World&, r: ecs::World&) {
    r.entities.clear();
    r.cells.clear();
    r.tick = w.tick;
    let size = ecs::get(w, 0, grid::SIZE);
    ecs::put(r, 0, grid::SIZE, size.x, size.y);
    for i in size.x * size.y {
        let id = ecs::spawn(r);
        ecs::put(r, id, PIXEL, 46, -1);
    }
    var src: i64 = 0;
    while true {
        src = ecs::query(w, src, ecs::bit(grid::POSITION) | ecs::bit(grid::SPRITE));
        if src == 0 { break; }
        let p = ecs::get(w, src, grid::POSITION);
        let s = ecs::get(w, src, grid::SPRITE);
        let id = ecs::spawn(r);
        ecs::put(r, id, grid::POSITION, p.x, p.y);
        ecs::put(r, id, grid::SPRITE, s.x, s.y);
    }
}

fn raster(r: ecs::World&) {
    let size = ecs::get(r, 0, grid::SIZE);
    var id: i64 = 0;
    while true {
        id = ecs::query(r, id, ecs::bit(grid::SPRITE) | ecs::bit(grid::POSITION));
        if id == 0 { break; }
        let p = ecs::get(r, id, grid::POSITION);
        if !grid::inside(size, p) { continue; }
        let sprite = ecs::get(r, id, grid::SPRITE);
        let dst = 1 + grid::index(size, p);
        if sprite.y >= ecs::get(r, dst, PIXEL).y {
            ecs::put(r, dst, PIXEL, sprite.x, sprite.y);
        }
    }
}

fn row(r: const ecs::World&, y: i64, out: u8[>..]&) {
    let size = ecs::get(r, 0, grid::SIZE);
    for x in size.x {
        let glyph = ecs::get(r, 1 + x + size.x * y, PIXEL).x;
        if glyph < 32 || glyph > 126 || glyph == 34 || glyph == 92 {
            out.push('?');
        } else {
            out.push(glyph as u8);
        }
    }
}

fn present(r: const ecs::World&) {
    let size = ecs::get(r, 0, grid::SIZE);
    for y in size.y {
        var line: u8[>..] = [];
        row(r, y, line);
        print(line);
    }
}
