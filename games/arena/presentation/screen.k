namespace screen;
import games.arena.presentation.gleam;
import games.arena.presentation.brace;
import games.arena.presentation.gait;
import games.arena.presentation.signature;
import games.arena.presentation.choreography;
import games.arena.presentation.tracing;
import games.arena.presentation.roll;
import games.arena.domain.agility;
import games.arena.domain.footwork;
import games.arena.presentation.repulse;
import games.arena.presentation.element;
import games.arena.presentation.stance;
import games.arena.presentation.appearance;
import games.arena.presentation.sequence;
import games.arena.presentation.form_names;
import games.arena.presentation.dust;
import games.arena.application.snapshot;
import gfx;
import ui;
import os;
import std;
import math;
import games.arena.presentation.catalog;
import games.arena.domain.technique;
import games.arena.domain.spin;
import games.arena.domain.projectile;
import games.arena.domain.advance;
import games.arena.presentation.cyclone;
import games.arena.presentation.spin_names;
import games.arena.presentation.missile;
import games.arena.presentation.range_names;
import games.arena.presentation.technique_names;
import games.arena.presentation.expression;
import games.arena.presentation.stride;
import games.arena.domain.duel;
import games.arena.presentation.motion;
import games.arena.presentation.tumble;
import games.arena.presentation.flame;
import games.arena.presentation.aura;

let gold = ui::rgb(255, 217, 72);
let white = ui::rgb(255, 249, 222);
let jade = ui::rgb(119, 255, 231);
let red = ui::rgb(255, 125, 84);
let ink = ui::rgba(7, 5, 27, 221);
let factions: const u8[:][4]            = ["魏", "蜀", "吴", "群雄"];
let maps:     const u8[:][duel::STAGES] = ["虎牢关", "官渡", "长坂坡", "赤壁", "青砖地牢", "铜雀台"];
let choices:  const u8[:][3]            = ["单人切磋", "创建房间", "加入房间"];
var c:     ui::Context      = ui::Context { 0 };
var fonts: ui::Font[3]      = [ui::Font { 0 }; 3];
var art:   gfx::Texture[31] = [gfx::Texture { 0 }; 31];

fn init() {
    let atlas = ui::create_font_atlas();
    var bytes: u8[>..] = [];
    assert(read_file("/System/Library/Fonts/STHeiti Medium.ttc", bytes));
    // The first sfnt directory uses absolute offsets into the collection.
    if bytes[..4] == "ttcf" {
        var off: i64 = 0;
        for i in 12..16 { off = off * 256 + bytes[i]; }
        let count = (bytes[off + 4] as i64) * 256 + bytes[off + 5];
        for j in 12 + count * 16 { bytes[j] = bytes[off + j]; }
    }
    // Bake only characters used by the interface, including move names.
    var ranges: u32[>..]    = [32, 126];
    var used:   bool[65536] = [false; 65536];
    var glyphs: u8[>..]     = [];
    glyphs.append(embed_file("screen.k"));
    glyphs.append(embed_file("catalog.k"));
    glyphs.append(embed_file("appearance.k"));
    glyphs.append(embed_file("technique_names.k"));
    glyphs.append(embed_file("spin_names.k"));
    glyphs.append(embed_file("form_names.k"));
    glyphs.append(embed_file("range_names.k"));
    each_utf8(glyphs) {
        if it >= 128 && it < 65536 { used[it] = true; }
    };
    for i in 128..65536 {
        if used[i] {
            ranges.push(i as u32);
            ranges.push(i as u32);
        }
    }
    fonts[0] = ui::add_font_from_memory(atlas, bytes, 20.0, ui::FontConfig {}, ranges);
    fonts[1] = ui::add_font_from_memory(atlas, bytes, 31.0, ui::FontConfig {}, ranges);
    fonts[2] = ui::add_font_from_memory(atlas, bytes, 57.0, ui::FontConfig {}, [32, 126]);
    assert(ui::bake(atlas, 2.0));
    c = ui::create_context(fonts[0]);
    let files: const u8[:][31] = [
        "title", "clouds", "room", "guardians",
        "cast-0", "cast-1", "cast-2", "cast-3", "cast-4", "cast-5", "cast-6", "cast-7",
        "cast-8", "cast-9", "cast-10", "cast-11", "cast-12", "cast-13", "cast-14", "cast-15",
        "cast-16", "cast-17", "cast-18",
        "stage0", "stage1", "stage2", "stage3", "stage4", "stage5", "brush", "impact",
    ];
    for i in files.len {
        art[i] = gfx::load_texture(str("assets/", files[i], ".png"), 0);
        assert(art[i].id != 0);
    }
    roll::init();
    stride::init();
    brace::init();
    gait::init(art[4..23]);
    signature::init();
    gleam::init(art[4..23]);
    tumble::init(art[4..23]);
    expression::init();
    stance::init();
}

