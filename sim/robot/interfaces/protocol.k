// Version 1 action and observation wire format. Validate an entire command before
// it can mutate any persistent control input or advance simulated time.
namespace protocol;

import std;
import math;
import json;
import vec;
import physics;
import engine.domain.machine;
import engine.domain.sensing;
import engine.application.robotics;
import sim.robot.interfaces.model;

let MAX_TICKS: i64 = 2400;
let MAX_LINE: i64 = 16384;

struct Scan {
    ray: i64 = -1,
    width: i64 = 0,
    height: i64 = 0,
    rgb: bool = false,
    cropped: bool = false,
    crop: i64[4] = [0; 4],
}

fn command(sim: robotics::Simulation&, scene: const machine::Scene&, line: const u8[:], scan: Scan&) -> i64, const u8[:] {
    scan = Scan { .. };
    if line.len > MAX_LINE { return 0, "command_too_large"; }
    var doc: json::Node[>..] = [];
    var decoded: u8[>..] = [];
    let root, err = json::parse(line,doc,decoded);
    if err.len > 0 { return 0, "bad_json"; }
    let op = model::text(root,"op");
    if op == "scan" {
        if !model::fields(root,"op ray width height rgb crop") { return 0, "unknown_field"; }
        let r = machine::ray_index(scene,model::text(root,"ray"));
        if r < 0 { return 0, "unknown_ray"; }
        let w, wok = json::as_i64(json::member(root,"width"));
        let h, hok = json::as_i64(json::member(root,"height"));
        var rgb = false;
        if json::member(root,"rgb") {
            let value, ok = json::as_bool(json::member(root,"rgb"));
            if !ok { return 0, "bad_rgb"; }
            rgb = value;
        }
        if !wok || !hok || w < 1 || w > 128 || h < 1 || h > 96 { return 0, "bad_resolution"; }
        let rect = json::member(root,"crop");
        var crop: i64[4] = [0,0,w,h];
        if rect {
            if model::array_len(rect) != 4 { return 0, "bad_crop"; }
            var item = rect.first;
            for i in 4 {
                guard item else { return 0, "bad_crop"; }
                let value, valid = json::as_i64(item);
                if !valid || value < 0 { return 0, "bad_crop"; }
                crop[i] = value;
                item .= item.next;
            }
            // Avoid adding untrusted coordinates before validating the bounds.
            if crop[2] == 0 || crop[3] == 0 || crop[2] > w-crop[0] || crop[3] > h-crop[1] {
                return 0, "bad_crop";
            }
        }
        scan = Scan { r,w,h,rgb,rect != null,crop };
        return 0, "";
    }
    if op == "reset" || op == "observe" || op == "quit" {
        if !model::fields(root,"op") { return 0, "unknown_field"; }
        if op == "quit" { return -1, ""; }
        if op == "reset" && !robotics::reset(sim,scene) { return 0, "world_init_failed"; }
        return 0, "";
    }
    var action = machine::Step { .. };
    let problem = read_step(root,scene,action);
    if problem.len > 0 { return 0, problem; }
    for i in sim.targets.len { if action.changed[i] { sim.targets[i] = action.targets[i]; } }
    robotics::apply_efforts(sim,scene,action);
    return action.ticks, "";
}

// Planner templates and live steps must accept precisely the same commands.
fn read_step(root: json::Node?, scene: const machine::Scene&, action: machine::Step&) -> const u8[:] {
    if model::text(root,"op") != "step" { return "bad_op"; }
    if !model::fields(root,"op ticks set effort") { return "unknown_field"; }
    let ticks, valid = json::as_i64(json::member(root,"ticks"));
    if !valid || ticks < 1 || ticks > MAX_TICKS { return "bad_ticks"; }
    let inputs = json::member(root,"set");
    if inputs {
        match inputs.val { Obj => {}, _ => { return "bad_set"; }, }
        var it = inputs.first;
        while it {
            let i = machine::drive_index(scene,it.key);
            if i < 0 || scene.drives[i].kind == machine::WELD || scene.drives[i].passive { return "unknown_drive"; }
            if action.changed[i] { return "duplicate_drive"; }
            let v, ok = json::as_f64(it);
            let d = scene.drives[i];
            if !ok || !(v >= -100000 && v <= 100000) || (v as f32) < d.low || (v as f32) > d.high
                || (d.kind == machine::SUCTION && v != 0.0 && v != 1.0) { return "bad_target"; }
            action.changed[i] = true;
            action.targets[i] = v as f32;
            it .= it.next;
        }
    }
    let limits = json::member(root,"effort");
    if limits {
        match limits.val { Obj => {}, _ => { return "bad_effort"; }, }
        var it = limits.first;
        while it {
            let i = machine::drive_index(scene,it.key);
            if i < 0 || scene.drives[i].passive { return "unknown_drive"; }
            let d = scene.drives[i];
            if d.kind != machine::SLIDE && d.kind != machine::HINGE { return "bad_effort_drive"; }
            if action.efforts[i] >= 0 { return "duplicate_drive"; }
            let v, ok = json::as_f64(it);
            if !ok || !(v >= 0 && v <= d.effort) { return "bad_effort"; }
            action.efforts[i] = v;
            it .= it.next;
        }
    }
    action.ticks = ticks;
    return "";
}

