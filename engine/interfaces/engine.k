// Public 2D composition root. The caller owns K root values, so worlds, the
// schedule and the framebuffer can be reset or inspected independently.
namespace engine;

import engine.domain.ecs;
import engine.domain.spatial;
import engine.domain.animation;
import engine.application.app;
import engine.application.plugins;
import engine.application.sprite;

fn install_2d(a: app::App&) -> bool {
    return app::plugin(a, spatial::INTEGRATE, plugins::spatial_plugin)
        && app::plugin(a, animation::ADVANCE, plugins::animation_plugin)
        && app::plugin(a, sprite::EXTRACT, sprite::install);
}

// Register game systems with app::add before compiling the schedule.
// Custom systems receive only the scheduled worlds, never a renderer handle.
fn update<Custom: fn(i64, ecs::World&, ecs::World&)>(a: app::App&, world: ecs::World&,
        view: ecs::World&, renderer: sprite::Renderer&, dt_ms: i64, background: i64) {
    app::frame(a, world, view, dt_ms) { key, w, r =>
        if key == spatial::INTEGRATE { spatial::integrate(w); }
        else if key == spatial::PROPAGATE { spatial::propagate(w); }
        else if key == animation::ADVANCE { animation::advance(w); }
        else if key == sprite::EXTRACT { sprite::extract(w, renderer); }
        else if key == sprite::DRAW { sprite::draw(renderer, background); }
        else { Custom(key, w, r); }
    }
}