var ox: i64 = 0;
var oy: i64 = 0;
fn bounds(x: i64, y: i64, w: i64, h: i64) -> ui::Rect {
    return ui::rect(x + ox, y + oy, w, h);
}
fn box(x: i64, y: i64, w: i64, h: i64, color: ui::Color) {
    if w > 0 && h > 0 { ui::fill_rect(c, bounds(x, y, w, h), 0.0, color); }
}
fn panel(x: i64, y: i64, w: i64, h: i64) {
    box(x, y, w, h, ink);
    ui::stroke_rect(c, bounds(x, y, w, h), 0.0, 2.0, ui::rgb(205, 153, 67));
}
fn label(x: i64, y: i64, s: const u8[:], color: ui::Color, size: i64 = 0) {
    let font = fonts[size];
    let w = (ui::text_width(font, s) as! i64) + 8;
    let h = if size == 2 { 60 } else { if size == 1 { 36 } else { 24 } };
    let clear = ui::rgba(0, 0, 0, 0);
    for i in 3 {
        let d = 2 - i;
        ui::draw_text(c, bounds(x - w / 2 + d, y + d, w, h), s, font, clear, if d == 0 { color } else { ui::rgb(15, 4, 20) });
    }
}
fn background(index: i64) {
    ui::draw_image(c, bounds(0, 0, 960, 720), ui::texture_image(art[index]), ui::rgb(255, 255, 255));
}
fn start(cursor: i64, address: const u8[:], editing: bool, failed: bool) {
    background(0);
    if editing {
        panel(201, 390, 558, 187);
        label(480, 408, "输入房主的局域网 IPv4 地址", gold, 1);
        label(480, 464, str(address, "_"), jade, 1);
        label(480, 530, "J 加入   K 返回   L 粘贴", white);
    } else {
        for i in 3 {
            let y = 407 + i * 59;
            if i == cursor {
                box(328, y, 304, 48, ui::rgba(152, 25, 10, 222));
                box(328, y, 304, 2, gold); box(328, y + 46, 304, 2, gold);
                label(314, y + 5, ">", gold, 1); label(648, y + 5, "<", gold, 1);
            }
            label(480, y + 5, choices[i], if cursor == i { gold } else { white }, 1);
        }
    }
    if failed { label(480, 604, "连接失败，请检查房间、地址和端口", red); }
    label(480, 671, if editing { "W S 选数字或点    D 添一位    A 删除" } else { "W S 选择   J 进入   L 操作   K 退出" }, white);
}
fn wait_room(ip: const u8[:]) {
    background(2);
    label(480, 148, "局域网对战", gold, 1);
    label(480, 245, "等待对手加入", white, 1);
    label(480, 321, ip, jade, 1);
    label(480, 385, "请对方在游戏中选择「加入房间」", white);
    label(480, 425, "输入上方地址即可开始选将", white);
    label(480, 534, "K 解散房间", gold);
}
// Three rows per fighter, with the left-facing frames in reverse order.
// Five high-resolution sheets share the same cells for play and selection.
fn figure(n: i64, x: i64, foot: i64, h: i64, dir: i64, pose: i64, tint: ui::Color) {
    if pose >= 12 {
        stride::draw(c, n, ox + x, oy + foot, h, dir, pose, tint);
        return;
    }
    let shift = stride::offsets(n)[pose];
    let cx = x + dir * shift * h / 176;
    stride::compact(c, art[4 + stride::sheet_index(n) / 2], n, ox + cx, oy + foot, h, dir, pose, tint);
}
fn route(x: i64, y: i64, n: i64, progress: i64) {
    let buttons: const u8[:][6] = ["", "J", "L", "前J", "下J", "J+L"];
    for i in 4 {
        let left = x + i * 58;
        let active = i == progress;
        let color = if active { gold } else { if i < progress { jade } else { white } };
        box(left, y, 48, 28, if active { ui::rgb(162, 31, 18) } else { ink });
        box(left, y + 27, 48, 2, color);
        label(left + 27, y + 2, buttons[duel::expected(duel::skill(n), i)], color);
    }
}
// Selection and HUD take the same crop from the same officer index.
fn select(s: const i64[:], choice: i64, map: i64, ready: bool, now: i64) {
    background(1);
    let group = choice / 10;
    let other = if s[0] == 1 { s[9] } else { s[6] };
    for i in 4 {
        label(312 + i * 103, 14, factions[i], if i == group { gold } else { white }, 1);
        if group == i { box(285 + i * 103, 52, 50, 3, gold); }
    }
    for i in 10 {
        let id = group * 10 + i;
        let x = 111 + i % 5 * 184;
        let y = 59 + i / 5 * 277;
        let focus = id == choice;
        let selected = focus || id == other;
        let border = if focus { gold } else { if selected { jade } else { ui::rgb(171, 176, 199) } };
        label(x, y, catalog::name[id], if selected { border } else { white }, 1);
        let w = if selected { 150 } else { 144 };
        let top = y + 39;
        box(x - w / 2 - 4, top - 4, w + 8, w + 8, ink);
        box(x - w / 2 - 2, top - 2, w + 4, w + 4, border);
        let tint = if selected { ui::rgb(255, 255, 255) } else { ui::rgb(219, 215, 218) };
        ui::draw_image(c, bounds(x - w / 2, top, w, w), expression::portrait(id, 0, 0, duel::MAX_HP), tint);
        let foot = y + 267;
        shadow(x, foot);
        let dir = if i % 5 > 2 || (i % 5 == 2 && i >= 5) { -1 } else { 1 };
        let size = (if selected { 118 } else { 101 }) + (appearance::looks[id].height - 175) / 3;
        if stride::slot(id) >= 0 { stride::preview(c, id, ox + x, oy + foot, size, dir, focus && ready); }
        else if focus && ready { figure(id, x, foot, size, dir, 8, white); }
        else { stance::draw(c, id, ox + x, oy + foot, size, 0, now); }
        if selected {
            let marker = if focus && other == choice { "1P 2P" } else { if focus == (s[0] == 1) { "1P" } else { "2P" } };
            label(x - 49, top + 1 + ((sin(now / 130.0) * 2.0) as! i64), marker, if marker == "2P" { jade } else { gold }, 1);
        }
    }
    box(0, 613, 960, 107, ui::rgba(9, 7, 27, 178));
    label(143, 625, str(s[0], "P  ", catalog::name[choice]), gold, 1);
    let arena: u8[>..] = if s[0] == 1 { str("<  ", maps[map], "  >") } else { str(maps[map]) };
    label(480, 625, arena, white, 1);
    label(480, 669, str(appearance::looks[choice].dress, "  ·  ", form_names::name[choice]), gold);
    label(111, 22, "L 换阵营", jade);
    if s[0] == 1 { label(850, 22, "I 换战场", jade); }
    let opponent = if s[s.len - 1] == 2 { "木桩" } else { if s[s.len - 1] == 1 { "AI" } else { if s[0] == 1 { "2P" } else { "1P" } } };
    label(817, 625, str(opponent, "  ", catalog::name[other]), jade, 1);
    if s[s.len - 1] == 0 && s[if s[0] == 1 { 10 } else { 7 }] == 1 { label(817, 669, "已准备", jade); }
    label(143, 669, if ready { "取消准备" } else { "J 出战  K 返回" }, white);
}
fn audio_status(enabled: bool, opened: bool) {
    if !opened { label(480, 78, "音频不可用", red); }
    else if !enabled { label(480, 78, "静音", white); }
}
fn guide(n: i64, step: i64) {
    panel(109, 27, 742, 669);
    label(480, 45, "操作与招式", gold, 1);
    label(480, 94, "A D 左右移动与转向    W 上移    S 下移    S+K 蹲下", white);
    label(480, 129, "J 轻击   K 跳跃   L 重击   I 格挡   W+K 快步", white);
    label(480, 164, "J+K 闪身       左右加 J+K 翻滚       W+J+K 扑跃", white);
    label(480, 199, "S+I 集气   W+I 爆气震开   J+L 绝技   满气 下上L 超杀", gold);
    label(480, 234, "下上J 挑空   下前J 追击   上下J 击倒   后前L 旋转   S+L 远程", jade);
    label(480, 269, if n == 10 { "W S W J 大鹏展翅 2.4秒    W S F J 白鹤亮翅 2.2秒  可追加J" } else { "下前上J 挑空    上下下J 或 上下上下J 追击    挑空后连按 J" }, white);
    label(480, 302, "前J 突进    下J 低扫    J J L 招式    W+L 辅助", white);
    label(480, 332, "双击 A 或 D 按住奔跑    J 向前突击    S+J 滑铲    L 重滑击", gold);
    if n >= 0 {
        label(480, 364, str(catalog::name[n], "    ", catalog::move[n], "    ", catalog::finish[n], "    ", range_names::name[n]), gold, 1);
        label(480, 405, str(technique_names::rising[n], "     ", technique_names::rush[n], "     ", technique_names::reverse[n], "     ", spin_names::name[n]), jade);
        route(364, 442, n, step);
        label(480, 493, str("首击命中间隔    J ", 50 * footwork::interval(n, 0, false, true), " ms    L ", 50 * footwork::interval(n, 0, true, true), " ms"), gold);
        label(480, 551, "L 切换木桩（单人）    A 托管    K 退出对战", white);
    } else {
        label(480, 387, "选将    W A S D 选择   L 换阵营   I 换战场   J 出战", gold);
        label(480, 446, "对战长按 A+D 打开此页，单人可按 L 切换木桩", jade);
        label(480, 505, "空中六连    下上J 之后再按五次 J    空中按 L 提前击落", white);
    }
    label(480, 593, "I 全屏    W 配乐    S 声音    J 关闭", white);
    label(480, 638, "对战长按 A+D 查看操作    计时继续", jade);
}

