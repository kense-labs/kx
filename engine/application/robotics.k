// All transforms and contact measurements come from the same Box3D world.
// Control values persist until the next action. One tick always advances 1/120 s.
namespace robotics;

import vec;
import math;
import physics;
import engine.domain.acceptance;
import engine.domain.machine;

struct Tracking {
    offset: float3 = float3 { 0,0,0 },
    turn: float3 = float3 { 0,0,0 },
    speed: f32 = 0,
    angle: f32 = -1,
    spin: f32 = -1,
    cost: f32 = 1e30,
}

struct Progress {
    held: i64 = 0,
    completed_at: i64 = -1,
    closest: Tracking = Tracking { .. },
    contact_lost_at: i64 = -1,
    forbidden_contact_at: i64 = -1,
}

struct ImuSample {
    velocity: float3 = float3 { 0,0,0 },
    omega: float3 = float3 { 0,0,0 },
    gyro: float3 = float3 { 0,0,0 },
    specific_force: float3 = float3 { 0,0,0 },
}

struct TorqueBasis {
    x: float3 = float3 { 0,0,0 },
    y: float3 = float3 { 0,0,0 },
    z: float3 = float3 { 0,0,0 },
}

let CONTACT_TOLERANCE: f32 = 0.0001;

// Convex proxies in body coordinates, including each compound part's local
// transform. These point ranges stay valid for the lifetime of this world.
struct Proxy {
    first: i64,
    end: i64,
    radius: f32,
    extent: f32,
}

struct PairStats {
    first_at: i64 = -1,
    last_at: i64 = -1,
    ticks: i64 = 0,
    streak: i64 = 0,
    longest: i64 = 0,
}

struct LoadStats {
    mean: f32 = 0,
    peak_mean: f32 = 0,
    peak_at: i64 = -1,
    violation_at: i64 = -1,
}

struct LoadWindow {
    values: f32[120] = [0.0; 120],
    total: f64 = 0,
}

struct PairAudit {
    loads: LoadStats[16] = [LoadStats { .. }; 16],
    violation_at: i64 = -1,
    pair: i64 = -1,
    touches: PairStats[64] = [PairStats { .. }; 64],
}

struct ContactCount {
    active: bool = false,
    total: i64 = 0,
}

struct SwitchState {
    down: bool = false,
    count: i64 = 0,
    pressed_at: i64 = -1,
    released_at: i64 = -1,
    pending: i64 = 0,
    next: i64 = -1,
}

struct Timing {
    matched: i64 = 0,
    wrong: i64 = 0,
    extra: i64 = 0,
    down: i64 = 0,
    success: bool = false,
}

struct DelayLine {
    history: f32[machine::MAX_DELAY] = [0.0; machine::MAX_DELAY],
    applied: f32 = 0,
    held: bool = false,
}

root struct Simulation {
    world: physics::World = physics::World { 0 },
    bodies: physics::Body[>..] = [],
    shapes: physics::Shape[>..] = [],
    proxies: Proxy[>..] = [],
    vertices: float3[>..] = [],
    joints: physics::Joint[>..] = [],
    targets: f32[>..] = [],
    delays: DelayLine[>..] = [],
    efforts: f64[>..] = [],
    imus: ImuSample[>..] = [],
    switches: SwitchState[>..] = [],
    timing: Timing = Timing { .. },
    pose_held: i64 = 0,
    initial_axes: TorqueBasis[>..] = [],
    tick: i64 = 0,
    impulses_applied: i64 = 0,
    triggered_at: i64[>..] = [],
    applied_at: i64[>..] = [],
    passed: i64 = 0,
    progress: Progress[>..] = [],
    audit: PairAudit = PairAudit { .. },
    pair_counts: ContactCount[>..] = [],
    loads: LoadWindow[>..] = [],
    held: i64 = 0,
    // Goal completion is latched. A later action can still move the object away.
    completed_at: i64 = -1,
}

fn close(sim: Simulation&) {
    if sim.world.id != 0 { physics::destroy(sim.world); }
    sim.world = physics::World { 0 };
    sim.bodies.clear();
    sim.shapes.clear();
    sim.proxies.clear();
    sim.vertices.clear();
    sim.joints.clear();
    sim.targets.clear();
    sim.delays.clear();
    sim.efforts.clear();
    sim.imus.clear();
    sim.switches.clear();
    sim.timing = Timing { .. };
    sim.pose_held = 0;
    sim.initial_axes.clear();
    sim.tick = 0;
    sim.impulses_applied = 0;
    sim.triggered_at.clear();
    sim.applied_at.clear();
    sim.passed = 0;
    sim.progress.clear();
    sim.audit = PairAudit { .. };
    sim.pair_counts.clear();
    sim.loads.clear();
    sim.held = 0;
    sim.completed_at = -1;
}

fn rotation(q: float4) -> physics::Quat {
    return physics::Quat { q.x,q.y,q.z,q.w };
}

fn geometry_frame(g: const machine::Geometry&) -> physics::Transform {
    return physics::Transform { g.pos, rotation(g.quat) };
}

fn local_axis(link: const machine::Link&, axis: float3) -> float3 {
    return physics::inv_rotate(rotation(link.quat),axis);
}

