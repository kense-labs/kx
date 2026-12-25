// KX Agent CLI. A single process owns one local simulation and optional GPU view.
// The wire protocol has no filesystem operations. Paths are CLI-only options.
import std;
import vec;
import engine.application.planning;
import sim.robot.interfaces.planner;
import os;
import engine.domain.gltf;
import engine.domain.machine;
import engine.domain.sensing;
import engine.domain.terrain;
import engine.application.robotics;
import engine.application.render3d;
import sim.robot.interfaces.model;
import sim.robot.interfaces.protocol;
import sim.robot.presentation.studio;

fn preset(name: const u8[:], script: bool) -> const u8[:] {
    if name == "printer" { return if script { embed_file("../tasks/printer.jsonl") } else { embed_file("../scenes/printer.json") }; }
    if name == "gripper" { return if script { embed_file("../tasks/gripper.jsonl") } else { embed_file("../scenes/gripper.json") }; }
    if name == "righting" { return if script { embed_file("../tasks/righting.jsonl") } else { embed_file("../scenes/righting.json") }; }
    if name == "printer_cell" { return if script { embed_file("../tasks/printer_cell.jsonl") } else { embed_file("../scenes/printer_cell.json") }; }
    if name == "weigh" { return if script { embed_file("../tasks/weigh.jsonl") } else { embed_file("../scenes/weigh.json") }; }
    if name == "plotter" { return if script { embed_file("../tasks/plotter.jsonl") } else { embed_file("../scenes/plotter.json") }; }
    if name == "polar" { return if script { embed_file("../tasks/polar.jsonl") } else { embed_file("../scenes/polar.json") }; }
    if name == "scara" { return if script { embed_file("../tasks/scara.jsonl") } else { embed_file("../scenes/scara.json") }; }
    if name == "route" { return if script { embed_file("../tasks/route.jsonl") } else { embed_file("../scenes/route.json") }; }
    if name == "watch" { return if script { embed_file("../tasks/watch.jsonl") } else { embed_file("../scenes/watch.json") }; }
    if name == "belt_cell" { return if script { embed_file("../tasks/belt_cell.jsonl") } else { embed_file("../scenes/belt_cell.json") }; }
    if name == "skew" { return if script { embed_file("../tasks/skew.jsonl") } else { embed_file("../scenes/skew.json") }; }
    if name == "transfer" { return if script { embed_file("../tasks/transfer.jsonl") } else { embed_file("../scenes/transfer.json") }; }
    if name == "fit" { return if script { embed_file("../tasks/fit.jsonl") } else { embed_file("../scenes/fit.json") }; }
    if name == "keys" { return if script { embed_file("../tasks/keys.jsonl") } else { embed_file("../scenes/keys.json") }; }
    if name == "chimes" { return if script { embed_file("../tasks/chimes.jsonl") } else { embed_file("../scenes/chimes.json") }; }
    if name == "press" { return if script { embed_file("../tasks/press.jsonl") } else { embed_file("../scenes/press.json") }; }
    if name == "plate" { return if script { embed_file("../tasks/plate.jsonl") } else { embed_file("../scenes/plate.json") }; }
    if name == "xy" { return if script { embed_file("../tasks/xy.jsonl") } else { embed_file("../scenes/xy.json") }; }
    if name == "fivebar" { return if script { embed_file("../tasks/fivebar.jsonl") } else { embed_file("../scenes/fivebar.json") }; }
    if name == "spherical" { return if script { embed_file("../tasks/spherical.jsonl") } else { embed_file("../scenes/spherical.json") }; }
    if name == "roller" { return if script { embed_file("../tasks/roller.jsonl") } else { embed_file("../scenes/roller.json") }; }
    if name == "crane" { return if script { embed_file("../tasks/crane.jsonl") } else { embed_file("../scenes/crane.json") }; }
    if name == "air" { return if script { embed_file("../tasks/air.jsonl") } else { embed_file("../scenes/air.json") }; }
    if name == "grip" { return if script { embed_file("../tasks/grip.jsonl") } else { embed_file("../scenes/grip.json") }; }
    if name == "compass" { return if script { embed_file("../tasks/compass.jsonl") } else { embed_file("../scenes/compass.json") }; }
    if name == "dual_arm" { return if script { embed_file("../tasks/dual_arm.jsonl") } else { embed_file("../scenes/dual_arm.json") }; }
    if name == "walker" { return if script { embed_file("../tasks/walker.jsonl") } else { embed_file("../scenes/walker.json") }; }
    if name == "quadruped" { return if script { embed_file("../tasks/quadruped.jsonl") } else { embed_file("../scenes/quadruped.json") }; }
    if name == "rover" { return if script { embed_file("../tasks/rover.jsonl") } else { embed_file("../scenes/rover.json") }; }
    if name == "arm" { return if script { embed_file("../tasks/arm.jsonl") } else { embed_file("../scenes/arm.json") }; }
    if name == "gantry" { return if script { embed_file("../tasks/gantry.jsonl") } else { embed_file("../scenes/gantry.json") }; }
    if name == "drone" { return if script { embed_file("../tasks/drone.jsonl") } else { embed_file("../scenes/drone.json") }; }
    if name == "conveyor" { return if script { embed_file("../tasks/conveyor.jsonl") } else { embed_file("../scenes/conveyor.json") }; }
    return "";
}

