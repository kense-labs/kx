namespace roll;

import math;
import gfx;
import ui;
import games.arena.domain.duel;

// Cache the turn around the tucked torso. The bearing of each cel is the
// bottom of its opaque silhouette, so the contact never drifts off the floor.
let side:   i64 = 138;
let frames: i64 = 14;
let width:  i64 = side * frames * 2;
let height: i64 = side * 10;
var pages: gfx::Texture[4]  = [gfx::Texture { 0 }; 4];
var foot:  i64[40 * frames] = [0; 40 * frames];

fn init() {
    var source: u8[>..] = [];
    source.resize(1000 * 400 * 4, 0);
    for i in 4 {
        let image = gfx::load_texture(str("assets/tuck-", i, ".png"), 0);
        assert(image.id != 0 && gfx::read_texture(image, gfx::Region {}, source));
        gfx::release(image);
        var dest: u8[>..] = [];
        dest.resize(width * height * 4, 0);
        for f in frames {
            let angle = TAU * f / frames;
            let co = cos(angle) * 1.84;
            let si = sin(angle) * 1.84;
            for y in side {
                for x in side {
                    let u = x - side / 2; let v = y - side / 2;
                    let a = 100 + ((u * co + v * si) as! i64);
                    let b = 100 + ((v * co - u * si) as! i64);
                    if a < 0 || a >= 200 || b < 0 || b >= 200 { continue; }
                    for n in 10 {
                        let pixel = ((n / 5 * 200 + b) * 1000 + n % 5 * 200 + a) * 4;
                        if source[pixel + 3] < 32 { continue; }
                        let left = ((n * side + y) * width + f * side + x) * 4;
                        let right = ((n * side + y + 1) * width - 1 - f * side - x) * 4;
                        for channel in 4 {
                            dest[left + channel] = source[pixel + channel];
                            dest[right + channel] = source[pixel + channel];
                        }
                        foot[(i * 10 + n) * frames + f] = y;
                    }
                }
            }
        }
        pages[i] = gfx::texture2d(width, height);
        assert(gfx::update_texture(pages[i], dest));
    }
    for y in foot { assert(y > side / 2 && y < side - 1); }
}

fn draw(c: ui::Context, n: i64, x: i64, ground: i64, h: i64, dir: i64, age: i64) {
    let t = duel::clamp(age - 35, 0, 292);
    let f = (t * frames / 293) % frames;
    let col = if dir == 1 { f } else { frames * 2 - 1 - f };
    let r = ui::rect(col * side, n % 10 * side, side, side);
    let img = ui::subimage_id(pages[n / 10].id, width as! u16, height as! u16, r);
    let size = h * 76 / 100;
    let bottom = foot[n * frames + f] * size / side;
    let lift = t * (292 - t) / 3200;
    ui::draw_image(c, ui::rect(x - size / 2, ground - bottom - lift, size, size), img, ui::rgb(255, 255, 255));
}
