// Shooting method for point and pose goals. Every objective measurement includes actual
// contacts, joint limits, motor response and settling in a new Box3D world.
namespace planning;
import math;
import vec;
import engine.domain.machine;
import engine.application.robotics;

struct Values {
    x: f32[64] = [0.0; 64],
}

struct Stage {
    step: machine::Step = machine::Step { .. },
    slot: i64[64] = [-1; 64],
}

root struct Timeline {
    stages: Stage[>..] = [],
    channels: i64[>..] = [],
    initial: Values = Values { .. },
    ticks: i64 = 0,
}

struct Score {
    offset: float3 = float3 { 0,0,0 },
    speed: f32 = 0,
    cost: f32 = 1e30,
    held: i64 = 0,
    success: bool = false,
    passed: i64 = 0,
    angle: f32 = -1,
    spin: f32 = -1,
    residual: float3 = float3 { 0,0,0 },
    turn: float3 = float3 { 0,0,0 },
    times: i64[16] = [-1; 16],
    lost: i64[16] = [-1; 16],
    forbidden: i64[16] = [-1; 16],
    audit: robotics::PairAudit = robotics::PairAudit { .. },
    timing: robotics::Timing = robotics::Timing { .. },
    interrupted: bool = false,
}

struct Result {
    baseline: Score = Score { .. },
    best: Score = Score { .. },
    values: Values = Values { .. },
    count: i64 = 0,
    failed: bool = false,
}

fn target(row: const Stage&, values: const Values&, i: i64) -> f32 {
    let k = row.slot[i];
    return if k < 0 { row.step.targets[i] } else { values.x[k] };
}

fn better(a: const Score&, b: const Score&) -> bool {
    if a.success != b.success { return a.success; }
    if (a.audit.violation_at >= 0) != (b.audit.violation_at >= 0) { return a.audit.violation_at < 0; }
    if a.passed != b.passed { return a.passed > b.passed; }
    if a.interrupted != b.interrupted { return !a.interrupted; }
    if a.timing.success != b.timing.success { return a.timing.success; }
    if a.timing.matched != b.timing.matched { return a.timing.matched > b.timing.matched; }
    if a.timing.extra != b.timing.extra { return a.timing.extra < b.timing.extra; }
    return a.cost < b.cost;
}

fn measure(sim: const robotics::Simulation&, scene: const machine::Scene&) -> Score {
    let g = scene.goal;
    let end = robotics::tracking(sim,g);
    var score = Score {
        offset:end.offset, speed:end.speed, angle:end.angle, spin:end.spin, cost:end.cost,
        held:sim.held, success:sim.held >= g.hold, passed:sim.passed, residual:end.offset, turn:end.turn, audit:sim.audit,
        timing:sim.timing,
    };
    for p, i in sim.progress {
        score.times[i] = p.completed_at;
        score.lost[i] = p.contact_lost_at;
        score.forbidden[i] = p.forbidden_contact_at;
        if p.contact_lost_at >= 0 || p.forbidden_contact_at >= 0 { score.interrupted = true; }
    }
    if sim.passed < sim.progress.len {
        let active = sim.progress[sim.passed].closest;
        score.residual = active.offset;
        score.turn = active.turn;
        score.cost = active.cost;
    }
    return score;
}

fn trial(sim: robotics::Simulation&, scene: const machine::Scene&, path: const Timeline&,
         values: const Values&, result: Result&) -> Score {
    if !robotics::reset(sim,scene) { result.failed = true; return Score { .. }; }
    for row in path.stages {
        for i in sim.targets.len {
            if row.step.changed[i] { sim.targets[i] = target(row,values,i); }
        }
        robotics::apply_efforts(sim,scene,row.step);
        robotics::advance(sim,scene,row.step.ticks);
    }
    let score = measure(sim,scene);
    if !(score.cost >= 0 && score.cost < 1e30 && score.speed < 1e15 && length(score.offset) < 1e15) { result.failed = true; return Score { .. }; }
    if result.count == 0 { result.baseline = score; }
    result.count += 1;
    // A first-stage violation can rank below an empty default score.
    // Always start with a real trial so its failed tape can be verified.
    if result.count == 1 || better(score,result.best) {
        result.best = score;
        result.values = values;
    }
    return score;
}

// Solve (JJ^T + damping I)u = -offset using three rows regardless of the
// number of control variables. The normalized control update is J^T u.
fn correction(columns: const float3[:], offset: float3) -> float3 {
    var a = float3 { 0.002,0,0 };
    var b = float3 { 0,0.002,0 };
    var c = float3 { 0,0,0.002 };
    for v in columns {
        a += v*v.x;
        b += v*v.y;
        c += v*v.z;
    }
    let det = dot(a,cross(b,c));
    if !(det > 1e-12 && det < 1e30) { return float3 { 0,0,0 }; }
    return -(cross(b,c)*offset.x + cross(c,a)*offset.y + cross(a,b)*offset.z)/det;
}

// Continue the rotation vector across the half-turn boundary of the log
// map. Comparing the two principal values directly can add a spurious 2 pi.
fn turn_delta(a: float3, b: float3, weight: f32) -> float3 {
    let n = length(a);
    if n == 0 || dot(a,b) >= 0 { return a-b; }
    let other = a - a*(6.28318530718*weight/n);
    return if length(other-b) < length(a-b) { other-b } else { a-b };
}

