# KX Voyager V7 — Universal LLM 3D World & Formally Verified Godot-Aligned Engine

[Robot Use over MCP](agent-mcp.md) connects the 44 world tools to 11 robot tools. Use `make agent` and `python3 -B tools/kx_mcp.py` for both sets.

KX Voyager upgrades KX's pure-K 3D engine (`klang >= 0.8.5` + `k-gfx` SDL3 GPU + `k-physics` Box3D) into an open, deterministic, formally verified Voyager-class 3D world-building and Godot-aligned game runtime (`SceneTree` lifecycle/`%UniqueName`/`call_group`/`Area3D` layers, `UndoRedo` ring history, `PackedScene`, `Tween` + `BlendSpace1D/2D` + Event Tracks, `InputMap`, `CharacterBody3D` moving platforms, Multi-Layer `NavigationServer3D` + `NavLink3D` + live `NavObstacle3D` + RVO2, `AudioBus` DSP + `ReverbZone`, 6-plane frustum + CSM cascade culling + Multi-LOD `VisibilityRange` + Light importance sorting) usable by **any LLM** via **Native Pure-K MCP v7.0.0 (44 tools)**.

## Architecture (First-Principles Rendering & Authoring Pipeline)

Every frame runs a unified physical light-transport pipeline (`engine/application/render3d.k`, `shaders_texgen.k`, `shaders_env.k`, `shaders_pbr.k`, `shaders_post.k`):

1. **Pure-K `512×512` Anti-Aliased Vector & Typography Canvas Texture Engine (`engine/domain/tex_canvas.k`)**:
   - Synthesizes crisp, high-resolution graphic/typography decal textures on CPU (KRun-safe) with UTF-8 Latin-1 accent support (`À È É Ì Ò Ù ·`) and uploads up to 32 live layers into `decal_array` (`512×512×32`, 8× anisotropic + 4× mip-0 `dFdx`/`dFdy` supersampling).
   - 9 built-in presets usable declaratively in `.kxworld` or live via MCP `create_texture`: `eu_plate`, `rally_door`, `rally_banner`, `rally_chevron`, `cafe_sign`, `shop_sign`, `street_plaque`, `container_stencil`, `custom`.
2. **Pure-K Loop Subdivision Surfaces, Lathe & Loft (`engine/domain/subd.k`)**:
   - Arbitrary triangle-mesh Loop Subdivision (`subdivide: 1..2`, configurable sharp `crease_deg`), analytic revolution `build_lathe`, and ring-lofting `build_loft`, plus 45 procedural architectural/automotive/character/foliage kit builders (`geometry.k`, `geometry_kit.k`), binary glTF 2.0 / `.glb` (`gltf.k`), and `.obj` (`mesh_obj.k`).
3. **GPU-Baked `1024×1024` PBR & Alpha-Cutout Foliage Compiler (`shaders_texgen.k`)**:
   - Full 10-level mipmapped PBR triads (Albedo+Alpha/Height, Tangent Normal, ORM) with 8× anisotropic filtering: conifer pine boughs (`pine_cards`), Mediterranean oak sprays (`oak_cards`), sword-fern fronds (`fern_cards`), 3-scale crushed-granite wet asphalt, flat-topped hammered European granite cobblestones, furrowed conifer bark, lime stucco, terracotta barrel roof tiles, and forest floor needles/moss.
4. **Real 6-Face `256×256` 3D Scene Local Reflection Probe + Physical Sky IBL (`PROBE_FS`, `SKY_CUBE_FS`, `IRRADIANCE_FS`, `PMREM_FS`)**:
   - Renders real live 3D scene geometry (forest pines, stucco buildings, cobblestones, sky, lighting) from `probe_pos` (excluding hero interior within `probe_exclude_r`) directly into the `env_cube`, then convolves diffuse irradiance (`32×32×6`) and 5-mip GGX specular PMREM cubemaps alongside a 128-sample Hammersley BRDF LUT.
