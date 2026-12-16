namespace scene;

import engine.domain.ecs;
import fixtures.relay.domain.grid;

struct Asset {
    start:  i64,
    width:  i64,
    height: i64,
}

root struct Assets {
    bytes: u8[>..]    = [],
    maps:  Asset[>..] = [],
}

// Validate before committing the asset. Handle zero means failure.
fn load(assets: Assets&, tiles: const u8[:], width: i64) -> i64 {
    if width < 1 || tiles.len == 0 || tiles.len % width != 0 { return 0; }
    var agents: i64 = 0;
    var goals:  i64 = 0;
    for glyph in tiles {
        if glyph == '@' { agents += 1; }
        else if glyph == 'G' { goals += 1; }
        else if glyph != '#' && glyph != '.' { return 0; }
    }
    if agents == 0 || goals == 0 { return 0; }
    assets.maps.push(Asset { start: assets.bytes.len, width: width, height: tiles.len / width });
    assets.bytes.append(tiles);
    return assets.maps.len;
}

fn instantiate(assets: const Assets&, handle: i64, w: ecs::World&) -> bool {
    if handle < 1 || handle > assets.maps.len || ecs::query(w, 0, 0) != 0 { return false; }
    let map = assets.maps[handle - 1];
    ecs::put(w, 0, grid::SIZE, map.width, map.height);
    for i in map.width * map.height {
        let x = i % map.width;
        let y = i / map.width;
        let glyph = assets.bytes[map.start + i];
        if glyph == '#' { let _ = grid::tile(w, x, y, glyph, grid::SOLID); }
        if glyph == 'G' { let _ = grid::tile(w, x, y, glyph, grid::GOAL); }
        if glyph == '@' {
            let id = grid::tile(w, x, y, glyph, grid::AGENT);
            ecs::put(w, id, grid::SPRITE, glyph, 1);
        }
    }
    return true;
}
