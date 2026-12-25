// Exercise the same editor handlers as the HUD and the same pose path as Breach.
// No interactive desktop or external asset download is needed.
import std;
import os;
import vec;
import gfx;
import physics;
import engine.domain.destruction;
import engine.domain.gltf;
import engine.domain.materials;
import engine.domain.terrain;
import engine.domain.particles;
import engine.application.physics3d;
import engine.application.render3d;
import engine.interfaces.engine3d;
import games.breach.domain.scenarios;
import games.breach.interfaces.scene_visual;
import games.breach.presentation.hud;

fn main() {
    let folder = str("build/visual-test-", clock_ns());
    assert(make_dir(folder));
    defer { let _ = delete_dir(folder); }
    let scene = str(folder, "/custom_scene.kxscene");
    let model = str(folder, "/arm.gltf");
    let raw = embed_file("../../../engine/tests/assets/inspection_arm.gltf");
    assert(write_file(model, raw));
    defer { let _ = delete_file(model); let _ = delete_file(scene); }
    assert(gfx::open_headless(960, 720, 0));
    defer gfx::close();
    var renderer = render3d::Renderer3D { .. };
    render3d::init(renderer);
    defer {
        render3d::shutdown(renderer);
        assert(render3d::live_handles(renderer) == 0);
    }
    var library = materials::Library { .. };
    materials::init_defaults(library);
    render3d::upload_materials(renderer, library);
    var ui = hud::State { editor_mode: true, .. };
    hud::init(ui);
    defer hud::shutdown(ui);
    assert(gfx::frame());
    let cold_handles = render3d::live_handles(renderer);
    var cfg = engine3d::Config { taa_enabled: false, .. };
    var terrain_field = terrain::Field { .. };
    terrain::init(terrain_field);
    var vfx = particles::Pool { .. };
    var boxes: render3d::BoxInstance[>..] = [];
    var slot = scene_visual::State { .. };
    var imported = gltf::Asset { .. };
    var history = scenarios::History { .. };
    var bp = scenarios::Blueprint { next_uid: 912, .. };
    var ds = destruction::State { .. };
    var phys = physics3d::World3D { .. };
    physics3d::init(phys, 128, 1);
    defer physics3d::shutdown(phys);
    let center = float3 { 0.0, 4.0, 0.0 };
    let eye = float3 { 0.0, 4.5, 6.5 };
    let half = float3 { 0.7, 0.35, 0.4 };
    let id = scenarios::add_block(bp, center, half, destruction::MAT_CONCRETE);
    assert(id == physics3d::spawn_block(phys, ds, center, half, destruction::MAT_CONCRETE, true));
    let body = phys.blocks[id].body;
    let mass = physics::mass(body);
    let probe = physics3d::raycast(phys, center + float3 { 0,0,4 }, float3 { 0,0,-1 }, 10);
    assert(probe.hit && physics::body(probe.shape).id == body.id);
    engine3d::render(cfg, ds, terrain_field, phys, vfx, renderer, boxes, eye, center, 0.0);
    // Breach lazily registers one foliage mesh on the first frame. The
    // second frame must reuse its vertex and index buffers.
    let handles = render3d::live_handles(renderer);
    assert(renderer.breach_pine_id >= 0 && handles == cold_handles + 2);
    let original = boxes.len;
    assert(gfx::frame());
    engine3d::render(cfg, ds, terrain_field, phys, vfx, renderer, boxes, eye, center, 0.0);
    assert(render3d::live_handles(renderer) == handles && boxes.len == original);
    ui.sun_elev = 0.73125;
    let _ = hud::draw(ui, hud::Telemetry { aim_uid: 912, .. }, 0.016);
    assert(ui.sun_elev == 0.73125);
    let name = "arm.gltf";
    copy_from(ui.visual_buf[..name.len], name);
    ui.visual_len = name.len;
    ui.visual_scale = 1.25;
    ui.visual_offset = float3 { 0.3, -0.35, 0.1 };
    assert(!hud::edit_visual(ui, slot, imported, renderer, bp, scene, history, 125, false));
    assert(hud::edit_visual(ui, slot, imported, renderer, bp, scene, history, 912, false));
    assert(bp.visuals[0].uid == 912 && bp.visuals[0].scale == 1.25 && imported.animations.len > 0);
    assert(history.edits.cursor == 1 && history.edits.count == 1);
    assert(history.undo_lens.len == 1 && render3d::live_handles(renderer) == handles + 3);
    assert(hud::save_blueprint(bp, scene));
    assert(scene_visual::restore(slot, imported, renderer, bp, scene, history, true));
    assert(bp.visuals.len == 0 && renderer.asset_draws.len == 0);
    assert(write_file(model, "malformed"));
    assert(!scene_visual::restore(slot, imported, renderer, bp, scene, history, false));
    assert(history.redo_lens.len == 1 && bp.visuals.len == 0);
    assert(history.edits.cursor == 0 && history.edits.count == 1);
    assert(write_file(model, raw));
    assert(scene_visual::restore(slot, imported, renderer, bp, scene, history, false));
    assert(bp.visuals[0].uid == 912 && bp.visuals[0].file[..] == name);
    var initial: u8[>..] = [];
    let valid_buffer = renderer.asset_vb.id;
    assert(write_file(model, "malformed"));
    assert(!hud::load_blueprint(slot, imported, renderer, bp, scene, initial));
    assert(initial.len == 0 && bp.visuals[0].uid == 912 && renderer.asset_vb.id == valid_buffer && imported.valid);
    assert(write_file(model, raw));
    assert(hud::edit_visual(ui, slot, imported, renderer, bp, scene, history, 0, true));
    assert(bp.visuals.len == 0 && renderer.asset_draws.len == 0);
    assert(hud::load_blueprint(slot, imported, renderer, bp, scene, initial));
    assert(bp.visuals[0].uid == 912 && bp.visuals[0].scale == 1.25 && initial[..9] == "KXSCENE 3");
    assert(bp.visuals[0].offset.x == 0.3 && bp.visuals[0].offset.y == -0.35 && bp.visuals[0].offset.z == 0.1);
    let after = physics3d::raycast(phys, center + float3 { 0,0,4 }, float3 { 0,0,-1 }, 10);
    assert(after.hit && after.shape.id == probe.shape.id && after.point.z == probe.point.z);
    assert(physics::mass(body) == mass);
    let buffer = renderer.asset_vb.id;
    physics::set_linear_velocity(body, float3 { 2.0,0.0,0.0 });
    physics::set_angular_velocity(body, float3 { 0.0,1.2,0.0 });
    for i in 12 {
        assert(gfx::frame());
        physics3d::step(phys, ds, physics3d::TICK_DT);
        let replaced, ok = scene_visual::pose(slot, imported, renderer, bp, scene, phys, ds, phys.ticks * physics3d::TICK_DT);
        assert(ok && replaced == id && renderer.asset_vb.id == buffer && renderer.asset_parts.len > 0);
        let tf = physics::transform(body);
        for instance in renderer.asset_parts {
            let origin = physics::world_point(body, bp.visuals[0].offset);
            assert(length(instance.position - origin) < 0.00001 && instance.half.x == 1.25);
            assert(abs(instance.rotation.y - tf.q.y) < 0.00001 && abs(instance.rotation.w - tf.q.w) < 0.00001);
        }
        engine3d::render(cfg, ds, terrain_field, phys, vfx, renderer, boxes, eye, center, 0.0, null, replaced);
        assert(boxes.len + 1 == original);
    }
    assert(physics::position(body).x > 0.2 && physics::transform(body).q.y > 0.05);
    let _ = destruction::apply_damage(ds, id, 500);
    physics3d::split_block(phys, ds, id, physics::position(body), 1.5);
    assert(phys.blocks[id].fragmented && phys.shards.len > 1);
    assert(gfx::frame());
    let removed, success = scene_visual::pose(slot, imported, renderer, bp, scene, phys, ds, 0.3);
    assert(success && removed == id && renderer.asset_draws.len == 0 && renderer.asset_parts.len == 0);
    assert(render3d::live_handles(renderer) == handles);
    engine3d::render(cfg, ds, terrain_field, phys, vfx, renderer, boxes, eye, center, 0.0, null, removed);
    assert(boxes.len == original - 1 + phys.shards.len);
    let count = phys.shards.len;
    physics3d::init(phys, 128, 1);
    destruction::clear(ds);
    let _ = physics3d::spawn_block(phys, ds, center, half, destruction::MAT_CONCRETE, true);
    let reset_slot, ready = scene_visual::pose(slot, imported, renderer, bp, scene, phys, ds, 0.0);
    assert(ready && reset_slot == id && renderer.asset_draws.len > 0);
    print("ok scene visual: HUD bind, save/load, undo, redo, invalid reload, same collider, 12 poses, ", count, " shards and reset");

    let cube = embed_file("../../../engine/tests/assets/two_materials.gltf");
    let path2 = str(folder,"/left.gltf");
    let path3 = str(folder,"/right.gltf");
    assert(write_file(path2,cube) && write_file(path3,cube));
    defer { let _ = delete_file(path2); let _ = delete_file(path3); }
    let positions = [center,float3 { -2.1,4,0 },float3 { 2.1,4,0 }];
    for i in 1..3 {
        let b = scenarios::add_block(bp,positions[i],half,destruction::MAT_CONCRETE);
        assert(b == physics3d::spawn_block(phys,ds,positions[i],half,destruction::MAT_CONCRETE,true));
    }
    scenarios::clear_history(history);
    let left = bp.blocks[1].uid;
    let right = bp.blocks[2].uid;
    for i in 1..3 {
        let file = if i == 1 { "left.gltf" } else { "right.gltf" };
        copy_from(ui.visual_buf[..file.len],file);
        ui.visual_len = file.len;
        ui.visual_scale = if i == 1 { 0.85 } else { 1.15 };
        ui.visual_offset = float3 { 0.1,0.25,0.15 };
        assert(hud::edit_visual(ui,slot,imported,renderer,bp,scene,history,bp.blocks[i].uid,false));
    }
    assert(bp.visuals.len == 3 && bp.visuals[0].uid == 912 && bp.visuals[1].uid == left);
    assert(render3d::live_handles(renderer) == handles + 8 && imported.animations.len == 1);
    assert(renderer.model_parts.len == 4 && renderer.model_parts[0].color[0] != renderer.model_parts[1].color[0]);
    assert(!hud::edit_visual(ui,slot,imported,renderer,bp,scene,history,0,true));
    assert(hud::save_blueprint(bp,scene));
    assert(scene_visual::restore(slot,imported,renderer,bp,scene,history,true));
    assert(bp.visuals.len == 2 && renderer.models[1].count == 2);
    let first_buffer = renderer.asset_vb.id;
    let second_buffer = renderer.models[1].vb.id;
    assert(write_file(path3,"invalid"));
    assert(!scene_visual::restore(slot,imported,renderer,bp,scene,history,false));
    assert(!hud::load_blueprint(slot,imported,renderer,bp,scene,initial));
    assert(history.edits.cursor == 1 && history.edits.count == 2);
    assert(history.redo_lens.len == 1 && bp.visuals.len == 2 && render3d::live_handles(renderer) == handles+6);
    assert(renderer.asset_vb.id == first_buffer && renderer.models[1].vb.id == second_buffer);
    assert(write_file(path3,cube) && scene_visual::restore(slot,imported,renderer,bp,scene,history,false));
    assert(hud::edit_visual(ui,slot,imported,renderer,bp,scene,history,left,true));
    assert(bp.visuals.len == 2 && bp.visuals[1].uid == right && bp.visuals[1].scale == 1.15);
    assert(hud::load_blueprint(slot,imported,renderer,bp,scene,initial) && initial[..9] == "KXSCENE 4");
    assert(bp.visuals.len == 3 && bp.visuals[1].uid == left && bp.visuals[2].uid == right);
    let left_body = phys.blocks[1].body;
    physics::set_linear_velocity(left_body,float3 { -1,0,0 });
    physics::set_angular_velocity(left_body,float3 { 0,2,0 });
    for tick in 5 {
        assert(gfx::frame());
        physics3d::step(phys,ds,physics3d::TICK_DT);
        let first, success = scene_visual::pose(slot,imported,renderer,bp,scene,phys,ds,phys.ticks*physics3d::TICK_DT);
        assert(success && first == id && renderer.asset_draws.len == 4 && renderer.model_draws.len == 4);
        for i in 1..3 {
            let tf = physics::transform(phys.blocks[i].body);
            let origin = physics::world_point(phys.blocks[i].body,bp.visuals[i].offset);
            let part = renderer.model_parts[renderer.models[i].first];
            assert(length(part.position - origin) < 0.00001 && abs(part.rotation.y - tf.q.y) < 0.00001);
            assert(part.half.x == bp.visuals[i].scale);
        }
        engine3d::render(cfg,ds,terrain_field,phys,vfx,renderer,boxes,eye,center,0.0,null,first,slot.hosts);
        assert(boxes.len == original-1);
    }
    assert(physics::position(left_body).x < positions[1].x && physics::transform(left_body).q.y > 0.01);
    let right_buffer = renderer.models[2].vb.id;
    let order: i64[3] = [1,0,2];
    for host, n in order {
        assert(gfx::frame());
        let _ = destruction::apply_damage(ds,host,500);
        physics3d::split_block(phys,ds,host,physics::position(phys.blocks[host].body),1.5);
        let first, success = scene_visual::pose(slot,imported,renderer,bp,scene,phys,ds,0.35);
        assert(success && phys.blocks[host].fragmented && scene_visual::draw_count(renderer,host) == 0);
        if n < 2 { assert(renderer.models[2].vb.id == right_buffer && renderer.models[2].first == 0); }
        if n == 0 { assert(renderer.asset_draws.len == 4); }
        let live: i64 = if n == 0 { 6 } else if n == 1 { 3 } else { 0 };
        assert(render3d::live_handles(renderer) == handles + live);
        engine3d::render(cfg,ds,terrain_field,phys,vfx,renderer,boxes,eye,center,0.0,null,first,slot.hosts);
        assert(boxes.len == original-1+phys.shards.len);
    }
    // Cached bytes restore every model after the last host has fractured.
    assert(write_file(path3,"corrupt after loading"));
    assert(!hud::save_blueprint(bp,scene));
    physics3d::init(phys,128,1);
    destruction::clear(ds);
    for pos in positions { let _ = physics3d::spawn_block(phys,ds,pos,half,destruction::MAT_CONCRETE,true); }
    assert(gfx::frame());
    let _, rebuilt = scene_visual::pose(slot,imported,renderer,bp,scene,phys,ds,0.0);
    assert(rebuilt && renderer.model_draws.len == 4 && render3d::live_handles(renderer) == handles+8);
    bp.visuals.clear();
    let empty, unbound = scene_visual::pose(slot,imported,renderer,bp,scene,phys,ds,0.0);
    assert(unbound && empty == -1 && slot.hosts.len == 0 && render3d::live_handles(renderer) == handles);
    engine3d::render(cfg,ds,terrain_field,phys,vfx,renderer,boxes,eye,center,0.0,null,empty,slot.hosts);
    assert(boxes.len == original+2);
    print("ok scene v4: independent poses, transactional reload and history, 3 fractures, cached reset, unbound fallback");
}
