// Translate live-protocol steps into a bounded search space and back.
namespace planner;
import std;
import json;
import vec;
import engine.domain.machine;
import engine.application.planning;
import engine.application.robotics;
import sim.robot.interfaces.protocol;

struct Filter {
    selected: bool[64] = [false; 64],
    row: i64[64] = [0; 64],
}

fn continuous(d: const machine::Drive&) -> bool {
    return !d.passive && d.kind != machine::SUCTION && d.kind != machine::WELD;
}

fn select_drives(scene: const machine::Scene&, names: const u8[:], filter: Filter&) -> bool {
    if names.len == 0 {
        for d, i in scene.drives { filter.selected[i] = continuous(d); }
        return true;
    }
    var start: i64 = 0;
    for i in 0..(names.len+1) {
        if i == names.len || names[i] == ',' {
            var end = start;
            while end < i && names[end] != '@' { end += 1; }
            let k = machine::drive_index(scene,names[start..end]);
            if k < 0 || filter.selected[k] || !continuous(scene.drives[k]) { return false; }
            if end < i {
                let row, ok = parse_int(names[end+1..i]);
                if !ok || row < 1 || row > 256 { return false; }
                filter.row[k] = row;
            }
            filter.selected[k] = true;
            start = i+1;
        }
    }
    return true;
}

fn add_stage(path: planning::Timeline&, step: const machine::Step&, filter: const Filter&, count: i64) -> const u8[:] {
    if path.stages.len >= 256 || path.ticks + step.ticks > 4800 { return "plan_too_long"; }
    var stage = planning::Stage { step:step };
    for i in count {
        if step.changed[i] && filter.selected[i] && (filter.row[i] == 0 || filter.row[i] == path.stages.len+1) {
            let n = path.channels.len;
            if n >= 64 { return "too_many_parameters"; }
            path.channels.push(i);
            stage.slot[i] = n;
            path.initial.x[n] = step.targets[i];
        }
    }
    path.ticks += step.ticks;
    path.stages.push(stage);
    return "";
}

fn from_tape(path: planning::Timeline&, s: const machine::Scene&, bytes: const u8[:], filter: const Filter&) -> const u8[:] {
    var start: i64 = 0;
    for i in 0..(bytes.len+1) {
        if i < bytes.len && bytes[i] != 10 { continue; }
        let end = if i > start && bytes[i-1] == 13 { i-1 } else { i };
        let line = bytes[start..end];
        start = i+1;
        if line.len == 0 { continue; }
        if line.len > protocol::MAX_LINE { return "command_too_large"; }
        var doc: json::Node[>..] = [];
        var decoded: u8[>..] = [];
        let root, err = json::parse(line,doc,decoded);
        if err.len > 0 { return "bad_json"; }
        var step = machine::Step { .. };
        let problem = protocol::read_step(root,s,step);
        if problem.len > 0 { return problem; }
        let error = add_stage(path,step,filter,s.drives.len);
        if error.len > 0 { return error; }
    }
    if path.stages.len == 0 { return "empty_template"; }
    return "";
}

fn prepare(path: planning::Timeline&, scene: const machine::Scene&, tune: const u8[:], bytes: const u8[:], template: bool) -> const u8[:] {
    var filter = Filter { .. };
    if !select_drives(scene,tune,filter) { return "bad_tune"; }
    if template {
        let err = from_tape(path,scene,bytes,filter);
        if err.len > 0 { return err; }
    } else {
        var move = machine::Step { ticks:180 };
        var settle = machine::Step { ticks: min(2400,180+scene.goal.hold) };
        for d, i in scene.drives {
            if !filter.selected[i] { continue; }
            move.changed[i] = true;
            if d.kind == machine::SPIN || d.kind == machine::BELT {
                settle.changed[i] = true;
                settle.ticks = min(2400,300+scene.goal.hold);
            }
        }
        let err = add_stage(path,move,filter,scene.drives.len);
        if err.len > 0 { return err; }
        let next = add_stage(path,settle,Filter { .. },scene.drives.len);
        if next.len > 0 { return next; }
    }
    if path.channels.len == 0 { return "no_parameters"; }
    if tune.len > 0 {
        for channel in path.channels { filter.selected[channel] = false; }
        for v in filter.selected { if v { return "unused_drive"; } }
    }
    var required = scene.goal.hold;
    for c in scene.checkpoints { required += c.goal.hold; }
    if path.ticks < required || path.ticks < scene.score_end { return "plan_too_short"; }
    return "";
}