fn add_geometry(b: physics::Body, link: const machine::Link&, g: const machine::Geometry&, hull: physics::Hull&) -> physics::Shape {
    var def = physics::ShapeDef {
        material: physics::SurfaceMaterial { friction: link.friction }, density: link.density,
    };
    // A fixed-speed conveyor belongs to the environment. Its material
    // velocity cannot be overwritten by a policy-controlled belt drive.
    if link.fixed_surface { def.material.tangent_velocity = link.surface_velocity; }
    // Printed targets participate in optical queries but cannot support a load.
    // Default query filters see both layers. Solid bodies collide only with layer 1.
    def.filter.category_bits = if link.visual_only { 2 } else { 1 };
    def.filter.mask_bits = def.filter.category_bits;
    if g.kind == machine::BALL {
        return physics::create_sphere_shape(b,def,physics::Sphere { center: g.pos, radius: g.half.x });
    }
    if g.kind == machine::CYLINDER {
        // One 32-sided unit hull per world build. Box3D copies the transformed
        // hull into each shape. Compensate for the inscribed polygon's area.
        // The locked Box3D version treats yOffset as the lower cap.
        if hull.id == 0 { hull = physics::create_cylinder_hull(2.0,1.0,-1.0,32); }
        if hull.id == 0 { return physics::Shape { 0 }; }
        def.density *= 1.0064545428;
        return physics::create_transformed_hull_shape(b,def,hull,geometry_frame(g),g.half);
    }
    return physics::create_box_shape(b,def,g.half,geometry_frame(g));
}

fn cache_proxy(sim: Simulation&, shape: physics::Shape, sphere: bool) -> bool {
    let first = sim.vertices.len;
    var radius: f32 = 0;
    if sphere {
        let ball = physics::sphere(shape);
        sim.vertices.push(ball.center);
        radius = ball.radius;
    } else {
        // Query the actual hull, including Box3D's inscribed cylinder.
        let hull = physics::hull(shape);
        if hull.id == 0 { return false; }
        defer { physics::destroy(hull); }
        let points = physics::vertices(hull);
        if points.len == 0 || points.len > 128 { return false; }
        sim.vertices.append(points[..]);
    }
    physics::set_user_data(shape, sim.proxies.len as u64);
    var extent: f32 = 0;
    for i in first..sim.vertices.len { extent = max(extent,length(sim.vertices[i])); }
    sim.proxies.push(Proxy { first, sim.vertices.len, radius, extent+radius });
    return true;
}

fn set_inertia(b: physics::Body, m: const machine::Inertial&) {
    let d = m.diagonal;
    let p = m.products;
    physics::set_mass_data(b,physics::MassData {
        mass: m.mass, center: m.center, inertia: physics::Mat3 {
            float3 { d.x,p.x,p.y }, float3 { p.x,d.y,p.z }, float3 { p.y,p.z,d.z },
        },
    });
}

// Box3D's prismatic and revolute joint frames use +X and +Z respectively.
fn alignment(axis: float3, slide: bool) -> physics::Quat {
    let initial = if slide { float3 { 1, 0, 0 } } else { float3 { 0, 0, 1 } };
    let v = cross(initial, axis);
    let c = dot(initial, axis);
    if c < -0.999999 { return physics::Quat { 0, 1, 0, 0 }; }
    return physics::normalize(physics::Quat { v.x, v.y, v.z, 1.0 + c });
}

fn install_joint(sim: const Simulation&, d: const machine::Drive&) -> physics::Joint {
    let frame = physics::Transform { p: d.anchor, q: alignment(d.axis, d.kind == machine::SLIDE) };
    var base = physics::joint_def(sim.bodies[d.a], sim.bodies[d.b], frame);
    base.constraint_hertz = d.constraint_hz;
    if d.kind == machine::WELD {
        return physics::create_weld_joint(sim.world, physics::WeldJointDef { base: base }).joint;
    }
    if d.kind == machine::SLIDE {
        return physics::create_prismatic_joint(sim.world, physics::PrismaticJointDef {
            base: base, enable_limit: true, lower_translation: d.low, upper_translation: d.high,
            enable_motor: d.effort > 0, max_motor_force: d.effort as f32,
        }).joint;
    }
    return physics::create_revolute_joint(sim.world, physics::RevoluteJointDef {
        base: base, enable_limit: d.kind == machine::HINGE,
        lower_angle: if d.kind == machine::HINGE { d.low } else { 0.0 },
        upper_angle: if d.kind == machine::HINGE { d.high } else { 0.0 },
        enable_motor: d.effort > 0, max_motor_torque: d.effort as f32,
    }).joint;
}

// Box3D derives linear slop and broad-phase margins from a process-wide
// length scale. The CLI hosts one model and selects it before the first
// physics call. Never change it when resetting or planning another rollout.
// World inputs, material values and all KX observations remain in SI units.
fn configure_tolerances(scene: const machine::Scene&) {
    physics::set_length_units_per_meter(scene.tolerance_scale);
}