fn shadow(x: i64, y: i64) {
    for i in 19 {
        let t = i - 9;
        let w = (sqrt(100.0 - t * t) * 6.4) as! i64;
        box(x - w, y + t, w * 2, 1, ui::rgba(6, 2, 10, 111));
        if i > 2 && i < 17 { box(x - w + 9, y + t, w * 2 - 18, 1, ui::rgba(6, 2, 10, 89)); }
    }
}
fn hud(d: const i64[:], side: i64, status: const i64[:], track: const motion::Track&, now: i64) {
    let n = d[8];
    let tint = if side == 0 { jade } else { red };
    let ix = if side == 0 { 12 } else { 884 };
    let left = if side == 0 { 84 } else { 624 };
    box(ix - 2, 9, 68, 68, gold);
    let elapsed = now - track.impact;
    let hurt = track.weight > 0 && elapsed >= 0 && elapsed < 228;
    let mode = if hurt { 5 } else { if now - track.at < 189 && track.move != 0 { track.move } else { track.last } };
    let face = if elapsed < 0 { expression::portrait(n, 0, 0, 1) } else { expression::portrait(n, mode, status[2], d[2]) };
    ui::draw_image(c, bounds(ix, 11, 64, 64), face, white);
    label(left + (if side == 0 { 15 } else { 237 }), 8, if side == 0 { "1P" } else { "2P" }, tint);
    label(left + (if side == 0 { 76 } else { 176 }), 8, catalog::name[n], gold);
    let charge = status[1];
    let mark = if side == 0 { left + 76 } else { left + 176 };
    if charge > 0 { label(mark, 65, str("爆气  ", (charge + 19) / 20, "   J+L"), gold); }
    else if d[3] >= 100 { label(mark, 65, "满气  W+I 爆气", gold); }
    else if d[6] == duel::CHARGING { label(mark, 65, str("集气  ", d[3]), jade); }
    else if d[13] > 0 { label(mark, 65, "封技", red); }
    for j in 2 {
        let y = 36 + j * 18;
        let width = if j == 0 { 252 } else { 154 };
        let h = if j == 0 { 10 } else { 6 };
        let origin = if side == 0 { left } else { left + 252 - width };
        let hp = if elapsed < 0 { min(duel::MAX_HP, d[2] + track.loss) } else { d[2] };
        let bar = if j == 0 { hp * width / duel::MAX_HP } else {
            if charge > 0 { charge * width / duel::BURST_TICKS } else { d[3] * width / 100 } };
        let edge = if side == 0 { origin } else { origin + width - bar };
        box(origin - 4, y - 4, width + 8, h + 8, ink);
        let ready = d[13] == 0 && (charge > 0 || d[5] == 0 && d[3] >= duel::skill(n).cost);
        box(origin - 2, y - 2, width + 4, h + 4, if j == 1 && ready { jade } else { gold });
        box(origin, y, width, h, ui::rgb(116, 22, 35));
        if j == 0 && elapsed >= 0 && elapsed < 310 {
            let echo = min(width - bar, track.loss * width * (100 - motion::ease(elapsed - 83, 227)) / (duel::MAX_HP * 100));
            box(if side == 0 { edge + bar } else { edge - echo }, y, echo, h, ui::rgb(255, 208, 78));
        }
        box(edge, y, bar, h, if j == 0 { ui::rgb(68, 177, 17) } else { ui::rgb(55, 137, 242) });
        box(edge, y, bar, 4, if j == 0 { ui::rgb(202, 255, 87) } else { jade });
        box(edge, y + h - 2, bar, 2, ui::rgba(11, 23, 28, 120));
        if j == 1 && (charge > 0 || d[3] == 100) {
            box(edge, y, bar, h, ui::rgb(254, 133, 21));
            box(edge, y, bar, 3, ui::rgb(255, 242, 110));
        } else if j == 1 {
            let cost = duel::skill(n).cost * width / 100;
            box(origin + (if side == 0 { cost } else { width - cost }), y - 1, 2, h + 2, white);
            if d[5] > 0 {
                let locked = width * d[5] / duel::skill(n).cooldown;
                box(if side == 0 { origin } else { origin + width - locked }, y, locked, h, ui::rgba(14, 15, 38, 181));
            }
        }
    }
}
// Tapered streaks share the arena coordinates and follow the local attack clock.
fn streak(x: i64, y: i64, u: i64, v: i64, width: i64, color: ui::Color) {
    ui::stroke_line(c, ox + x, oy + y, ox + u, oy + v, width + 6, color);
    ui::stroke_line(c, ox + x, oy + y, ox + u, oy + v, width, white);
}
fn crescent(x: i64, y: i64, dir: i64, span: i64, progress: i64, reverse: bool, color: ui::Color, weight: i64) {
    var px = x - dir * 68;
    var py = if reverse { y - 12 } else { y - 220 };
    for i in 1..29 {
        let u = i / 28.0;
        let k = 1.0 - u;
        let nx = x + dir * ((span * (1.0 - k * k * k) - k * k * 68.0) as! i64);
        let dy = (u * u * (145.0 + progress)) as! i64;
        let ny = if reverse { y - 12 - dy } else { y - 220 + dy };
        let w = (sin(u * 3.14159) * weight) as! i64;
        streak(px, py, nx, ny, w + 1, color);
        px = nx; py = ny;
    }
}
fn burst(x: i64, y: i64, r: i64, count: i64, color: ui::Color) {
    for i in count {
        let a = i * 2.4;
        let reach = r * (6 + i % 5) / 10;
        let dx = (cos(a) * reach) as! i64;
        let dy = (sin(a) * reach) as! i64;
        let px = x + dx * 2 / 3;
        let py = y + dy * 2 / 3;
        let w = if i % 3 == 0 { 4 } else { 2 };
        ui::fill_triangle(c, ox + px - w, oy + py + w, ox + px + w, oy + py - w, ox + x + dx, oy + y + dy, color);
        box(x + dx - 2, y + dy - 2, 4, 4, white);
    }
}