fn failure(msg: const u8[:], tick: i64 = 0) -> i64 {
    print("{\"v\":1,\"ok\":false,\"error\":\"",msg,"\",\"tick\":",tick,"}");
    flush_stdout();
    return 2;
}

// Read scripts incrementally so a long live recording always fits the replay
// path. Stream 0 consumes only the bytes embedded in this executable.
fn next_line(stream: u64, tape: u8[>..]&, cursor: i64&, line: u8[>..]&) -> i64 {
    loop {
        if cursor >= tape.len {
            if stream == 0 { return if line.len > 0 { 1 } else { 0 }; }
            cursor = 0;
            tape.clear();
            let n = os_reader::read(stream,tape,65536);
            if n < 0 { return -1; }
            if n == 0 { return if line.len > 0 { 1 } else { 0 }; }
        }
        let start = cursor;
        while cursor < tape.len && tape[cursor] != 10 { cursor += 1; }
        if line.len + cursor - start > protocol::MAX_LINE + 1 { return -2; }
        line.append(tape[start..cursor]);
        if cursor < tape.len { cursor += 1; return 1; }
    }
}

fn png_name(path: const u8[:]) -> bool {
    if path.len < 4 || path[path.len-4] != '.' { return false; }
    let end = path[path.len-3..];
    return (end[0] | 32) == 'p' && (end[1] | 32) == 'n' && (end[2] | 32) == 'g';
}

// Number frames exactly as a complete export, including reset frames.
fn selected_frame(index: i64, first: i64, last: i64) -> bool {
    return index >= first && (last < 0 || index <= last);
}

fn point(s: machine::Scene&, args: const u8[:][:], reach: bool) -> bool {
    let offset: i64 = if reach { 1 } else { 0 };
    if args.len < offset+3 { return false; }
    if reach {
        let link = machine::link_index(s,args[0]);
        if s.goal.link >= 0 || link < 0 || !s.links[link].dynamic { return false; }
        s.goal = machine::Goal { link:link, radius:0.02, max_speed:0.05, hold:24 };
    }
    if s.goal.link < 0 { return false; }
    var values: f32[3] = [0.0; 3];
    for i in 3 {
        let v, ok = parse_flt(args[i+offset]);
        if !ok || !(v >= -1000 && v <= 1000) { return false; }
        values[i] = v as f32;
    }
    s.goal.point = float3 { values[0],values[1],values[2] };
    return true;
}

// Keep these separate until --reach has created a goal, so flag order
// does not silently replace the requested orientation or angular limits.
struct PoseOptions {
    specified: bool = false,
    quat: float4 = float4 {0,0,0,1},
    up: float3 = float3 {0,0,0},
    tolerance: f32 = -1,
    spin: f32 = -1,
}

