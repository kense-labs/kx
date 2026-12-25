// Stream the authored non-physical landscape independently of dynamic
// destruction bodies. Only the instances in resident cells own draw data.
namespace scenery;

import std;
import vec;
import math;
import engine.domain.world_stream;
import engine.domain.culling;
import engine.application.render3d;

let TRUNK: i64 = 0;
let PINE:  i64 = 1;
let ROCK:  i64 = 2;
let GRASS: i64 = 3;

struct Prop {
    cell: world_stream::CellId,
    kind: i64,
    id:   i64,
    lod:  i64,
    draw: render3d::BoxInstance,
}

root struct Cache {
    props:     Prop[>..] = [],
    loaded:    i64       = 0,
    evicted:   i64       = 0,
    submitted: i64       = 0,
}

fn owner(x: f32, z: f32) -> world_stream::CellId {
    return world_stream::cell_of(world_stream::WorldPos64 { x: x, z: z, .. });
}

fn contains(cells: const world_stream::CellId[:], id: world_stream::CellId) -> bool {
    for c in cells { if c.cx == id.cx && c.cz == id.cz { return true; } }
    return false;
}

fn add(cache: Cache&, cell: world_stream::CellId, kind: i64, id: i64, draw: render3d::BoxInstance) {
    cache.props.push(Prop { cell: cell, kind: kind, id: id, lod: -1, draw: draw });
    cache.loaded += 1;
}

// Yaw about world Y followed by lean about the local X axis.
fn rotation(yaw: f32, lean: f32) -> float4 {
    let sy = sin(yaw * 0.5);
    let cy = cos(yaw * 0.5);
    let sx = sin(lean * 0.5);
    let cx = cos(lean * 0.5);
    return float4 { cy * sx, sy * cx, -sy * sx, cy * cx };
}