// Local timing deliberately leaves the center of a hit visible.
fn effect(row: i64, frame: i64, x: i64, y: i64, w: i64, h: i64, mirror: bool, tint: ui::Color) {
    if frame < 0 || frame > 3 { return; }
    let col = if mirror { 7 - frame } else { frame };
    let img = ui::subimage_id(art[30].id, 2496, 1248, ui::rect(col * 312, row * 312, 312, 312));
    ui::draw_image(c, bounds(x - w / 2, y - h / 2, w, h), img, tint);
}

fn special(n: i64, x: i64, y: i64, dir: i64, age: i64, finish: bool) {
    let s = duel::skill(n);
    let colors: ui::Color[4] = [ui::rgb(84, 148, 255), ui::rgb(14, 221, 196), ui::rgb(255, 86, 26), ui::rgb(201, 88, 255)];
    let color = if n == 10 { ui::rgb(62, 197, 255) } else { colors[s.faction] };
    let span = s.reach;
    let cx = x + dir * span;
    let cy = y - 92;
    let style = if n == 25 { 4 } else { s.style };
    if age < 30 {
        burst(x + dir * 40, cy, 60 - age, 10, color);
        return;
    }
    let t = (age - 30) * 3 / 5;
    let size = if finish { 11 } else { 6 };
    if style == 4 && n >= 20 && n < 30 {
        // Huang Gai starts close, Lu Xun starts behind the target, and
        // Zhou Yu rolls the front across the whole lane.
        for i in 4 {
            let slot = if n == 21 { 3 - i } else { i };
            let elapsed = t - i * (if n == 25 { 36 } else { 26 });
            let px = x + dir * (52 + slot * (span - 52) / 3);
            let h = if n == 24 { 152 } else { 120 + slot * 24 };
            if elapsed >= 0 { effect(0, elapsed / 57, px, y - h / 2, 112, h, dir < 0, white); }
        }
    } else if style == 8 || n == 17 || n == 30 || n == 36 {
        effect(2, t / 62, cx, y - 156, 181, 289, dir < 0, white);
        if finish && t > 81 { effect(2, (t - 81) / 61, cx - dir * 62, y - 114, 116, 221, dir > 0, white); }
    }
    if t < 245 {
        if style == 3 || style == 4 && (n < 20 || n >= 30) {
            // Stagger the points in the fan. A volley descends across lanes.
            for i in 5 {
                let elapsed = t - i * 21;
                if elapsed < 0 || elapsed > 150 { continue; }
                let k = (i + 2) % 5 - 2;
                let offset = k * 30 - 124;
                let start = x + dir * (56 + elapsed / 3 + i * 3);
                let end = cx + dir * (elapsed / 4 + 27 - i * 5);
                if dir * (end - start) > 0 { streak(start, cy + offset, end, cy + k * 9, size / (i + 4) + 1, color); }
            }
        } else if style == 5 || style == 0 {
            let r = 40 + t / 4;
            ui::stroke_circle(c, bounds(cx - r, cy - r, r * 2, r * 2), 4.0, color);
            for i in 8 {
                let a = i * 0.7854 + t / 180.0;
                let b = a + (if style == 5 { 2.3562 } else { 0.7854 });
                let dx = (cos(a) * r) as! i64;
                let dy = (sin(a) * r) as! i64;
                if style == 5 {
                    ui::stroke_line(c, ox + cx + dx, oy + cy + dy, ox + cx + ((cos(b) * r) as! i64), oy + cy + ((sin(b) * r) as! i64), 2.0, gold);
                } else { streak(cx + dx, cy + dy, cx + dx * 4 / 3, cy + dy * 4 / 3, 3, color); }
            }
        } else if style == 6 {
            for i in 5 {
                let dx = (i - 2) * 25;
                let dy = (i - 2) * (i - 2) * 23;
                streak(cx + dx, cy + 91, cx + dx + dir * 32, cy + dy - 134 - t / 5, size / 2, color);
            }
        } else if style == 2 || style == 7 || style == 9 {
            let reverse = style == 7;
            effect(1, duel::clamp(1 + t / 77, 1, 3), x + dir * (span - 100), y - 119, 295, 292, dir > 0, white);
            if finish && t > 62 {
                crescent(x, y, dir, span - 14, (t - 62) / 3, !reverse, color, 5);
            }
        }
    }
    if finish && t < 265 {
        burst(cx, cy, 41 + t / 2, 14, if t < 125 { gold } else { color });
    }
}