fn pose_flag(key: const u8[:]) -> bool {
    return key == "--orient" || key == "--up" || key == "--angle-tolerance" || key == "--max-angular-speed";
}

fn parse_pose(p: PoseOptions&, key: const u8[:], args: const u8[:][:]) -> i64 {
    if args.len == 0 { return 0; }
    if key == "--up" {
        if args.len < 3 || p.specified { return 0; }
        var axis: f32[3] = [0.0; 3];
        for k in 3 {
            let v, ok = parse_flt(args[k]);
            if !ok || !(v >= -1.001 && v <= 1.001) { return 0; }
            axis[k] = v as f32;
        }
        let dir = float3 {axis[0],axis[1],axis[2]};
        if abs(length_sq(dir)-1.0) > 0.002 { return 0; }
        p.up = normalize(dir);
        p.specified = true;
        return 3;
    }
    if key == "--orient" {
        if args.len < 4 || p.specified { return 0; }
        var q: f32[4] = [0.0; 4];
        for k in 4 {
            let v, ok = parse_flt(args[k]);
            if !ok || !(v >= -1.001 && v <= 1.001) { return 0; }
            q[k] = v as f32;
        }
        let v = float4 {q[0],q[1],q[2],q[3]};
        if abs(length_sq(v)-1.0) > 0.002 { return 0; }
        p.quat = normalize(v);
        p.specified = true;
        return 4;
    }
    let v, ok = parse_flt(args[0]);
    if !ok || !(v >= 0) { return 0; }
    if key == "--angle-tolerance" && p.tolerance < 0 && v <= 3.141592653589793 { p.tolerance = v as f32; return 1; }
    if key == "--max-angular-speed" && p.spin < 0 && v <= 1000 { p.spin = v as f32; return 1; }
    return 0;
}

fn apply_pose(g: machine::Goal&, p: const PoseOptions&) -> bool {
    if g.link < 0 { return !p.specified && p.tolerance < 0 && p.spin < 0; }
    if p.specified {
        g.quat = p.quat;
        g.up = p.up;
        if g.angle_tolerance < 0 { g.angle_tolerance = 0.1; }
    }
    if p.tolerance >= 0 {
        if g.angle_tolerance < 0 { return false; }
        g.angle_tolerance = p.tolerance;
    }
    if p.spin >= 0 { g.max_angular_speed = p.spin; }
    return true;
}

fn plan(s: machine::Scene&, argv: const u8[:][:]) -> i64 {
    var template: u8[>..] = [];
    var record: u8[>..] = [];
    var tune: u8[>..] = [];
    var budget: i64 = 0;
    var override_point = false;
    var pose = PoseOptions { .. };
    var i: i64 = 0;
    while i < argv.len {
        let key = argv[i];
        i += 1;
        if pose_flag(key) {
            let count = parse_pose(pose,key,argv[i..]);
            if count == 0 { return failure("bad_pose"); }
            i += count;
            continue;
        }
        if i == argv.len || argv[i].len == 0 { return failure("missing_value"); }
        if (key == "--goal" || key == "--reach") && !override_point {
            if !point(s,argv[i..],key == "--reach") { return failure("bad_point"); }
            override_point = true;
            if key == "--reach" { i += 1; }
            i += 2;
        }
        else if key == "--template" && template.len == 0 { template.append(argv[i]); }
        else if key == "--tune" && tune.len == 0 { tune.append(argv[i]); }
        else if key == "--record" && record.len == 0 { record.append(argv[i]); }
        else if key == "--budget" && budget == 0 {
            let n, ok = parse_int(argv[i]);
            if !ok || n < 1 || n > 512 { return failure("bad_budget"); }
            budget = n;
        }
        else { return failure("bad_option"); }
        i += 1;
    }
    if s.goal.link < 0 { return failure("missing_goal"); }
    if !apply_pose(s.goal,pose) { return failure("bad_pose"); }
    if record.len > 0 && stat_kind(record,false) != 0 { return failure("record_exists"); }
    var bytes: u8[>..] = [];
    if template.len > 0 && (stat_kind(template,true) != 1 || stat_size(template,true) > 262144
        || !read_file(template,bytes)) { return failure("bad_template_path"); }
    var path = planning::Timeline { .. };
    let err = planner::prepare(path,s,tune,bytes,template.len > 0);
    if err.len > 0 { return failure(err); }
    let result = planning::solve(s,path,if budget == 0 { 96 } else { budget });
    if result.failed { return failure("simulation_failed"); }
    var tape: u8[>..] = [];
    planner::actions(tape,s,path,result.values,false);
    if !planner::verify(s,tape,result.best) { return failure("replay_mismatch"); }
    if result.best.success && record.len > 0 {
        if stat_kind(record,false) != 0 || !write_file(record,tape) { return failure("record_failed"); }
    }
    var out: u8[>..] = [];
    planner::report(out,s,path,result);
    print(out);
    return if result.best.success { 0 } else { 3 };
}

