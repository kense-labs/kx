// Persistent visual bindings. CPU decoding and GPU uploads are staged before
// replacing the current blueprint or consuming an editor history entry.
namespace scene_visual;

import std;
import vec;
import engine.domain.destruction;
import engine.domain.gltf;
import engine.application.physics3d;
import engine.application.render3d;
import games.breach.domain.scenarios;
import games.breach.interfaces.scene_assets;

struct Entry {
    visual: scenarios::Visual,
    start: i64,
    end: i64,
}

root struct State {
    // Source bytes survive fracture so reset never re-opens a modified file.
    source:    u8[>..] = [],
    entries:   Entry[>..] = [],
    hosts:     i64[>..] = [],
    transient: bool = false,
}

fn clear(s: State&, model: gltf::Asset&, renderer: render3d::Renderer3D&) {
    if s.entries.len == 0 { return; }
    render3d::unload_asset(renderer);
    render3d::unload_models(renderer);
    gltf::clear_asset(model);
    s.entries.clear();
    s.hosts.clear();
    s.source.clear();
}

fn cache(next: State&, bp: const scenarios::Blueprint&, file: const u8[:]) -> bool {
    if bp.visuals.len > scenarios::MAX_VISUALS || bp.visuals.len > render3d::MAX_MODELS { return false; }
    var bytes: u8[>..] = [];
    for v, i in bp.visuals {
        if !scenarios::valid_visual(bp,v) || scenarios::visual_index(bp,v.uid) != i { return false; }
        var start = next.source.len;
        var end = start;
        for previous in next.entries {
            if previous.visual.file[..] == v.file[..] {
                start = previous.start;
                end = previous.end;
                break;
            }
        }
        if start == end {
            if !scene_assets::read_visual(file,v.file[..],bytes) { return false; }
            next.source.append(bytes);
            end = next.source.len;
        }
        next.entries.push(Entry { visual:v, start:start, end:end });
        next.hosts.push(scenarios::block_index(bp,v.uid));
    }
    return true;
}

fn prepare(s: State&, model: gltf::Asset&, renderer: render3d::Renderer3D&, bp: const scenarios::Blueprint&,
           file: const u8[:]) -> bool {
    if bp.visuals.len == 0 { clear(s,model,renderer); return true; }
    if s.transient || !renderer.ready { return false; }
    var next = State { .. };
    if !cache(next,bp,file) { return false; }

    // Stage only the rigid-model buffers, without creating a second device,
    // pipelines or render targets. Slot zero keeps the v3 animation pipeline.
    var staged = render3d::Renderer3D { ready:true, .. };
    defer render3d::unload_models(staged);
    for i in 1..next.entries.len {
        let e = next.entries[i];
        let pos = bp.blocks[next.hosts[i]].pos;
        if !render3d::load_model(staged,i,next.source[e.start..e.end],pos,e.visual.scale) { return false; }
    }
    let first = next.entries[0];
    if !gltf::parse_asset(next.source[first.start..first.end],model) ||
       !render3d::upload_asset(renderer,model,bp.blocks[next.hosts[0]].pos,first.visual.scale) {
        if s.entries.len > 0 {
            let old = s.entries[0];
            let _ = gltf::parse_asset(s.source[old.start..old.end],model);
        } else { gltf::clear_asset(model); }
        return false;
    }
    // All fallible work succeeded. Transfer the new GPU handles exactly once.
    render3d::unload_models(renderer);
    renderer.models.append(staged.models);
    renderer.model_parts.append(staged.model_parts);
    renderer.model_draws.append(staged.model_draws);
    renderer.model_instances = staged.model_instances;
    staged.models.clear();
    staged.model_instances.id = 0;
    s.hosts.clear();
    s.hosts.append(next.hosts);
    s.entries.clear();
    s.entries.append(next.entries);
    s.source.clear();
    s.source.append(next.source);
    return true;
}

fn reload(s: State&, model: gltf::Asset&, renderer: render3d::Renderer3D&, bp: scenarios::Blueprint&, file: const u8[:],
          text: const u8[:]) -> bool {
    var candidate = scenarios::Blueprint { .. };
    if !scenarios::deserialize(text, candidate) || !prepare(s, model, renderer, candidate, file) {
        return false;
    }
    scenarios::replace(bp, candidate);
    return true;
}