fn reset(sim: Simulation&, scene: const machine::Scene&) -> bool {
    if physics::length_units_per_meter() != scene.tolerance_scale { return false; }
    close(sim);
    sim.world = physics::create_world(physics::WorldDef {
        gravity: float3 { 0.0, scene.gravity, 0.0 }, workers: 1, enable_sleep: false,
    });
    if sim.world.id == 0 { return false; }
    sim.progress.resize(scene.checkpoints.len,Progress { .. });
    for sensor in scene.switches { sim.switches.push(SwitchState { next:sensor.first }); }
    sim.pair_counts.resize(scene.avoid_pairs.len,ContactCount { .. });
    if scene.impulse_pairs.len > 0 {
        sim.triggered_at.resize(scene.impulse_pairs.len,-1);
        sim.applied_at.resize(scene.impulses.len,-1);
    }
    var hull = physics::Hull { 0 };
    defer { if hull.id != 0 { physics::destroy(hull); } }
    // A recycled, resting contact retains the old surface velocity. A belt
    // has to recompute it even when a stationary package has not moved.
    var conveyor: bool[128] = [false; 128];
    for d in scene.drives { if d.kind == machine::BELT { conveyor[d.a] = true; } }
    for link, i in scene.links {
        let round = link.count == 1 && scene.shapes[link.first].kind != machine::BOX;
        let b = physics::create_body(sim.world, physics::BodyDef {
            body_type: if link.dynamic { physics::DYNAMIC } else { physics::STATIC }, position: link.pos,
            rotation: rotation(link.quat), allow_fast_rotation: round,
            linear_damping: link.linear_damping, angular_damping: link.angular_damping,
            enable_contact_recycling: link.contact_recycling && !conveyor[i], user_data: (i + 1) as u64,
        });
        if b.id == 0 { close(sim); return false; }
        for k in link.count {
            let shape = add_geometry(b,link,scene.shapes[link.first+k],hull);
            if shape.id == 0 || !cache_proxy(sim,shape,scene.shapes[link.first+k].kind == machine::BALL) {
                close(sim);
                return false;
            }
            sim.shapes.push(shape);
        }
        if link.inertial.mass > 0 { set_inertia(b,link.inertial); }
        sim.bodies.push(b);
    }
    for d in scene.drives {
        if machine::tracks_applied(d) && sim.delays.len == 0 {
            sim.delays.resize(scene.drives.len,DelayLine { .. });
        }
        var j = physics::Joint { 0 };
        if d.kind <= machine::SPIN || d.kind == machine::WELD {
            j = install_joint(sim, d);
            if j.id == 0 { close(sim); return false; }
        }
        sim.joints.push(j);
        sim.targets.push(0.0);
        sim.efforts.push(-1.0);
    }
    sim.loads.resize(scene.load_limits.len,LoadWindow { .. });
    sim.initial_axes.resize(scene.wrench_sensors.len,TorqueBasis { .. });
    for mount in scene.imus {
        let body = sim.bodies[mount.link];
        sim.imus.push(ImuSample {
            velocity:physics::linear_velocity(body), omega:physics::angular_velocity(body),
        });
    }
    inspect_pairs(sim,scene);
    return true;
}

fn apart(a: physics::AABB, b: physics::AABB, e: f32) -> bool {
    return a.lower.x > b.upper.x+e || b.lower.x > a.upper.x+e ||
           a.lower.y > b.upper.y+e || b.lower.y > a.upper.y+e ||
           a.lower.z > b.upper.z+e || b.lower.z > a.upper.z+e;
}

// A degenerate GJK simplex can report zero even for disjoint hulls.
// A single separating direction is proof of separation. Failure to find
// one on this axis says nothing; keep the original distance test then.
fn separated(sim: const Simulation&, a: Proxy, b: Proxy, ta: physics::Transform,
             tb: physics::Transform, axis: float3, margin: f32) -> bool {
    if length_sq(axis) < 1e-12 { return false; }
    let n = normalize(axis);
    let na = physics::inv_rotate(ta.q,n);
    let nb = physics::inv_rotate(tb.q,n);
    var high = dot(sim.vertices[a.first],na);
    var low = dot(sim.vertices[b.first],nb);
    for i in (a.first+1)..a.end { high = max(high,dot(sim.vertices[i],na)); }
    for j in (b.first+1)..b.end { low = min(low,dot(sim.vertices[j],nb)); }
    return dot(tb.p-ta.p,n) + low - high > a.radius + b.radius + margin;
}

// Always order the pair the same way so both bodies agree, including at
// the numerical tolerance boundary.
fn surfaces_meet(sim: const Simulation&, i: i64, j: i64) -> bool {
    let left = min(i,j);
    let right = max(i,j);
    let a = sim.proxies[left];
    let b = sim.proxies[right];
    // The parent bodies' boxes may intersect while these two child shapes
    // are far apart. Guard only the rejection tests for f32 roundoff.
    let box_a = physics::aabb(sim.shapes[left]);
    let box_b = physics::aabb(sim.shapes[right]);
    let margin = CONTACT_TOLERANCE + 0.00001 * (1.0+a.extent+b.extent);
    if apart(box_a,box_b,margin) { return false; }
    let ta = physics::transform(physics::body(sim.shapes[left]));
    let tb = physics::transform(physics::body(sim.shapes[right]));
    let gap = physics::shape_distance(sim.vertices[a.first..a.end],a.radius,
                                      sim.vertices[b.first..b.end],b.radius,physics::inv_mul(ta,tb),true);
    if !(gap.distance <= CONTACT_TOLERANCE) { return false; }
    let axis = (box_b.lower-box_a.lower) + (box_b.upper-box_a.upper);
    return !separated(sim,a,b,ta,tb,axis,margin);
}

// Unlike general contact telemetry, a named pair can also be tested at
// tick zero, before the solver has built its first contact manifolds.
fn pair_hit(sim: const Simulation&, scene: const machine::Scene&, p: machine::ContactPair) -> bool {
    let a = physics::aabb(sim.bodies[p.a]);
    let b = physics::aabb(sim.bodies[p.b]);
    if apart(a,b,CONTACT_TOLERANCE) { return false; }
    for d, i in scene.drives {
        if sim.joints[i].id == 0 { continue; }
        if (p.a == d.a && p.b == d.b) || (p.a == d.b && p.b == d.a) { return false; }
    }
    let left = scene.links[p.a];
    let right = scene.links[p.b];
    for i in left.count {
        for j in right.count {
            if surfaces_meet(sim,left.first+i,right.first+j) { return true; }
        }
    }
    return false;
}