// Build transforms only for entering cells. The order used to fill instance
// buffers stays stable even after a cell is evicted and later revisited.
fn populate(cache: Cache&, stream: const world_stream::Streamer&) {
    // Authored tree positions. Trunk and crown share a cell owner.
    let trunk_col: u8[4] = [72, 50, 34, render3d::MAT_TAG_WOOD];
    let pine_pal: u8[4][3] = [
        [34, 58, 30, render3d::MAT_TAG_FOLIAGE],
        [44, 68, 35, render3d::MAT_TAG_FOLIAGE],
        [26, 48, 26, render3d::MAT_TAG_FOLIAGE],
    ];
    let trees: float2[64] = [
        // Dense western woodland stand
        float2 { -38.0, -42.0 }, float2 { -43.0, -47.0 }, float2 { -34.0, -52.0 }, float2 { -47.0, -34.0 },
        float2 { -51.0, -23.0 }, float2 { -45.0, -14.0 }, float2 { -55.0,  -5.0 }, float2 { -47.0,   7.0 },
        float2 { -42.0,  21.0 }, float2 { -53.0,  17.0 }, float2 { -58.0, -44.0 }, float2 { -54.0, -58.0 },
        float2 { -41.0, -36.0 }, float2 { -49.0, -40.0 }, float2 { -37.0, -28.0 }, float2 { -50.0, -10.0 },
        // Northern alpine ridge grove framing the watchtower & radar hill
        float2 { -27.0, -47.0 }, float2 { -22.0, -55.0 }, float2 { -16.0, -46.0 }, float2 { -10.0, -53.0 },
        float2 {  -4.0, -60.0 }, float2 {   4.0, -51.0 }, float2 {  15.0, -55.0 }, float2 {  22.0, -47.0 },
        float2 {  28.0, -53.0 }, float2 {  34.0, -45.0 }, float2 { -30.0, -70.0 }, float2 { -18.0, -76.0 },
        float2 {  -6.0, -74.0 }, float2 {   6.0, -80.0 }, float2 {  24.0, -72.0 }, float2 {  38.0, -66.0 },
        float2 { -42.0, -78.0 }, float2 { -12.0, -92.0 }, float2 {  18.0, -90.0 }, float2 {  46.0, -76.0 },
        float2 { -24.0, -50.0 }, float2 { -13.0, -58.0 }, float2 {  -1.0, -54.0 }, float2 {  10.0, -50.0 },
        float2 {  19.0, -52.0 }, float2 {  26.0, -49.0 }, float2 {  32.0, -58.0 }, float2 { -33.0, -62.0 },
        // Dense eastern ridge grove
        float2 {  41.0, -38.0 }, float2 {  47.0, -30.0 }, float2 {  53.0, -18.0 }, float2 {  45.0,  -8.0 },
        float2 {  51.0,   4.0 }, float2 {  43.0,  16.0 }, float2 {  57.0,  14.0 }, float2 {  55.0, -46.0 },
        float2 {  63.0, -34.0 }, float2 {  61.0, -58.0 }, float2 {  34.0, -84.0 }, float2 { -50.0, -66.0 },
        float2 {  39.0, -42.0 }, float2 {  44.0, -24.0 }, float2 {  49.0, -14.0 }, float2 {  42.0,   6.0 },
        // Mid-ground framing accents just outside perimeter fence
        float2 { -34.0, -32.0 }, float2 {  36.0, -34.0 }, float2 { -38.0,  -5.0 }, float2 {  38.0,   2.0 },
    ];
    for i in 64 {
        let tx = trees[i].x;
        let tz = trees[i].y;
        let cell = owner(tx, tz);
        if !contains(stream.to_load, cell) { continue; }
        let ty = render3d::outer_terrain_h(tx, tz);
        let h_var: f32 = 0.70 + ((i * 37 + 11) % 7) * 0.13;
        let w_var: f32 = 1.05 + ((i * 23 + 5) % 5) * 0.13;
        let fi: f32 = i;
        let yaw: f32 = (fi * 1.37) % 6.2831853;
        let lean_x: f32 = (((i * 19) % 7) - 3) * 0.016;
        let tq = rotation(yaw, lean_x);
        add(cache, cell, TRUNK, i, render3d::BoxInstance {
            position: float3 { tx, ty + 1.6 * h_var, tz },
            half: float3 { 0.24 * w_var, 1.8 * h_var, 0.24 * w_var },
            rotation: tq,
            color: trunk_col, material: float4 { 0.92, 0.0, 0.0, 0.0 },
        });
        add(cache, cell, PINE, i, render3d::BoxInstance {
            position: float3 { tx, ty + 5.2 * h_var, tz },
            half: float3 { 2.85 * w_var, 3.85 * h_var, 2.85 * w_var },
            rotation: tq,
            color: pine_pal[i % 3], material: float4 { 0.88, 0.0, 0.0, 0.0 },
        });
    }

    // Boulders along the tree line.
    let rock_col: u8[4] = [122, 118, 110, render3d::MAT_TAG_ROCK];
    let rocks_xy: float2[22] = [
        float2 { -34.0, -18.0 }, float2 { -37.0,  10.0 }, float2 {  35.0, -20.0 }, float2 {  36.0,  12.0 },
        float2 { -26.0, -34.0 }, float2 {  26.0, -36.0 }, float2 {  -8.0, -40.0 }, float2 {  12.0, -38.0 },
        float2 { -42.0, -30.0 }, float2 {  44.0, -26.0 }, float2 { -28.0,  26.0 }, float2 {  28.0,  24.0 },
        float2 { -18.0, -44.0 }, float2 {  20.0, -44.0 }, float2 { -46.0,   2.0 }, float2 {  46.0,  -4.0 },
        float2 {  -2.0, -48.0 }, float2 {  32.0, -42.0 }, float2 { -32.0, -22.0 }, float2 {  33.0, -16.0 },
        float2 { -15.0, -38.0 }, float2 {  16.0, -36.0 },
    ];
    for i in 22 {
        let bx = rocks_xy[i].x;
        let bz = rocks_xy[i].y;
        let cell = owner(bx, bz);
        if !contains(stream.to_load, cell) { continue; }
        let by = render3d::outer_terrain_h(bx, bz);
        let sx: f32 = 1.35 + ((i * 29) % 5) * 0.45;
        let sy: f32 = 0.72 + ((i * 17) % 4) * 0.28;
        let sz: f32 = 1.20 + ((i * 41) % 5) * 0.40;
        let fi: f32 = i;
        let rq = rotation(fi * 1.13, 0.0);
        add(cache, cell, ROCK, i, render3d::BoxInstance {
            position: float3 { bx, by + sy * 0.35, bz },
            half: float3 { sx, sy, sz },
            rotation: rq,
            color: rock_col, material: float4 { 0.92, 0.02, 0.0, 0.0 },
        });
    }

    // Four tufts per clump, excluding paths and buildings.
    let grass_pal: u8[4][3] = [
        [72, 86, 44, render3d::MAT_TAG_FOLIAGE],
        [94, 92, 50, render3d::MAT_TAG_FOLIAGE],
        [58, 74, 38, render3d::MAT_TAG_FOLIAGE],
    ];
    for cl in 70 {
        let fcl: f32 = cl;
        let ang: f32 = fcl * 2.3999632;
        let ring: f32 = 11.4 + (fcl / 70.0) * 24.0;
        let cx0: f32 = cos(ang) * ring * 1.16;
        let cz0: f32 = sin(ang) * ring * 0.96;
        if abs(cx0 + 11.5) < 2.2 && cz0 > -2.0 && cz0 < 18.0 { continue; }
        if abs(cz0 + 14.0) < 3.6 && abs(abs(cx0) - 19.0) < 4.2 { continue; }
        for sub in 4 {
            let fs: f32 = sub;
            let sa: f32 = fcl * 1.7 + fs * 1.57;
            let sr: f32 = 0.45 + fs * 0.38;
            let gx: f32 = cx0 + cos(sa) * sr;
            let gz: f32 = cz0 + sin(sa) * sr;
            let cell = owner(gx, gz);
            if !contains(stream.to_load, cell) { continue; }
            let gy = render3d::outer_terrain_h(gx, gz);
            let gs: f32 = 0.52 + (((cl * 5 + sub * 13) % 5)) * 0.14;
            let gq = rotation(sa * 1.3, 0.0);
            add(cache, cell, GRASS, cl * 4 + sub, render3d::BoxInstance {
                position: float3 { gx, gy + gs * 0.38, gz },
                half: float3 { gs * 0.85, gs * 0.44, gs * 0.85 },
                rotation: gq,
                color: grass_pal[(cl + sub) % 3], material: float4 { 0.90, 0.0, 0.0, 0.0 },
            });
        }
    }
    sort(cache.props) { a, b => a.kind < b.kind || (a.kind == b.kind && a.id < b.id) };
}

