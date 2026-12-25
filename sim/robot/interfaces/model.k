// Read one versioned, bounded model before allocating any native physics handles.
namespace model;
import std;
import json;
import vec;
import engine.domain.machine;

fn listed(keys: const u8[:], key: const u8[:]) -> bool {
    var start: i64 = 0;
    for i in 0..(keys.len + 1) {
        if i == keys.len || keys[i] == ' ' {
            if keys[start..i] == key { return true; }
            start = i + 1;
        }
    }
    return false;
}

fn fields(n: json::Node?, keys: const u8[:]) -> bool {
    guard n else { return false; }
    match n.val { Obj => {}, _ => { return false; }, }
    var child = n.first;
    while child {
        if !listed(keys, child.key) { return false; }
        var other = child.next;
        while other {
            if other.key == child.key { return false; }
            other .= other.next;
        }
        child .= child.next;
    }
    return true;
}

fn array_len(n: json::Node?) -> i64 {
    guard n else { return -1; }
    match n.val { Arr a => a.count, _ => -1, }
}

fn text(n: json::Node?, key: const u8[:]) -> const u8[:] {
    let val, ok = json::as_string(json::member(n, key));
    return if ok { val } else { "" };
}

fn identifier(name: const u8[:]) -> bool {
    if name.len < 1 || name.len > 32 { return false; }
    for c in name {
        if !(c == '_' || c == '-' || (c >= '0' && c <= '9') ||
            (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z')) { return false; }
    }
    return true;
}

fn number(n: json::Node?, key: const u8[:], low: f64, high: f64, dst: f32&) -> bool {
    let val = json::member(n, key);
    guard val else { return true; }
    let v, ok = json::as_f64(val);
    if !ok || !(v >= low && v <= high) { return false; }
    dst = v as f32;
    return true;
}

fn vector(n: json::Node?, key: const u8[:], dst: float3&, required: bool = true, limit: f64 = 1000.0) -> bool {
    let arr = json::member(n, key);
    guard arr else { return !required; }
    if array_len(arr) != 3 { return false; }
    var v: f32[3] = [0.0; 3];
    var it = arr.first;
    for i in 3 {
        guard it else { return false; }
        let c, ok = json::as_f64(it);
        if !ok || !(c >= -limit && c <= limit) { return false; }
        v[i] = c as f32;
        it .= it.next;
    }
    dst = float3 { v[0], v[1], v[2] };
    return true;
}

fn orientation(n: json::Node?, dst: float4&) -> bool {
    let arr = json::member(n,"quat");
    guard arr else { return true; }
    if array_len(arr) != 4 { return false; }
    var it = arr.first;
    var q: f32[4] = [0.0; 4];
    for i in 4 {
        guard it else { return false; }
        let value, ok = json::as_f64(it);
        if !ok || !(value >= -1.001 && value <= 1.001) { return false; }
        q[i] = value as f32;
        it .= it.next;
    }
    let v = float4 { q[0],q[1],q[2],q[3] };
    if abs(length_sq(v) - 1.0) > 0.002 { return false; }
    dst = normalize(v);
    return true;
}

fn shape(s: machine::Scene&, n: json::Node&, local: bool) -> bool {
    if s.shapes.len >= machine::MAX_SHAPES { return false; }
    var g = machine::Geometry { .. };
    if local && (!fields(n,"pos quat half radius height") || !vector(n,"pos",g.pos,false) || !orientation(n,g.quat)) { return false; }
    if json::member(n,"radius") {
        var r: f32 = 0;
        if json::member(n,"half") || !number(n,"radius",0.02,20,r) { return false; }
        if json::member(n,"height") {
            var h: f32 = 0;
            if !number(n,"height",0.04,200,h) { return false; }
            g.kind = machine::CYLINDER;
            g.half = float3 { r,h*0.5,r };
        } else {
            g.kind = machine::BALL;
            g.half = float3 { r,r,r };
        }
    } else {
        if json::member(n,"height") || !vector(n,"half",g.half) { return false; }
        let h = g.half;
        if min(h.x,min(h.y,h.z)) < 0.02 || max(h.x,max(h.y,h.z)) > 100 { return false; }
    }
    s.shapes.push(g);
    return true;
}

fn add_link(s: machine::Scene&, n: json::Node&) -> bool {
    if !fields(n,"id pos quat half radius height shapes dynamic contact_recycling visual_only surface_velocity density inertial friction linear_damping angular_damping rgb") { return false; }
    let name = text(n,"id");
    if !identifier(name) || machine::link_index(s,name) >= 0 { return false; }
    var link = machine::Link { .. };
    link.name.append(name);
    if !vector(n,"pos",link.pos) || !orientation(n,link.quat) { return false; }
    link.first = s.shapes.len;
    let parts = json::member(n,"shapes");
    if parts {
        if json::member(n,"radius") || json::member(n,"height") || json::member(n,"half")
            || array_len(parts) < 1 || array_len(parts) > machine::MAX_PER_LINK { return false; }
        var item = parts.first;
        while item {
            if !shape(s,item,true) { return false; }
            item .= item.next;
        }
    } else if !shape(s,n,false) { return false; }
    link.count = s.shapes.len-link.first;
    if json::member(n,"dynamic") {
        let val, ok = json::as_bool(json::member(n,"dynamic"));
        if !ok { return false; }
        link.dynamic = val;
    }
    if json::member(n,"contact_recycling") {
        let val, ok = json::as_bool(json::member(n,"contact_recycling"));
        if !ok { return false; }
        link.contact_recycling = val;
    }
    if json::member(n,"visual_only") {
        let val, ok = json::as_bool(json::member(n,"visual_only"));
        if !ok || (val && link.dynamic) { return false; }
        link.visual_only = val;
    }
    if json::member(n,"surface_velocity") {
        if link.dynamic || link.visual_only || !vector(n,"surface_velocity",link.surface_velocity) ||
           length(link.surface_velocity) > 30 { return false; }
        link.fixed_surface = true;
    }
    if !number(n,"density",0.1,10000,link.density) || !number(n,"friction",0,5,link.friction) { return false; }
    if json::member(n,"linear_damping") || json::member(n,"angular_damping") {
        if !link.dynamic || !number(n,"linear_damping",0,120,link.linear_damping)
            || !number(n,"angular_damping",0,120,link.angular_damping) { return false; }
    }
    let inertia = json::member(n,"inertial");
    if inertia {
        if !link.dynamic || json::member(n,"density") || !fields(inertia,"mass center diagonal products")
            || !json::member(inertia,"mass") || !number(inertia,"mass",1e-6,1e6,link.inertial.mass)
            || !vector(inertia,"center",link.inertial.center,false)
            || !vector(inertia,"diagonal",link.inertial.diagonal,true,1e9)
            || !vector(inertia,"products",link.inertial.products,false,1e9)
            || !machine::valid_inertia(link.inertial) { return false; }
    }
    if json::member(n,"rgb") {
        var c = float3 { 0,0,0 };
        if !vector(n,"rgb",c) || min(c.x,min(c.y,c.z)) < 0 || max(c.x,max(c.y,c.z)) > 255 { return false; }
        if c.x % 1.0 != 0 || c.y % 1.0 != 0 || c.z % 1.0 != 0 { return false; }
        link.rgb = [c.x as u8,c.y as u8,c.z as u8];
    }
    s.links.push(link);
    return true;
}

fn add_drive(s: machine::Scene&, n: json::Node&) -> bool {
    let name = text(n,"id");
    if !identifier(name) || machine::drive_index(s,name) >= 0 { return false; }
    var d = machine::Drive { .. };
    d.name.append(name);
    for kind in 1..8 { if machine::drive_type(kind) == text(n,"type") { d.kind = kind; } }
    if d.kind == 0 { return false; }
    d.a = machine::link_index(s, text(n,"a"));
    if d.a < 0 || s.links[d.a].visual_only { return false; }
    if d.kind != machine::THRUST && d.kind != machine::BELT {
        d.b = machine::link_index(s, text(n,"b"));
        if d.b < 0 || d.b == d.a || !s.links[d.b].dynamic { return false; }
        // Box3D caps constraint tuning at one quarter of the substep rate.
        // An omitted value retains the native 60 Hz default and its clamp.
        if !number(n,"constraint_hz",1,0.25*machine::HZ*s.substeps,d.constraint_hz) { return false; }
    }
    if d.kind == machine::SUCTION || d.kind == machine::WELD {
        if !fields(n, "id type a b constraint_hz") { return false; }
        d.anchor = s.links[d.a].pos;
        if d.kind == machine::SUCTION { d.high = 1; }
    } else {
        if !vector(n,"axis",d.axis) || length(d.axis) < 0.0001 { return false; }
        d.axis = normalize(d.axis);
        if d.kind == machine::BELT || d.kind == machine::THRUST {
            if d.kind == machine::BELT {
                if !fields(n,"id type a axis high delay_ticks") || s.links[d.a].dynamic || s.links[d.a].fixed_surface { return false; }
                for prev in s.drives { if prev.kind == machine::BELT && prev.a == d.a { return false; } }
            } else {
                if !fields(n,"id type a anchor axis high delay_ticks") || !s.links[d.a].dynamic || !vector(n,"anchor",d.anchor) { return false; }
            }
            if !json::member(n,"high") || !number(n,"high",0.001,if d.kind == machine::BELT { 30.0 } else { 10000.0 },d.high) { return false; }
            if d.kind == machine::BELT { d.low = -d.high; }
        } else {
            if !vector(n,"anchor",d.anchor) || !number(n,"rate",0.001,80,d.rate) { return false; }
            if d.kind == machine::SPIN {
                if !fields(n,"id type a b anchor axis rate effort constraint_hz delay_ticks") { return false; }
                d.low = -d.rate;
                d.high = d.rate;
            } else {
                if !fields(n,"id type a b anchor axis low high rate effort constraint_hz passive delay_ticks zero_shift command_hold") { return false; }
                let passive = json::member(n,"passive");
                if passive {
                    let value, valid = json::as_bool(passive);
                    if !valid { return false; }
                    d.passive = value;
                }
                let limit: f64 = if d.kind == machine::HINGE { 3.141592653589793 } else { 100.0 };
                if !number(n,"low",-limit,0,d.low) || !number(n,"high",0,limit,d.high) || d.high <= d.low { return false; }
                let shift = json::member(n,"zero_shift");
                if shift {
                    if d.passive || !fields(shift,"tick offset") || !json::member(shift,"offset") { return false; }
                    let t, valid = json::as_i64(json::member(shift,"tick"));
                    if !valid || t < 0 || t > 1000000000 { return false; }
                    // Check the full span before narrowing the two limits to
                    // floats. Independent float rounding can lose an endpoint.
                    let lo, has_lo = json::as_f64(json::member(n,"low"));
                    let hi, has_hi = json::as_f64(json::member(n,"high"));
                    let delta, has_delta = json::as_f64(json::member(shift,"offset"));
                    let span: f64 = (if has_hi { hi } else { 0.0 }) - (if has_lo { lo } else { 0.0 });
                    let bound = span * 1.000000000000001;
                    if !has_delta || !(delta >= -bound && delta <= bound) { return false; }
                    d.shift_offset = delta as f32;
                    if d.shift_offset == 0 { return false; }
                    d.shift_tick = t;
                }
                let hold = json::member(n,"command_hold");
                if hold {
                    if d.passive || !fields(hold,"tick ticks") { return false; }
                    let start, has_start = json::as_i64(json::member(hold,"tick"));
                    let duration, has_duration = json::as_i64(json::member(hold,"ticks"));
                    if !has_start || start < 0 || start > 1000000000 ||
                       !has_duration || duration < 1 || duration > 1000000000 { return false; }
                    d.hold_tick = start;
                    d.hold_end = start + duration;
                }
            }
            let effort = json::member(n,"effort");
            if effort {
                let v, ok = json::as_f64(effort);
                if !ok || !((d.passive && v == 0) || (v >= 0.001 && v <= 100000)) { return false; }
                d.effort = v;
            }
        }
        let delay = json::member(n,"delay_ticks");
        if delay {
            let v, ok = json::as_i64(delay);
            if d.passive || !ok || v < 0 || v > machine::MAX_DELAY { return false; }
            d.delay_ticks = v;
        }
    }
    s.drives.push(d);
    return true;
}

fn add_ray(s: machine::Scene&, n: json::Node&) -> bool {
    if !fields(n,"id link start axis range") { return false; }
    let name = text(n,"id");
    if !identifier(name) { return false; }
    for prev in s.rays { if prev.name[..] == name { return false; } }
    var ray = machine::Ray { .. };
    ray.name.append(name);
    ray.link = machine::link_index(s,text(n,"link"));
    if ray.link < 0 || !vector(n,"start",ray.start) || !vector(n,"axis",ray.axis)
        || length(ray.axis) < 0.0001 || !number(n,"range",0.01,1000,ray.range) { return false; }
    ray.axis = normalize(ray.axis);
    s.rays.push(ray);
    return true;
}

fn add_range(s: machine::Scene&, n: json::Node&) -> bool {
    if !fields(n,"id link start anchor range") { return false; }
    let name = text(n,"id");
    if !identifier(name) { return false; }
    for prior in s.ranges { if prior.name[..] == name { return false; } }
    var sensor = machine::RangeSensor { link:machine::link_index(s,text(n,"link")) };
    if sensor.link < 0 || !vector(n,"start",sensor.start) || !vector(n,"anchor",sensor.anchor)
        || !number(n,"range",0.01,1000,sensor.range) { return false; }
    sensor.name.append(name);
    s.ranges.push(sensor);
    return true;
}

fn add_imu(s: machine::Scene&, n: json::Node&) -> bool {
    if !fields(n,"id link pos quat") { return false; }
    let name = text(n,"id");
    if !identifier(name) { return false; }
    for prior in s.imus { if prior.name[..] == name { return false; } }
    var imu = machine::Imu { link:machine::link_index(s,text(n,"link")) };
    if imu.link < 0 || !vector(n,"pos",imu.pos,false) || !orientation(n,imu.quat) { return false; }
    imu.name.append(name);
    s.imus.push(imu);
    return true;
}

fn add_wrench(s: machine::Scene&, n: json::Node&) -> bool {
    if !fields(n,"id drive quat") { return false; }
    let name = text(n,"id");
    if !identifier(name) { return false; }
    for prior in s.wrench_sensors { if prior.name[..] == name { return false; } }
    var mount = machine::WrenchSensor { drive:machine::drive_index(s,text(n,"drive")) };
    if mount.drive < 0 || !orientation(n,mount.quat) { return false; }
    let kind = s.drives[mount.drive].kind;
    if kind == machine::THRUST || kind == machine::BELT { return false; }
    mount.name.append(name);
    s.wrench_sensors.push(mount);
    return true;
}

fn add_impulse(s: machine::Scene&, n: json::Node&) -> bool {
    if !fields(n,"tick after_contact delay link impulse point") { return false; }
    let id = machine::link_index(s,text(n,"link"));
    if id < 0 || !s.links[id].dynamic { return false; }
    var event = machine::Impulse { link:id };
    if !vector(n,"impulse",event.impulse) { return false; }
    if json::member(n,"point") {
        event.at_center = false;
        if !vector(n,"point",event.point) { return false; }
    }
    if json::member(n,"tick") {
        if json::member(n,"after_contact") || json::member(n,"delay") { return false; }
        let tick, valid = json::as_i64(json::member(n,"tick"));
        if !valid || tick < 0 || tick > 1000000000 { return false; }
        // Relative entries may be interleaved with the ordered absolute events.
        for prior in s.impulses {
            if prior.trigger < 0 && tick < prior.tick { return false; }
        }
        event.tick = tick;
    } else {
        let delay, valid = json::as_i64(json::member(n,"delay"));
        if !valid || delay < 0 || delay > 1000000000 { return false; }
        var pair = machine::ContactPair { .. };
        if !read_pair(s,json::member(n,"after_contact"),pair) { return false; }
        // All delays for the same unordered pair share one physical sample.
        for p, i in s.impulse_pairs {
            if (p.a == pair.a && p.b == pair.b) || (p.a == pair.b && p.b == pair.a) {
                event.trigger = i;
                break;
            }
        }
        if event.trigger < 0 {
            event.trigger = s.impulse_pairs.len;
            s.impulse_pairs.push(pair);
        }
        event.delay = delay;
    }
    s.impulses.push(event);
    return true;
}

fn read_goal(s: const machine::Scene&, goal: json::Node&, g: machine::Goal&) -> const u8[:] {
    g.link = machine::link_index(s,text(goal,"link"));
    if g.link < 0 || !s.links[g.link].dynamic || !vector(goal,"point",g.point)
        || !number(goal,"radius",0.001,100,g.radius) || !number(goal,"max_speed",0,100,g.max_speed) { return "bad_goal"; }
    let has_up = json::member(goal,"up") != null;
    if has_up || json::member(goal,"quat") {
        g.angle_tolerance = 0.1;
        if !number(goal,"angle_tolerance",0,3.141592653589793,g.angle_tolerance) { return "bad_orientation"; }
        if has_up {
            if json::member(goal,"quat") || !vector(goal,"up",g.up) || abs(length_sq(g.up)-1.0) > 0.002 {
                return "bad_orientation";
            }
            g.up = normalize(g.up);
        } else if !orientation(goal,g.quat) { return "bad_orientation"; }
    } else if json::member(goal,"angle_tolerance") { return "missing_orientation"; }
    if !number(goal,"max_angular_speed",0,1000,g.max_angular_speed) { return "bad_angular_speed"; }
    if json::member(goal,"released") {
        let release, valid = json::as_bool(json::member(goal,"released"));
        if !valid { return "bad_goal"; }
        g.released = release;
    }
    if json::member(goal,"hold") {
        let hold, valid = json::as_i64(json::member(goal,"hold"));
        if !valid || hold < 1 || hold > 100000 { return "bad_hold"; }
        g.hold = hold;
    }
    return "";
}

fn contact_list(s: const machine::Scene&, n: json::Node&, link: i64, ids: i64[..16]&) -> bool {
    if array_len(n) < 1 || array_len(n) > 16 { return false; }
    var item = n.first;
    while item {
        let name, valid = json::as_string(item);
        let id = machine::link_index(s,name);
        if !valid || id < 0 || id == link || s.links[id].visual_only { return false; }
        for prior in ids { if prior == id { return false; } }
        ids.push(id);
        item .= item.next;
    }
    return true;
}

fn add_checkpoint(s: machine::Scene&, n: json::Node&) -> bool {
    if !fields(n,"id link point radius max_speed hold released quat up angle_tolerance max_angular_speed attached contact avoid_contact exclusive contact_until maintain") { return false; }
    let name = text(n,"id");
    if !identifier(name) { return false; }
    for c in s.checkpoints { if c.name[..] == name { return false; } }
    var c = machine::Checkpoint { .. };
    c.name.append(name);
    if read_goal(s,n,c.goal).len > 0 { return false; }
    if json::member(n,"attached") {
        c.attached = machine::drive_index(s,text(n,"attached"));
        if c.attached < 0 || c.goal.released { return false; }
        let d = s.drives[c.attached];
        if d.kind != machine::SUCTION || d.b != c.goal.link { return false; }
    }
    let required = json::member(n,"contact");
    if required {
        if array_len(required) < 0 {
            let id = machine::link_index(s,text(n,"contact"));
            if id < 0 || id == c.goal.link || s.links[id].visual_only { return false; }
            c.contacts.push(id);
        } else if !contact_list(s,required,c.goal.link,c.contacts) { return false; }
    }
    let avoid = json::member(n,"avoid_contact");
    if avoid {
        if !contact_list(s,avoid,c.goal.link,c.avoid_contact) { return false; }
        for id in c.avoid_contact {
            for must in c.contacts { if id == must { return false; } }
        }
    }
    if json::member(n,"exclusive") {
        let exact, ok = json::as_bool(json::member(n,"exclusive"));
        if !ok || c.contacts.len == 0 { return false; }
        c.exclusive = exact;
    }
    if json::member(n,"maintain") {
        let keep, valid = json::as_bool(json::member(n,"maintain"));
        if !valid { return false; }
        c.maintain = keep;
    }
    s.checkpoints.push(c);
    return true;
}

fn read_pair(s: const machine::Scene&, n: json::Node?, dst: machine::ContactPair&) -> bool {
    guard n else { return false; }
    if array_len(n) != 2 { return false; }
    let first = n.first;
    guard first else { return false; }
    let left, ok_left = json::as_string(first);
    let right, ok_right = json::as_string(first.next);
    let a = machine::link_index(s,left);
    let b = machine::link_index(s,right);
    if !ok_left || !ok_right || a < 0 || b < 0 || a == b { return false; }
    if s.links[a].visual_only || s.links[b].visual_only { return false; }
    if !s.links[a].dynamic && !s.links[b].dynamic { return false; }
    dst.a = a;
    dst.b = b;
    return true;
}

fn add_switch(s: machine::Scene&, item: json::Node&) -> bool {
    if !fields(item,"id pair debounce") { return false; }
    let name = text(item,"id");
    var sensor = machine::Switch { .. };
    if !identifier(name) || !read_pair(s,json::member(item,"pair"),sensor.pair) { return false; }
    let p = sensor.pair;
    for other in s.switches {
        let q = other.pair;
        if other.name[..] == name || (p.a == q.a && p.b == q.b) || (p.a == q.b && p.b == q.a) { return false; }
    }
    let dwell = json::member(item,"debounce");
    if dwell {
        let n, ok = json::as_i64(dwell);
        if !ok || n < 1 || n > 24 { return false; }
        sensor.debounce = n;
    }
    sensor.name.append(name);
    s.switches.push(sensor);
    return true;
}

fn read_score(s: machine::Scene&, spec: json::Node&) -> bool {
    if s.goal.link < 0 || s.switches.len == 0 || !fields(spec,"end tolerance events") { return false; }
    let deadline, end_ok = json::as_i64(json::member(spec,"end"));
    let tolerance, tol_ok = json::as_i64(json::member(spec,"tolerance"));
    if !end_ok || deadline < 1 || deadline > 1000000 || !tol_ok || tolerance < 0 || tolerance > deadline {
        return false;
    }
    let list = json::member(spec,"events");
    guard list else { return false; }
    if array_len(list) < 1 || array_len(list) > machine::MAX_SCORE_EVENTS { return false; }
    var last: i64[32] = [-1; 32];
    var prev: i64 = 0;
    var item = list.first;
    while item {
        if !fields(item,"key start stop") { return false; }
        let name = text(item,"key");
        var key: i64 = -1;
        for sensor, i in s.switches { if sensor.name[..] == name { key = i; break; } }
        let start, a = json::as_i64(json::member(item,"start"));
        let stop, b = json::as_i64(json::member(item,"stop"));
        if key < 0 || !a || !b || start < 1 || start < prev || stop <= start || stop > deadline { return false; }
        let index = s.events.len;
        let prior = last[key];
        if prior < 0 {
            s.switches[key].first = index;
        } else {
            if start <= s.events[prior].stop { return false; }
            s.events[prior].next = index;
        }
        s.events.push(machine::ScoreEvent { start:start, stop:stop });
        last[key] = index;
        prev = start;
        item .= item.next;
    }
    s.score_end = deadline;
    s.tolerance = tolerance;
    return true;
}

fn pair_list(s: machine::Scene&, list: json::Node&, avoid: bool) -> bool {
    if array_len(list) < 1 || array_len(list) > machine::MAX_PAIRS { return false; }
    var pairs: machine::ContactPair[..64] = [];
    var item = list.first;
    while item {
        var pair = machine::ContactPair { .. };
        if avoid && fields(item,"pair except max_touches") {
            if !read_pair(s,json::member(item,"pair"),pair) { return false; }
            if json::member(item,"max_touches") {
                let count, valid = json::as_i64(json::member(item,"max_touches"));
                if !valid || count < 1 || count > 1000000 { return false; }
                pair.max_touches = count;
            }
            let allowed = json::member(item,"except");
            guard allowed else { return false; }
            if array_len(allowed) < 1 || array_len(allowed) > machine::MAX_CHECKPOINTS { return false; }
            var entry = allowed.first;
            while entry {
                let name, ok = json::as_string(entry);
                var stage: i64 = -1;
                for c, i in s.checkpoints {
                    if c.name[..] == name { stage = i; break; }
                }
                if !ok || stage < 0 || pair.allowed[stage] { return false; }
                pair.allowed[stage] = true;
                entry .= entry.next;
            }
        } else if !read_pair(s,item,pair) { return false; }
        for p in pairs {
            if (p.a == pair.a && p.b == pair.b) || (p.a == pair.b && p.b == pair.a) { return false; }
        }
        pairs.push(pair);
        item .= item.next;
    }
    if avoid { s.avoid_pairs.append(pairs[..]); } else { s.touch_pairs.append(pairs[..]); }
    return true;
}

fn load(s: machine::Scene&, bytes: const u8[:]) -> const u8[:] {
    if bytes.len > 262144 { return "model_too_large"; }
    var doc: json::Node[>..] = [];
    var decoded: u8[>..] = [];
    let root, err = json::parse(bytes,doc,decoded);
    if err.len > 0 || !fields(root,"version name gravity substeps tolerance_scale eye look bodies drives rays ranges switches score imus wrench_sensors tactile load_limits impulses avoid_pairs touch_pairs checkpoints goal") { return "bad_model"; }
    let version, ok = json::as_i64(json::member(root,"version"));
    if !ok || version != 1 { return "bad_version"; }
    let substeps = json::member(root,"substeps");
    if substeps {
        let count, valid = json::as_i64(substeps);
        if !valid || count < 1 || count > 32 { return "bad_substeps"; }
        s.substeps = count;
    }
    let name = text(root,"name");
    if !identifier(name) { return "bad_name"; }
    s.name.append(name);
    if !number(root,"gravity",-50,0,s.gravity) || !number(root,"tolerance_scale",0.2,1,s.tolerance_scale)
        || !vector(root,"eye",s.eye,false) || !vector(root,"look",s.look,false)
        || length(cross(s.eye-s.look,float3 { 0,1,0 })) < 0.001 { return "bad_environment"; }
    let bodies = json::member(root,"bodies");
    guard bodies else { return "missing_bodies"; }
    if array_len(bodies) < 1 || array_len(bodies) > machine::MAX_BODIES { return "bad_body_count"; }
    var b = bodies.first;
    while b {
        if !add_link(s,b) { return "bad_body"; }
        b .= b.next;
    }
    let drives = json::member(root,"drives");
    if drives {
        if array_len(drives) < 0 || array_len(drives) > machine::MAX_DRIVES { return "bad_drive_count"; }
        var d = drives.first;
        while d {
            if !add_drive(s,d) { return "bad_drive"; }
            d .= d.next;
        }
    }
    let rays = json::member(root,"rays");
    if rays {
        if array_len(rays) < 0 || array_len(rays) > machine::MAX_RAYS { return "bad_ray_count"; }
        var ray = rays.first;
        while ray {
            if !add_ray(s,ray) { return "bad_ray"; }
            ray .= ray.next;
        }
    }
    let ranges = json::member(root,"ranges");
    if ranges {
        if array_len(ranges) < 0 || array_len(ranges) > machine::MAX_RANGES { return "bad_range_count"; }
        var item = ranges.first;
        while item {
            if !add_range(s,item) { return "bad_range"; }
            item .= item.next;
        }
    }
    let switches = json::member(root,"switches");
    if switches {
        if array_len(switches) < 1 || array_len(switches) > machine::MAX_SWITCHES { return "bad_switch_count"; }
        var item = switches.first;
        while item {
            if !add_switch(s,item) { return "bad_switch"; }
            item .= item.next;
        }
    }
    let imus = json::member(root,"imus");
    if imus {
        if array_len(imus) < 0 || array_len(imus) > machine::MAX_IMUS { return "bad_imu_count"; }
        var item = imus.first;
        while item {
            if !add_imu(s,item) { return "bad_imu"; }
            item .= item.next;
        }
    }
    let wrench = json::member(root,"wrench_sensors");
    if wrench {
        if array_len(wrench) < 0 || array_len(wrench) > machine::MAX_WRENCH_SENSORS { return "bad_wrench_count"; }
        var item = wrench.first;
        while item {
            if !add_wrench(s,item) { return "bad_wrench"; }
            item .= item.next;
        }
    }
    let touch = json::member(root,"tactile");
    if touch {
        if array_len(touch) < 1 || array_len(touch) > machine::MAX_BODIES { return "bad_tactile"; }
        var item = touch.first;
        while item {
            let name, valid = json::as_string(item);
            let id = machine::link_index(s,name);
            if !valid || id < 0 || s.links[id].visual_only { return "bad_tactile"; }
            for prior in s.tactile { if prior == id { return "bad_tactile"; } }
            s.tactile.push(id);
            item .= item.next;
        }
    }
    let loads = json::member(root,"load_limits");
    if loads {
        if array_len(loads) < 1 || array_len(loads) > 16 { return "bad_load_limits"; }
        var row = loads.first;
        while row {
            if !fields(row,"link window max_mean") { return "bad_load_limits"; }
            let id = machine::link_index(s,text(row,"link"));
            var instrumented = false;
            for link in s.tactile { if link == id { instrumented = true; break; } }
            for prior in s.load_limits { if prior.link == id { return "bad_load_limits"; } }
            let n, valid = json::as_i64(json::member(row,"window"));
            let force, ok = json::as_f64(json::member(row,"max_mean"));
            if !instrumented || !valid || n < 1 || n > 120 || !ok || !(force >= 0 && force <= 1000000) {
                return "bad_load_limits";
            }
            s.load_limits.push(machine::LoadLimit { id,n,force as f32 });
            row .= row.next;
        }
    }
    let impulses = json::member(root,"impulses");
    if impulses {
        if array_len(impulses) < 0 || array_len(impulses) > machine::MAX_IMPULSES { return "bad_impulse_count"; }
        var event = impulses.first;
        while event {
            if !add_impulse(s,event) { return "bad_impulse"; }
            event .= event.next;
        }
    }
    let goal = json::member(root,"goal");
    if goal {
        if !fields(goal,"link point radius max_speed hold released quat up angle_tolerance max_angular_speed") { return "bad_goal"; }
        var final_goal = machine::Goal { .. };
        let err = read_goal(s,goal,final_goal);
        s.goal = final_goal;
        if err.len > 0 { return err; }
    }
    let score = json::member(root,"score");
    if score && !read_score(s,score) { return "bad_score"; }
    let stages = json::member(root,"checkpoints");
    if stages {
        if s.goal.link < 0 || array_len(stages) < 1 || array_len(stages) > machine::MAX_CHECKPOINTS {
            return "bad_checkpoint_count";
        }
        var stage = stages.first;
        while stage {
            if !add_checkpoint(s,stage) { return "bad_checkpoint"; }
            stage .= stage.next;
        }
        // Resolve only forward references once every checkpoint ID is known.
        var entry = stages.first;
        var index: i64 = 0;
        while entry {
            if json::member(entry,"contact_until") {
                if s.checkpoints[index].contacts.len == 0 { return "bad_checkpoint"; }
                let stop = text(entry,"contact_until");
                var last: i64 = -1;
                for c, j in s.checkpoints {
                    if j > index && c.name[..] == stop { last = j; }
                }
                if last < 0 { return "bad_checkpoint"; }
                s.checkpoints[index].contact_until = last;
            }
            entry .= entry.next;
            index += 1;
        }
    }
    // Resolve pair exceptions only after every checkpoint ID is known.
    let avoid_pairs = json::member(root,"avoid_pairs");
    if avoid_pairs && !pair_list(s,avoid_pairs,true) { return "bad_avoid_pairs"; }
    let touch_pairs = json::member(root,"touch_pairs");
    if touch_pairs && !pair_list(s,touch_pairs,false) { return "bad_touch_pairs"; }
    return "";
}
