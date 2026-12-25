// Exercise the instance arrays passed to rendering without opening a GPU.
import std;
import vec;
import engine.application.render3d;
import engine.application.scenery;
import engine.domain.culling;
import engine.domain.world_stream;

fn verify_batches(cache: const scenery::Cache&) -> i64, i64, i64 {
    var trunks: render3d::BoxInstance[>..] = [];
    var cones: render3d::BoxInstance[>..] = [];
    var pines: render3d::BoxInstance[>..] = [];
    var rocks: render3d::BoxInstance[>..] = [];
    var grass: render3d::BoxInstance[>..] = [];
    scenery::emit(cache, trunks, cones, pines, rocks, grass);
    assert(trunks.len + cones.len + pines.len + rocks.len + grass.len == cache.submitted);
    assert(trunks.len == pines.len + cones.len);
    return pines.len, cones.len, grass.len;
}

fn main() {
    var cache = scenery::Cache { .. };
    var stream = world_stream::Streamer { .. };
    let start = float3 { 15.0, 8.2, 24.5 };
    scenery::update(cache, stream, start);
    let initial = cache.props.len;
    assert(initial > 350 && cache.loaded == initial && cache.evicted == 0);
    let pines, cones, grass = verify_batches(cache);
    assert(pines == 64 && cones == 0 && grass > 0 && grass < initial - 64 * 2 - 22);
    var keys: i64[>..] = [];
    for p in cache.props {
        assert(world_stream::has_cell(stream, p.cell));
        keys.push(p.kind * 1000 + p.id);
    }

    // Move the eye through the grass LOD band, keeping all cells resident.
    var target: i64 = -1;
    for p, i in cache.props {
        if p.kind == scenery::GRASS && p.id % 4 == 3 { target = i; break; }
    }
    assert(target >= 0);
    let pos = cache.props[target].draw.position;
    scenery::update(cache, stream, pos);
    assert(cache.props[target].lod == culling::LOD_ULTRA && scenery::visible(cache.props[target]));
    scenery::update(cache, stream, pos + float3 { 0.0, 29.0, 0.0 });
    assert(cache.props[target].lod == culling::LOD_ULTRA);
    scenery::update(cache, stream, pos + float3 { 0.0, 31.0, 0.0 });
    assert(cache.props[target].lod == culling::LOD_HIGH && !scenery::visible(cache.props[target]));
    scenery::update(cache, stream, pos + float3 { 0.0, 27.0, 0.0 });
    assert(cache.props[target].lod == culling::LOD_HIGH);
    scenery::update(cache, stream, pos + float3 { 0.0, 25.0, 0.0 });
    assert(cache.props[target].lod == culling::LOD_ULTRA);
    assert(cache.loaded == initial && cache.evicted == 0);

    // With the same resident cells, distance must change actual mesh batches.
    scenery::update(cache, stream, float3 { 15.0, 180.0, 24.5 });
    let p_far, c_far, g_far = verify_batches(cache);
    assert(p_far == 0 && c_far == 64 && g_far == 0);
    assert(cache.props.len == initial && cache.submitted == 128);

    // Evict just the western half, then all cells. Returning must regenerate
    // every unique instance once, with deterministic draw order.
    scenery::update(cache, stream, float3 { 208.0, 8.2, 24.5 });
    assert(cache.props.len > 0 && cache.props.len < initial && cache.evicted > 0);
    for p in cache.props { assert(p.cell.cx == 0 && world_stream::has_cell(stream, p.cell)); }
    scenery::update(cache, stream, float3 { 1200.0, 0.0, -800.0 });
    assert(stream.rebases > 0 && cache.evicted == initial && cache.props.len == 0);
    assert(cache.submitted == 0);
    scenery::update(cache, stream, start);
    assert(cache.loaded == initial * 2 && cache.props.len == initial);
    for p, i in cache.props { assert(keys[i] == p.kind * 1000 + p.id); }
    let p_again, c_again, g_again = verify_batches(cache);
    assert(p_again == pines && c_again == cones && g_again == grass);
    print("ok scenery: ", initial, " resident props, ", cache.submitted, " submitted, ",
          c_far, " far proxies, partial/full eviction, camera return and LOD hysteresis");
}