5. **Opaque + Porous Alpha-Cutout Shadows & 4-Target Hybrid OpenPBR G-Buffer (`PBR_FS`, `TRANS_FS`)**:
   - 3 texel-snapped CSM cascades (`2048²`) + primary local spotlight shadow map (`1024²`), including `CULL_NONE` alpha-cutout foliage shadows and 16-tap IGN-rotated Vogel-disk PCSS with receiver-plane slope depth bias.
   - 256-slot OpenPBR `MaterialGpu` SSBO (`96 B` each): Albedo, Roughness, Metallic, Clearcoat, Charlie Sheen, Wrapped+Backlit SSS, Emissive HDR, Refractive Transmission/IOR, 35 procedural material shaders, plus back-to-front sorted curved automotive glazing & turbulent refractive water (`TRANS_FS`).
6. **Dual-Scale Micro-Contact GTAO, SSGI, Cone-Traced SSR, 3D Froxel Volumetrics & Filmic Post (`shaders_post.k`)**:
   - Dual-scale Horizon Bent-Normal GTAO (`1.65m` macro + `0.26m` tight foot/tire/pot micro-contact pass), half-res 8-ray colored SSGI + 5-mip roughness×distance SSR with temporal bilateral denoising, `96×54×48` 3D Froxel volumetric fog & god-rays, motion-vector Catmull-Rom TAA, physical Bokeh DoF, 5-mip Karis bloom, and AgX Punchy / Khronos PBR Neutral / ACES tonemapping.
   - 12 diagnostic AOVs (`beauty, albedo, normal, shadow, wireframe, gtao, ssgi, decals, orm, ssr, volumetric, depth`).

## Godot-Aligned Runtime Subsystems (`engine/domain/*`, KRun-Safe)

Deeply inspired by Godot 4.x's foundational engine architecture (`github.com/godotengine/godot`), KX V6 provides six pure-K, KRun-verified gameplay and scene-graph subsystems wired natively into `kx_world` and `KX Breach`:

1. **SceneTree, NodePath, Groups, Signals, ProcessMode & Area3D (`engine/domain/scene_tree.k`)**: Generational `NodeId`/`RID` pool, dirty-flagged global `Transform3D` hierarchy propagation, `/root/...` & `../` `NodePath` lookup, multi-tag Groups, observer Signal bus, 5-mode pause hierarchy (`inherit`, `pausable`, `when_paused`, `always`, `disabled`), deferred `queue_free`/`flush_freed`, and spherical `Area3D` `body_entered`/`body_exited` triggers.
2. **Tween, Keyframe AnimationPlayer & AnimationTree StateMachine (`engine/domain/tween.k`)**: All 12 Godot `TransitionType` curves (`linear`, `sine`, `quint`, `quart`, `quad`, `expo`, `elastic`, `cubic`, `circ`, `bounce`, `back`, `spring`) × 4 `EaseType` modes (`in`, `out`, `in_out`, `out_in`), parallel & sequential step groups, loops, ping-pong, Catmull-Rom cubic keyframe clips, and cross-fade state machines.
3. **PackedScene Prefab Instancing (`engine/domain/world_ir.k`)**: `instantiate_prefab` merges any `.kxworld` scene cleanly into a live world under a unique prefix + offset position/rotation/scale without clobbering existing textures, materials, or meshes.
4. **NavigationServer3D: NavMap Baker, A* + Funnel & RVO2 Crowd Avoidance (`engine/domain/nav3d.k`)**: 2.5D walkable NavMesh baking (exact cell-center AABBs + circular obstacle rasterization for fountains, columns, trees & tables), deterministic binary-heap 8-neighbor A* with corner-cut prevention, supercover LOS Funnel string-pulling, and Reciprocal Velocity Obstacle (RVO2) local crowd avoidance.
5. **InputMap & CharacterBody3D (`engine/domain/input_map.k`, `engine/domain/char_body.k`, `engine/application/physics3d.k`)**: Named actions with deadzones, circularly-clamped `get_vector()` (eliminating `1.414×` diagonal speed boosts), 120ms input buffering, and multi-slide Box3D `CharacterBody3D` (`step_character_body`: 4-slide wall projection, `floor_max_angle`, stair auto-step, coyote time, downhill floor snap).
6. **AudioBus Hierarchy + DSP & Per-Instance Frustum Culling (`engine/domain/audio_bus.k`, `engine/application/audio_mix.k`, `engine/application/render3d.k`)**: Hierarchical `Master -> SFX / Ambience / Music / UI` dB/mute/solo routing + biquad LP/HP/BP, soft limiter, and Schroeder reverb; plus 6-plane Gribb-Hartmann per-instance frustum culling on custom Voyager batches (culling ~31%–68% offscreen instances after CSM shadow & reflection-probe passes with 0 extra GPU handles).

