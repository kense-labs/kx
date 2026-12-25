// Offline Breach scene editor. Operations emit one JSON result and never
// modify the input. Only constant names and validated numbers enter JSON.
import std;
import os;
import vec;
import engine.domain.destruction;
import games.breach.domain.scenarios;
import games.breach.interfaces.scene_assets;

fn failure(code: const u8[:]) -> i64 {
    print("{\"v\":1,\"ok\":false,\"error\":\"", code, "\"}");
    flush_stdout();
    return 2;
}

fn preset(name: const u8[:]) -> i64 {
    if name == "watchtower" || name == "0" { return scenarios::WATCHTOWER; }
    if name == "viaduct" || name == "1" { return scenarios::VIADUCT; }
    if name == "fortress" || name == "2" { return scenarios::FORTRESS; }
    return -1;
}

fn material_name(id: i64) -> const u8[:] {
    let names: const u8[:][6] = ["concrete", "brick", "steel", "wood", "explosive", "ground"];
    return names[id];
}

fn find_block(bp: const scenarios::Blueprint&, text: const u8[:]) -> i64 {
    let uid, ok = parse_int(text);
    if ok { return scenarios::block_index(bp, uid); }
    return -1;
}

fn object_json(out: u8[>..]&, b: scenarios::BlockSpec) {
    // Decimal strings preserve 64-bit identities for JS consumers.
    format(out, "{\"uid\":\"", b.uid, "\",\"material\":\"", material_name(b.mat),
           "\",\"position\":[", b.pos.x, ",", b.pos.y, ",", b.pos.z,
           "],\"half\":[", b.half.x, ",", b.half.y, ",", b.half.z,
           "],\"tint\":[", b.tint[0], ",", b.tint[1], ",", b.tint[2], ",", b.tint[3],
           "],\"dynamic\":", b.dynamic, ",\"load_bearing\":", b.load_bearing, "}");
}

fn visual_json(out: u8[>..]&, v: scenarios::Visual) {
    let p = v.offset;
    format(out, "{\"uid\":\"", v.uid, "\",\"file\":\"", v.file[..],
           "\",\"scale\":", v.scale, ",\"offset\":[", p.x, ",", p.y, ",", p.z, "]}");
}

fn summary(out: u8[>..]&, bp: const scenarios::Blueprint&, target: i64) {
    format(out, "{\"scenario\":", bp.id, ",\"blocks\":", bp.blocks.len, ",\"welds\":", bp.welds.len,
           ",\"weather\":", bp.weather, ",\"seed\":\"", bp.seed, "\",\"sun\":", bp.sun_elev,
           ",\"weld_strength\":", bp.weld_strength,
           ",\"camera\":[", bp.cam_pos.x, ",", bp.cam_pos.y, ",", bp.cam_pos.z, ",", bp.cam_yaw, ",", bp.cam_pitch,
           "],\"vehicle\":[", bp.vehicle_pos.x, ",", bp.vehicle_pos.y, ",", bp.vehicle_pos.z, ",", bp.vehicle_yaw, "]");
    if bp.visuals.len == 1 {
        out.append(",\"visual\":");
        visual_json(out,bp.visuals[0]);
    } else if bp.visuals.len > 1 {
        out.append(",\"visuals\":[");
        for v, i in bp.visuals {
            if i > 0 { out.push(','); }
            visual_json(out,v);
        }
        out.push(']');
    }
    if target >= 0 {
        out.append(",\"target\":");
        object_json(out, bp.blocks[target]);
    }
    out.push('}');
}

fn list_scene(bp: const scenarios::Blueprint&, target: i64) {
    var out: u8[>..] = [];
    out.append("{\"v\":1,\"ok\":true,\"action\":\"list\",\"scene\":");
    summary(out, bp, -1);
    out.append(",\"objects\":[");
    var first = true;
    for b, i in bp.blocks {
        if target >= 0 && i != target { continue; }
        if !first { out.push(','); }
        object_json(out, b);
        first = false;
    }
    out.append("],\"links\":[");
    first = true;
    for w in bp.welds {
        if target >= 0 && w.a != target && w.b != target { continue; }
        if !first { out.push(','); }
        format(out, "[\"", bp.blocks[w.a].uid, "\",\"", bp.blocks[w.b].uid, "\"]");
        first = false;
    }
    out.append("]}");
    print(out);
}

