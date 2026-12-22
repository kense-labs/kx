// Pure-K destructible architecture blueprints for KX Breach.
// Zero native dependencies so scenarios are testable in isolation and deterministic.
namespace scenarios;

import std;
import vec;
import engine.domain.destruction;

let WATCHTOWER: i64 = 0;
let VIADUCT:    i64 = 1;
let FORTRESS:   i64 = 2;
let COUNT:      i64 = 3;

let WEAPON_RIFLE:     i64 = 0;
let WEAPON_RPG:       i64 = 1;
let WEAPON_C4:        i64 = 2;
let WEAPON_SHOCKWAVE: i64 = 3;

struct BlockSpec {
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

root struct Blueprint {
    id:          i64            = 0,
    cam_pos:     float3         = float3 { 0.0, 6.0, 22.0 },
    cam_yaw:     f32            = -1.5708,
    cam_pitch:   f32            = -0.14,
    vehicle_pos: float3         = float3 { -11.5, 0.2, 13.5 },
    blocks:      BlockSpec[>..] = [],
    welds:       WeldSpec[>..]  = [],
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
        pos: pos, half: half, mat: mat, dynamic: dynamic,
        load_bearing: load_bearing, tint: tint,
    });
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
    bp.vehicle_pos = float3 { -11.5, 0.2, 13.5 };
    match id {
        1 => build_viaduct(bp),
        2 => build_fortress(bp),
        _ => build_watchtower(bp),
    }
}

// Deterministic blueprint text format for FrostEd-lite save/load.
// Line format:
//   B px_mm py_mm pz_mm hx_mm hy_mm hz_mm mat dynamic load_bearing
//   W a b
fn serialize(bp: const Blueprint&, out: u8[>..]&) {
    out.clear();
    format(out, "KXSCENE 1 ", bp.id, "\n");
    for b in bp.blocks {
        if b.mat == destruction::MAT_GROUND { continue; }
        format(out, "B ",
               round(b.pos.x * 1000.0) as i64, " ",
               round(b.pos.y * 1000.0) as i64, " ",
               round(b.pos.z * 1000.0) as i64, " ",
               round(b.half.x * 1000.0) as i64, " ",
               round(b.half.y * 1000.0) as i64, " ",
               round(b.half.z * 1000.0) as i64, " ",
               b.mat, " ", if b.dynamic { 1 } else { 0 }, " ",
               if b.load_bearing { 1 } else { 0 }, "\n");
    }
    for w in bp.welds {
        format(out, "W ", w.a, " ", w.b, "\n");
    }
}

fn next_int_tok(s: const u8[:], pos: i64&) -> i64, bool {
    while pos < s.len && (s[pos] == ' ' || s[pos] == '\t' || s[pos] == '\r') { pos += 1; }
    if pos >= s.len { return 0, false; }
    var neg = false;
    if s[pos] == '-' { neg = true; pos += 1; }
    var val: i64 = 0;
    var digits: i64 = 0;
    while pos < s.len && s[pos] >= '0' && s[pos] <= '9' {
        if val > 100000000 { return 0, false; }
        val = val * 10 + (s[pos] - '0');
        digits += 1;
        pos += 1;
    }
    if digits == 0 { return 0, false; }
    return if neg { -val } else { val }, true;
}

fn deserialize(src: const u8[:], bp: Blueprint&) -> bool {
    bp.blocks.clear();
    bp.welds.clear();
    bp.cam_pos = float3 { 15.0, 8.2, 24.5 };
    bp.cam_yaw = -2.10;
    bp.cam_pitch = -0.07;
    bp.vehicle_pos = float3 { -11.5, 0.2, 13.5 };
    let _ = add_block(bp, float3 { 0.0, -0.5, 0.0 }, float3 { 45.0, 0.5, 45.0 },
                      destruction::MAT_GROUND, false, false, [230, 232, 224, 255]);
    var i: i64 = 0;
    var header_ok = false;
    while i < src.len {
        var end = i;
        while end < src.len && src[end] != '\n' { end += 1; }
        let line = src[i..end];
        i = end + 1;
        if line.len == 0 { continue; }
        if line.len >= 7 && line[..7] == "KXSCENE" { header_ok = true; continue; }
        if line[0] == 'B' && line.len > 2 {
            var p: i64 = 1;
            let px, ok0 = next_int_tok(line, p);
            let py, ok1 = next_int_tok(line, p);
            let pz, ok2 = next_int_tok(line, p);
            let hx, ok3 = next_int_tok(line, p);
            let hy, ok4 = next_int_tok(line, p);
            let hz, ok5 = next_int_tok(line, p);
            let mat, ok6 = next_int_tok(line, p);
            let dyn_i, ok7 = next_int_tok(line, p);
            let lb_i, ok8 = next_int_tok(line, p);
            if ok0 && ok1 && ok2 && ok3 && ok4 && ok5 && ok6 && ok7 && ok8 {
                let _ = add_block(bp,
                    float3 { px / 1000.0, py / 1000.0, pz / 1000.0 },
                    float3 { max(0.05, hx / 1000.0), max(0.05, hy / 1000.0), max(0.05, hz / 1000.0) },
                    mat, dyn_i != 0, lb_i != 0);
            }
        } else if line[0] == 'W' && line.len > 2 {
            var p: i64 = 1;
            let wa, ok0 = next_int_tok(line, p);
            let wb, ok1 = next_int_tok(line, p);
            if ok0 && ok1 { add_weld(bp, wa, wb); }
        }
    }
    return header_ok && bp.blocks.len > 1;
}
