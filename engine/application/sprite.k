namespace sprite;

import engine.application.app;
import engine.domain.ecs;
import engine.domain.spatial;
import engine.domain.animation;

// Nearest-neighbour software backend. Colors are straight-alpha 0xRRGGBBAA.
let IMAGE:   i64 = 25; // atlas handle, z
let SCALE:   i64 = 26; // signed integer x/y scales
let CAMERA:  i64 = 27; // resource: world position of top-left pixel
let EXTRACT: i64 = 701;
let DRAW:    i64 = 702;

struct Texture {
    offset: i64,
    width:  i64,
    height: i64,
    frames: i64,
}

struct Draw {
    texture: i64,
    frame:   i64,
    x:       i64,
    y:       i64,
    z:       i64,
    sx:      i64,
    sy:      i64,
}

root struct Renderer {
    width:    i64          = 0,
    height:   i64          = 0,
    colors:   i64[>..]     = [],
    textures: Texture[>..] = [],
    pixels:   i64[>..]     = [],
    queue:    Draw[>..]    = [],
}

fn install(a: app::App&) {
    app::add(a, app::EXTRACT, EXTRACT);
    app::add(a, app::RENDER, DRAW);
}

fn resize(r: Renderer&, width: i64, height: i64) -> bool {
    if width < 1 || height < 1 || width > 4096 || height > 4096 { return false; }
    r.width = width;
    r.height = height;
    r.pixels.clear();
    for i in width * height { r.pixels.push(0); }
    return true;
}

// Atlas frames are consecutive row-major blocks.
fn upload(r: Renderer&, width: i64, height: i64, colors: const i64[:]) -> i64 {
    if width < 1 || height < 1 || width > 4096 || height > 4096 { return 0; }
    let area = width * height;
    if colors.len == 0 || colors.len % area != 0 { return 0; }
    for color in colors { if color < 0 || color > 4294967295 { return 0; } }
    r.textures.push(Texture { offset: r.colors.len, width: width, height: height, frames: colors.len / area });
    r.colors.append(colors);
    return r.textures.len;
}

fn extract(w: const ecs::World&, r: Renderer&) {
    r.queue.clear();
    var camera = ecs::Value { .. };
    if ecs::has(w, 0, CAMERA) { camera = ecs::get(w, 0, CAMERA); }
    var id: i64 = 0;
    while true {
        id = ecs::query(w, id, ecs::bit(spatial::GLOBAL) | ecs::bit(IMAGE));
        if id == 0 { break; }
        let img = ecs::get(w, id, IMAGE);
        if img.x < 1 || img.x > r.textures.len { continue; }
        let p = ecs::get(w, id, spatial::GLOBAL);
        var scale = ecs::Value { x: 1, y: 1 };
        if ecs::has(w, id, SCALE) { scale = ecs::get(w, id, SCALE); }
        if scale.x == 0 || scale.y == 0 { continue; }
        var frame: i64 = 0;
        if ecs::has(w, id, animation::FRAME) { frame = ecs::get(w, id, animation::FRAME).x; }
        if frame < 0 || frame >= r.textures[img.x - 1].frames { continue; }
        let item = Draw { texture: img.x, frame: frame, x: p.x - camera.x, y: p.y - camera.y,
            z: img.y, sx: scale.x, sy: scale.y };
        var index = r.queue.len;
        r.queue.push(item);
        while index > 0 && r.queue[index - 1].z > item.z {
            r.queue[index] = r.queue[index - 1];
            index -= 1;
        }
        r.queue[index] = item;
    }
}

fn over(src: i64, dst: i64) -> i64 {
    let a = src & 255;
    if a == 0 { return dst; }
    if a == 255 { return src; }
    let back = (dst & 255) * (255 - a);
    let total = a * 255 + back;
    var color = (total + 127) / 255;
    for i in 3 {
        let shift = 8 * (i + 1);
        let fg = (src >> shift) & 255;
        let bg = (dst >> shift) & 255;
        color |= ((fg * a * 255 + bg * back + total / 2) / total) << shift;
    }
    return color;
}

fn draw(r: Renderer&, clear: i64) {
    for i in r.pixels.len { r.pixels[i] = clear; }
    for index in r.queue.len {
        let d = r.queue[index];
        let t = r.textures[d.texture - 1];
        let offset = t.offset + d.frame * t.width * t.height;
        let sx = spatial::abs(d.sx);
        let sy = spatial::abs(d.sy);
        let x0 = if d.x < 0 { 0 } else { d.x };
        let y0 = if d.y < 0 { 0 } else { d.y };
        let x1 = if d.x + t.width * sx < r.width { d.x + t.width * sx } else { r.width };
        let y1 = if d.y + t.height * sy < r.height { d.y + t.height * sy } else { r.height };
        if x0 >= x1 || y0 >= y1 { continue; }
        for y in y0..y1 {
            var v = (y - d.y) / sy;
            if d.sy < 0 { v = t.height - 1 - v; }
            for x in x0..x1 {
                var u = (x - d.x) / sx;
                if d.sx < 0 { u = t.width - 1 - u; }
                let pixel = y * r.width + x;
                r.pixels[pixel] = over(r.colors[offset + v * t.width + u], r.pixels[pixel]);
            }
        }
    }
}