// The approach trail is behind the body. It disappears at contact.
fn trail(n: i64, x: i64, y: i64, h: i64, dir: i64, pose: i64, step: i64) {
    for i in 2 {
        let d = 2 - i;
        figure(n, x - dir * d * step, y, h, dir, pose, if d == 1 { ui::rgba(133, 235, 255, 72) } else { ui::rgba(111, 187, 255, 38) });
    }
}

fn fighter(d: const i64[:], status: const i64[:], a: const motion::Track&, x: i64, y: i64, now: i64, blend: i64, ending: i64) {
    let n = d[8];
    let dir = a.face;
    let mode = a.last;
    let kind = a.move;
    let clock = motion::local(a, now);
    let age = clock - a.at;
    let active = age < motion::span(a) && mode != 5;
    let height = appearance::looks[n].height + (y - 560) / 10;
    let jump = a.from + (a.height - a.from) * blend / 50;
    let hit = now - a.impact;
    if hit < 0 && mode == 5 {
        figure(n, x, y - a.dropHeight, height, dir, stride::combat(n, a.prior), white);
        return;
    }
    if status[2] > 0 && hit >= a.hold.duration {
        let elapsed = (duel::DOWN_TICKS - status[2]) * 50 + (if ending >= 0 { ending } else { blend });
        let ms = motion::fall(a, if ending >= 0 { min(elapsed, 650) } else { elapsed });
        let drop = a.dropHeight * duel::clamp(400 - ms, 0, 400) / 400;
        tumble::draw(c, n, ox + x, oy + y - drop, height, dir, duel::DOWN_TICKS - ms / 50, ms % 50);
        return;
    }
    if mode == agility::ROLL && now - a.step >= 35 && now - a.step < 328 {
        roll::draw(c, n, ox + x, oy + y, height, dir, now - a.step);
        return;
    }
    let flow = motion::flow(a, n, clock);
    let turn = now - a.sweep;
    let spinning = spin::active(kind) && turn >= 0 && turn < 400;
    let breath = if !active && mode == 0 && a.air == 0 { ((1.0 + sin(now / 290.0 + n)) * 1.25) as! i64 } else { 0 };
    let hang = if mode == 5 && a.air > 0 { motion::pulse(hit, 83, 220) * 13 / 100 } else { 0 };
    let foot = y - jump - hang - flow.lift - (if spinning { cyclone::lift(n, turn) } else { 0 });
    let pose = if spinning && motion::hero(n) && turn >= 132 && turn < 227 { 26 } else if spinning { stride::combat(n, cyclone::pose(n, turn)) } else { stride::cel(a, n, age, motion::pose(a, n, clock)) };
    let walking = (mode == 1 || mode == duel::RUN) && a.air == 0 && !active && (pose % 12 == 4 || pose % 12 == 5);
    let release = motion::closing(a) && age >= motion::contact(kind) + 64;
    let accent = active && signature::has(n) && ((kind == duel::FORM && age >= motion::contact(kind) && age < 215) || (release && age < motion::contact(kind) + 197));
    let flash = hit >= 0 && hit < 72 && mode == 5;
    let reach = flow.forward + motion::pulse(age, motion::contact(kind), 150) * a.coast / 100;
    let recoil = if mode == 5 { motion::pulse(hit, 50, 150) * a.side / 9 } else { 0 };
    let center = x + dir * (reach + breath) + recoil;
    if mode == duel::CHARGING || status[1] > 0 {
        aura::gather(c, ox + x, oy + foot, n, now, d[3], status[1] > 0);
        if mode == duel::BURSTING {
            burst(x, foot - 86, 56 + (now - a.step) / 2, 18, gold);
        }
    }
    if advance::active(mode) || (walking && mode == duel::RUN) {
        let speed = flow.trail;
        for j in 3 {
            let px = x - dir * (31 + j * 9);
            let py = foot - 39 - j * 22;
            streak(px, py, px - dir * (15 + speed * 3 / 4), py + j * 3, 2, aura::fade(aura::hue(n), speed));
        }
    }
    if active && duel::running_attack(kind) {
        tracing::rush(c, n, ox + center, oy + foot, dir, age, kind == duel::DASH_STRIKE);
    }
    if spinning { cyclone::draw(c, n, ox + center, oy + foot, dir, turn, false); }
    if flow.trail > 12 && mode != 5 && !walking && !accent {
        // A short exposure samples the previous pose along the arc, so
        // the afterimage follows take-off, reversal and landing.
        if spinning || a.air > 0 {
            let ghost = if spinning { stride::combat(n, cyclone::pose(n, max(0, turn - 35))) } else { pose };
            let dy = if spinning { cyclone::lift(n, turn) - cyclone::lift(n, max(0, turn - 35)) } else { (a.height - a.from) / 2 };
            figure(n, center - dir * (6 + flow.trail / 5), foot + dy, height, dir, ghost, ui::rgba(133, 222, 255, 58));
        } else if mode == agility::DODGE {
            for k in 2 {
                let past = motion::pose(a, n, max(a.step, clock - 36 * (k + 1)));
                figure(n, center + dir * (k + 1) * 17, foot, height, dir, stride::combat(n, past), ui::rgba(134, 211, 255, flow.trail / (k + 2)));
            }
        } else { trail(n, center, foot, height, dir, pose, 6 + flow.trail / 5); }
    }
    let normal = if status[3] > 0 && now / 70 % 2 == 0 { ui::rgba(172, 225, 255, 157) } else { ui::rgb(255, 255, 255) };
    let form = sequence::variant(n, kind, a.series);
    if mode == 4 && stride::slot(n) >= 0 { brace::draw(c, n, ox + center, oy + foot, height, dir, normal); }
    else if walking { gait::draw(c, n, ox + center, oy + foot, height, dir, mode == duel::RUN, now - a.step, normal, a.travel + a.delta * blend / 50, appearance::looks[n].height); }
    else if accent { signature::draw(c, n, ox + center, oy + foot, height, dir, normal); }
    else { figure(n, center, foot, height, dir, pose, if flash { ui::rgb(255, 161, 111) } else { normal }); }
    if active && !accent {
        gleam::draw(c, n, pose, ox + center, oy + foot, height, dir, age - motion::contact(kind));
    }
    if spinning {
        cyclone::draw(c, n, ox + center, oy + foot, dir, turn, true);
    } else if active && sequence::basic(kind) {
        let follow = active && a.streak >= 2 && age >= motion::contact(kind) + 81 && kind != duel::FORM;
        let arc = if release { spin::style(n).path } else { form };
        let elapsed = if release { age - 86 } else if follow { age - 92 } else { age };
        tracing::trail(c, n, ox + center, oy + foot, dir, elapsed, arc, release || kind == duel::FORM || kind == 6, choreography::accent(n, kind, a.series));
    } else if kind == projectile::CAST && active {
        if age < 124 { aura::glow(c, ox + center + dir * 58, oy + foot - 87, 24 + age / 5, aura::hue(n), 180 - age); }
    } else if active && n == 10 && kind == technique::LAUNCH {
        // A rising crescent passes over the shoulder, then cuts back down.
        let down = age >= 1600 || age / 400 == 2;
        let t = (age % 400) * 158 / 400;
        if t >= 0 && t < 158 {
            let sweep = (if down { 2.64 } else { -2.78 }) * min(1.0, (t + 12) / 106.0);
            let start = if down { -1.53 } else { 1.18 };
            let alpha = min(240, (158 - t) * 4);
            for i in 2 {
                aura::ribbon(c, ox + center + dir * 25, oy + foot - 88, dir, 147 - i * 25, 112 - i * 17,
                    start, sweep, 14 - i * 9, if i == 0 { ui::rgb(64, 201, 255) } else { white }, alpha);
            }
        }
    } else if active && n == 10 && kind >= technique::FIRST && kind <= technique::THIRD {
        let t = if kind == technique::FIRST { age % 440 * 135 / 440 } else { age - 21 };
        if t >= 0 && t < 135 {
            let index = if kind == technique::FIRST { [0, 1, 0, 2, 0][age / 440 % 5] } else { kind - technique::FIRST };
            for i in 3 {
                let u = max(0, t - i * 13);
                let dx = 50 + min(88, u);
                let dy = [-6, 0, -42][index] * dx / 134;
                aura::ribbon(c, ox + center + dir * dx, oy + foot - 89 + dy, dir, 49, 12 + i * 5,
                    0.057 * u + i * 2.1, if index == 1 { -4.15 } else { 4.15 }, 6, ui::rgb(126, 232, 255), min(235, (135 - t) * 4));
            }
        }
    } else if active && technique::active(kind) && age >= motion::contact(kind) && age < 185 {
        let rise = kind == technique::LAUNCH;
        let slam = kind == technique::SLAM;
        let color = aura::hue(n);
        let sweep = if rise { -2.6 } else { if slam { 3.2 } else { 1.5 } };
        let start = if rise { 1.15 } else { if slam { -1.88 } else { -0.8 } };
        let t = duel::clamp(age, 28, 158);
        let span = if rise || slam { 120 } else { 68 };
        let sign = if kind == technique::SECOND { -1 } else { 1 };
        aura::ribbon(c, ox + center + dir * 28, oy + foot - 88, dir, 123, span,
            start * sign, sweep * sign * (t + 81) / 172.0, if slam { 19 } else { 11 }, color, 255 * (185 - age) / 163);
        if rise || slam {
            aura::ribbon(c, ox + center + dir * 28, oy + foot - 88, dir, 108, span - 16, start, sweep * (t + 70) / 172.0, 5, gold, 197);
        }
    } else if kind != 3 && !duel::running_attack(kind) && active && age >= 25 && age < 130 {
        let color = if kind == 6 { ui::rgb(255, 152, 40) } else { ui::rgb(68, 204, 255) };
        let span = if n == 12 { 160 } else { 134 };
        if kind == duel::SWEEP {
            for i in 2 {
                streak(x + dir * 26, foot - 16 - i * 13, x + dir * (116 + age / 3), foot - 28 + i * 6, 2, color);
            }
        } else if kind == duel::AIR_STRIKE {
            let sign = if a.streak % 2 == 0 { 1 } else { -1 };
            let arc = if a.streak >= 6 { 2.7 } else { 1.72 };
            aura::ribbon(c, ox + center + dir * 21, oy + foot - 81, dir, 107, 88,
                -1.04 * sign, sign * arc * (age + 76) / 154.0, if a.streak >= 6 { 14 } else { 8 }, aura::hue(n), 235 - age);
        } else if kind == 6 {
            effect(1, (age - 25) / 29, x + dir * 70, foot - 111, 205, 212, dir > 0, white);
        } else {
            crescent(x, foot, dir, span, age * 2 / 3, a.series == 1, color, 4);
        }
    }
    if d[14] > 1 && d[15] > 0 {
        let lift = if d[17] > 0 { 158 } else { 76 };
        label(duel::clamp(x + dir * (if d[17] > 0 { 127 } else { 26 }), 82, 878), foot - height - lift, str(d[14], if d[7] > 0 { " HIT  浮空" } else { " HIT" }), gold, if d[17] > 0 { 2 } else { 1 });
    }
}

