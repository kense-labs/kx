// Pure-K destructible architecture blueprints for KX Breach.
// Zero native dependencies so scenarios are testable in isolation and deterministic.
namespace scenarios;

import std;
import vec;
import math;
import engine.domain.destruction;
import engine.domain.undo_redo;

let WATCHTOWER: i64 = 0;
let VIADUCT:    i64 = 1;
let FORTRESS:   i64 = 2;
let COUNT:      i64 = 3;

let WEAPON_RIFLE:     i64 = 0;
let WEAPON_RPG:       i64 = 1;
let WEAPON_C4:        i64 = 2;
let WEAPON_SHOCKWAVE: i64 = 3;

struct BlockSpec {
    uid:          i64    = 0, // Stable scene identity. Runtime indices may change on import.
    pos:          float3 = float3 { 0.0, 0.0, 0.0 },
    half:         float3 = float3 { 0.5, 0.5, 0.5 },
    mat:          i64    = 0,
    dynamic:      bool   = true,
    load_bearing: bool   = false,
    tint:         u8[4]  = [255, 255, 255, 255],
}

struct WeldSpec {
    a: i64 = -1,
    b: i64 = -1,
}

// A visual replaces one block's drawing only. The UID is resolved after the
// complete file has been read so the order of B records is immaterial.
let MAX_VISUALS: i64 = 16;
struct Visual {
    uid:   i64       = 0,
    scale: f32       = 1.0,
    file:  u8[..240] = [],
    offset: float3   = float3 { 0.0, 0.0, 0.0 }, // Metres in the rigid body's local frame.
}

