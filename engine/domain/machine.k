// A transport-independent, SI-unit description of a machine and its environment.
// Each link owns a contiguous range of local collision shapes.
namespace machine;

import std;
import vec;

let HZ: i64 = 120;
let MAX_BODIES: i64 = 128;
let MAX_SHAPES: i64 = 256;
let MAX_PER_LINK: i64 = 16;
let MAX_DRIVES: i64 = 64;
let MAX_DELAY: i64 = 120;
let MAX_CHECKPOINTS: i64 = 16;
let MAX_PAIRS: i64 = 64;
let MAX_IMPULSES: i64 = 256;
let MAX_RAYS: i64 = 32;
let MAX_RANGES: i64 = 32;
let MAX_SWITCHES: i64 = 32;
let MAX_SCORE_EVENTS: i64 = 256;
let MAX_IMUS: i64 = 32;
let MAX_WRENCH_SENSORS: i64 = 32;
let CAMERA_FOV: f32 = 0.96;
let HINGE: i64 = 1;
let SLIDE: i64 = 2;
let SPIN: i64 = 3;
let BELT: i64 = 4;
let THRUST: i64 = 5;
let SUCTION: i64 = 6;
let WELD: i64 = 7;

let BOX: i64 = 0;
let BALL: i64 = 1;
let CYLINDER: i64 = 2;

struct Geometry {
    kind: i64 = BOX,
    pos: float3 = float3 { 0,0,0 },
    quat: float4 = float4 { 0,0,0,1 },
    half: float3 = float3 { 0.5,0.5,0.5 },
}

struct Inertial {
    mass: f32 = 0,
    center: float3 = float3 { 0,0,0 },
    diagonal: float3 = float3 { 0,0,0 },
    products: float3 = float3 { 0,0,0 },
}

struct Link {
    name: u8[..32] = [],
    pos: float3 = float3 { 0, 0, 0 },
    quat: float4 = float4 { 0,0,0,1 },
    first: i64 = 0,
    count: i64 = 0,
    inertial: Inertial = Inertial { .. },
    dynamic: bool = false,
    contact_recycling: bool = true,
    visual_only: bool = false,
    fixed_surface: bool = false,
    surface_velocity: float3 = float3 { 0,0,0 },
    density: f32 = 100.0,
    friction: f32 = 0.7,
    linear_damping: f32 = 0.0,
    angular_damping: f32 = 0.08,
    rgb: u8[3] = [107, 130, 152],
}

struct Drive {
    name: u8[..32] = [],
    kind: i64 = 0,
    a: i64 = -1,
    b: i64 = -1,
    axis: float3 = float3 { 0, 1, 0 },
    anchor: float3 = float3 { 0, 0, 0 },
    low: f32 = 0,
    high: f32 = 0,
    // Keep the declared ceiling at JSON precision until command validation.
    effort: f64 = 100,
    rate: f32 = 2,
    constraint_hz: f32 = 60,
    passive: bool = false,
    delay_ticks: i64 = 0,
    // A persistent zero shift at the servo, downstream of the command queue.
    shift_tick: i64 = -1,
    shift_offset: f32 = 0,
    // Freeze the final setpoint for pre-step ticks in [hold_tick, hold_end).
    hold_tick: i64 = -1,
    hold_end: i64 = -1,
}

// Formal machine topology & actuator bounds (native K compiler + SMT verified).
fn checked_drive_kind(kind: i64) -> i64
    ensures result == -1 || (result >= HINGE && result <= WELD)
{
    if kind < HINGE || kind > WELD { return -1; }
    return kind;
}

fn clamp_delay_ticks(delay: i64) -> i64
    ensures result >= 0 && result <= MAX_DELAY
{
    if delay < 0 { return 0; }
    if delay > MAX_DELAY { return MAX_DELAY; }
    return delay;
}

fn checked_shape_span(first: i64, count: i64, total_shapes: i64) -> i64
    requires total_shapes >= 0 && total_shapes <= MAX_SHAPES
    ensures result == -1 || (result >= 0 && result <= total_shapes)
{
    if first < 0 || count < 0 || count > MAX_PER_LINK || first > total_shapes - count { return -1; }
    return first + count;
}

fn tracks_applied(d: const Drive&) -> bool {
    return clamp_delay_ticks(d.delay_ticks) > 0 || d.shift_tick >= 0 || d.hold_tick >= 0;
}

// Only the marked channels change at the beginning of a step.
struct Step {
    ticks: i64 = 0,
    changed: bool[64] = [false; 64],
    targets: f32[64] = [0.0; 64],
    // -1 leaves the previous motor limit unchanged. Zero is a valid limit.
    efforts: f64[64] = [-1.0; 64],
}

struct Ray {
    name: u8[..32] = [],
    link: i64 = -1,
    start: float3 = float3 { 0, 0, 0 },
    axis: float3 = float3 { 0, 0, -1 },
    range: f32 = 10,
}

// A body-local tag paired with a stationary world-space anchor.
struct RangeSensor {
    name: u8[..32] = [],
    link: i64 = -1,
    start: float3 = float3 { 0,0,0 },
    anchor: float3 = float3 { 0,0,0 },
    range: f32 = 10,
}

// Mount pose is relative to the body's origin. The quaternion rotates
// sensor-frame vectors into the body's local frame.
struct Imu {
    name: u8[..32] = [],
    link: i64 = -1,
    pos: float3 = float3 { 0,0,0 },
    quat: float4 = float4 { 0,0,0,1 },
}