// Count consecutive samples of the opposite state. The edge belongs to
// the confirming tick, even inside a long action. Never sample at tick 0.
fn sample_switches(sim: Simulation&, scene: const machine::Scene&) {
    for sensor, i in scene.switches {
        let hit = pair_hit(sim,scene,sensor.pair);
        var state = sim.switches[i];
        let pending, edge = acceptance::debounce(state.pending,sensor.debounce,hit,state.down);
        state.pending = pending;
        if edge {
            state.down = hit;
            if hit {
                state.count += 1;
                state.pressed_at = sim.tick;
                sim.timing.down += 1;
                if scene.events.len > 0 && state.next < 0 { sim.timing.extra += 1; }
            } else {
                state.released_at = sim.tick;
                sim.timing.down -= 1;
                if state.next >= 0 {
                    let expected = scene.events[state.next];
                    // Consume each played note once, even on a timing error.
                    if acceptance::on_time(state.pressed_at,sim.tick,expected.start,expected.stop,
                                           scene.tolerance,scene.score_end) {
                        sim.timing.matched += 1;
                    } else {
                        sim.timing.wrong += 1;
                    }
                    state.next = expected.next;
                }
            }
        }
        sim.switches[i] = state;
    }
    if scene.events.len > 0 {
        sim.timing.success = acceptance::complete(sim.tick,scene.score_end,sim.timing.matched,
                                                  scene.events.len,sim.timing.extra,sim.timing.down);
    }
}

fn inspect_pairs(sim: Simulation&, scene: const machine::Scene&) {
    for p, i in scene.impulse_pairs {
        if sim.triggered_at[i] < 0 && pair_hit(sim,scene,p) { sim.triggered_at[i] = sim.tick; }
    }
    if sim.audit.violation_at < 0 {
        for p, i in scene.avoid_pairs {
            // Check before evaluate_task consumes this tick. The initial
            // pose and the final goal have no active checkpoint exception.
            let allowed = sim.tick > 0 && sim.passed < scene.checkpoints.len && p.allowed[sim.passed];
            if allowed && p.max_touches == 0 { continue; }
            let hit = pair_hit(sim,scene,p);
            if p.max_touches > 0 {
                // Count each onset exactly once, even when a contact spans
                // several checkpoints or commands. Separation rearms it.
                if hit && !sim.pair_counts[i].active { sim.pair_counts[i].total += 1; }
                sim.pair_counts[i].active = hit;
                if allowed && sim.pair_counts[i].total <= p.max_touches { continue; }
            }
            if !hit { continue; }
            sim.audit.violation_at = sim.tick;
            sim.audit.pair = i;
            break;
        }
    }
    for p, i in scene.touch_pairs {
        var stats = sim.audit.touches[i];
        if pair_hit(sim,scene,p) {
            if stats.first_at < 0 { stats.first_at = sim.tick; }
            stats.last_at = sim.tick;
            // Initial overlap has a timestamp, but no elapsed physical time.
            if sim.tick > 0 {
                stats.ticks += 1;
                stats.streak += 1;
                stats.longest = max(stats.longest,stats.streak);
            }
        } else { stats.streak = 0; }
        sim.audit.touches[i] = stats;
    }
}

// The solver's manifolds can still describe the previous configuration.
// Query neighbours at the end of the tick, including newly arrived shapes.
// Use the same collision exclusions as the machine's Box3D joints.
fn contacts(sim: const Simulation&, scene: const machine::Scene&, id: i64) -> i64[..128] {
    var result: i64[..128] = [];
    if sim.tick == 0 || scene.links[id].visual_only { return result; }
    let link = scene.links[id];
    var skip: bool[128] = [false; 128];
    var found: bool[128] = [false; 128];
    skip[id] = true;
    for d, i in scene.drives {
        if sim.joints[i].id == 0 { continue; }
        if d.a == id { skip[d.b] = true; }
        if d.b == id { skip[d.a] = true; }
    }
    var box = physics::aabb(sim.bodies[id]);
    let margin = float3 { CONTACT_TOLERANCE, CONTACT_TOLERANCE, CONTACT_TOLERANCE };
    box.lower -= margin;
    box.upper += margin;
    var shapes: physics::Shape[256] = [physics::Shape { 0 }; 256];
    let n = physics::overlap_aabb_into(sim.world,box,physics::QueryFilter { .. },shapes[..]);
    for i in n {
        let shape = shapes[i];
        let other = (physics::user_data(physics::body(shape)) as i64)-1;
        if skip[other] || found[other] || scene.links[other].visual_only || (!link.dynamic && !scene.links[other].dynamic) { continue; }
        let index = physics::user_data(shape) as i64;
        for k in link.count {
            if surfaces_meet(sim,link.first+k,index) {
                found[other] = true;
                break;
            }
        }
    }
    // Keep the wire format independent of the broad-phase tree traversal.
    for i in scene.links.len { if found[i] { result.push(i); } }
    return result;
}

// A newly arrived pair may have no solved impulse yet. Report geometry
// separately from compressive load over the final solver substep.
fn touch(sim: const Simulation&, scene: const machine::Scene&, id: i64) -> bool, f32 {
    let hits = contacts(sim,scene,id);
    if hits.len == 0 { return false, 0.0; }
    var impulse: f32 = 0;
    for m in physics::contacts(sim.bodies[id]) {
        let a = physics::user_data(m.shape_a) as i64;
        let b = physics::user_data(m.shape_b) as i64;
        if !surfaces_meet(sim,a,b) { continue; }
        for k in m.point_count {
            impulse += max(0.0,m.points[k].normal_impulse);
        }
    }
    return true, impulse*(machine::HZ*scene.substeps);
}

