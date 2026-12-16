namespace plugins;

import engine.application.app;
import engine.domain.spatial;
import engine.domain.animation;

fn spatial_plugin(a: app::App&) {
    app::add(a, app::FIXED_UPDATE, spatial::INTEGRATE);
    app::add(a, app::POST_UPDATE, spatial::PROPAGATE);
}

fn animation_plugin(a: app::App&) { app::add(a, app::FIXED_LAST, animation::ADVANCE); }