fn change(s: State&, model: gltf::Asset&, renderer: render3d::Renderer3D&, bp: scenarios::Blueprint&, file: const u8[:],
          history: scenarios::History&, v: scenarios::Visual) -> bool {
    var candidate = scenarios::Blueprint { .. };
    scenarios::replace(candidate,bp);
    if !scenarios::set_visual(candidate,v.uid,v) || !prepare(s,model,renderer,candidate,file) { return false; }
    scenarios::checkpoint(history, bp);
    scenarios::replace(bp,candidate);
    return true;
}

fn stage_snapshot(s: State&, model: gltf::Asset&, renderer: render3d::Renderer3D&, file: const u8[:],
                  src: const u8[:], lengths: const i64[:]) -> bool {
    if lengths.len < 1 { return false; }
    let n = lengths[lengths.len-1];
    if n < 1 || n > src.len { return false; }
    var candidate = scenarios::Blueprint { .. };
    return scenarios::deserialize(src[src.len-n..], candidate) &&
           prepare(s, model, renderer, candidate, file);
}

fn restore(s: State&, model: gltf::Asset&, renderer: render3d::Renderer3D&, bp: scenarios::Blueprint&, file: const u8[:],
           history: scenarios::History&, undo: bool) -> bool {
    if undo {
        return stage_snapshot(s, model, renderer, file, history.undo_buf, history.undo_lens) && scenarios::undo(history, bp);
    }
    return stage_snapshot(s, model, renderer, file, history.redo_buf, history.redo_lens) && scenarios::redo(history, bp);
}

fn matches(s: const State&, bp: const scenarios::Blueprint&) -> bool {
    if bp.visuals.len != s.entries.len { return false; }
    for v, i in bp.visuals {
        let previous = s.entries[i].visual;
        let host = s.hosts[i];
        if host < 0 || host >= bp.blocks.len || bp.blocks[host].uid != v.uid ||
           previous.uid != v.uid || previous.file[..] != v.file[..] || previous.scale != v.scale ||
           previous.offset.x != v.offset.x || previous.offset.y != v.offset.y || previous.offset.z != v.offset.z {
            return false;
        }
    }
    return true;
}

fn draw_count(renderer: const render3d::Renderer3D&, i: i64) -> i64 {
    if i == 0 { return renderer.asset_draws.len; }
    return if i < renderer.models.len { renderer.models[i].count } else { 0 };
}

// Keep the original single-host return value. The complete skip list is in
// s.hosts. Fracture detaches only the corresponding model, never its siblings.
fn pose(s: State&, model: gltf::Asset&, renderer: render3d::Renderer3D&, bp: const scenarios::Blueprint&, file: const u8[:],
        phys: const physics3d::World3D&, dest: const destruction::State&, seconds: f32) -> i64, bool {
    if !matches(s,bp) && !prepare(s,model,renderer,bp,file) { return -1,false; }
    if s.entries.len == 0 { return -1,true; }
    for e, i in s.entries {
        let index = s.hosts[i];
        if index >= phys.blocks.len || index >= dest.blocks.len || index >= phys.transforms.len { return -1,false; }
        if phys.blocks[index].fragmented {
            if i == 0 { render3d::unload_asset(renderer); }
            else { render3d::unload_model(renderer,i); }
            continue;
        }
        let tf = phys.transforms[index];
        let q = tf.q;
        let origin = tf.p + physics3d::rotate_quat(q,e.visual.offset);
        let rotation = float4 { q.x,q.y,q.z,q.w };
        if i == 0 {
            if renderer.asset_draws.len == 0 && !render3d::upload_asset(renderer,model,tf.p,e.visual.scale) { return -1,false; }
            if model.animations.len > 0 && !render3d::animate_asset(renderer,model,0,seconds) { return -1,false; }
            if !render3d::pose_asset(renderer,origin,rotation) { return -1,false; }
        } else {
            if draw_count(renderer,i) == 0 &&
               !render3d::load_model(renderer,i,s.source[e.start..e.end],tf.p,e.visual.scale) { return -1,false; }
            if !render3d::pose_model(renderer,i,origin,rotation) { return -1,false; }
        }
    }
    return s.hosts[0],render3d::flush_models(renderer);
}