// Check a rolling mean of solved tactile loads, independent of command length.
// Before a full window has elapsed, earlier (pre-start) samples are zero.
fn inspect_loads(sim: Simulation&, scene: const machine::Scene&) {
    for limit, i in scene.load_limits {
        let _, force = touch(sim,scene,limit.link);
        let k = (sim.tick-1) % limit.window;
        let old = sim.loads[i].values[k];
        sim.loads[i].values[k] = force;
        sim.loads[i].total += (force as f64) - old;
        var stats = sim.audit.loads[i];
        stats.mean = max(0.0,(sim.loads[i].total / limit.window) as f32);
        if stats.mean > stats.peak_mean {
            stats.peak_mean = stats.mean;
            stats.peak_at = sim.tick;
        }
        if stats.mean > limit.max_mean && stats.violation_at < 0 {
            stats.violation_at = sim.tick;
            if sim.audit.violation_at < 0 { sim.audit.violation_at = sim.tick; }
        }
        sim.audit.loads[i] = stats;
    }
}

// b3SolveRevoluteJoint uses the shortest relative rotation for the final
// two bending constraints. The getter uses unflipped start-of-tick frames.
fn revolute_axes(sim: const Simulation&, d: const machine::Drive&, joint: physics::Joint, final_frame: bool) -> TorqueBasis {
    let a = physics::mul(physics::transform(sim.bodies[d.a]).q,physics::local_frame_a(joint).q);
    let b = physics::mul(physics::transform(sim.bodies[d.b]).q,physics::local_frame_b(joint).q);
    let r = physics::mul(physics::conjugate(a),b);
    let half = if final_frame && r.w < 0 { -0.5 } else { 0.5 };
    return TorqueBasis {
        x:physics::rotate(a,float3 { r.w,r.z,-r.y }) * half,
        y:physics::rotate(a,float3 { -r.z,r.w,r.x }) * half,
        z:physics::rotate(a,float3 { 0,0,1 }),
    };
}

// Constraint impulses divided by the final substep duration. The force acts
// on b at its joint anchor; torque is the couple at that same point.
fn wrench(sim: const Simulation&, scene: const machine::Scene&, index: i64) -> bool, float3, float3 {
    let mount = scene.wrench_sensors[index];
    let joint = sim.joints[mount.drive];
    if sim.tick == 0 || joint.id == 0 {
        return false, float3 { 0,0,0 }, float3 { 0,0,0 };
    }
    let d = scene.drives[mount.drive];
    var force = physics::constraint_force(joint);
    var torque = physics::constraint_torque(joint);
    // Adapt the pinned k-physics 0.8.5 Box3D getters to the actual impulses
    // applied by its joint solvers. Weld and suction already use world axes.
    if d.kind == machine::HINGE || d.kind == machine::SPIN {
        // b3GetRevoluteJointTorque adds the axial impulse along BOTH
        // the original and updated axes. Recover the three coefficients
        // in the getter basis, then use the solver's final basis instead.
        let start = sim.initial_axes[index];
        let end = revolute_axes(sim,d,joint,true);
        let twice = start.z + end.z;
        let det = dot(start.x,cross(start.y,twice));
        if abs(det) < 1e-6 { return false, float3 { 0,0,0 }, float3 { 0,0,0 }; }
        let x = dot(torque,cross(start.y,twice)) / det;
        let y = dot(torque,cross(twice,start.x)) / det;
        let z = dot(torque,cross(start.x,start.y)) / det;
        torque = end.x*x + end.y*y + start.z*z;
    } else if d.kind == machine::SLIDE {
        let frame = physics::mul(physics::transform(sim.bodies[d.a]).q,physics::local_frame_a(joint).q);
        // b3GetPrismaticJointForce packs (Y, Z, X) in joint coordinates,
        // adding both nonnegative stop impulses. The solver subtracts the
        // upper one. The two stop regions are disjoint quarter intervals.
        let packed = physics::inv_rotate(frame,force);
        let slide = physics::PrismaticJoint { joint };
        let axial = if physics::translation(slide) > (d.low+d.high)*0.5 {
            2.0*physics::motor_force(slide)-packed.z
        } else { packed.z };
        force = physics::rotate(frame,float3 { axial, packed.x, packed.y });
        // The solver stores the angular impulse in world coordinates,
        // but b3GetPrismaticJointTorque applies the joint rotation again.
        torque = physics::inv_rotate(frame,torque);
    }
    let orientation = physics::mul(physics::transform(sim.bodies[d.b]).q,rotation(mount.quat));
    return true, physics::inv_rotate(orientation,force), physics::inv_rotate(orientation,torque);
}

fn touching(sim: const Simulation&, scene: const machine::Scene&, a: i64, b: i64) -> bool {
    for id in contacts(sim,scene,a) {
        if id == b { return true; }
    }
    return false;
}

// Box3D's limit setters retain the cached motor impulse. Clear it on
// reductions only, before a warm start could apply the old, larger impulse.
fn apply_efforts(sim: Simulation&, scene: const machine::Scene&, step: const machine::Step&) {
    for d, i in scene.drives {
        if step.efforts[i] < 0 { continue; }
        let limit = step.efforts[i] as f32;
        let old = if sim.efforts[i] < 0 { d.effort as f32 } else { sim.efforts[i] as f32 };
        sim.efforts[i] = step.efforts[i];
        if old == limit { continue; }
        if d.kind == machine::SLIDE {
            let j = physics::PrismaticJoint { sim.joints[i] };
            if limit < old { physics::enable_motor(j,false); physics::enable_motor(j,true); }
            physics::set_max_motor_force(j,limit);
        } else if d.kind == machine::HINGE {
            let j = physics::RevoluteJoint { sim.joints[i] };
            if limit < old { physics::enable_motor(j,false); physics::enable_motor(j,true); }
            physics::set_max_motor_torque(j,limit);
        }
    }
}

