namespace expression;
import games.arena.domain.technique;
import games.arena.domain.spin;
import games.arena.domain.projectile;
import gfx;
import ui;
import games.arena.domain.duel;

// All three sets use the same ten roster slots on each faction page.
// Cache only subimage handles. The textures belong to the graphics context.
var faces: ui::Image[120] = [ui::Image {}; 120];

fn init() {
    let names: const u8[:][3] = ["visage", "visage-roar", "visage-wince"];
    for set in 3 {
        for page in 4 {
            let sheet = gfx::load_texture(str("assets/", names[set], "-", page, ".png"), 0);
            assert(sheet.id != 0);
            let size = gfx::texture_info(sheet);
            let w: i64 = size.width;
            let h: i64 = size.height;
            // Keep the cell dividers out of bilinear samples at HUD size.
            let inset = w / 275;
            let side = w / 5 - 2 * inset;
            for i in 10 {
                let x = w * (i % 5) / 5 + inset;
                let y = h * (i / 5) / 2 + (h / 2 - side) / 2;
                faces[set * 40 + page * 10 + i] = ui::subimage_id(sheet.id, w as! u16, h as! u16, ui::rect(x, y, side, side));
            }
        }
    }
}

fn portrait(n: i64, mode: i64, down: i64, hp: i64) -> ui::Image {
    // An interruption must override an attack still held for display.
    if hp <= 0 || down > 0 || mode == 5 { return faces[80 + n]; }
    if mode == duel::FORM || mode == projectile::CAST || spin::active(mode) || technique::active(mode) || mode == 2 || mode == 3 || mode == 6 || mode == duel::BURSTING ||
       (mode >= duel::RUSH && mode <= duel::SWEEP) { return faces[40 + n]; }
    return faces[n];
}