fn spark(x: i64, y: i64, age: i64, heavy: bool) {
    let size = if heavy { 140 } else { 99 };
    effect(3, age / 38, x, y, size, size, false, white);
}

// Sparse, stage-specific weather. Keep motion behind the fighters.
fn weather(map: i64, t: i64) {
    if map == 2 {
        for i in 61 {
            let x = (i * 379 + 994 - (t / 6) % 994) % 994;
            let y = (i * i * 83 + t) % 722;
            ui::stroke_line(c, ox + x, oy + y, ox + x - 3, oy + y + 14, 1.0, ui::rgba(185, 230, 255, 77));
        }
        for i in 9 {
            let u = (t / 31 + i * 13) % 38;
            ui::stroke_circle(c, bounds(39 + i * 101 - u / 2, 447 + i * 53 % 244, u, 2 + u / 5), 1.0, ui::rgba(159, 209, 243, 74));
        }
    } else if map == 4 || map == 5 {
        for i in 21 {
            let x = if map == 4 { 176 + (i * 137 + t / 36) % 235 } else { (i * 37 + t / 22) % 955 };
            let y = 111 + (i * i * 17 + t / 41) % 298;
            box(x, y, 2, 2, ui::rgba(254, 245, 172, 122));
        }
    } else if map == 3 {
        for i in 39 {
            let x = (i * 233 + t / 11) % 960;
            let y = 416 - (i * i * 31 + t / (8 + i % 5)) % 417;
            box(x, y, 2, 3 + i % 3, ui::rgba(255, 138, 47, 185));
        }
    } else {
        for i in 12 {
            let x = (i * 257 + t / (10 + i)) % 974;
            let y = (i * i * 47 + t / (23 + i)) % 603;
            let bend = (sin(t / 175.0 + i) * 6.0) as! i64;
            ui::fill_triangle(c, ox + x, oy + y, ox + x + 11, oy + y + bend, ox + x + 6, oy + y + 4, if map == 1 { ui::rgba(255, 173, 38, 186) } else { ui::rgba(201, 70, 32, 189) });
        }
    }
}