## Universal LLM Closed-Loop Authoring (`.kxworld` + Native MCP V7.0.0)

Any LLM can author, texture, animate, tween, undo/redo, multi-layer pathfind, carve dynamic obstacles, query overlaps, configure audio buses, simulate, render, and visually self-critique 3D worlds via the native Pure-K MCP JSON-RPC 2.0 stdio server (`./build/kx_world --mcp`, schema in `docs/llm_tool_schema.json`) or persistent NDJSON session (`./build/kx_world --session`):

```sh
# Native Pure-K MCP Server v7.0.0 (44 tools — zero Python/Node wrappers!)
./build/kx_world --mcp --width 1280 --height 720

# Headless multi-camera + multi-AOV render + JSON telemetry report (including frustum & CSM cascade culling stats)
./build/kx_world \
  --world games/voyager/scenes/wet_forest_rally.kxworld \
  --render-all \
  --out-dir build/voyager_out/rally \
  --warmup 16 \
  --aovs beauty,normal,gtao,ssgi,ssr \
  --report build/voyager_out/rally/report.json

# Interactive live-reload Godot-style Studio (SceneTree dock, Inspector, UndoRedo, Raycast-Picking, Playbar, Walk mode, auto hot-reload!)
# Keys: Tab toggle docks, LMB pick node, 1-4 cameras, F free-fly, C CharacterBody3D walk, WASD/QE, Right-Click look, Space physics/jump, P anim, G probe, R reload, F1-F8 AOVs, F9 screenshot
make voyager
```

### 44 Universal LLM Voyager V7 MCP Tools
- **World, Prefabs, History & Discovery**: `catalog`, `load_world`, `load_world_inline`, `patch_world`, `instantiate_prefab`, `undo`, `redo`, `export_world`
- **Live Scene Authoring (Partial-Field Upsert)**: `create_texture`, `add_node`, `update_node`, `delete_node`, `set_material`, `set_environment`, `set_animation`, `capture_probe`
- **Godot SceneTree, Signals, Tweens, AnimationTree & AudioServer**: `scene_tree`, `query_group`, `set_pause`, `emit_signal`, `add_tween`, `set_state_machine`, `set_audio_bus`
- **Multi-Layer NavigationServer3D & Spatial Physics QA**: `bake_navmesh`, `add_nav_link`, `add_nav_obstacle`, `find_path`, `spawn_agent`, `step_agents`, `raycast`, `query_overlap_sphere`, `check_overlaps`, `snap_to_ground`, `frame_nodes`, `inspect_camera`
- **Simulation & Multimodal Rendering**: `step_physics`, `physics_state`, `render_view`, `render_sequence`, `render_turntable`
- **Solid modeling**: `pipe_spec`, `eval_pipe`, `export_model`, `inspect_model`

### Flagship Benchmarks
- [`games/voyager/scenes/wet_forest_rally.kxworld`](../games/voyager/scenes/wet_forest_rally.kxworld): Photorealistic Pacific Northwest wet pine forest, rain-slicked tarmac with eroded gravel-to-moss shoulders, widebody Group-B/Rally1 hero car with translucent curved glazing revealing a 3D roll cage & racing helmets, live `tex_canvas` plates & door decals, 6-face local reflection probe, and smooth-min basalt boulders.
- [`games/voyager/scenes/bite_size_town.kxworld`](../games/voyager/scenes/bite_size_town.kxworld): Sunlit Mediterranean piazza, hammered European granite cobblestones, warm stucco townhouses with dark glossy smoked café glass & glowing brass pendant lamps, crisp `tex_canvas` Italian shop signs & street plaque, triple-arch limestone viaduct framing grounded Tuscan hilltop villas, turquoise refractive fountain, animated Pixar-style fur critter, and Box3D dynamic crates.

### Verification
Run `make test` to execute architecture boundary validation (`make boundaries`), static checks, KRun unit suites (`engine-test`, `relay-test`), `KX Breach` multi-client LAN + KRun kernel + 119→0 GPU/Box3D/Audio/Process leak tests (`breach-test`, `leak-test`), and `voyager-test`.
