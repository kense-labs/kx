// Headless authoring regressions. No GPU, audio device or external assets.
import std;
import vec;
import engine.domain.destruction;
import engine.domain.materials;
import engine.domain.profiler;
import engine.domain.undo_redo;
import games.breach.domain.scenarios;

fn assert_vec(a: float3, b: float3) {
    assert(a.x == b.x && a.y == b.y && a.z == b.z);
}

fn same_scene(a: const scenarios::Blueprint&, b: const scenarios::Blueprint&) {
    assert(a.id == b.id && a.next_uid == b.next_uid);
    assert_vec(a.cam_pos, b.cam_pos);
    assert(a.cam_pitch == b.cam_pitch && a.cam_yaw == b.cam_yaw);
    assert_vec(a.vehicle_pos, b.vehicle_pos);
    assert(a.vehicle_yaw == b.vehicle_yaw);
    assert(a.weather == b.weather && a.seed == b.seed);
    assert(a.sun_elev == b.sun_elev && a.weld_strength == b.weld_strength);
    assert(a.blocks.len == b.blocks.len && a.welds.len == b.welds.len);
    for x, i in a.blocks {
        let y = b.blocks[i];
        assert(x.uid == y.uid && x.mat == y.mat);
        assert(x.dynamic == y.dynamic && x.load_bearing == y.load_bearing);
        assert_vec(x.pos, y.pos);
        assert_vec(x.half, y.half);
        for c in 4 { assert(x.tint[c] == y.tint[c]); }
    }
    for w, i in a.welds {
        assert(w.a == b.welds[i].a && w.b == b.welds[i].b);
    }
}

fn roundtrip() {
    var a = scenarios::Blueprint { .. };
    var b = scenarios::Blueprint { .. };
    var text: u8[>..] = [];
    var copy: u8[>..] = [];
    for id in scenarios::COUNT {
        scenarios::build(a, id);
        a.cam_pos.y = 2.0001237;
        a.cam_pitch = -0.18223356;
        a.vehicle_pos.x = -0.0000971234;
        a.vehicle_yaw = 0.66921234;
        a.weather = 2;
        a.seed = 18446744073709551615;
        a.sun_elev = 0.16;
        a.weld_strength = 1.8125;
        a.blocks[0].tint = [37, 44, 214, 73];
        scenarios::serialize(a, text);
        assert(scenarios::deserialize(text, b));
        same_scene(a, b);
        scenarios::serialize(b, copy);
        assert(text[..] == copy[..]);
    }
    print("ok KXSCENE v2 round-trip across all scenarios, exact f32 and u64 fields");
}

fn migration_and_ids() {
    var bp = scenarios::Blueprint { .. };
    let v1 = "KXSCENE 1 1\r\nB -550 1000 0 500 500 500 1 1 0\r\nW 0 1\r\n";
    assert(scenarios::deserialize(v1, bp));
    assert(bp.id == scenarios::VIADUCT && bp.cam_pos.y == 7.5);
    assert(bp.blocks.len == 2 && bp.blocks[0].mat == destruction::MAT_GROUND);
    assert(bp.blocks[1].pos.x == -0.55 && bp.blocks[1].tint[3] == 255);
    assert(bp.welds[0].a == 0 && bp.welds[0].b == 1);
    var upgraded: u8[>..] = [];
    scenarios::serialize(bp, upgraded);
    assert(upgraded[..9] == "KXSCENE 2");
    assert(scenarios::deserialize(upgraded, bp));
    let reordered = "KXSCENE 2 1 2 1 100\nC 1 2 3 .1 .2\nV 4 5 6 -.25\nE 1 42 .55 1.2\nW 8 43\nB 43 0 1 0 1 1 1 2 1 0 5 6 7 8\nB 8 0 0 0 1 1 1 0 0 0 9 10 11 12\n";
    assert(scenarios::deserialize(reordered, bp));
    assert(bp.welds[0].a == 1 && bp.welds[0].b == 0);
    let k = scenarios::add_block(bp, float3 { 1.0, 2.0, 3.0 }, float3 { 0.1, 0.2, 0.3 }, destruction::MAT_BRICK);
    assert(bp.blocks[k].uid == 100 && bp.next_uid == 101);
    print("ok v1 upgrade, UID lookup, non-contiguous IDs and reordered blocks");
}