fn run(argv: const u8[:][:]) -> i64 {
    if argv.len < 2 || argv[1] == "--help" || (argv.len == 3 && argv[1] == "robot" && argv[2] == "--help") {
        print("kx robot list | describe MODEL | run MODEL | demo PRESET");
        print("kx robot plan MODEL [--template FILE] [--tune DRIVE,...] [--budget N] [--record NEW]");
        print("Change the goal point on plan, run or demo with --goal X Y Z. For goal-free models use --reach BODY X Y Z.");
        print("Pose options: [--orient X Y Z W | --up X Y Z] [--angle-tolerance RAD] [--max-angular-speed RAD_PER_SEC]");
        print("MODEL is a preset or a JSON file. run uses JSON Lines on stdin or --script FILE.");
        print("Options: --record FILE --view --studio --capture FILE.png --frames DIR [--fps N] --camera RAY [--require-success | --require-held]");
        print("Use --frame-range FIRST LAST with --fps to export an inclusive, zero-based frame range.");
        print("--follow-scan --frames DIR captures the RGB view of each requested depth scan.");
        print("Perception: --sensors-only [--noise-mm 2] [--dropout 0.05] [--seed 42]");
        print("Repeat up to 16 times: --visual BODY FILE.glb [--scale NUMBER]");
        print("See docs/robot.md for commands, units, model schema and examples.");
        return 0;
    }
    if argv.len < 3 || argv[1] != "robot" { return failure("expected_robot"); }
    let mode = argv[2];
    if mode == "list" && argv.len == 3 {
        print("{\"v\":1,\"ok\":true,\"hz\":120,\"models\":[\"rover\",\"arm\",\"gantry\",\"conveyor\",\"drone\",\"quadruped\",\"walker\",\"printer\",\"gripper\",\"righting\",\"printer_cell\",\"dual_arm\",\"weigh\",\"plotter\",\"polar\",\"scara\",\"route\",\"watch\",\"belt_cell\",\"skew\",\"compass\",\"transfer\",\"fit\",\"keys\",\"chimes\",\"press\",\"plate\",\"crane\",\"air\",\"xy\",\"fivebar\",\"spherical\",\"roller\",\"grip\"]}");
        return 0;
    }
    if argv.len < 4 || (mode != "run" && mode != "demo" && mode != "describe" && mode != "plan") { return failure("bad_usage"); }
    let source = argv[3];
    let demo = mode == "demo";
    var bytes: u8[>..] = [];
    let bundled = preset(source,false);
    if bundled.len > 0 { bytes.append(bundled); }
    else if demo || stat_kind(source,true) != 1 || stat_size(source,true) > 262144 || !read_file(source,bytes) { return failure("bad_model_path"); }
    var s = machine::Scene { .. };
    let err = model::load(s,bytes);
    if err.len > 0 { return failure(err); }
    if mode == "describe" {
        if argv.len != 4 { return failure("bad_usage"); }
        print(bytes);
        return 0;
    }
    robotics::configure_tolerances(s);
    if mode == "plan" { return plan(s,argv[4..]); }
    var override_point = false;
    var pose = PoseOptions { .. };
    var options = sensing::Options { .. };
    var seeded = false;
    var noisy = false;
    var drop = false;
    var window = false;
    var studio_mode = false;
    var camera: i64 = -1;
    var follow_scan = false;
    var interval: i64 = 0;
    var first_frame: i64 = 0;
    var last_frame: i64 = -1;
    var mounts: i64[>..] = [];
    var files: i64[>..] = [];
    var scales: f32[>..] = [];
    var first_scale: f32 = 0;
    var require_goal = false;
    var require_held = false;
    var script: u8[>..] = [];
    var frames: u8[>..] = [];
    var capture: u8[>..] = [];
    var record: u8[>..] = [];
    var i: i64 = 4;
    while i < argv.len {
        let key = argv[i];
        i += 1;
        if pose_flag(key) {
            let count = parse_pose(pose,key,argv[i..]);
            if count == 0 { return failure("bad_pose"); }
            i += count;
            continue;
        }
        if (key == "--goal" || key == "--reach") && !override_point {
            if !point(s,argv[i..],key == "--reach") { return failure("bad_point"); }
            override_point = true;
            if key == "--reach" { i += 1; }
            i += 3;
            continue;
        }
        if key == "--sensors-only" && !options.limited { options.limited = true; continue; }
        if key == "--studio" {
            if studio_mode { return failure("duplicate_studio"); }
            studio_mode = true; continue;
        }
        if key == "--view" { window = true; continue; }
        if key == "--follow-scan" { follow_scan = true; continue; }
        if key == "--frame-range" {
            if last_frame >= 0 || i + 1 >= argv.len { return failure("bad_frame_range"); }
            let first, first_ok = parse_int(argv[i]);
            let last, last_ok = parse_int(argv[i+1]);
            if !first_ok || !last_ok || first < 0 || last < first { return failure("bad_frame_range"); }
            first_frame = first;
            last_frame = last;
            i += 2;
            continue;
        }
        if key == "--require-success" || key == "--require-held" {
            require_goal = true;
            if key == "--require-held" { require_held = true; }
            continue;
        }
        if i == argv.len || argv[i].len == 0 { return failure("missing_path"); }
        if key == "--script" && !demo && script.len == 0 { script.append(argv[i]); }
        else if key == "--noise-mm" && !noisy {
            let value, ok = parse_flt(argv[i]);
            if !ok || !(value >= 0 && value <= 1000) { return failure("bad_noise"); }
            options.amplitude = (value*0.001) as f32;
            noisy = true;
        }
        else if key == "--dropout" && !drop {
            let value, ok = parse_flt(argv[i]);
            if !ok || !(value >= 0 && value <= 1) { return failure("bad_dropout"); }
            options.dropout = value as f32;
            drop = true;
        }
        else if key == "--seed" && !seeded {
            let value, ok = parse_int(argv[i]);
            if !ok || value < 0 || value > 2147483647 { return failure("bad_seed"); }
            options.seed = value;
            seeded = true;
        }
        else if key == "--capture" && capture.len == 0 { capture.append(argv[i]); }
        else if key == "--frames" && frames.len == 0 { frames.append(argv[i]); }
        else if key == "--fps" && interval == 0 {
            let hz, ok = parse_int(argv[i]);
            if !ok || hz < 1 || hz > machine::HZ || machine::HZ % hz != 0 { return failure("bad_fps"); }
            interval = machine::HZ / hz;
        }
        else if key == "--record" && record.len == 0 { record.append(argv[i]); }
        else if key == "--camera" && camera < 0 {
            camera = machine::ray_index(s,argv[i]);
            if camera < 0 { return failure("unknown_ray"); }
        }
        else if key == "--visual" && i + 1 < argv.len {
            if mounts.len >= render3d::MAX_MODELS { return failure("too_many_visuals"); }
            let mount = machine::link_index(s,argv[i]);
            if mount < 0 { return failure("unknown_body"); }
            for link in mounts { if link == mount { return failure("duplicate_visual"); } }
            i += 1;
            files.push(i);
            mounts.push(mount);
            scales.push(first_scale);
            first_scale = 0;
        }
        else if key == "--scale" {
            let factor, ok = parse_flt(argv[i]);
            if !ok || !(factor >= 0.0001 && factor <= 1000) { return failure("bad_scale"); }
            if scales.len == 0 && first_scale == 0 { first_scale = factor as f32; }
            else if scales.len > 0 && scales[scales.len-1] == 0 { scales[scales.len-1] = factor as f32; }
            else { return failure("bad_option"); }
        }
        else { return failure("bad_option"); }
        i += 1;
    }
    if !apply_pose(s.goal,pose) { return failure("bad_pose"); }
    if require_goal && s.goal.link < 0 { return failure("missing_goal"); }
    if !options.limited && (noisy || drop || seeded) { return failure("requires_sensors_only"); }
    if options.limited && (window || frames.len > 0 || capture.len > 0) && camera < 0 {
        if s.rays.len == 0 { return failure("missing_camera"); }
        camera = 0;
    }
    let batch = demo || script.len > 0;
    if window && !batch { return failure("view_requires_script"); }
    if last_frame >= 0 && interval == 0 { return failure("frame_range_requires_fps"); }
    if interval > 0 && (frames.len == 0 || window) { return failure("fps_requires_offscreen_frames"); }
    if follow_scan && (frames.len == 0 || interval > 0) { return failure("scan_requires_command_frames"); }
    var tape: u8[>..] = [];
    if demo { tape.append(preset(source,true)); }
    var stream: u64 = 0;
    if script.len > 0 {
        if stat_kind(script,true) != 1 { return failure("bad_script_path"); }
        stream = os_reader::open(script);
        if stream == 0 { return failure("bad_script_path"); }
    }
    defer { if stream != 0 { os_reader::close(stream); } }
    if record.len > 0 && (stat_kind(record,false) != 0 || record == capture) { return failure("record_exists"); }
    if record.len > 0 && (frames.len > 0 || capture.len > 0) && png_name(record) { return failure("record_is_png"); }
    if capture.len > 0 && (capture.len <= 4 || capture[capture.len-4..] != ".png") { return failure("expected_png"); }
    if capture.len > 0 && stat_kind(capture,false) != 0 { return failure("capture_exists"); }
    if frames.len > 0 && !make_dir(frames) { return failure("bad_frames_path"); }
    var sim = robotics::Simulation { .. };
    defer robotics::close(sim);
    if !robotics::reset(sim,s) { return failure("world_init_failed"); }
    var renderer = render3d::Renderer3D { .. };
    var ground = terrain::Field { .. };
    let visual = window || capture.len > 0 || frames.len > 0;
    if studio_mode && !visual { return failure("studio_requires_output"); }
    if camera >= 0 && !visual { return failure("camera_requires_output"); }
    if first_scale > 0 || (mounts.len > 0 && !visual) { return failure("bad_visual_options"); }
    if visual && !studio::init(renderer,window) { return failure("gpu_init_failed"); }
    defer { if visual { studio::close(renderer); } }
    var photo = studio::Photo { .. };
    defer { if visual { studio::release(photo); } }
    if studio_mode && camera < 0 && !studio::prepare(photo) { return failure("studio_init_failed"); }
    for mount, slot in mounts {
        let mesh = argv[files[slot]];
        let scale = scales[slot];
        var data: u8[>..] = [];
        if stat_kind(mesh,true) != 1 || stat_size(mesh,true) > gltf::MAX_BYTES || !read_file(mesh,data)
            || !render3d::load_model(renderer,slot,data,s.links[mount].pos,if scale > 0 { scale } else { 1.0 }) {
            return failure("bad_visual");
        }
    }
    if record.len > 0 && !write_file(record,"") { return failure("record_failed"); }
    var cursor: i64 = 0;
    var seq: i64 = 0;
    var previous_tick: i64 = -1;
    var line: u8[>..] = [];
    var out: u8[>..] = [];
    var scan = protocol::Scan { .. };
    var bad = false;
    var next_frame = clock_ns();
    var viewpoint = camera;
    loop {
        // A scan and its RGB frame share a pose. All other commands switch
        // back to the configured default. Headless replay stays identical.
        viewpoint = if follow_scan && scan.ray >= 0 { scan.ray } else { camera };
        if window || (frames.len > 0 && (interval == 0 || (sim.tick == 0 && previous_tick != 0))) {
            if selected_frame(seq,first_frame,last_frame) {
                if !studio::draw(renderer,ground,sim,s,viewpoint,mounts,photo) { return failure("view_closed",sim.tick); }
                if frames.len > 0 {
                    let path = str(frames,"/",seq,".png");
                    if stat_kind(path,false) != 0 { return failure("frame_exists",sim.tick); }
                    if !studio::capture(path,window) { return failure("capture_failed",sim.tick); }
                }
            }
            if frames.len > 0 { seq += 1; }
        }
        protocol::observation(sim,s,out,scan,options);
        print(out);
        flush_stdout();
        previous_tick = sim.tick;
        var ticks: i64 = -1;
        loop {
            line.clear();
            if batch {
                let status = next_line(stream,tape,cursor,line);
                if status == 0 { break; }
                if status < 0 { return failure(if status == -2 { "command_too_large" } else { "script_read_failed" },sim.tick); }
            } else if !read_line(line) { break; }
            if line.len > 0 && line[line.len-1] == 13 { line.resize(line.len-1,0); }
            if line.len == 0 && batch { continue; }
            let steps, problem = protocol::command(sim,s,line,scan);
            if problem.len > 0 {
                let code = failure(problem,sim.tick);
                if batch || sim.world.id == 0 { return code; }
                bad = true;
                continue;
            }
            ticks = steps;
            if ticks >= 0 && record.len > 0 {
                line.push(10);
                if !append_file(record,line) { return failure("record_failed",sim.tick); }
            }
            break;
        }
        if ticks < 0 { break; }
        if window {
            while ticks > 0 {
                let n = min(ticks,2);
                robotics::advance(sim,s,n);
                ticks -= n;
                next_frame += n * 1000000000 / machine::HZ;
                let remaining = (next_frame - clock_ns()) / 1000000;
                if remaining > 0 { sleep_ms(remaining); }
                if ticks > 0 && !studio::draw(renderer,ground,sim,s,camera,mounts,photo) { return failure("view_closed",sim.tick); }
            }
        } else if interval > 0 {
            // Sample simulated time across uneven command boundaries without
            // introducing extra protocol responses or changing the integration.
            while ticks > 0 {
                let n = min(ticks,interval - sim.tick % interval);
                robotics::advance(sim,s,n);
                ticks -= n;
                if sim.tick % interval == 0 {
                    if selected_frame(seq,first_frame,last_frame) {
                        let path = str(frames,"/",seq,".png");
                        if stat_kind(path,false) != 0 { return failure("frame_exists",sim.tick); }
                        if !studio::draw(renderer,ground,sim,s,camera,mounts,photo) || !studio::capture(path) {
                            return failure("capture_failed",sim.tick);
                        }
                    }
                    seq += 1;
                }
            }
        } else { robotics::advance(sim,s,ticks); }
    }
    if capture.len > 0 {
        if stat_kind(capture,false) != 0 { return failure("capture_exists",sim.tick); }
        if !studio::draw(renderer,ground,sim,s,viewpoint,mounts,photo) || !studio::capture(capture,window) { return failure("capture_failed",sim.tick); }
    }
    if bad { return 2; }
    if require_goal && sim.completed_at < 0 { return 3; }
    if require_held && sim.held < s.goal.hold { return 3; }
    return 0;
}

fn main() {
    let result = run(args());
    if result != 0 { exit(result); }
}