// Changes are staged in the process-local blueprint. The normal game loader
// validates the complete serialized result before anything reaches the disk.
fn edit(bp: scenarios::Blueprint&, target: i64, options: const u8[:][:]) -> const u8[:] {
    var changed = false;
    var resize = false;
    var move_visual = false;
    var offset: f32[3] = [0.0; 3];
    var scale: f32[1] = [1.0];
    var i: i64 = 0;
    while i < options.len {
        let key = options[i];
        for j in i { if options[j] == key { return "duplicate_option"; } }
        i += 1;
        if i == options.len { return "missing_value"; }
        if key == "--uid" { i += 1; continue; }
        if key == "--position" || key == "--material" || key == "--tint" || key == "--asset" ||
           key == "--scale" || key == "--offset" {
            if target < 0 { return "missing_uid"; }
            if bp.blocks[target].mat == destruction::MAT_GROUND { return "ground_anchor"; }
        }
        if key == "--asset" {
            let uid = bp.blocks[target].uid;
            let at = scenarios::visual_index(bp,uid);
            var v = scenarios::Visual { uid:uid, .. };
            if options[i] == "none" {
                if at < 0 { return "unbound_uid"; }
            } else {
                if !scenarios::valid_visual_file(options[i]) { return "invalid_asset_path"; }
                if at < 0 && bp.visuals.len >= scenarios::MAX_VISUALS { return "too_many_visuals"; }
                if at >= 0 { v = bp.visuals[at]; }
                v.file.clear();
                v.file.append(options[i]);
            }
            if !scenarios::set_visual(bp,uid,v) { return "invalid_visual"; }
        } else if key == "--offset" {
            if !scenarios::read_floats(options, i, offset) { return "invalid_asset_offset"; }
            for n in offset { if abs(n) > 1000.0 { return "invalid_asset_offset"; } }
            move_visual = true;
            i += 2;
        } else if key == "--scale" {
            if !scenarios::read_floats(options, i, scale) || scale[0] < 0.001 || scale[0] > 1000.0 {
                return "invalid_asset_scale";
            }
            resize = true;
        } else if key == "--material" {
            var material: i64 = -1;
            for id in destruction::MAT_GROUND {
                if material_name(id) == options[i] { material = id; }
            }
            if material < 0 { return "invalid_material"; }
            bp.blocks[target].mat = material;
        } else if key == "--tint" {
            var rgba: i64[4] = [0; 4];
            if !scenarios::read_ints(options, i, rgba) { return "invalid_tint"; }
            for component, c in rgba {
                if component < 0 || component > 255 { return "invalid_tint"; }
                bp.blocks[target].tint[c] = component as u8;
            }
            i += 3;
        } else if key == "--position" || key == "--vehicle" || key == "--camera" {
            let size: i64 = if key == "--camera" { 5 } else if key == "--vehicle" { 4 } else { 3 };
            var v: f32[5] = [0.0; 5];
            if !scenarios::read_floats(options, i, v[..size]) { return "invalid_transform"; }
            let pos = float3 { v[0], v[1], v[2] };
            if key == "--position" { bp.blocks[target].pos = pos; }
            else if key == "--vehicle" { bp.vehicle_pos = pos; bp.vehicle_yaw = v[3]; }
            else {
                if abs(v[4]) > 1.5707964 { return "invalid_pitch"; }
                bp.cam_pos = pos; bp.cam_yaw = v[3]; bp.cam_pitch = v[4];
            }
            i += size - 1;
        } else if key == "--weather" {
            if options[i] == "golden" { bp.weather = 0; }
            else if options[i] == "storm" { bp.weather = 1; }
            else if options[i] == "dusk" { bp.weather = 2; }
            else { return "invalid_weather"; }
        } else if key == "--seed" {
            let seed, valid = parse_uint(options[i]);
            if !valid { return "invalid_seed"; }
            bp.seed = seed;
        } else if key == "--sun" || key == "--weld-strength" {
            var v: f32[1] = [0.0];
            if !scenarios::read_floats(options, i, v) { return "invalid_number"; }
            if key == "--sun" {
                if v[0] < 0.0 || v[0] > 1.5707964 { return "invalid_sun"; }
                bp.sun_elev = v[0];
            } else {
                if v[0] < 0.3 || v[0] > 2.5 { return "invalid_strength"; }
                bp.weld_strength = v[0];
            }
        } else { return "unknown_option"; }
        changed = true;
        i += 1;
    }
    if !changed { return "missing_edit"; }
    if resize || move_visual {
        let at = scenarios::visual_index(bp,bp.blocks[target].uid);
        if at < 0 { return "unbound_uid"; }
        if resize { bp.visuals[at].scale = scale[0]; }
        if move_visual { bp.visuals[at].offset = float3 { offset[0], offset[1], offset[2] }; }
    }
    return "";
}