fn rejects_without_mutation(text: const u8[:], bp: scenarios::Blueprint&) {
    var before: u8[>..] = [];
    var after: u8[>..] = [];
    scenarios::serialize(bp, before);
    assert(!scenarios::deserialize(text, bp));
    scenarios::serialize(bp, after);
    assert(before[..] == after[..]);
}

fn malformed() {
    var bp = scenarios::Blueprint { .. };
    scenarios::build(bp, scenarios::VIADUCT);
    rejects_without_mutation("KXSCENE 3 0\nB 0 0 0 1 1 1 0 1 0\n", bp);
    rejects_without_mutation("KXSCENE 1 1\nB 0 0 0 1 1 1 0 1 0\nW 0 2", bp);
    rejects_without_mutation("KXSCENE 1 1\nB 0 0 0 1 1 1 0 1 0\nW 1 1", bp);
    rejects_without_mutation("KXSCENE 1 1\nB 0 0 0 1 1 1 0 1 0\nW 1 0\nW 0 1", bp);
    rejects_without_mutation("KXSCENE 1 1\nB 0 0 0 1 1 1 0 1 0\nB 5 junk", bp);
    rejects_without_mutation("KXSCENE 1 1\nB 0 0 0 0 1 1 0 1 0\n", bp);
    rejects_without_mutation("KXSCENE 2 1 1 0 2\nC 1 2 3 .1 .2\nV 4 5 6 -.25\nE 1 42 .55 1.2\n", bp);
    let header = "KXSCENE 2 1 1 0 2\nC 1 2 3 .1 .2\nV 4 5 6 -.25\nE 1 42 .55 1.2\n";
    rejects_without_mutation(str(header, "B 1 nan 1 0 1 1 1 0 1 0 2 3 4 5"), bp);
    rejects_without_mutation(str(header, "B 1 0 1 0 1 1 1 0 1 0 256 3 4 5"), bp);
    rejects_without_mutation(str(header, "B 1 0 1 0 1 1 1 0 2 0 2 3 4 5"), bp);
    rejects_without_mutation(str(header, "B 1 0 1 0 1 1 1 0 1 0 2 3 4 5\nE 1 24 .4 1"), bp);
    rejects_without_mutation("KXSCENE 2 0 2 0 3\nC 1 2 3 .1 .2\nV 4 5 6 -.25\nE 1 42 .55 1.2\nB 1 0 1 0 1 1 1 0 1 0 2 3 4 5\nB 1 0 1 2 1 1 1 0 1 0 2 3 4 5", bp);
    assert(scenarios::deserialize(str(header, "B 1 0 1 0 1 1 1 0 1 0 2 3 4 5"), bp));
    assert(bp.blocks.len == 1 && bp.welds.len == 0);
    print("ok malformed or truncated scenes rejected atomically");
}

fn assert_depth(h: const scenarios::History&, undo: i64, redo: i64) {
    assert(h.undo_lens.len == undo && h.redo_lens.len == redo);
    assert(undo_redo::undo_depth(h.edits) == undo && undo_redo::redo_depth(h.edits) == redo);
}