// Form the 6x6 damped normal system in task space. Damping makes the
// matrix positive definite even for an underactuated or singular arm.
fn pose_correction(columns: const float3[:], turns: const float3[:], position: float3, turn: float3) -> float3, float3 {
    let zero = float3 { 0,0,0 };
    var m: f64[42] = [0.0; 42];
    let rhs: f32[6] = [-position.x,-position.y,-position.z,-turn.x,-turn.y,-turn.z];
    for i in 6 {
        m[i*7+i] = 0.002;
        m[i*7+6] = rhs[i];
    }
    for v, k in columns {
        let w = turns[k];
        let col: f32[6] = [v.x,v.y,v.z,w.x,w.y,w.z];
        for i in 6 {
            for j in 6 { m[i*7+j] += (col[i] as f64)*col[j]; }
        }
    }
    for i in 6 {
        let pivot = m[i*7+i];
        if !(pivot > 0 && pivot < 1e30) { return zero,zero; }
        for j in (i+1)..6 {
            let scale = m[j*7+i]/pivot;
            for k in (i+1)..7 { m[j*7+k] -= scale*m[i*7+k]; }
        }
    }
    var u: f32[6] = [0.0; 6];
    for k in 6 {
        let i = 5-k;
        var value = m[i*7+6];
        for j in (i+1)..6 { value -= m[i*7+j]*m[j*7+6]; }
        m[i*7+6] = value/m[i*7+i];
        u[i] = m[i*7+6] as f32;
    }
    return float3 {u[0],u[1],u[2]},float3 {u[3],u[4],u[5]};
}

fn solve(scene: const machine::Scene&, path: const Timeline&, budget: i64) -> Result {
    var result = Result { .. };
    var sim = robotics::Simulation { .. };
    defer robotics::close(sim);
    trial(sim,scene,path,path.initial,result);
    var columns: float3[>..] = [];
    var turns: float3[>..] = [];
    var center = result.values;
    var current = result.best;
    var seed: i64 = 1907;
    var iteration: i64 = 0;
    while !result.failed && !result.best.success && result.count < budget {
        let base = center;
        let score = current;
        columns.clear();
        turns.clear();
        var active = scene.goal;
        if score.passed < scene.checkpoints.len { active = scene.checkpoints[score.passed].goal; }
        let pose = active.angle_tolerance >= 0;
        // Keep the linearization point fixed even if an individual probe
        // improves the incumbent. Turn the difference inward at the bounds.
        for channel, i in path.channels {
            let d = scene.drives[channel];
            let span = (d.high-d.low)*0.5;
            var delta: f32 = if iteration % 2 == 0 { 0.035 } else { -0.035 };
            let next = base.x[i]+delta*span;
            if next > d.high || next < d.low { delta = -delta; }
            var probe = base;
            probe.x[i] += delta*span;
            let measured = trial(sim,scene,path,probe,result);
            if result.failed || result.best.success || result.count >= budget { return result; }
            if better(measured,current) { center = probe; current = measured; }
            // Do not differentiate positions of two different stage targets.
            columns.push(if measured.passed == score.passed { (measured.residual-score.residual)/delta } else { float3 { 0,0,0 } });
            if pose {
                turns.push(if measured.passed == score.passed { turn_delta(measured.turn,score.turn,robotics::turn_scale(active))/delta } else { float3 { 0,0,0 } });
            }
        }
        var u = float3 {0,0,0};
        var w = float3 {0,0,0};
        if pose {
            let linear, angular = pose_correction(columns,turns,score.residual,score.turn);
            u = linear;
            w = angular;
        } else { u = correction(columns,score.residual); }
        var scale: f32 = 1;
        for attempt in 4 {
            var proposal = base;
            for channel, i in path.channels {
                let d = scene.drives[channel];
                var change = dot(columns[i],u);
                if pose { change += dot(turns[i],w); }
                let dx = clamp(change,-1.0,1.0)*scale;
                proposal.x[i] = clamp(base.x[i]+dx*(d.high-d.low)*0.5,d.low,d.high);
            }
            let measured = trial(sim,scene,path,proposal,result);
            if result.failed || result.best.success || result.count >= budget { return result; }
            if better(measured,current) { center = proposal; current = measured; }
            if better(measured,score) { break; }
            scale *= 0.5;
        }
        // Flat contact responses and symmetric poses can have no usable
        // derivative. Try deterministic restarts, retaining every improvement.
        if current.passed == score.passed && current.cost >= score.cost*0.9999 {
            // Start the next local solve from the most promising sampled
            // point, even when the incumbent is better in a different basin.
            current = Score { .. };
            for attempt in 5 {
                var probe = base;
                for channel, i in path.channels {
                    let d = scene.drives[channel];
                    seed = (seed*48271) % 2147483647;
                    let t = (seed as f32) / 2147483647.0;
                    let candidate = d.low+t*(d.high-d.low);
                    probe.x[i] = clamp(candidate,d.low,d.high);
                }
                let measured = trial(sim,scene,path,probe,result);
                if better(measured,current) { center = probe; current = measured; }
                if result.failed || result.best.success || result.count >= budget { return result; }
            }
        }
        iteration += 1;
    }
    return result;
}