fn run(argv: const u8[:][:]) -> i64 {
    if argv.len == 2 && argv[1] == "--help" {
        print("scene export watchtower|viaduct|fortress NEW.kxscene");
        print("scene list FILE.kxscene [--uid N]");
        print("scene edit FILE.kxscene NEW.kxscene [--uid N --material NAME --tint R G B A --position X Y Z]");
        print("  [--weather golden|storm|dusk] [--seed N] [--sun RAD] [--weld-strength F]");
        print("  [--camera X Y Z YAW PITCH] [--vehicle X Y Z YAW]");
        print("  [--uid N --asset MODEL.gltf|MODEL.glb|none --scale F --offset X Y Z] (relative to NEW.kxscene)");
        print("Edit one UID per command. Up to 16 bound UIDs per scene. The first binding supports animation.");
        return 0;
    }
    if argv.len < 3 { return failure("bad_usage"); }
    let mode = argv[1];
    var bp = scenarios::Blueprint { .. };
    if mode == "export" {
        if argv.len != 4 { return failure("bad_usage"); }
        let id = preset(argv[2]);
        if id < 0 { return failure("unknown_preset"); }
        scenarios::build(bp, id);
    } else if mode == "list" || mode == "edit" {
        var raw: u8[>..] = [];
        if stat_kind(argv[2], true) != 1 || stat_size(argv[2], true) > scenarios::MAX_SCENE_BYTES ||
           !read_file(argv[2], raw) { return failure("read_failed"); }
        if !scenarios::deserialize(raw, bp) { return failure("invalid_scene"); }
    } else { return failure("bad_usage"); }
    if mode == "list" {
        var target: i64 = -1;
        if argv.len == 5 && argv[3] == "--uid" {
            target = find_block(bp, argv[4]);
            if target < 0 { return failure("unknown_uid"); }
        } else if argv.len != 3 { return failure("bad_usage"); }
        list_scene(bp, target);
        return 0;
    }
    if argv.len < 4 || argv[3].len == 0 { return failure("missing_output"); }
    let path = argv[3];
    if stat_kind(path, false) != 0 { return failure("output_exists"); }
    var result: u8[>..] = [];
    format(result, "{\"v\":1,\"ok\":true,\"action\":\"", mode, "\",\"before\":");
    var target: i64 = -1;
    if mode == "edit" {
        for i in 4..argv.len {
            if argv[i] != "--uid" { continue; }
            if i + 1 == argv.len { return failure("missing_value"); }
            target = find_block(bp, argv[i + 1]);
            if target < 0 { return failure("unknown_uid"); }
        }
        summary(result, bp, target);
        let issue = edit(bp, target, argv[4..]);
        if issue.len > 0 { return failure(issue); }
    } else { result.append("null"); }
    var data: u8[>..] = [];
    var verified = scenarios::Blueprint { .. };
    scenarios::serialize(bp, data);
    if !scenarios::deserialize(data, verified) { return failure("invalid_result"); }
    if !scene_assets::all_available(path, verified) { return failure("asset_missing_or_invalid_at_destination"); }
    if !write_file_atomic(path, data) { return failure("write_failed"); }
    result.append(",\"after\":");
    summary(result, verified, target);
    result.push('}');
    print(result);
    return 0;
}

fn main() {
    let status = run(args());
    if status != 0 { exit(status); }
}