fn actuate(sim: Simulation&, scene: const machine::Scene&, d: const machine::Drive&, i: i64) {
    // A zero-effort passive joint keeps its limits but has no motor.
    if d.effort == 0 { return; }
    var target = sim.targets[i];
    if d.delay_ticks > 0 {
        // One sample per physical tick, even across long actions. Read the
        // N-tick-old request before replacing it with the held input.
        let slot = sim.tick % d.delay_ticks;
        target = sim.delays[i].history[slot];
        sim.delays[i].history[slot] = sim.targets[i];
    }
    // The requested value stays visible at the port. A slipped reference
    // changes the physical set point even during an otherwise idle hold.
    if d.shift_tick >= 0 && sim.tick >= d.shift_tick {
        target = clamp(target + d.shift_offset,d.low,d.high);
    }
    if machine::tracks_applied(d) {
        // Freeze only the setpoint. The queue keeps sampling requests and
        // the motor still responds to the joint's actual position and load.
        if d.hold_tick >= 0 {
            let held = sim.tick >= d.hold_tick && sim.tick < d.hold_end;
            sim.delays[i].held = held;
            if held { target = sim.delays[i].applied; }
        }
        sim.delays[i].applied = target;
    }
    let joint = sim.joints[i];
    if d.kind == machine::HINGE || d.kind == machine::SPIN {
        let j = physics::RevoluteJoint { joint };
        let speed = if d.kind == machine::SPIN { target } else { clamp((target - physics::angle(j)) * 12.0, -d.rate, d.rate) };
        physics::set_motor_speed(j, speed);
    } else if d.kind == machine::SLIDE {
        let j = physics::PrismaticJoint { joint };
        physics::set_motor_speed(j, clamp((target - physics::translation(j)) * 12.0, -d.rate, d.rate));
    } else if d.kind == machine::THRUST {
        let body = sim.bodies[d.a];
        let force = physics::world_vector(body, d.axis) * float3 { target, target, target };
        physics::apply_force(body, force, physics::world_point(body, d.anchor), true);
    } else if d.kind == machine::BELT {
        let link = scene.links[d.a];
        for k in link.count {
            let shape = sim.shapes[link.first+k];
            var mat = physics::surface_material(shape);
            mat.tangent_velocity = d.axis * target;
            physics::set_surface_material(shape, mat);
        }
    } else if d.kind == machine::SUCTION {
        // This simplified vacuum cup must physically contact its payload before attachment.
        if target == 0.0 && joint.id != 0 {
            physics::destroy(joint, true);
            sim.joints[i] = physics::Joint { 0 };
        } else if target == 1.0 && joint.id == 0 && touching(sim,scene,d.a,d.b) {
            var base = physics::joint_def(sim.bodies[d.a], sim.bodies[d.b], physics::position(sim.bodies[d.a]));
            base.constraint_hertz = d.constraint_hz;
            sim.joints[i] = physics::create_weld_joint(sim.world, physics::WeldJointDef { base: base }).joint;
        }
    }
}

fn goal_offset(sim: const Simulation&, g: const machine::Goal&) -> float3 {
    return physics::position(sim.bodies[g.link]) - g.point;
}

fn goal_speed(sim: const Simulation&, g: const machine::Goal&) -> f32 {
    return length(origin_velocity(sim.bodies[g.link]));
}

fn distance_to_goal(sim: const Simulation&, g: const machine::Goal&) -> f32 {
    return length(goal_offset(sim,g));
}

// A compound's body origin can be offset from its centre of mass. The
// position, velocity observation and goal speed gate refer to the same point.
fn origin_velocity(b: physics::Body) -> float3 {
    return physics::world_point_velocity(b,physics::position(b));
}

struct Rotation {
    radians: f32 = 0,
    vector: float3 = float3 {0,0,0},
}

// The shortest rotation to the target is invariant to the sign chosen for
// either quaternion. atan2 retains accuracy near zero where acos loses it.
fn rotation_error(sim: const Simulation&, g: const machine::Goal&) -> Rotation {
    let q = physics::transform(sim.bodies[g.link]).q;
    if length_sq(g.up) > 0 {
        // Map the requested direction to the actual one, matching the sign
        // of q * conjugate(goal). Twist around this axis has zero cost.
        let current = physics::rotate(q,float3 { 0,1,0 });
        let axis = cross(g.up,current);
        let sine = length(axis);
        let cosine = dot(current,g.up);
        let angle = atan2(sine,cosine);
        if sine >= 1e-7 { return Rotation { angle, axis * (angle/sine) }; }
        if cosine >= 0 { return Rotation { .. }; }
        // The antipodal case has no unique shortest arc.
        let basis = if abs(g.up.x) < 0.8 { float3 { 1,0,0 } } else { float3 { 0,0,1 } };
        return Rotation { angle, normalize(cross(g.up,basis)) * angle };
    }
    let r = physics::mul(q,physics::Quat { -g.quat.x,-g.quat.y,-g.quat.z,g.quat.w });
    let axis = float3 {r.x,r.y,r.z};
    let norm = length(axis);
    // A float32 quaternion multiplied by its own conjugate can leave
    // sub-ulp products. Keep the scalar angle for gates and reporting so
    // remeasuring the scaled axis cannot round a half turn above pi.
    if norm < 1e-7 { return Rotation { .. }; }
    let angle = min(3.141592653589793,2.0*atan2(norm,abs(r.w)));
    // At exactly half a turn choose the same axis for q and -q.
    let reverse = r.w < 0 || (r.w == 0 && (r.x < 0 || (r.x == 0 && (r.y < 0 || (r.y == 0 && r.z < 0)))));
    return Rotation { radians:angle, vector:axis * (if reverse { -angle/norm } else { angle/norm }) };
}