fn xyz(out: u8[>..]&, v: float3) {
    format(out, "[",v.x,",",v.y,",",v.z,"]");
}

// Ray distances in metres, paired with a compact body ID mask. The field of
// view is fixed, so changing resolution never changes the sampled frustum.
fn depth_image(sim: const robotics::Simulation&, scene: const machine::Scene&, out: u8[>..]&, scan: Scan, options: const sensing::Options&) {
    let ray = scene.rays[scan.ray];
    let cam = robotics::camera(sim,ray);
    let sy = tan(machine::CAMERA_FOV * 0.5);
    let sx = sy * 1.6;
    var ids: i64[>..] = [];
    format(out,",\"scan\":{\"ray\":\"",ray.name[..],"\",\"width\":",scan.width,",\"height\":",scan.height,
           ",\"fov_y\":",machine::CAMERA_FOV,",\"aspect\":1.6");
    let left = scan.crop[0];
    let top = scan.crop[1];
    if scan.cropped {
        format(out,",\"crop\":[",left,",",top,",",scan.crop[2],",",scan.crop[3],"]");
    }
    if !options.limited {
        out.append(",\"eye\":");
        xyz(out,cam.eye);
        out.append(",\"forward\":");
        xyz(out,cam.forward);
        out.append(",\"up\":");
        xyz(out,cam.up);
    }
    let frame = sensing::frame(options,sim.tick,scan.ray);
    out.append(",\"distances\":[");
    // Keep full-frame coordinates for both projection and deterministic noise.
    for y in top..(top+scan.crop[3]) {
        let dy = sy * (1.0 - (y + 0.5) * 2.0 / scan.height);
        for x in left..(left+scan.crop[2]) {
            let dx = sx * ((x + 0.5) * 2.0 / scan.width - 1.0);
            let dir = normalize(cam.forward + cam.right * float3 { dx,dx,dx } + cam.up * float3 { dy,dy,dy });
            let dist, hit = robotics::cast(sim,cam.eye,dir,ray.range);
            if x > left || y > top { out.push(','); }
            let reading = sensing::measure(options,frame,x,y,scan.width,scan.height,dist,ray.range);
            if hit < 0 || reading < 0 { out.append("null"); } else { format(out,reading); }
            // Keep the same nearest hit and missing-data mask for both
            // channels. Limited observations never emit the internal IDs.
            if !options.limited || scan.rgb { ids.push(if reading < 0 { -1 } else { hit }); }
        }
    }
    if scan.rgb {
        out.append("],\"rgb\":[");
        for id, i in ids {
            if i > 0 { out.push(','); }
            if id < 0 { out.append("null"); continue; }
            let rgb = scene.links[id].rgb;
            let packed = (rgb[0] as i64)*65536 + (rgb[1] as i64)*256 + rgb[2];
            format(out,packed);
        }
    }
    if options.limited { out.append("]}"); return; }
    out.append("],\"labels\":[");
    for b, i in scene.links {
        if i > 0 { out.push(','); }
        format(out,"\"",b.name[..],"\"");
    }
    out.append("],\"ids\":[");
    for id, i in ids {
        if i > 0 { out.push(','); }
        format(out,id);
    }
    out.append("]}");
}