// A joint's b-side anchor, with sensor axes expressed in b's local frame.
struct WrenchSensor {
    name: u8[..32] = [],
    drive: i64 = -1,
    quat: float4 = float4 { 0,0,0,1 },
}

// A scheduled external impulse belongs to the experiment. It is never an
// actuator a policy can call to move itself or its payload.
struct Impulse {
    tick: i64 = 0,
    trigger: i64 = -1,
    delay: i64 = 0,
    link: i64 = -1,
    impulse: float3 = float3 { 0,0,0 },
    point: float3 = float3 { 0,0,0 },
    at_center: bool = true,
}

struct Goal {
    link: i64 = -1,
    point: float3 = float3 { 0, 0, 0 },
    radius: f32 = 0.15,
    max_speed: f32 = 0.25,
    hold: i64 = 12,
    released: bool = false,
    quat: float4 = float4 { 0,0,0,1 },
    // A nonzero world direction constrains local +Y and leaves twist free.
    up: float3 = float3 { 0,0,0 },
    angle_tolerance: f32 = -1,
    max_angular_speed: f32 = -1,
}

struct Checkpoint {
    name: u8[..32] = [],
    goal: Goal = Goal { .. },
    attached: i64 = -1,
    contacts: i64[..16] = [],
    avoid_contact: i64[..16] = [],
    exclusive: bool = false,
    contact_until: i64 = -1,
    maintain: bool = false,
}

struct ContactPair {
    a: i64 = -1,
    b: i64 = -1,
    allowed: bool[16] = [false; 16],
    max_touches: i64 = 0,
}

struct Switch {
    name: u8[..32] = [],
    pair: ContactPair = ContactPair { .. },
    debounce: i64 = 2,
    first: i64 = -1,
}

// Separate forward chains let simultaneous keys play in either order.
struct ScoreEvent {
    start: i64,
    stop: i64,
    next: i64 = -1,
}

struct LoadLimit {
    link: i64,
    window: i64,
    max_mean: f32,
}

root struct Scene {
    name: u8[..32] = [],
    links: Link[>..] = [],
    shapes: Geometry[>..] = [],
    drives: Drive[>..] = [],
    rays: Ray[>..] = [],
    ranges: RangeSensor[>..] = [],
    switches: Switch[>..] = [],
    events: ScoreEvent[>..] = [],
    score_end: i64 = 0,
    tolerance: i64 = 0,
    imus: Imu[>..] = [],
    wrench_sensors: WrenchSensor[>..] = [],
    tactile: i64[>..] = [],
    load_limits: LoadLimit[>..] = [],
    impulses: Impulse[>..] = [],
    impulse_pairs: ContactPair[>..] = [],
    avoid_pairs: ContactPair[>..] = [],
    touch_pairs: ContactPair[>..] = [],
    checkpoints: Checkpoint[>..] = [],
    goal: Goal = Goal { .. },
    gravity: f32 = -9.81,
    tolerance_scale: f32 = 1.0,
    substeps: i64 = 4,
    eye: float3 = float3 { 4, 3, 5 },
    look: float3 = float3 { 0, 0.8, 0 },
}

fn link_index(s: const Scene&, name: const u8[:]) -> i64 {
    for link, i in s.links { if link.name[..] == name { return i; } }
    return -1;
}

fn drive_index(s: const Scene&, name: const u8[:]) -> i64 {
    for d, i in s.drives { if d.name[..] == name { return i; } }
    return -1;
}

fn ray_index(s: const Scene&, name: const u8[:]) -> i64 {
    for ray, i in s.rays { if ray.name[..] == name { return i; } }
    return -1;
}

fn drive_type(kind: i64) -> const u8[:] {
    match kind {
        1 => "hinge", 2 => "slide", 3 => "spin", 4 => "belt",
        5 => "thrust", 6 => "suction", 7 => "weld", _ => "unknown",
    }
}

// For symmetric matrices products are (xy,xz,yz). A physical inertia tensor I
// must be positive definite. The second moment (trace(I)/2)E-I must be PSD,
// including the case of a flat object with one zero principal second moment.
fn determinant(d: float3, p: float3) -> f32 {
    return d.x*d.y*d.z + 2.0*p.x*p.y*p.z - d.x*p.z*p.z - d.y*p.y*p.y - d.z*p.x*p.x;
}

fn valid_inertia(m: Inertial) -> bool {
    let max_d = max(m.diagonal.x,max(m.diagonal.y,m.diagonal.z));
    if max_d < 0.000000001 || max_d > 1e9 { return false; }
    let d = m.diagonal / max_d;
    let p = m.products / max_d;
    if min(d.x,min(d.y,d.z)) <= 0 || max(abs(p.x),max(abs(p.y),abs(p.z))) > 1.0 { return false; }
    if d.x*d.y <= p.x*p.x || determinant(d,p) < 1e-7 { return false; }
    let t = (d.x+d.y+d.z)*0.5;
    let c = float3 { t,t,t } - d;
    return min(c.x,min(c.y,c.z)) >= -1e-6 && c.x*c.y-p.x*p.x >= -1e-6
        && c.x*c.z-p.y*p.y >= -1e-6 && c.y*c.z-p.z*p.z >= -1e-6
        && determinant(c,-p) >= -1e-6;
}