fn spin_rate(sim: const Simulation&, g: const machine::Goal&) -> f32 {
    return length(physics::angular_velocity(sim.bodies[g.link]));
}

// A displacement of one position tolerance and a rotation of one angular
// tolerance carry equal cost. Gates below always use the original SI values.
fn turn_scale(g: const machine::Goal&) -> f32 {
    return clamp(g.radius/max(0.001,g.angle_tolerance),0.01,100.0);
}

fn tracking(sim: const Simulation&, g: const machine::Goal&) -> Tracking {
    var t = Tracking { offset:goal_offset(sim,g), speed:goal_speed(sim,g) };
    let penalty = 0.2*max(0.0,t.speed-g.max_speed);
    t.cost = dot(t.offset,t.offset)+penalty*penalty;
    if g.angle_tolerance >= 0 {
        let r = rotation_error(sim,g);
        t.angle = r.radians;
        t.turn = r.vector*turn_scale(g);
        t.cost += dot(t.turn,t.turn);
    }
    if g.max_angular_speed >= 0 {
        t.spin = spin_rate(sim,g);
        let excess = 0.2*max(0.0,t.spin-g.max_angular_speed);
        t.cost += excess*excess;
    }
    return t;
}

fn qualifies(sim: const Simulation&, scene: const machine::Scene&, goal: const machine::Goal&) -> bool {
    if !(distance_to_goal(sim,goal) <= goal.radius && goal_speed(sim,goal) <= goal.max_speed) { return false; }
    if goal.angle_tolerance >= 0 && !(rotation_error(sim,goal).radians <= goal.angle_tolerance) { return false; }
    if goal.max_angular_speed >= 0 && !(spin_rate(sim,goal) <= goal.max_angular_speed) { return false; }
    if goal.released {
        for d, i in scene.drives {
            if d.kind == machine::SUCTION && d.b == goal.link && sim.joints[i].id != 0 { return false; }
        }
    }
    return true;
}

// A required contact can be missing while a forbidden one is already
// present. Check both against the same end-of-tick geometry.
fn contact_set(sim: const Simulation&, scene: const machine::Scene&, c: const machine::Checkpoint&) -> bool, bool {
    if c.contacts.len == 0 && c.avoid_contact.len == 0 { return true, false; }
    var found: bool[16] = [false; 16];
    var matched = true;
    var forbidden = false;
    for id in contacts(sim,scene,c.goal.link) {
        for link in c.avoid_contact { if link == id { forbidden = true; break; } }
        var expected = false;
        for link, i in c.contacts {
            if link == id { found[i] = true; expected = true; break; }
        }
        if c.exclusive && !expected { matched = false; }
    }
    for i in c.contacts.len { if !found[i] { return false, forbidden; } }
    return matched, forbidden;
}

fn stage_conditions(sim: const Simulation&, scene: const machine::Scene&, c: const machine::Checkpoint&) -> bool, bool {
    let ready = qualifies(sim,scene,c.goal) && (c.attached < 0 || sim.joints[c.attached].id != 0);
    if !ready && c.avoid_contact.len == 0 { return false, false; }
    let matched, forbidden = contact_set(sim,scene,c);
    return ready && matched && !forbidden, forbidden;
}

fn satisfied(sim: const Simulation&, scene: const machine::Scene&, c: const machine::Checkpoint&) -> bool {
    let hit, _ = stage_conditions(sim,scene,c);
    return hit;
}

// A lost grasp cannot be hidden by restoring it before the next observation.
// Evaluate after every physical tick through the destination's final hold.
fn continuous_contact(sim: Simulation&, scene: const machine::Scene&) -> bool {
    var valid = true;
    for i in sim.passed {
        let c = scene.checkpoints[i];
        if c.contact_until < sim.passed { continue; }
        if sim.progress[i].contact_lost_at < 0 {
            let matched, _ = contact_set(sim,scene,c);
            if !matched { sim.progress[i].contact_lost_at = sim.tick; }
        }
        if sim.progress[i].contact_lost_at >= 0 { valid = false; }
    }
    return valid;
}

// Consume at most one stage per physical tick. Future or simultaneous hits
// cannot count in advance. Completed timestamps survive a later departure.
fn evaluate_task(sim: Simulation&, scene: const machine::Scene&) {
    let g = scene.goal;
    if g.link < 0 { return; }
    if sim.passed < scene.checkpoints.len {
        let i = sim.passed;
        let c = scene.checkpoints[i];
        // Use the closest attempt during this stage for motion planning.
        // A later movement away from the point must not erase that attempt.
        let attempt = tracking(sim,c.goal);
        if attempt.cost < sim.progress[i].closest.cost { sim.progress[i].closest = attempt; }
        let ready, forbidden = stage_conditions(sim,scene,c);
        if forbidden && sim.progress[i].forbidden_contact_at < 0 {
            sim.progress[i].forbidden_contact_at = sim.tick;
        }
        let hit = continuous_contact(sim,scene) && ready && sim.progress[i].forbidden_contact_at < 0 &&
                  sim.audit.violation_at < 0;
        sim.progress[i].held = acceptance::dwell(sim.progress[i].held,c.goal.hold,hit);
        if sim.progress[i].held >= c.goal.hold {
            sim.progress[i].completed_at = sim.tick;
            sim.passed += 1;
        }
        return;
    }
    // Resting at the goal may overlap the final silence. The score is
    // mandatory even for historical success: a later extra edge revokes it.
    let timed = scene.events.len == 0 || sim.timing.success;
    var hit = sim.audit.violation_at < 0 && qualifies(sim,scene,g);
    for c in scene.checkpoints {
        if c.maintain && !satisfied(sim,scene,c) { hit = false; break; }
    }
    sim.pose_held = if hit { sim.pose_held + 1 } else { 0 };
    let held, stamp = acceptance::completion(timed,sim.pose_held,g.hold,sim.completed_at,sim.tick);
    sim.held = held;
    sim.completed_at = stamp;
}