fn observation(sim: const robotics::Simulation&, scene: const machine::Scene&, out: u8[>..]&, scan: Scan, options: const sensing::Options&) {
    out.clear();
    format(out,"{\"v\":1,\"ok\":true,\"scene\":\"",scene.name[..],"\",\"hz\":",machine::HZ,",\"tick\":",sim.tick);
    if !options.limited { bodies(sim,scene,out); }
    if scene.imus.len > 0 {
        out.append(",\"imu\":{");
        for mount, i in scene.imus {
            if i > 0 { out.push(','); }
            let sample = sim.imus[i];
            format(out,"\"",mount.name[..],"\":{\"valid\":",sim.tick > 0,",\"gyro\":");
            xyz(out,sample.gyro);
            out.append(",\"specific_force\":");
            xyz(out,sample.specific_force);
            out.push('}');
        }
        out.push('}');
    }
    if scene.wrench_sensors.len > 0 {
        out.append(",\"wrench\":{");
        for mount, i in scene.wrench_sensors {
            if i > 0 { out.push(','); }
            let valid, force, torque = robotics::wrench(sim,scene,i);
            format(out,"\"",mount.name[..],"\":{\"valid\":",valid,",\"force\":");
            xyz(out,force);
            out.append(",\"torque\":");
            xyz(out,torque);
            out.push('}');
        }
        out.push('}');
    }
    if scene.tactile.len > 0 {
        out.append(",\"touch\":{");
        for id, k in scene.tactile {
            if k > 0 { out.push(','); }
            let touching, force = robotics::touch(sim,scene,id);
            format(out,"\"",scene.links[id].name[..],"\":{\"contact\":",touching,",\"force\":",force,"}");
        }
        out.push('}');
    }
    if scene.switches.len > 0 {
        out.append(",\"switches\":{");
        for sensor, i in scene.switches {
            if i > 0 { out.push(','); }
            let state = sim.switches[i];
            format(out,"\"",sensor.name[..],"\":{\"down\":",state.down,",\"count\":",state.count,
                   ",\"pressed_at\":",state.pressed_at,",\"released_at\":",state.released_at,"}");
        }
        out.push('}');
    }
    out.append(",\"drives\":{");
    var count: i64 = 0;
    for d, i in scene.drives {
        if d.kind == machine::WELD || (options.limited && d.passive) { continue; }
        if count > 0 { out.push(','); }
        count += 1;
        format(out,"\"",d.name[..],"\":{\"type\":\"",machine::drive_type(d.kind),"\",\"min\":",d.low,",\"max\":",d.high,",\"target\":",sim.targets[i]);
        if d.passive { out.append(",\"passive\":true"); }
        if !options.limited && d.delay_ticks > 0 {
            format(out,",\"delay_ticks\":",d.delay_ticks);
        }
        if !options.limited && d.shift_tick >= 0 {
            let offset = if sim.tick > d.shift_tick { d.shift_offset } else { 0.0 };
            format(out,",\"zero_offset\":",offset);
        }
        if !options.limited && d.hold_tick >= 0 {
            format(out,",\"command_held\":",sim.delays[i].held);
        }
        if !options.limited && machine::tracks_applied(d) {
            format(out,",\"applied_target\":",sim.delays[i].applied);
        }
        if sim.efforts[i] >= 0 { format(out,",\"effort\":",sim.efforts[i]); }
        if d.kind == machine::HINGE || d.kind == machine::SPIN {
            let j = physics::RevoluteJoint { sim.joints[i] };
            let a = sim.bodies[d.a];
            let axis = physics::world_vector(a,robotics::local_axis(scene.links[d.a],d.axis));
            let speed = dot(physics::angular_velocity(sim.bodies[d.b])-physics::angular_velocity(a),axis);
            format(out,",\"angle\":",physics::angle(j),",\"speed\":",speed,",\"torque\":",physics::motor_torque(j));
        } else if d.kind == machine::SLIDE {
            let j = physics::PrismaticJoint { sim.joints[i] };
            format(out,",\"position\":",physics::translation(j),",\"speed\":",physics::speed(j),",\"force\":",physics::motor_force(j));
        } else if d.kind == machine::SUCTION {
            format(out,",\"attached\":",sim.joints[i].id != 0);
        }
        out.push('}');
    }
    out.append("},\"rays\":{");
    for ray, i in scene.rays {
        if i > 0 { out.push(','); }
        let dist, id = robotics::scan(sim,ray);
        format(out,"\"",ray.name[..],"\":{\"distance\":");
        if options.limited {
            let frame = sensing::frame(options,sim.tick,i);
            let reading = sensing::measure(options,frame,0,0,1,1,dist,ray.range);
            if id < 0 || reading < 0 { out.append("null"); } else { format(out,reading); }
        } else {
            format(out,dist,",\"hit\":");
            if id < 0 { out.append("null"); } else { format(out,"\"",scene.links[id].name[..],"\""); }
        }
        out.push('}');
    }
    out.push('}');
    if scene.ranges.len > 0 {
        out.append(",\"ranges\":{");
        for sensor, i in scene.ranges {
            if i > 0 { out.push(','); }
            format(out,"\"",sensor.name[..],"\":{\"distance\":");
            var dist = robotics::tag_distance(sim,sensor);
            if !(dist <= sensor.range) {
                dist = -1;
            } else if options.limited {
                // Reserve streams 0..31 for rays and their scan pixels,
                // even when a scene installs fewer than 32 cameras.
                let frame = sensing::frame(options,sim.tick,machine::MAX_RAYS+i);
                dist = sensing::measure(options,frame,0,0,1,1,dist,sensor.range);
            }
            if dist < 0 { out.append("null"); } else { format(out,dist); }
            out.push('}');
        }
        out.push('}');
    }
    if !options.limited { task(sim,scene,out); }
    if scan.ray >= 0 { depth_image(sim,scene,out,scan,options); }
    out.push('}');
}