fn visible(p: Prop) -> bool {
    if p.kind == GRASS {
        // Clumps have four tufts. Keep the same subset at each coarser tier.
        let density: i64[4] = [4, 2, 1, 0];
        return p.id % 4 < density[p.lod];
    }
    if p.kind == ROCK { return p.lod != culling::LOD_FAR; }
    return true;
}

fn update(cache: Cache&, stream: world_stream::Streamer&, eye: float3) {
    let focus = world_stream::WorldPos64 { x: eye.x, y: eye.y, z: eye.z };
    world_stream::update(stream, focus);
    if stream.to_unload.len > 0 {
        var count = cache.props.len;
        while count > 0 {
            count -= 1;
            if contains(stream.to_unload, cache.props[count].cell) {
                swap_remove(cache.props, count);
                cache.evicted += 1;
            }
        }
    }
    if stream.to_load.len > 0 { populate(cache, stream); }
    else if stream.to_unload.len > 0 {
        sort(cache.props) { a, b => a.kind < b.kind || (a.kind == b.kind && a.id < b.id) };
    }
    let local_eye = world_stream::to_local_f32(stream, focus);
    cache.submitted = 0;
    for i in cache.props.len {
        let pos = cache.props[i].draw.position;
        let local = world_stream::to_local_f32(stream, world_stream::WorldPos64 { x: pos.x, y: pos.y, z: pos.z });
        let mm = round(length(local - local_eye) * 1000.0) as i64;
        cache.props[i].lod = culling::select_lod(mm, cache.props[i].lod, 2000);
        if visible(cache.props[i]) { cache.submitted += 1; }
    }
}

fn emit(cache: const Cache&, cylinders: render3d::BoxInstance[>..]&, cones: render3d::BoxInstance[>..]&,
        pines: render3d::BoxInstance[>..]&, rocks: render3d::BoxInstance[>..]&, grass: render3d::BoxInstance[>..]&) {
    for p in cache.props {
        if !visible(p) { continue; }
        if p.kind == TRUNK { cylinders.push(p.draw); }
        else if p.kind == PINE {
            // A low-poly cone replaces the six-tier crown at long range.
            if p.lod == culling::LOD_FAR { cones.push(p.draw); }
            else { pines.push(p.draw); }
        } else if p.kind == ROCK { rocks.push(p.draw); }
        else { grass.push(p.draw); }
    }
}