// Velocity history spans one fixed tick, including impulses applied at its
// start. Compute the lever arm from the centre of mass at the end of the
// tick. Differencing body-frame velocities would mix in frame rotation.
fn sample_imus(sim: Simulation&, scene: const machine::Scene&) {
    let gravity = float3 { 0,scene.gravity,0 };
    let rate: f32 = machine::HZ;
    for mount, i in scene.imus {
        let body = sim.bodies[mount.link];
        let velocity = physics::linear_velocity(body);
        let omega = physics::angular_velocity(body);
        let acceleration = (velocity - sim.imus[i].velocity) * rate;
        let alpha = (omega - sim.imus[i].omega) * rate;
        let r = physics::world_vector(body,mount.pos - physics::local_center(body));
        let force = acceleration - gravity + cross(alpha,r) + cross(omega,cross(omega,r));
        let orientation = physics::mul(physics::transform(body).q,rotation(mount.quat));
        sim.imus[i] = ImuSample {
            velocity:velocity, omega:omega,
            gyro:physics::inv_rotate(orientation,omega),
            specific_force:physics::inv_rotate(orientation,force),
        };
    }
}

// Apply at the start of the next integration. No impulse changes an
// observation retroactively. An untriggered event cannot block another.
fn apply_impulses(sim: Simulation&, scene: const machine::Scene&) {
    if sim.impulses_applied == scene.impulses.len { return; }
    let fixed = scene.impulse_pairs.len == 0;
    let start = if fixed { sim.impulses_applied } else { 0 };
    for i in start..scene.impulses.len {
        let event = scene.impulses[i];
        if event.trigger >= 0 {
            let first = sim.triggered_at[event.trigger];
            if first < 0 || first + event.delay != sim.tick { continue; }
        } else if event.tick != sim.tick {
            if fixed { break; }
            continue;
        }
        let b = sim.bodies[event.link];
        if event.at_center {
            physics::apply_linear_impulse_to_center(b,event.impulse,true);
        } else {
            physics::apply_linear_impulse(b,event.impulse,physics::world_point(b,event.point),true);
        }
        if !fixed { sim.applied_at[i] = sim.tick; }
        sim.impulses_applied += 1;
    }
}

fn advance(sim: Simulation&, scene: const machine::Scene&, ticks: i64) {
    for t in ticks {
        apply_impulses(sim,scene);
        for d, i in scene.drives { actuate(sim,scene,d,i); }
        if t+1 == ticks {
            for mount, i in scene.wrench_sensors {
                let d = scene.drives[mount.drive];
                if d.kind == machine::HINGE || d.kind == machine::SPIN {
                    sim.initial_axes[i] = revolute_axes(sim,d,sim.joints[mount.drive],false);
                }
            }
        }
        // Box3D subdivides one fixed tick internally. Sample sensors,
        // contacts and the task exactly once at the end of that tick.
        physics::step(sim.world, 1.0 / machine::HZ, scene.substeps);
        sim.tick += 1;
        inspect_pairs(sim,scene);
        if scene.switches.len > 0 { sample_switches(sim,scene); }
        if scene.load_limits.len > 0 { inspect_loads(sim,scene); }
        if scene.imus.len > 0 { sample_imus(sim,scene); }
        evaluate_task(sim,scene);
    }
}

// Body-local imager. Local -Z defines image up for vertical sensors.
struct Camera {
    eye: float3,
    forward: float3,
    right: float3,
    up: float3,
}

fn camera(sim: const Simulation&, ray: const machine::Ray&) -> Camera {
    let body = sim.bodies[ray.link];
    let ref = if abs(ray.axis.y) > 0.999 { float3 { 0,0,-1 } } else { float3 { 0,1,0 } };
    let fwd = physics::world_vector(body,ray.axis);
    let right = normalize(cross(fwd,physics::world_vector(body,ref)));
    return Camera { physics::world_point(body,ray.start), fwd, right, cross(right,fwd) };
}

fn cast(sim: const Simulation&, pos: float3, direction: float3, range: f32) -> f32, i64 {
    let aim = direction * float3 { range, range, range };
    let hit = physics::cast_ray_closest(sim.world, pos, aim, physics::QueryFilter {});
    if !hit.hit { return range, -1; }
    return hit.fraction * range, (physics::user_data(physics::body(hit.shape)) as i64) - 1;
}

// Ideal anchor ranging does not raycast against intervening bodies.
fn tag_distance(sim: const Simulation&, sensor: const machine::RangeSensor&) -> f32 {
    let tag = physics::world_point(sim.bodies[sensor.link],sensor.start);
    return length(tag - sensor.anchor);
}

fn scan(sim: const Simulation&, ray: const machine::Ray&) -> f32, i64 {
    let body = sim.bodies[ray.link];
    return cast(sim,physics::world_point(body,ray.start),physics::world_vector(body,ray.axis),ray.range);
}