fn valid_visual_file(file: const u8[:]) -> bool {
    if file.len < 5 || file.len > 240 { return false; }
    if file[file.len-4..] != ".glb" && file[file.len-5..] != ".gltf" { return false; }
    var start = true;
    for c in file {
        if c == '/' {
            if start { return false; }
            start = true;
            continue;
        }
        if !((c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') ||
             c == '_' || c == '-' || (c == '.' && !start)) { return false; }
        start = false;
    }
    return !start;
}

root struct Blueprint {
    id:          i64            = 0,
    cam_pos:     float3         = float3 { 0.0, 6.0, 22.0 },
    cam_yaw:     f32            = -1.5708,
    cam_pitch:   f32            = -0.14,
    vehicle_pos: float3         = float3 { -11.5, 0.2, 13.5 },
    vehicle_yaw: f32            = -0.62,
    weather:     i32            = 0,
    sun_elev:    f32            = 0.42,
    seed:        u64            = 20261220,
    weld_strength: f32          = 1.0,
    next_uid:    i64            = 1,
    visuals:     Visual[>..]    = [],
    blocks:      BlockSpec[>..] = [],
    welds:       WeldSpec[>..]  = [],
}

fn block_index(bp: const Blueprint&, uid: i64) -> i64 {
    if uid > 0 {
        for b, i in bp.blocks { if b.uid == uid { return i; } }
    }
    return -1;
}

fn valid_visual(bp: const Blueprint&, v: Visual) -> bool {
    if v.uid <= 0 { return false; }
    if !(v.scale >= 0.001 && v.scale <= 1000.0) || !valid_visual_file(v.file[..]) { return false; }
    if !(abs(v.offset.x) <= 1000.0 && abs(v.offset.y) <= 1000.0 && abs(v.offset.z) <= 1000.0) { return false; }
    let index = block_index(bp, v.uid);
    return index >= 0 && bp.blocks[index].mat != destruction::MAT_GROUND;
}

fn visual_index(bp: const Blueprint&, uid: i64) -> i64 {
    for v, i in bp.visuals { if v.uid == uid { return i; } }
    return -1;
}

fn first_visual(bp: const Blueprint&) -> Visual {
    return if bp.visuals.len > 0 { bp.visuals[0] } else { Visual { .. } };
}

// Preserve record order so editing a material or offset does not change
// which binding owns the animated slot. A blank filename removes just uid.
fn set_visual(bp: Blueprint&, uid: i64, v: Visual) -> bool {
    let at = visual_index(bp,uid);
    if v.file.len == 0 {
        if at < 0 { return false; }
        for i in (at+1)..bp.visuals.len { bp.visuals[i-1] = bp.visuals[i]; }
        bp.visuals.resize(bp.visuals.len - 1,Visual { .. });
        return true;
    }
    if v.uid != uid || !valid_visual(bp,v) { return false; }
    if at >= 0 { bp.visuals[at] = v; }
    else if bp.visuals.len < MAX_VISUALS { bp.visuals.push(v); }
    else { return false; }
    return true;
}

fn name(id: i64) -> const u8[:] {
    match id {
        1 => "Viaduct & Barricades",
        2 => "Mega-Wall Stress Test",
        _ => "Watchtower Bunker",
    }
}

fn weapon_name(w: i64) -> const u8[:] {
    match w {
        1 => "RPG Launcher",
        2 => "C4 Charge [G=Detonate]",
        3 => "Shockwave Pulse",
        _ => "AP Rifle (Micro-Chip)",
    }
}

fn add_block(bp: Blueprint&, pos: float3, half: float3, mat: i64, dynamic: bool = true,
             load_bearing: bool = false, tint: u8[4] = [255, 255, 255, 255]) -> i64 {
    let idx = bp.blocks.len;
    bp.blocks.push(BlockSpec {
        uid: bp.next_uid, pos: pos, half: half, mat: mat, dynamic: dynamic,
        load_bearing: load_bearing, tint: tint,
    });
    bp.next_uid += 1;
    return idx;
}

fn add_weld(bp: Blueprint&, a: i64, b: i64) {
    if a >= 0 && b >= 0 && a != b { bp.welds.push(WeldSpec { a: a, b: b }); }
}

fn add_arena_floor(bp: Blueprint&) -> i64 {
    let ground = add_block(bp, float3 { 0.0, -0.5, 0.0 }, float3 { 45.0, 0.5, 45.0 },
                           destruction::MAT_GROUND, false, false, [230, 232, 224, 255]);
    // Perimeter tactical curbs (static)
    let _ = add_block(bp, float3 { 0.0, 0.6, -28.0 }, float3 { 32.0, 0.6, 0.6 },
                      destruction::MAT_CONCRETE, false, false, [180, 184, 190, 255]);
    let _ = add_block(bp, float3 { -32.0, 0.6, 0.0 }, float3 { 0.6, 0.6, 28.0 },
                      destruction::MAT_CONCRETE, false, false, [180, 184, 190, 255]);
    let _ = add_block(bp, float3 { 32.0, 0.6, 0.0 }, float3 { 0.6, 0.6, 28.0 },
                      destruction::MAT_CONCRETE, false, false, [180, 184, 190, 255]);
    return ground;
}

// Scenario 0: 4-story Watchtower Bunker with reinforced corner pillars, slabs,
// masonry infill walls, roof parapets, steel mast, and ground explosive barrels.
fn build_watchtower(bp: Blueprint&) {
    bp.id = WATCHTOWER;
    bp.cam_pos = float3 { 15.0, 8.2, 24.5 };
    bp.cam_yaw = -2.10;
    bp.cam_pitch = -0.07;
    let ground = add_arena_floor(bp);

    let cx: f32 = 0.0;
    let cz: f32 = 0.0;
    let span: f32 = 3.2;       // pillar center offset
    let floor_h: f32 = 3.0;
    let slab_h: f32 = 0.36;
    let floors: i64 = 4;

    var prev_pillars: i64[4] = [-1, -1, -1, -1];
    var prev_slab: i64 = ground;

    let corners: float2[4] = [
        float2 { -span, -span }, float2 {  span, -span },
        float2 {  span,  span }, float2 { -span,  span },
    ];

    for f in floors {
        let base_y = f * (floor_h + slab_h * 2.0);
        let pil_y = base_y + floor_h * 0.5;
        var cur_pillars: i64[4] = [-1, -1, -1, -1];

        // 4 load-bearing reinforced concrete corner pillars
        for c in 4 {
            let px = cx + corners[c].x;
            let pz = cz + corners[c].y;
            let pid = add_block(bp, float3 { px, pil_y, pz }, float3 { 0.45, floor_h * 0.5, 0.45 },
                                destruction::MAT_CONCRETE, true, true, [225, 224, 218, 255]);
            cur_pillars[c] = pid;
            if f == 0 {
                add_weld(bp, ground, pid);
            } else {
                add_weld(bp, prev_slab, pid);
                add_weld(bp, prev_pillars[c], pid);
            }
        }

        // Brick infill masonry panels on all 4 sides with recessed bunker window embrasures on upper floors
        let brick_w: f32 = 0.85;
        let brick_h: f32 = 0.68;
        let brick_t: f32 = 0.28;
        for side in 4 {
            var row_prev: i64[3] = [-1, -1, -1];
            for r in 2 {
                let by = base_y + brick_h + r * (brick_h * 2.02);
                var prev_b: i64 = -1;
                for k in 3 {
                    // Leave central upper window embrasure open on floors 1..3 for authentic bunker silhouette & light shafts
                    if f >= 1 && r == 1 && k == 1 {
                        prev_b = -1;
                        continue;
                    }
                    let off = (k - 1) * (brick_w * 2.04);
                    var bpos = float3 { 0.0, by, 0.0 };
                    var bhalf = float3 { brick_w, brick_h, brick_t };
                    if side == 0 {
                        bpos = float3 { cx + off, by, cz + span };
                    } else if side == 1 {
                        bpos = float3 { cx + off, by, cz - span };
                    } else if side == 2 {
                        bpos = float3 { cx + span, by, cz + off };
                        bhalf = float3 { brick_t, brick_h, brick_w };
                    } else {
                        bpos = float3 { cx - span, by, cz + off };
                        bhalf = float3 { brick_t, brick_h, brick_w };
                    }
                    let shade = (225 + ((f + r + k) % 3) * 12) as u8;
                    let bid = add_block(bp, bpos, bhalf, destruction::MAT_BRICK, true, false,
                                        [shade, (shade as i64 * 92 / 100) as u8, (shade as i64 * 88 / 100) as u8, 255]);
                    if prev_b >= 0 { add_weld(bp, prev_b, bid); }
                    if r == 0 { add_weld(bp, prev_slab, bid); } else if row_prev[k] >= 0 { add_weld(bp, row_prev[k], bid); }
                    if k == 0 {
                        let p0 = if side == 0 { 3 } else if side == 1 { 0 } else if side == 2 { 1 } else { 0 };
                        add_weld(bp, cur_pillars[p0], bid);
                    }
                    if k == 2 {
                        let p1 = if side == 0 { 2 } else if side == 1 { 1 } else if side == 2 { 2 } else { 3 };
                        add_weld(bp, cur_pillars[p1], bid);
                    }
                    prev_b = bid;
                    row_prev[k] = bid;
                }
            }
        }

        // Reinforced floor slab resting on all 4 pillars
        let slab_y = base_y + floor_h + slab_h;
        let slab = add_block(bp, float3 { cx, slab_y, cz }, float3 { span + 0.65, slab_h, span + 0.65 },
                             destruction::MAT_CONCRETE, true, true, [202, 204, 210, 255]);
        for c in 4 { add_weld(bp, cur_pillars[c], slab); }
        prev_pillars = cur_pillars;
        prev_slab = slab;
    }

    // Rooftop parapets + steel comms mast
    let roof_y = floors * (floor_h + slab_h * 2.0);
    for side in 4 {
        for k in 3 {
            let off = (k - 1) * 2.1;
            var ppos = float3 { cx + off, roof_y + 0.55, cz + span + 0.25 };
            var phalf = float3 { 0.85, 0.55, 0.25 };
            if side == 1 { ppos = float3 { cx + off, roof_y + 0.55, cz - span - 0.25 }; }
            else if side == 2 { ppos = float3 { cx + span + 0.25, roof_y + 0.55, cz + off }; phalf = float3 { 0.25, 0.55, 0.85 }; }
            else if side == 3 { ppos = float3 { cx - span - 0.25, roof_y + 0.55, cz + off }; phalf = float3 { 0.25, 0.55, 0.85 }; }
            let par = add_block(bp, ppos, phalf, destruction::MAT_CONCRETE, true, false, [215, 215, 210, 255]);
            add_weld(bp, prev_slab, par);
        }
    }
    // Rooftop armored observation cupola + compact tactical sensor box + HVAC generator unit (zero T-cross silhouette!)
    let mast = add_block(bp, float3 { cx - 1.15, roof_y + 0.52, cz - 0.85 }, float3 { 0.68, 0.52, 0.68 },
                         destruction::MAT_CONCRETE, true, false, [168, 168, 162, 255]);
    add_weld(bp, prev_slab, mast);
    let radar = add_block(bp, float3 { cx - 1.45, roof_y + 1.85, cz - 1.15 }, float3 { 0.07, 0.82, 0.07 },
                          destruction::MAT_STEEL, true, false, [86, 92, 96, 255]);
    add_weld(bp, mast, radar);
    let hvac = add_block(bp, float3 { cx + 1.35, roof_y + 0.58, cz - 1.1 }, float3 { 0.85, 0.58, 0.72 },
                         destruction::MAT_STEEL, true, false, [112, 122, 114, 255]);
    add_weld(bp, prev_slab, hvac);

    // Explosive red fuel barrels at key base pillars + foreground concrete cover walls
    let _ = add_block(bp, float3 { cx + span + 1.15, 0.72, cz + span + 0.2 }, float3 { 0.44, 0.72, 0.44 },
                      destruction::MAT_EXPLOSIVE, true, false);
    let _ = add_block(bp, float3 { cx - span - 1.15, 0.72, cz + span + 0.2 }, float3 { 0.44, 0.72, 0.44 },
                      destruction::MAT_EXPLOSIVE, true, false);
    let _ = add_block(bp, float3 { cx + 0.0, 0.72, cz + span - 1.2 }, float3 { 0.44, 0.72, 0.44 },
                      destruction::MAT_EXPLOSIVE, true, false);

    // Foreground stepped concrete Jersey barriers (wide heavy base + tapered upper wall) & wooden crates
    for i in 4 {
        let bx = -7.5 + i * 5.0;
        let jb_lo = add_block(bp, float3 { bx, 0.24, 9.5 }, float3 { 1.45, 0.24, 0.56 },
                              destruction::MAT_CONCRETE, true, false, [186, 188, 184, 255]);
        let jb_hi = add_block(bp, float3 { bx, 0.72, 9.5 }, float3 { 1.42, 0.28, 0.26 },
                              destruction::MAT_CONCRETE, true, false, [202, 204, 200, 255]);
        add_weld(bp, jb_lo, jb_hi);
    }
    for i in 3 {
        let _ = add_block(bp, float3 { -8.0, 0.55 + i * 1.12, 3.0 }, float3 { 0.55, 0.55, 0.55 },
                          destruction::MAT_WOOD, true, false);
    }
}

// Scenario 1: Multi-span concrete viaduct over 4 twin piers + barricades + chain barrels.
fn build_viaduct(bp: Blueprint&) {
    bp.id = VIADUCT;
    bp.cam_pos = float3 { 0.0, 7.5, 23.5 };
    bp.cam_yaw = -1.5708;
    bp.cam_pitch = -0.18;
    let ground = add_arena_floor(bp);

    let pier_xs: f32[4] = [-12.0, -4.0, 4.0, 12.0];
    let pier_h: f32 = 5.4;
    var piers_front: i64[4] = [-1, -1, -1, -1];
    var piers_back:  i64[4] = [-1, -1, -1, -1];

    for i in 4 {
        let px = pier_xs[i];
        // Split each pier into 2 stacked sections so blast breaks mid-pier cleanly
        let f_lo = add_block(bp, float3 { px, pier_h * 0.25, 2.2 }, float3 { 0.65, pier_h * 0.25, 0.65 },
                             destruction::MAT_CONCRETE, true, true, [216, 216, 210, 255]);
        let f_hi = add_block(bp, float3 { px, pier_h * 0.75, 2.2 }, float3 { 0.65, pier_h * 0.25, 0.65 },
                             destruction::MAT_CONCRETE, true, true, [224, 224, 218, 255]);
        let b_lo = add_block(bp, float3 { px, pier_h * 0.25, -2.2 }, float3 { 0.65, pier_h * 0.25, 0.65 },
                             destruction::MAT_CONCRETE, true, true, [216, 216, 210, 255]);
        let b_hi = add_block(bp, float3 { px, pier_h * 0.75, -2.2 }, float3 { 0.65, pier_h * 0.25, 0.65 },
                             destruction::MAT_CONCRETE, true, true, [224, 224, 218, 255]);
        add_weld(bp, ground, f_lo);
        add_weld(bp, f_lo, f_hi);
        add_weld(bp, ground, b_lo);
        add_weld(bp, b_lo, b_hi);
        // Cross-beam tie between front & back pier
        let beam = add_block(bp, float3 { px, pier_h - 0.5, 0.0 }, float3 { 0.55, 0.45, 2.5 },
                             destruction::MAT_STEEL, true, true, [220, 230, 240, 255]);
        add_weld(bp, f_hi, beam);
        add_weld(bp, b_hi, beam);
        piers_front[i] = f_hi;
        piers_back[i] = b_hi;
    }

    // 3 heavy bridge spans + steel guard rails
    var prev_deck: i64 = -1;
    for s in 3 {
        let sx = (pier_xs[s] + pier_xs[s + 1]) * 0.5;
        let deck = add_block(bp, float3 { sx, pier_h + 0.48, 0.0 }, float3 { 3.96, 0.48, 3.2 },
                             destruction::MAT_CONCRETE, true, true, [196, 200, 206, 255]);
        add_weld(bp, piers_front[s], deck);
        add_weld(bp, piers_back[s], deck);
        add_weld(bp, piers_front[s + 1], deck);
        add_weld(bp, piers_back[s + 1], deck);
        if prev_deck >= 0 { add_weld(bp, prev_deck, deck); }

        let rail_f = add_block(bp, float3 { sx, pier_h + 1.35, 3.0 }, float3 { 3.85, 0.38, 0.16 },
                               destruction::MAT_STEEL, true, false, [215, 222, 230, 255]);
        let rail_b = add_block(bp, float3 { sx, pier_h + 1.35, -3.0 }, float3 { 3.85, 0.38, 0.16 },
                               destruction::MAT_STEEL, true, false, [215, 222, 230, 255]);
        add_weld(bp, deck, rail_f);
        add_weld(bp, deck, rail_b);
        prev_deck = deck;

        // Brick barricade wall under each bridge arch + explosive barrel
        for k in 3 {
            let wx = sx + (k - 1) * 1.65;
            let w0 = add_block(bp, float3 { wx, 0.65, 1.5 }, float3 { 0.8, 0.65, 0.35 },
                               destruction::MAT_BRICK, true, false);
            let w1 = add_block(bp, float3 { wx, 1.96, 1.5 }, float3 { 0.8, 0.65, 0.35 },
                               destruction::MAT_BRICK, true, false);
            add_weld(bp, w0, w1);
        }
        // Explosive barrels on deck and at pier base for chain detonation
        let _ = add_block(bp, float3 { sx, pier_h + 1.68, 0.0 }, float3 { 0.44, 0.72, 0.44 },
                          destruction::MAT_EXPLOSIVE, true, false);
    }
    let _ = add_block(bp, float3 { -4.0, 0.72, 3.6 }, float3 { 0.44, 0.72, 0.44 },
                      destruction::MAT_EXPLOSIVE, true, false);
    let _ = add_block(bp, float3 { 4.0, 0.72, 3.6 }, float3 { 0.44, 0.72, 0.44 },
                      destruction::MAT_EXPLOSIVE, true, false);
}

// Scenario 2: High-body-count Stress Test (~900+ dynamic blocks) showcasing Box3D multi-threading
// and single-draw-call GPU instancing throughput.
fn build_fortress(bp: Blueprint&) {
    bp.id = FORTRESS;
    bp.cam_pos = float3 { 0.0, 9.5, 28.0 };
    bp.cam_yaw = -1.5708;
    bp.cam_pitch = -0.22;
    let ground = add_arena_floor(bp);

    // Grand masonry curtain wall: 24 wide x 10 tall = 240 dynamic bricks (running bond)
    let bw: f32 = 0.56;
    let bh: f32 = 0.42;
    let bd: f32 = 0.45;
    for r in 10 {
        let stagger: f32 = if r % 2 == 1 { bw } else { 0.0 };
        let y = bh + r * (bh * 2.01);
        for c in 24 {
            let x = (c - 11.5) * (bw * 2.02) + stagger;
            let shade = (210 + ((r * 7 + c * 3) % 4) * 10) as u8;
            let _ = add_block(bp, float3 { x, y, 0.0 }, float3 { bw, bh, bd },
                              destruction::MAT_BRICK, true, false, [shade, shade, shade, 255]);
        }
    }

    // Two welded concrete bastion towers flanking the curtain wall
    let tower_xs: f32[2] = [-16.0, 16.0];
    for t in 2 {
        let tx = tower_xs[t];
        var prev_slab: i64 = ground;
        for f in 3 {
            let by = f * 3.1;
            let c0 = add_block(bp, float3 { tx - 1.6, by + 1.25, -1.6 }, float3 { 0.38, 1.25, 0.38 },
                               destruction::MAT_CONCRETE, true, true);
            let c1 = add_block(bp, float3 { tx + 1.6, by + 1.25, -1.6 }, float3 { 0.38, 1.25, 0.38 },
                               destruction::MAT_CONCRETE, true, true);
            let c2 = add_block(bp, float3 { tx + 1.6, by + 1.25,  1.6 }, float3 { 0.38, 1.25, 0.38 },
                               destruction::MAT_CONCRETE, true, true);
            let c3 = add_block(bp, float3 { tx - 1.6, by + 1.25,  1.6 }, float3 { 0.38, 1.25, 0.38 },
                               destruction::MAT_CONCRETE, true, true);
            let slab = add_block(bp, float3 { tx, by + 2.8, 0.0 }, float3 { 2.1, 0.3, 2.1 },
                                 destruction::MAT_CONCRETE, true, true);
            add_weld(bp, prev_slab, c0);
            add_weld(bp, prev_slab, c1);
            add_weld(bp, prev_slab, c2);
            add_weld(bp, prev_slab, c3);
            add_weld(bp, c0, slab);
            add_weld(bp, c1, slab);
            add_weld(bp, c2, slab);
            add_weld(bp, c3, slab);
            prev_slab = slab;
        }
        let _ = add_block(bp, float3 { tx, 0.72, 3.2 }, float3 { 0.44, 0.72, 0.44 },
                          destruction::MAT_EXPLOSIVE, true, false);
    }

    // Secondary interior masonry grid: 4 rows x 16 cols x 8 high = 512 dynamic crates/blocks
    for z_idx in 4 {
        let z = -4.5 - z_idx * 2.2;
        for r in 8 {
            let y = 0.42 + r * 0.85;
            for c in 16 {
                let x = (c - 7.5) * 1.12;
                let mat = if (r + c + z_idx) % 4 == 0 { destruction::MAT_WOOD } else { destruction::MAT_CONCRETE };
                let _ = add_block(bp, float3 { x, y, z }, float3 { 0.48, 0.42, 0.48 }, mat, true, false);
            }
        }
    }
    // Central chain barrels in front of mega-wall
    let _ = add_block(bp, float3 { -4.0, 0.72, 2.0 }, float3 { 0.44, 0.72, 0.44 }, destruction::MAT_EXPLOSIVE, true, false);
    let _ = add_block(bp, float3 {  0.0, 0.72, 2.0 }, float3 { 0.44, 0.72, 0.44 }, destruction::MAT_EXPLOSIVE, true, false);
    let _ = add_block(bp, float3 {  4.0, 0.72, 2.0 }, float3 { 0.44, 0.72, 0.44 }, destruction::MAT_EXPLOSIVE, true, false);
}

fn build(bp: Blueprint&, id: i64) {
    bp.blocks.clear();
    bp.welds.clear();
    bp.next_uid = 1;
    bp.visuals.clear();
    bp.vehicle_pos = float3 { -11.5, 0.2, 13.5 };
    bp.vehicle_yaw = -0.62;
    bp.weather = 0;
    bp.sun_elev = 0.42;
    bp.seed = 20261220;
    bp.weld_strength = 1.0;
    match id {
        1 => build_viaduct(bp),
        2 => build_fortress(bp),
        _ => build_watchtower(bp),
    }
}

// KXSCENE 2 stores round-trippable f32 text in metres/radians, all blocks
// including the ground, and weld endpoints by persistent UID. See docs/scene.md.
let MAX_SCENE_BLOCKS: i64 = 3800; // physics3d::MAX_BLOCKS
let MAX_SCENE_WELDS:  i64 = 16384;
let MAX_SCENE_BYTES:  i64 = 4194304;
let MAX_HISTORY:      i64 = 32;

fn serialize(bp: const Blueprint&, out: u8[>..]&) {
    out.clear();
    let version = if bp.visuals.len == 0 { 2 } else if bp.visuals.len == 1 { 3 } else { 4 };
    format(out, "KXSCENE ", version, " ", bp.id, " ", bp.blocks.len, " ", bp.welds.len, " ", bp.next_uid);
    if version == 4 { format(out, " ", bp.visuals.len); }
    out.push('\n');
    format(out, "C ", bp.cam_pos.x, " ", bp.cam_pos.y, " ", bp.cam_pos.z, " ", bp.cam_yaw, " ", bp.cam_pitch, "\n");
    format(out, "V ", bp.vehicle_pos.x, " ", bp.vehicle_pos.y, " ", bp.vehicle_pos.z, " ", bp.vehicle_yaw, "\n");
    format(out, "E ", bp.weather, " ", bp.seed, " ", bp.sun_elev, " ", bp.weld_strength, "\n");
    for v in bp.visuals {
        let p = v.offset;
        format(out, "A ", v.uid, " ", v.scale, " ", v.file[..]);
        if p.x != 0 || p.y != 0 || p.z != 0 { format(out, " ", p.x, " ", p.y, " ", p.z); }
        out.push('\n');
    }
    for b in bp.blocks {
        format(out, "B ", b.uid, " ", b.pos.x, " ", b.pos.y, " ", b.pos.z, " ",
               b.half.x, " ", b.half.y, " ", b.half.z, " ", b.mat, " ",
               if b.dynamic { 1 } else { 0 }, " ", if b.load_bearing { 1 } else { 0 }, " ",
               b.tint[0], " ", b.tint[1], " ", b.tint[2], " ", b.tint[3], "\n");
    }
    for w in bp.welds {
        format(out, "W ", bp.blocks[w.a].uid, " ", bp.blocks[w.b].uid, "\n");
    }
}

fn read_ints(fields: const u8[:][:], start: i64, dst: i64[:]) -> bool {
    if fields.len < start + dst.len { return false; }
    for i in dst.len {
        let v, ok = parse_int(fields[start + i]);
        if !ok { return false; }
        dst[i] = v;
    }
    return true;
}

fn read_floats(fields: const u8[:][:], start: i64, dst: f32[:]) -> bool {
    if fields.len < start + dst.len { return false; }
    for i in dst.len {
        let v, ok = parse_flt(fields[start + i]);
        if !ok || !is_finite(v) || abs(v) > 1000000.0 { return false; }
        dst[i] = v as f32;
    }
    return true;
}

fn read_block(fields: const u8[:][:], bp: Blueprint&, legacy: bool) -> bool {
    if bp.blocks.len >= MAX_SCENE_BLOCKS { return false; }
    var b = BlockSpec { .. };
    var xyz: f32[6] = [0.0; 6];
    var opts: i64[7] = [0; 7];
    if legacy {
        // V1 omitted the ground. Its welds use the original zero-based indices.
        var mm: i64[6] = [0; 6];
        if fields.len != 10 || !read_ints(fields, 1, mm) || !read_ints(fields, 7, opts[..3]) { return false; }
        for i in 6 {
            if mm[i] < -1000000000 || mm[i] > 1000000000 { return false; }
            xyz[i] = (mm[i] / 1000.0) as f32;
        }
        b.uid = bp.next_uid;
        bp.next_uid += 1;
    } else {
        if fields.len != 15 || !read_floats(fields, 2, xyz) || !read_ints(fields, 8, opts) { return false; }
        let uid, ok = parse_int(fields[1]);
        if !ok || uid < 1 || uid >= bp.next_uid { return false; }
        b.uid = uid;
        for i in 4 {
            if opts[3 + i] < 0 || opts[3 + i] > 255 { return false; }
            b.tint[i] = opts[3 + i] as u8;
        }
    }
    if opts[0] < 0 || opts[0] > destruction::MAT_GROUND { return false; }
    if opts[1] < 0 || opts[1] > 1 || opts[2] < 0 || opts[2] > 1 { return false; }
    if opts[0] == destruction::MAT_GROUND && (legacy || opts[1] != 0) { return false; }
    if xyz[3] <= 0.0 || xyz[4] <= 0.0 || xyz[5] <= 0.0 { return false; }
    b.pos = float3 { xyz[0], xyz[1], xyz[2] };
    b.half = float3 { xyz[3], xyz[4], xyz[5] };
    b.mat = opts[0];
    b.dynamic = opts[1] == 1;
    b.load_bearing = opts[2] == 1;
    bp.blocks.push(b);
    return true;
}

struct BlockRef {
    uid: i64,
    index: i64,
}

fn find_uid(refs: const BlockRef[:], uid: i64) -> i64 {
    var lo: i64 = 0;
    var hi = refs.len;
    while lo < hi {
        let mid = (lo + hi) / 2;
        if refs[mid].uid < uid { lo = mid + 1; }
        else { hi = mid; }
    }
    if lo < refs.len && refs[lo].uid == uid { return refs[lo].index; }
    return -1;
}

// Resolve only after all blocks are known. Reordering B lines is legal.
fn resolve_welds(bp: Blueprint&, legacy: bool) -> bool {
    var refs: BlockRef[>..] = [];
    for b, i in bp.blocks { refs.push(BlockRef { uid: b.uid, index: i }); }
    sort(refs) { a, b => a.uid < b.uid };
    for i in 1..refs.len { if refs[i - 1].uid == refs[i].uid { return false; } }
    var pairs: i64[>..] = [];
    for i in bp.welds.len {
        var w = bp.welds[i];
        if !legacy {
            w.a = find_uid(refs, w.a);
            w.b = find_uid(refs, w.b);
        }
        if w.a < 0 || w.a >= refs.len || w.b < 0 || w.b >= refs.len || w.a == w.b { return false; }
        if !bp.blocks[w.a].dynamic && !bp.blocks[w.b].dynamic { return false; }
        pairs.push(min(w.a, w.b) * MAX_SCENE_BLOCKS + max(w.a, w.b));
        bp.welds[i] = w;
    }
    sort(pairs);
    for i in 1..pairs.len { if pairs[i - 1] == pairs[i] { return false; } }
    return true;
}

fn decode(src: const u8[:], bp: Blueprint&) -> bool {
    if src.len == 0 || src.len > MAX_SCENE_BYTES { return false; }
    var version: i64 = 0;
    var expected_blocks: i64 = 0;
    var expected_welds: i64 = 0;
    var expected_visuals: i64 = 0;
    var camera = false;
    var vehicle = false;
    var environment = false;
    var pos: i64 = 0;
    while pos < src.len {
        var end = pos;
        while end < src.len && src[end] != '\n' { end += 1; }
        if end - pos > 512 { return false; }
        let fields = words(src[pos..end]);
        pos = end + 1;
        if fields.len == 0 || fields[0][0] == '#' { continue; }
        let tag = fields[0];
        if version == 0 {
            var header: i64[5] = [0; 5];
            if tag != "KXSCENE" || !read_ints(fields, 1, header[..2]) { return false; }
            version = header[0];
            if header[1] < 0 || header[1] >= COUNT { return false; }
            bp.id = header[1];
            if version == 1 {
                if fields.len != 3 { return false; }
                // Use the correct scenario camera. V1 has no tint, vehicle,
                // lighting or seed records, so fall back to its defaults.
                build(bp, header[1]);
                bp.blocks.resize(1, BlockSpec { .. });
                bp.welds.clear();
                bp.next_uid = 2;
            } else if version >= 2 && version <= 4 {
                if version == 4 {
                    if fields.len != 7 { return false; }
                    let count, valid = parse_int(fields[6]);
                    if !valid || count < 2 || count > MAX_VISUALS { return false; }
                    expected_visuals = count;
                } else {
                    if fields.len != 6 { return false; }
                    if version == 3 { expected_visuals = 1; }
                }
                if !read_ints(fields, 3, header[2..]) { return false; }
                expected_blocks = header[2];
                expected_welds = header[3];
                if expected_blocks < 1 || expected_blocks > MAX_SCENE_BLOCKS { return false; }
                if expected_welds < 0 || expected_welds > MAX_SCENE_WELDS { return false; }
                if header[4] <= expected_blocks || header[4] > 9000000000000000000 { return false; }
                bp.next_uid = header[4];
            } else { return false; }
        } else if tag == "A" && bp.visuals.len < expected_visuals {
            if (fields.len != 4 && fields.len != 7) || !valid_visual_file(fields[3]) { return false; }
            let uid, ok = parse_int(fields[1]);
            var scale: f32[1] = [0.0];
            if !ok || uid <= 0 || !read_floats(fields, 2, scale) { return false; }
            if visual_index(bp,uid) >= 0 { return false; }
            var binding = Visual { uid: uid, scale: scale[0], .. };
            binding.file.append(fields[3]);
            if fields.len == 7 {
                var p: f32[3] = [0.0; 3];
                if !read_floats(fields, 4, p) { return false; }
                binding.offset = float3 { p[0], p[1], p[2] };
            }
            bp.visuals.push(binding);
        } else if tag == "C" && version >= 2 && !camera {
            var v: f32[5] = [0.0; 5];
            if fields.len != 6 || !read_floats(fields, 1, v) { return false; }
            bp.cam_pos = float3 { v[0], v[1], v[2] };
            bp.cam_yaw = v[3];
            bp.cam_pitch = v[4];
            camera = true;
        } else if tag == "V" && version >= 2 && !vehicle {
            var v: f32[4] = [0.0; 4];
            if fields.len != 5 || !read_floats(fields, 1, v) { return false; }
            bp.vehicle_pos = float3 { v[0], v[1], v[2] };
            bp.vehicle_yaw = v[3];
            vehicle = true;
        } else if tag == "E" && version >= 2 && !environment {
            var v: f32[2] = [0.0; 2];
            if fields.len != 5 || !read_floats(fields, 3, v) { return false; }
            let weather, okw = parse_int(fields[1]);
            let seed, oks = parse_uint(fields[2]);
            if !okw || weather < 0 || weather > 2 || !oks || v[1] <= 0.0 { return false; }
            bp.weather = weather as i32;
            bp.seed = seed;
            bp.sun_elev = v[0];
            bp.weld_strength = v[1];
            environment = true;
        } else if tag == "B" {
            if !read_block(fields, bp, version == 1) { return false; }
        } else if tag == "W" {
            var ids: i64[2] = [0; 2];
            if fields.len != 3 || bp.welds.len >= MAX_SCENE_WELDS || !read_ints(fields, 1, ids) { return false; }
            bp.welds.push(WeldSpec { a: ids[0], b: ids[1] });
        } else { return false; }
    }
    if version >= 2 {
        if bp.visuals.len != expected_visuals { return false; }
        for v in bp.visuals { if !valid_visual(bp,v) { return false; } }
        if !camera || !vehicle || !environment { return false; }
        if bp.blocks.len != expected_blocks || bp.welds.len != expected_welds { return false; }
    } else if version != 1 || bp.blocks.len <= 1 { return false; }
    return resolve_welds(bp, version == 1);
}

// Decode into a separate owner. Neither a late parse error nor an unresolved
// weld is allowed to clear the user's current scene.
fn deserialize(src: const u8[:], bp: Blueprint&) -> bool {
    var next = Blueprint { .. };
    if !decode(src, next) { return false; }
    replace(bp, next);
    return true;
}

fn replace(bp: Blueprint&, next: const Blueprint&) {
    bp.id = next.id;
    bp.cam_pos = next.cam_pos;
    bp.cam_yaw = next.cam_yaw;
    bp.cam_pitch = next.cam_pitch;
    bp.vehicle_pos = next.vehicle_pos;
    bp.vehicle_yaw = next.vehicle_yaw;
    bp.weather = next.weather;
    bp.seed = next.seed;
    bp.sun_elev = next.sun_elev;
    bp.weld_strength = next.weld_strength;
    bp.next_uid = next.next_uid;
    bp.visuals.clear();
    bp.visuals.append(next.visuals);
    bp.blocks.clear();
    bp.blocks.append(next.blocks);
    bp.welds.clear();
    bp.welds.append(next.welds);
}

// UndoRedo tracks the applied branch and its labels. The byte stacks own
// complete blueprints including UIDs and model references. A failed decode
// or staged GPU upload must never advance the transaction cursor.
root struct History {
    edits: undo_redo::History = undo_redo::History { cap: MAX_HISTORY, .. },
    undo_buf:  u8[>..]  = [],
    undo_lens: i64[>..] = [],
    redo_buf:  u8[>..]  = [],
    redo_lens: i64[>..] = [],
}

fn clear_history(history: History&) {
    undo_redo::clear(history.edits);
    history.undo_buf.clear();
    history.undo_lens.clear();
    history.redo_buf.clear();
    history.redo_lens.clear();
}

fn push_snapshot(buf: u8[>..]&, lens: i64[>..]&, snap: const u8[:]) {
    if lens.len >= MAX_HISTORY {
        let drop = lens[0];
        copy_from(buf[..buf.len - drop], buf[drop..]);
        buf.resize(buf.len - drop, 0);
        copy_from(lens[..lens.len - 1], lens[1..]);
        lens.pop();
    }
    buf.append(snap);
    lens.push(snap.len);
}

fn checkpoint(history: History&, bp: const Blueprint&, place_block: bool = false) {
    var snap: u8[>..] = [];
    serialize(bp, snap);
    push_snapshot(history.undo_buf, history.undo_lens, snap);
    history.redo_buf.clear();
    history.redo_lens.clear();
    let action = undo_redo::Entry { action_id: if place_block { 10 } else { 11 }, .. };
    let _ = undo_redo::commit(history.edits, action, if place_block { "place_block" } else { "edit_scene" });
}

fn restore_snapshot(src: u8[>..]&, lengths: i64[>..]&, dst: u8[>..]&, sizes: i64[>..]&, bp: Blueprint&) -> bool {
    if lengths.len == 0 { return false; }
    let size = lengths[lengths.len - 1];
    if size < 1 || size > src.len { return false; }
    let offset = src.len - size;
    var current: u8[>..] = [];
    serialize(bp, current);
    if !deserialize(src[offset..], bp) { return false; }
    src.resize(offset, 0);
    lengths.pop();
    push_snapshot(dst, sizes, current);
    return true;
}

fn undo(history: History&, bp: Blueprint&) -> bool {
    if !undo_redo::can_undo(history.edits) || !restore_snapshot(history.undo_buf, history.undo_lens, history.redo_buf, history.redo_lens, bp) { return false; }
    let _, applied = undo_redo::undo(history.edits);
    return applied;
}

fn redo(history: History&, bp: Blueprint&) -> bool {
    if !undo_redo::can_redo(history.edits) || !restore_snapshot(history.redo_buf, history.redo_lens, history.undo_buf, history.undo_lens, bp) { return false; }
    let _, applied = undo_redo::redo(history.edits);
    return applied;
}