fn battle(s: const i64[:], actors: const motion::Track[:], xy: const i64[:], now: i64, blend: i64, shake: i64, line: i64, endAge: i64, finishing: bool) {
    let a = s[match_state::LEFT..match_state::RIGHT];
    let b = s[match_state::RIGHT..match_state::STATUS];
    gait::retain(a[8], b[8]);
    let pan = (960 - xy[0] - xy[2]) / 42;
    ox += shake;
    ui::draw_image(c, bounds(-28 + pan, -15, 1016, 762), ui::texture_image(art[23 + s[3]]), ui::rgb(235, 234, 244));
    weather(s[3], now);
    let finish = if a[17] > b[17] { a[17] } else { b[17] };
    if finish > 6 { box(0, 0, 960, 720, ui::rgba(13, 6, 34, ((finish - 6) * 14) as! u8)); }
    // At close range, two horizontal silhouettes can read as one.
    // Offset only the two drawing layers. Actor scale and collision
    // coordinates still come from the original world positions.
    let close = duel::clamp((450 - duel::distance(xy[0] - xy[2])) / 17, 0, 11);
    let depth = if stride::slot(a[8]) >= 0 && stride::slot(b[8]) >= 0 { close } else { 0 };
    let layer: i64[2] = [-depth, depth];
    shadow(xy[0], xy[1] + layer[0]); shadow(xy[2], xy[3] + layer[1]);
    for side in 2 {
        oy += layer[side];
        let track = actors[side];
        repulse::wave(c, ox + track.origin, oy + track.floor, now - track.burst);
        if duel::distance(track.knock) >= 14 && track.air == 0 && track.last == 5 {
            repulse::wake(c, ox + xy[side * 2], oy + xy[side * 2 + 1], if track.knock < 0 { 1 } else { -1 }, now - track.impact - track.hold.duration, duel::distance(track.knock));
        }
        dust::draw(c, s[3], ox + xy[side * 2], oy + xy[side * 2 + 1], track.face, track.last, track.air, now - track.step, now - track.landed,
            s[match_state::status(side) + 2], blend, now, side);
        oy -= layer[side];
    }
    for i in 2 {
        oy += layer[i];
        let fx = actors[i].effect;
        if fx.power > 0 { element::draw(c, fx.kind, ox + fx.x, oy + fx.ground, fx.dir, now - fx.at, fx.power, false); }
        let f = actors[i].cast;
        aura::backdrop(c, f, art[3], ox, oy, now);
        // Keep the early silhouette clean. The elements carry the longer
        // second beat, so a common slash cannot hide a column or downpour.
        if now - f.at < 303 || f.finish { aura::release(c, f, ox, oy, now); }
        if f.hero == 21 || f.hero == 24 || f.hero == 25 || f.hero == 10 && f.finish {
            let range = if f.hero == 10 { 135 } else { duel::skill(f.hero).reach * 2 / 3 };
            flame::ring(c, ox + f.x + f.dir * range, oy + f.y - 111, f.dir, now - f.at, f.finish);
        }
        if now - f.at < (if f.finish || f.hero == 25 { 765 } else { 275 }) { special(f.hero, f.x, f.y, f.dir, (now - f.at) * 2 / 3, f.finish); }
        oy -= layer[i];
    }
    let diff = xy[1] + layer[0] - xy[3] - layer[1];
    let front = if diff > 0 || (diff == 0 && b[6] == 5) { 0 } else { 1 };
    for i in 2 {
        let side = if i == 0 { 1 - front } else { front };
        let base = match_state::status(side);
        oy += layer[side];
        fighter(if side == 0 { a } else { b }, s[base..base + match_state::STATUS_WIDTH], actors[side], xy[side * 2], xy[side * 2 + 1], now, blend, if s[1] == 3 { endAge } else { -1 });
        oy -= layer[side];
    }
    for i in 2 {
        oy += layer[i];
        let fx = actors[i].effect;
        if fx.power > 0 { element::draw(c, fx.kind, ox + fx.x, oy + fx.ground, fx.dir, now - fx.at, fx.power, true); }
        let index = match_state::shot(i);
        if s[index + 2] > 0 {
            let hero = s[match_state::actor(i) + 8];
            let dir = if s[index + 2] == 1 { 1 } else { -1 };
            let ms = max(0, (s[index + 3] - 1) * 50 + blend);
            let px = ox + s[index] + dir * projectile::distance(hero, ms);
            if ms >= 35 { missile::draw(c, hero, px, oy + s[index + 1] * 4 / 3 - 87, dir, ms); }
        }
        let age = now - actors[i].impact;
        let defender = actors[i];
        if defender.guardFace != 0 && age >= 0 && age < 216 {
            let n = s[match_state::actor(i) + 8];
            let h = appearance::looks[n].height + (defender.guardY - 560) / 10;
            let point = brace::point(n, defender.guardX, defender.guardY, h, defender.guardFace);
            let precise = defender.parry == defender.impact;
            brace::sparks(c, ox + point[0], oy + point[1], defender.guardFace, age, precise);
            if precise { label(duel::clamp(point[0], 63, 897), defender.guardY - h - 27 - age / 13, "完美格挡", gold); }
        } else if age >= 0 && age < 152 && actors[i].last == 5 {
            spark(actors[i].impactX, actors[i].impactY, age, actors[i].weight > 10);
        }
        oy -= layer[i];
    }
    ox -= shake;
    hud(a, 0, s[match_state::STATUS..match_state::status(1)], actors[0], now);
    hud(b, 1, s[match_state::status(1)..match_state::shot(0)], actors[1], now);
    for side in 2 {
        let action = actors[side].move;
        if (action == duel::FORM || motion::closing(actors[side])) && now - actors[side].at < 770 {
            label(if side == 0 { 240 } else { 720 }, 92, form_names::name[s[match_state::actor(side) + 8]], gold, 1);
        } else if action == projectile::CAST && now - actors[side].at < 640 {
            label(if side == 0 { 240 } else { 720 }, 92, range_names::name[s[match_state::actor(side) + 8]], gold, 1);
        } else if spin::active(action) && now - actors[side].sweep < 730 {
            label(if side == 0 { 240 } else { 720 }, 92, spin_names::name[s[match_state::actor(side) + 8]], gold, 1);
        } else if technique::active(action) && now - actors[side].at < 610 {
            let n = s[match_state::actor(side) + 8];
            let name = if action == technique::LAUNCH { technique_names::rising[n] } else {
                if action == technique::SLAM { technique_names::reverse[n] } else { technique_names::rush[n] } };
            label(if side == 0 { 240 } else { 720 }, 92, name, gold, 1);
        }
    }
    let seconds = (duel::LIMIT - s[match_state::TICK] + 19) / 20;
    label(480, 8, str(seconds), if seconds > 10 { gold } else { red }, 2);
    if s[1] == 2 && seconds == 10 {
        ui::draw_image(c, bounds(401, 110, 158, 75), ui::subimage_id(art[29].id, 1672, 941, ui::rect(360, 484, 960, 456)), white);
    }
    if line >= 0 && s[1] == 2 {
        label(480, 663, if finishing { catalog::finish[line] } else { catalog::move[line] }, gold, 1);
    }
    if s[1] == 1 {
        ui::draw_image(c, bounds(287, 141, 386, 111), ui::subimage_id(art[29].id, 1672, 941, ui::rect(0, 0, 1672, 483)), white);
        label(480, 263, maps[s[3]], white, 1);
        label(480, 303, str((s[4] + 999) / 1000), gold, 2);
    }
    if s[1] == 3 {
        if endAge < 590 { label(480, 226, if a[2] == 0 || b[2] == 0 { "K.O." } else { "TIME UP" }, gold, 2); return; }
        panel(204, 244, 552, 153);
        if s[match_state::RESULT] == 3 { label(480, 270, "平局", gold, 1); }
        else {
            let winner = if s[match_state::RESULT] == 1 { a[8] } else { b[8] };
            label(480, 270, str(catalog::name[winner], "  胜"), gold, 1);
        }
        label(480, 341, "J 再战    K 返回主界面", jade);
    }
}