fn bodies(sim: const robotics::Simulation&, scene: const machine::Scene&, out: u8[>..]&) {
    out.append(",\"bodies\":{");
    for link, i in scene.links {
        if i > 0 { out.push(','); }
        let b = sim.bodies[i];
        let tf = physics::transform(b);
        let q = tf.q;
        format(out,"\"",link.name[..],"\":{\"p\":");
        xyz(out,tf.p);
        format(out,",\"q\":[",q.x,",",q.y,",",q.z,",",q.w,"]");
        if link.dynamic {
            out.append(",\"v\":");
            xyz(out,robotics::origin_velocity(b));
            out.append(",\"omega\":");
            xyz(out,physics::angular_velocity(b));
            let tensor = physics::rotational_inertia(b);
            format(out,",\"mass\":",physics::mass(b),",\"inertia\":{\"center\":");
            xyz(out,physics::local_center(b));
            out.append(",\"diagonal\":");
            xyz(out,float3 { tensor.cx.x,tensor.cy.y,tensor.cz.z });
            out.append(",\"products\":");
            xyz(out,float3 { tensor.cy.x,tensor.cz.x,tensor.cz.y });
            out.append("},\"contacts\":[");
            for idx, k in robotics::contacts(sim,scene,i) {
                if k > 0 { out.push(','); }
                format(out,"\"",scene.links[idx].name[..],"\"");
            }
            out.push(']');
        }
        out.push('}');
    }
    out.push('}');
}

fn orientation_target(out: u8[>..]&, g: const machine::Goal&) {
    if length_sq(g.up) > 0 {
        out.append(",\"up\":");
        xyz(out,g.up);
    } else {
        format(out,",\"quat\":[",g.quat.x,",",g.quat.y,",",g.quat.z,",",g.quat.w,"]");
    }
    format(out,",\"angle_tolerance\":",g.angle_tolerance);
}

fn orientation(out: u8[>..]&, sim: const robotics::Simulation&, g: const machine::Goal&) {
    if g.angle_tolerance >= 0 {
        orientation_target(out,g);
        format(out,",\"angle_error\":",robotics::rotation_error(sim,g).radians);
    }
    if g.max_angular_speed >= 0 {
        format(out,",\"max_angular_speed\":",g.max_angular_speed,",\"angular_speed\":",robotics::spin_rate(sim,g));
    }
}

fn pair_names(out: u8[>..]&, scene: const machine::Scene&, p: machine::ContactPair) {
    format(out,"[\"",scene.links[p.a].name[..],"\",\"",scene.links[p.b].name[..],"\"]");
}

