// Unified game-agnostic KX Runtime Composition Root (KRun-safe deterministic core).
// Coordinates caller-owned root subsystems (ECS, SceneTree, SpatialIndex, Nav3D, Tween,
// UndoRedo, Snapshot BranchPool, Profiler) without coupling to any specific game or renderer.
namespace runtime;

import std;
import vec;
import engine.domain.ecs;
import engine.domain.scene_tree;
import engine.domain.spatial_index;
import engine.domain.nav3d;
import engine.domain.tween;
import engine.domain.undo_redo;
import engine.domain.snapshot;
import engine.domain.profiler;
import engine.domain.runtime_object;

struct SessionConfig {
    fixed_dt:          f32 = 1.0 / 60.0,
    spatial_cell_size: f32 = 4.0,
    max_substeps:      i64 = 8,
}

struct SessionClock {
    sim_time: f32 = 0.0,
    accum:    f32 = 0.0,
    tick:     i64 = 0,
    paused:   bool = false,
}

// Runtime-owned identity registry. ECS and SceneTree remain caller-owned
// storage layers, while this registry supplies a shared generation-checked
// identity for gameplay, replication, save/restore, and resource references.
struct ObjectRuntime {
    registry: runtime_object::Registry = runtime_object::Registry { .. },
}

fn init_objects(objects: ObjectRuntime&) {
    runtime_object::reset(objects.registry);
}

fn spawn_object(objects: ObjectRuntime&, type_id: i32, flags: i32 = 0) -> runtime_object::ObjectId {
    return runtime_object::create(objects.registry, type_id, flags);
}

fn destroy_object(objects: ObjectRuntime&, id: runtime_object::ObjectId) -> bool {
    return runtime_object::destroy(objects.registry, id);
}

fn object_is_alive(objects: const ObjectRuntime&, id: runtime_object::ObjectId) -> bool {
    return runtime_object::validate_id(objects.registry, id);
}

fn audit_objects(objects: const ObjectRuntime&) -> bool {
    return runtime_object::audit(objects.registry);
}

fn init(cfg: SessionConfig, clock: SessionClock&,
        w: ecs::World&, tree: scene_tree::Tree&, spatial: spatial_index::SpatialHash3D&,
        agents: nav3d::AgentPool&, tweens: tween::Runner&, history: undo_redo::History&,
        branches: snapshot::BranchPool&, prof: profiler::Tracker&,
        objects: ObjectRuntime&) {
    ecs::reset(w);
    scene_tree::reset(tree);
    spatial_index::hash_init(spatial, cfg.spatial_cell_size);
    agents.items.clear();
    tween::clear(tweens);
    undo_redo::clear(history);
    branches.headers.clear();
    branches.alive_arena.clear();
    branches.upsert_arena.clear();
    branches.erased_ids.clear();
    branches.erased_kinds.clear();
    branches.has_base = false;
    prof.cursor = 0;
    prof.count = 0;
    init_objects(objects);
    clock = SessionClock { .. };
}

fn step_tick(cfg: SessionConfig, clock: SessionClock&,
             w: ecs::World&, tree: scene_tree::Tree&,
             nav_map: const nav3d::NavMap&, agents: nav3d::AgentPool&,
             tweens: tween::Runner&) {
    if clock.paused { return; }
    let dt = if cfg.fixed_dt > 0.0 { cfg.fixed_dt } else { 1.0 / 60.0 };
    clock.sim_time += dt;
    clock.tick += 1;
    w.tick = clock.tick;
    scene_tree::propagate_transforms(tree);
    scene_tree::flush_freed(tree);
    let _ = tween::step(tweens, dt);
    if nav_map.baked && agents.items.len > 0 {
        nav3d::step_agents(agents, nav_map, dt);
    }
    ecs::flush(w);
}

fn step_frame(cfg: SessionConfig, clock: SessionClock&, dt: f32,
              w: ecs::World&, tree: scene_tree::Tree&,
              nav_map: const nav3d::NavMap&, agents: nav3d::AgentPool&,
              tweens: tween::Runner&) -> i64 {
    if clock.paused || dt <= 0.0 { return 0; }
    let fixed = if cfg.fixed_dt > 0.0 { cfg.fixed_dt } else { 1.0 / 60.0 };
    let cap = if cfg.max_substeps > 0 { cfg.max_substeps } else { 8 };
    clock.accum += dt;
    var ran: i64 = 0;
    while clock.accum >= fixed && ran < cap {
        clock.accum -= fixed;
        step_tick(cfg, clock, w, tree, nav_map, agents, tweens);
        ran += 1;
    }
    return ran;
}

fn state_hash(w: const ecs::World&) -> u64 {
    return snapshot::state_hash(w);
}

fn fork_branch(branches: snapshot::BranchPool&, w: const ecs::World&) -> i64 {
    return snapshot::pool_fork(branches, w);
}

fn restore_branch(branches: const snapshot::BranchPool&, branch_id: i64,
                  clock: SessionClock&, w: ecs::World&) -> bool {
    let ok = snapshot::pool_restore(branches, branch_id, w);
    if ok { clock.tick = w.tick; }
    return ok;
}
