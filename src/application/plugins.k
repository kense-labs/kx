namespace plugins;

import src.application.app;
import src.domain.grid;
import src.domain.spatial;
import src.domain.animation;

fn grid_plugin(a: app::App&) {
    app::add(a, app::FIXED_UPDATE, grid::MOTION);
}

fn spatial_plugin(a: app::App&) {
    app::add(a, app::FIXED_UPDATE, spatial::INTEGRATE);
    app::add(a, app::POST_UPDATE, spatial::PROPAGATE);
}

fn animation_plugin(a: app::App&) { app::add(a, app::FIXED_LAST, animation::ADVANCE); }