fn pair_audit(out: u8[>..]&, scene: const machine::Scene&, audit: const robotics::PairAudit&) {
    if scene.load_limits.len > 0 {
        out.append(",\"loads\":[");
        for limit, i in scene.load_limits {
            if i > 0 { out.push(','); }
            let stats = audit.loads[i];
            format(out,"{\"link\":\"",scene.links[limit.link].name[..],"\",\"window\":",limit.window,
                   ",\"max_mean\":",limit.max_mean,",\"mean\":",stats.mean,",\"peak_mean\":",stats.peak_mean,
                   ",\"peak_at\":",stats.peak_at,",\"violation_at\":",stats.violation_at,"}");
        }
        out.push(']');
    }
    if scene.avoid_pairs.len > 0 || scene.load_limits.len > 0 {
        format(out,",\"safety\":{\"violation_at\":",audit.violation_at,",\"pair\":");
        if audit.pair < 0 { out.append("null"); }
        else { pair_names(out,scene,scene.avoid_pairs[audit.pair]); }
        out.push('}');
    }
    if scene.touch_pairs.len > 0 {
        out.append(",\"touch_pairs\":[");
        for p, i in scene.touch_pairs {
            if i > 0 { out.push(','); }
            let t = audit.touches[i];
            out.append("{\"pair\":");
            pair_names(out,scene,p);
            format(out,",\"first_at\":",t.first_at,",\"last_at\":",t.last_at,",\"ticks\":",t.ticks,",\"longest\":",t.longest,"}");
        }
        out.push(']');
    }
}

fn timing_report(out: u8[>..]&, scene: const machine::Scene&, timing: const robotics::Timing&) {
    if scene.events.len == 0 { return; }
    format(out,",\"score\":{\"success\":",timing.success,",\"matched\":",timing.matched,",\"total\":",scene.events.len,
           ",\"extra\":",timing.extra,",\"wrong\":",timing.wrong,",\"down\":",timing.down,
           ",\"end\":",scene.score_end,",\"tolerance\":",scene.tolerance,"}");
}

fn task(sim: const robotics::Simulation&, scene: const machine::Scene&, out: u8[>..]&) {
    timing_report(out,scene,sim.timing);
    out.append(",\"goal\":");
    let g = scene.goal;
    if g.link < 0 { out.append("null"); } else {
        format(out,"{\"link\":\"",scene.links[g.link].name[..],"\",\"point\":");
        xyz(out,g.point);
        format(out,",\"radius\":",g.radius,",\"max_speed\":",g.max_speed,",\"hold\":",g.hold,",\"released\":",g.released,
                   ",\"distance\":",robotics::distance_to_goal(sim,g),",\"held\":",sim.held,
                   ",\"success\":",sim.completed_at >= 0,",\"completed_at\":",sim.completed_at);
        orientation(out,sim,g);
        out.push('}');
    }
    if scene.checkpoints.len > 0 {
        format(out,",\"passed\":",sim.passed,",\"checkpoints\":[");
        for c, i in scene.checkpoints {
            if i > 0 { out.push(','); }
            let p = sim.progress[i];
            format(out,"{\"id\":\"",c.name[..],"\",\"link\":\"",scene.links[c.goal.link].name[..],
                   "\",\"held\":",p.held,",\"hold\":",c.goal.hold,",\"completed_at\":",p.completed_at,
                   ",\"satisfied\":",robotics::satisfied(sim,scene,c));
            orientation(out,sim,c.goal);
            if c.contact_until >= 0 {
                format(out,",\"contact_until\":\"",scene.checkpoints[c.contact_until].name[..],
                       "\",\"contact_lost_at\":",p.contact_lost_at);
            }
            if c.avoid_contact.len > 0 { format(out,",\"forbidden_contact_at\":",p.forbidden_contact_at); }
            out.push('}');
        }
        out.push(']');
    }
    if scene.impulses.len > 0 { format(out,",\"impulses_applied\":",sim.impulses_applied); }
    if scene.impulse_pairs.len > 0 {
        out.append(",\"contact_impulses\":[");
        var first = true;
        for event, i in scene.impulses {
            if event.trigger < 0 { continue; }
            if !first { out.push(','); }
            first = false;
            format(out,"{\"index\":",i,",\"triggered_at\":",sim.triggered_at[event.trigger],
                   ",\"applied_at\":",sim.applied_at[i],"}");
        }
        out.push(']');
    }
    pair_audit(out,scene,sim.audit);
}