fn actions(out: u8[>..]&, s: const machine::Scene&, path: const planning::Timeline&, values: const planning::Values&, array: bool) {
    if array { out.push('['); }
    for row, k in path.stages {
        if array && k > 0 { out.push(','); }
        format(out,"{\"op\":\"step\",\"ticks\":",row.step.ticks,",\"set\":{");
        var first = true;
        for d, i in s.drives {
            if !row.step.changed[i] { continue; }
            if !first { out.push(','); }
            first = false;
            format(out,"\"",d.name[..],"\":",planning::target(row,values,i));
        }
        var has_effort = false;
        for d, i in s.drives {
            if row.step.efforts[i] < 0 { continue; }
            if has_effort { out.push(','); } else { out.append("},\"effort\":{"); }
            has_effort = true;
            format(out,"\"",d.name[..],"\":",row.step.efforts[i]);
        }
        out.append("}}");
        if !array { out.push(10); }
    }
    if array { out.push(']'); }
}

// Read the serialized tape back, bypassing the optimizer. Reject any change
// from rounding, stale hidden state or a non-reproducible physics outcome.
fn verify(s: const machine::Scene&, data: const u8[:], expected: const planning::Score&) -> bool {
    var path = planning::Timeline { .. };
    if from_tape(path,s,data,Filter { .. }).len > 0 { return false; }
    var sim = robotics::Simulation { .. };
    defer robotics::close(sim);
    if !robotics::reset(sim,s) { return false; }
    for row in path.stages {
        for i in sim.targets.len { if row.step.changed[i] { sim.targets[i] = row.step.targets[i]; } }
        robotics::apply_efforts(sim,s,row.step);
        robotics::advance(sim,s,row.step.ticks);
    }
    let score = planning::measure(sim,s);
    if score.passed != expected.passed { return false; }
    if score.timing.matched != expected.timing.matched || score.timing.wrong != expected.timing.wrong
        || score.timing.extra != expected.timing.extra || score.timing.down != expected.timing.down
        || score.timing.success != expected.timing.success { return false; }
    if score.audit.violation_at != expected.audit.violation_at || score.audit.pair != expected.audit.pair { return false; }
    for i in s.load_limits.len {
        let a = score.audit.loads[i];
        let b = expected.audit.loads[i];
        if a.violation_at != b.violation_at || a.peak_at != b.peak_at || a.peak_mean != b.peak_mean || a.mean != b.mean { return false; }
    }
    for i in s.touch_pairs.len {
        let a = score.audit.touches[i];
        let b = expected.audit.touches[i];
        if a.first_at != b.first_at || a.last_at != b.last_at || a.ticks != b.ticks || a.longest != b.longest { return false; }
    }
    for i in s.checkpoints.len {
        if score.times[i] != expected.times[i] || score.lost[i] != expected.lost[i] ||
           score.forbidden[i] != expected.forbidden[i] { return false; }
    }
    return score.success == expected.success && score.held == expected.held &&
        abs(score.angle-expected.angle) <= 0.000001 && abs(score.spin-expected.spin) <= 0.000001 &&
        length(score.offset-expected.offset) <= 0.000001 && abs(score.speed-expected.speed) <= 0.000001;
}

fn metric(out: u8[>..]&, score: const planning::Score&) {
    format(out,"{\"distance\":",length(score.offset),",\"speed\":",score.speed,",\"held\":",score.held,",\"passed\":",score.passed);
    if score.angle >= 0 { format(out,",\"angle_error\":",score.angle); }
    if score.spin >= 0 { format(out,",\"angular_speed\":",score.spin); }
    out.push('}');
}

fn report(out: u8[>..]&, scene: const machine::Scene&, path: const planning::Timeline&, result: const planning::Result&) {
    format(out,"{\"v\":1,\"ok\":true,\"op\":\"plan\",\"scene\":\"",scene.name[..],"\",\"success\":",result.best.success,
           ",\"verified\":true,\"rollouts\":",result.count,",\"ticks\":",path.ticks,",\"parameters\":",path.channels.len,",\"point\":");
    protocol::xyz(out,scene.goal.point);
    let g = scene.goal;
    if g.angle_tolerance >= 0 { protocol::orientation_target(out,g); }
    if g.max_angular_speed >= 0 { format(out,",\"max_angular_speed\":",g.max_angular_speed); }
    out.append(",\"baseline\":");
    metric(out,result.baseline);
    out.append(",\"best\":");
    metric(out,result.best);
    protocol::pair_audit(out,scene,result.best.audit);
    protocol::timing_report(out,scene,result.best.timing);
    if scene.checkpoints.len > 0 {
        out.append(",\"checkpoints\":[");
        for c, i in scene.checkpoints {
            if i > 0 { out.push(','); }
            format(out,"{\"id\":\"",c.name[..],"\",\"completed_at\":",result.best.times[i]);
            if c.contact_until >= 0 { format(out,",\"contact_lost_at\":",result.best.lost[i]); }
            if c.avoid_contact.len > 0 { format(out,",\"forbidden_contact_at\":",result.best.forbidden[i]); }
            out.push('}');
        }
        out.push(']');
    }
    out.append(",\"actions\":");
    actions(out,scene,path,result.values,true);
    out.push('}');
}