fn history() {
    var h = scenarios::History { .. };
    var bp = scenarios::Blueprint { .. };
    var original = scenarios::Blueprint { .. };
    var edited = scenarios::Blueprint { .. };
    scenarios::build(bp, scenarios::VIADUCT);
    scenarios::build(original, scenarios::VIADUCT);
    assert(!scenarios::undo(h, bp));
    scenarios::checkpoint(h, bp, true);
    assert_depth(h, 1, 0);
    assert(h.edits.entries[0].action_id == 10);
    bp.cam_pitch = -0.31;
    bp.weather = 1;
    bp.seed = 17;
    bp.vehicle_yaw = 0.235;
    bp.blocks[3].tint = [44, 55, 66, 77];
    let idx = scenarios::add_block(bp, float3 { 0.0, 0.8, 0.0 }, float3 { 0.7, 0.7, 0.7 }, 0);
    scenarios::add_weld(bp, 0, idx);
    var text: u8[>..] = [];
    scenarios::serialize(bp, text);
    assert(scenarios::deserialize(text, edited));
    assert(scenarios::undo(h, bp));
    assert_depth(h, 0, 1);
    same_scene(bp, original);
    assert(scenarios::redo(h, bp));
    assert_depth(h, 1, 0);
    same_scene(bp, edited);
    assert(scenarios::undo(h, bp));
    for i in 36 {
        scenarios::checkpoint(h, bp);
        assert_depth(h, min(32, i+1), 0);
        bp.seed = i as u64;
    }
    assert(!scenarios::redo(h, bp) && h.undo_lens.len == 32);
    for i in 32 {
        assert(scenarios::undo(h, bp));
        assert_depth(h, 31-i, i+1);
        assert(bp.seed == (34 - i) as u64);
    }
    assert(!scenarios::undo(h, bp) && h.redo_lens.len == 32);
    h.redo_buf[h.redo_buf.len - 2] = '!';
    assert(!scenarios::redo(h, bp));
    assert(bp.seed == 3 && h.redo_lens.len == 32 && h.undo_lens.len == 0);
    assert_depth(h, 0, 32);
    scenarios::clear_history(h);
    assert_depth(h, 0, 0);
    assert(h.redo_lens.len == 0 && h.undo_lens.len == 0);
    print("ok undo, redo, branch, history eviction and invalid snapshot recovery");
}

fn material_edits() {
    var lib = materials::Library { .. };
    materials::init_defaults(lib);
    let old = lib.entries[1];
    let update = "M 1 .5 .3 .8 .49321 .71325 .031 .5\n";
    assert(materials::parse_kmat(update, lib) == 1);
    let mat = lib.entries[1];
    assert(mat.albedo_rough.w == 0.49321 && mat.metal_bump.x == 0.71325);
    assert(mat.metal_bump.z == old.albedo_rough.w && mat.metal_bump.w == old.metal_bump.x);
    assert(materials::parse_kmat(str(update, "M 2 3"), lib) == 0);
    assert(materials::parse_kmat("M 1 .1 .1 .1 inf .1 .1 .1", lib) == 0);
    assert(materials::parse_kmat("M 1 .1 .1 .1 .1 .1 .1 .1\nM 2 junk", lib) == 0);
    assert(lib.version == 2 && lib.entries[1].albedo_rough.x == 0.5);
    var file: u8[>..] = [];
    materials::serialize_kmat(lib, file);
    var copy = materials::Library { .. };
    materials::init_defaults(copy);
    assert(materials::parse_kmat(file, copy) == materials::MAX_MATERIALS);
    assert(copy.entries[1].albedo_rough.w == mat.albedo_rough.w && copy.entries[1].metal_bump.x == mat.metal_bump.x);
    print("ok atomic .kmat hot edits and exact roughness/metallic round-trip");
}

fn percentiles() {
    var t = profiler::Tracker { .. };
    for i in 20 { profiler::record(t, profiler::FrameSample { total_ms: 20 - i, .. }); }
    let small = profiler::summarize(t);
    assert(small.p95_ms == 19.0 && small.max_ms == 20.0 && small.avg_ms == 10.5);
    for i in 60 { profiler::record(t, profiler::FrameSample { total_ms: if i < 3 { 99.0 } else { 8.25 }, .. }); }
    let full = profiler::summarize(t);
    assert(full.p95_ms == 8.25 && full.max_ms == 99.0);
    profiler::record(t, profiler::FrameSample { total_ms: 7.5, .. });
    assert(profiler::summarize(t).p95_ms == 8.25);
    print("ok rolling nearest-rank p95 and separate worst frame");
}

fn main() {
    roundtrip();
    migration_and_ids();
    malformed();
    history();
    material_edits();
    percentiles();
}
