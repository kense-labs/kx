# Each context owns its executables and checks. K resolves imports from
# the workspace root, including for entry points under bin/ and tests/.
ifneq ($(wildcard /opt/homebrew/bin),)
# PATH is part of K's native package cache key. Preserve the caller's
# toolchain order and reuse the locked build cache across recursive make.
ifeq ($(filter /opt/homebrew/bin,$(subst :, ,$(PATH))),)
export PATH := $(PATH):/opt/homebrew/bin
endif
endif
K ?= k
ZIG ?= $(if $(wildcard /opt/homebrew/bin/zig),/opt/homebrew/bin/zig,zig)
KRUN ?= $(if $(wildcard ../krun/build/krun),../krun/build/krun,krun)
ifneq ($(wildcard ../knix/build/knix),)
export KRUN_KNIX_BIN ?= $(abspath ../knix/build/knix)
endif
ARCH ?= $(if $(filter arm64 aarch64,$(shell uname -m)),aarch64,x86_64)
# On Darwin arm64 the knix runner in KRun 2.2.0 fails to run some
# optimized Linux guests. Skip LLVM IR passes in that combination while
# retaining K and machine code optimization. Override for other runners.
GUEST_C_OPT ?= -O2 $(if $(filter Darwin-aarch64,$(shell uname -s)-$(ARCH)),-Xclang -disable-llvm-passes)
GUEST_ARCH_FLAGS := $(if $(filter aarch64,$(ARCH)),-mcpu=generic+reserve_x18,)
OUT := build/$(ARCH)
KFLAGS := --offline --locked --stdlib $(CURDIR)
CORE := $(wildcard engine/*/*.k)
SDK_API := engine/kx.k
GAME_FILES := $(wildcard games/*/*/*.k)
ENGINE_MODULES := $(filter-out engine/tests/%,$(CORE))
.DEFAULT_GOAL := all

.PHONY: all check boundaries engine-test test verify verify-iris verify-frozen verify-k verify-k-legacy verify-tla-ai verify-tla-mutants v4-baseline v4-host-preflight v4-wiring-audit v4-ga-evidence v4-ga-verify v4-gate network-gate network-pressure-regression bench mcp-smoke mcp-daemon-test gpu-hiz-test gpu-box-views-test gpu-vnext-test gpu-bench ue5-parity-test ue5-production-test ue5-v2-slice-test ue5-v3-test kx-server-test kx-server-pressure-test net-ue5-test agent mcp mcp-test
all: $(OUT)/engine_tests

# Build a pure K simulation or test guest for KRun.
# Reserve x18 on aarch64 so large binaries never exhaust Knix's Darwin x18 trampoline pool.
define guest
	mkdir -p $(OUT)
	$(K) $(KFLAGS) --standalone -O2 -o $@.c $<
	$(ZIG) cc -target $(ARCH)-linux-musl $(GUEST_ARCH_FLAGS) -static -fPIE $(GUEST_C_OPT) -DK_STACK_RESERVE=8388608 $@.c -o $@
endef

# Use GUEST_C_OPT (-O2 -Xclang -disable-llvm-passes on Darwin-aarch64) so the
# expanded engine test guest stays within Knix's AArch64 ELF size cap; native
# `--debug` checks still run on every `engine-test` invocation below.
$(OUT)/engine_tests: engine/tests/engine_tests.k $(ENGINE_MODULES) Makefile
	$(guest)

.PHONY: engine-native-test engine-knix-test
engine-native-test:
	$(K) run engine/tests/engine_tests.k $(KFLAGS) --debug
	$(K) run tools/architecture.k $(KFLAGS) -- $(CORE) $(SDK_API)

engine-test: $(OUT)/engine_tests engine-native-test
	$(KRUN) run -- $(abspath $<)

# On Linux the suite reserves 151 guarded 8 MiB stacks. KRun 2.2's
# run command has no memory option. Offer a separate Knix test.
engine-knix-test: $(OUT)/engine_tests engine-native-test
	$(or $(KRUN_KNIX_BIN),knix) run --mem-limit 1536 -- $(abspath $<)

# An engine checkout does not need a training fixture or showcase game.
-include fixtures/relay/relay.mk
-include games/breach/breach.mk
-include games/voyager/voyager.mk
-include sim/robot/robot.mk

boundaries:
	$(K) audit
	python3 -B tools/sdk.py
	$(K) run tools/architecture.k $(KFLAGS) -- $(CORE) $(SDK_API) $(RELAY_FILES) $(GAME_FILES) $(ROBOT_FILES)

SDK_FLAGS ?= --offline
.PHONY: sdk-test sdk-native-test flagship flagship-preview m0-check m0-color m0-profile m0-trace
sdk-test: boundaries
	python3 -B tools/m0_frames_test.py
	python3 -B tools/m0_capture_test.py
	python3 -B games/flagship/tools/measure_rain_test.py
	K="$(K)" python3 -B tools/sdk_test.py $(if $(SDK_FLAGS),,--warm)

sdk-native-test: boundaries
	K="$(K)" K_GFX_NATIVE_SWAPCHAIN=1 python3 -B tools/sdk_test.py --native $(if $(SDK_FLAGS),,--warm)

flagship: boundaries
	mkdir -p build
	cd games/flagship && $(K) build $(SDK_FLAGS) --locked --stdlib ../.. -O2 -o ../../build/flagship

flagship-preview: flagship
	K_GFX_NATIVE_SWAPCHAIN=1 build/flagship 1280 720 3600 show

M0_WIDTH ?= 3840
M0_HEIGHT ?= 2160
M0_FRAMES ?= 240
M0_BACKEND ?= 3
M0_SETTINGS = --width $(M0_WIDTH) --height $(M0_HEIGHT) --backend $(M0_BACKEND)
m0-check: flagship
	python3 -B tools/m0_capture.py $(M0_SETTINGS) --frames 5 --mode check

m0-color: flagship
	python3 -B tools/m0_capture.py $(M0_SETTINGS) --frames 3 --mode check --replay

m0-profile: flagship
	python3 -B tools/m0_capture.py $(M0_SETTINGS) --frames $(M0_FRAMES) --mode profile

m0-trace: flagship
	python3 -B tools/m0_capture.py $(M0_SETTINGS) --frames $(M0_FRAMES) --mode profile --trace

# The programmable SDL_GPU path owns its swapchain. The M0 fixed native
# pipeline and its tracing contract remain independent.
RAIN_WIDTH ?= 3840
RAIN_HEIGHT ?= 2160
RAIN_FRAMES ?= 240
RAIN_PYTHON ?= python3
RAIN_RUN = K_GFX_NATIVE_SWAPCHAIN=0 $(RAIN_PYTHON) -B games/flagship/tools/measure_rain.py
.PHONY: rain rain-preview rain-check rain-profile rain-video rain-reference
rain: boundaries
	mkdir -p build/rain
	$(RAIN_PYTHON) -B games/flagship/tools/cook_rain.py --out build/rain/scene
	cd games/flagship && $(K) build bin/rain.k $(SDK_FLAGS) --locked --stdlib ../.. -O2 -o ../../build/rain/kx-rain

rain-preview: rain
	K_GFX_NATIVE_SWAPCHAIN=0 build/rain/kx-rain 1600 900 1800 show 0 100 build/rain/scene build/rain/view

rain-check: rain
	$(RAIN_RUN) check --width $(RAIN_WIDTH) --height $(RAIN_HEIGHT)

rain-reference: rain
	$(RAIN_RUN) reference --width $(RAIN_WIDTH) --height $(RAIN_HEIGHT)

rain-profile: rain
	$(RAIN_RUN) profile --width $(RAIN_WIDTH) --height $(RAIN_HEIGHT) --frames $(RAIN_FRAMES)

rain-video: rain
	$(RAIN_RUN) video --width 1920 --height 1080 --frames 180

check: boundaries
	$(K) check $(KFLAGS)
	cd games/flagship && $(K) check --offline --locked --stdlib ../..
	cd games/flagship && $(K) check bin/rain.k --offline --locked --stdlib ../..
	@set -e; for file in engine/tests/*.k $(RELAY_ENTRY) $(BREACH_ENTRY) $(VOYAGER_ENTRY) $(ROBOT_ENTRY); do $(K) check "$$file" $(KFLAGS); done

.PHONY: native-test native-gpu-test regression-test asset-render-test udp-game-test crossing-test scene-test

build/gltf_render: tools/gltf_render.k $(ENGINE_MODULES) Makefile
	mkdir -p build
	$(K) build $< $(KFLAGS) -o $@

build/sphere_tests build/multi_asset_tests: build/%: engine/tests/%.k $(ENGINE_MODULES) Makefile k.lock
	mkdir -p build
	$(K) build $< $(KFLAGS) -o $@

build/%_tests: $(BREACH)/tests/%_tests.k $(BREACH_DEPS)
	mkdir -p build
	$(K) build $< $(KFLAGS) -o $@

build/scene build/crossing: build/%: $(BREACH)/bin/%.k $(BREACH_DEPS)
	mkdir -p build
	$(K) build $< $(KFLAGS) -o $@

crossing-test: build/crossing
	./build/crossing --wheel-hz 480

scene-test: build/scene
	python3 $(BREACH)/tests/scene_tool_test.py ./build/scene

regression-test: crossing-test scene-test
	$(K) run engine/tests/gltf_tests.k $(KFLAGS)
	$(K) run $(BREACH)/tests/scene_tests.k $(KFLAGS)
	$(K) run $(BREACH)/tests/scenery_tests.k $(KFLAGS)
	$(K) run $(BREACH)/tests/udp_room_tests.k $(KFLAGS)

asset-render-test: build/gltf_render build/sphere_tests build/multi_asset_tests build/material_gpu_tests build/scene_visual_tests build/scene build/breach
	./build/gltf_render
	./build/sphere_tests
	./build/multi_asset_tests
	./build/material_gpu_tests
	./build/scene_visual_tests
	python3 $(BREACH)/tests/scene_tool_test.py ./build/scene ./build/breach

# Native path for installations without a Linux guest runner.
native-test: check regression-test robot-test build/breach_tests
	$(K) run engine/tests/engine_tests.k $(KFLAGS)
	$(K) run $(RELAY)/tests/tests.k $(KFLAGS)
	$(K) run $(RELAY)/bin/relay.k $(KFLAGS) < $(RELAY)/actions.txt > build/native-trace.jsonl
	diff -u $(RELAY)/trace.jsonl build/native-trace.jsonl
	$(K) run $(BREACH)/tests/udp_sync_e2e_tests.k $(KFLAGS)
	./build/breach_tests

# The OS leak check deliberately looks for any live Breach process. In a
# parallel suite, wait for it before launching the scene and UDP smoke tests.
# Standalone native targets still work without the guest runner.
ifneq ($(filter test breach-test leak-test,$(MAKECMDGOALS)),)
asset-render-test udp-game-test: | leak-test
endif

udp-game-test: build/breach
	python3 $(BREACH)/tests/udp_game_test.py ./build/breach

native-gpu-test: asset-render-test robot-render-test udp-game-test build/breach
	./build/breach --smoke --frames 100 --before build/breach_before.png --after build/breach_after.png

test: mcp-test voyager-test check engine-test relay-test breach-test regression-test asset-render-test robot-test robot-render-test udp-game-test gpu-hiz-test gpu-box-views-test network-pressure-regression

# Build once for MCP clients. Reserve stdout for JSON-RPC, including on a fresh build.
agent: build/kx build/kx_world

mcp:
	@$(MAKE) --no-print-directory agent >&2 && exec python3 -B tools/kx_mcp.py

mcp-test: agent
	python3 -B games/voyager/tests/world_mcp_test.py --kx "$(abspath build/kx)" --world "$(abspath build/kx_world)"
	python3 -B sim/robot/tests/mcp_test.py --kx "$(abspath build/kx)"
	python3 -B sim/robot/tests/mcp_test.py --kx "$(abspath build/kx)" --world "$(abspath build/kx_world)"
	python3 -B sim/robot/tests/robot_world_test.py "$(abspath build/kx)" "$(abspath build/kx_world)"

VERIFY_JOBS ?= 1
verify:
	python3 -B verification/current-v7.py --jobs $(VERIFY_JOBS)
	$(MAKE) --no-print-directory verify-iris

# Verify the actual dedicated server's generated code after the frozen
# inventory and current V7 checks. Never share a worker pool with V7.
verify-iris:
	python3 -B verification/verify_iris.py

verify-frozen:
	python3 verification/verify.py

v4-baseline:
	python3 -B tools/v4_baseline.py --out "$(if $(OUT_FILE),$(OUT_FILE),reports/v4_baseline/$(shell uname -s)-$(ARCH)/identity.json)" \
		--backend "$(if $(BACKEND),$(BACKEND),unknown)" \
		--scene "$(if $(SCENE),$(SCENE),kx_v4_100k_instances)" \
		--notes "identity capture only; populate measurements from a real run; schema includes k-gfx revision, lock digests and domain module count"

v4-host-preflight:
	@test -n "$(HOST)" || (echo "HOST=<name> is required" >&2; exit 2)
	@test -n "$(BACKEND)" || (echo "BACKEND=<Metal|D3D12|Vulkan|SDL_GPU> is required" >&2; exit 2)
	@test -n "$(OUT_FILE)" || (echo "OUT_FILE=<preflight.json> is required" >&2; exit 2)
	python3 -B tools/v4_host_preflight.py --host "$(HOST)" --backend "$(BACKEND)" --out "$(OUT_FILE)" $(if $(SSH_TARGET),--ssh-target "$(SSH_TARGET)")

v4-wiring-audit:
	python3 -B tools/v4_wiring_audit.py --root . $(if $(OUT_FILE),--out "$(OUT_FILE)")

v4-ga-evidence:
	@test -n "$(OUT_FILE)" || (echo "OUT_FILE=<ga-evidence.json> is required" >&2; exit 2)
	@test -n "$(HOST)" || (echo "HOST=<host> is required" >&2; exit 2)
	@test -n "$(BACKEND)" || (echo "BACKEND=<Metal|D3D12|Vulkan|SDL_GPU> is required" >&2; exit 2)
	python3 -B tools/ga_evidence.py generate --root . --out "$(OUT_FILE)" --host "$(HOST)" --backend "$(BACKEND)" \
		$(if $(SCENE),--scene "$(SCENE)") $(if $(SCENE_FILE),--scene-file "$(SCENE_FILE)") \
		$(if $(BASELINE),--baseline "$(BASELINE)") $(if $(PREFLIGHT),--preflight "$(PREFLIGHT)") \
		$(if $(PERFORMANCE),--performance "$(PERFORMANCE)") $(foreach G,$(GATE),--gate "$(G)") \
		--status "$(if $(STATUS),$(STATUS),pending)" $(if $(NOTES),--notes "$(NOTES)")

v4-ga-verify:
	@test -n "$(REPORT)" || (echo "REPORT=<ga-evidence.json> is required" >&2; exit 2)
	python3 -B tools/ga_evidence.py validate --root . --report "$(REPORT)" $(if $(MAX_AGE_HOURS),--max-age-hours "$(MAX_AGE_HOURS)")

v4-gate:
	@test -n "$(REPORT)" || (echo "REPORT=<performance.json> is required" >&2; exit 2)
	python3 -B tools/validate_v4_report.py --report "$(REPORT)" --release

verify-k:
	python3 -B tools/verify_domain_test.py
	python3 -B tools/verify_domain.py --compiler "$(K)"

verify-k-legacy:
	@set -e; for f in \
		engine/domain/ecs.k \
		engine/domain/spatial_index.k \
		engine/domain/snapshot.k \
		engine/domain/profiler.k \
		engine/domain/gltf.k \
		engine/domain/anim_graph.k \
		engine/domain/terrain.k \
		engine/domain/nav3d.k \
		engine/domain/ai_bt.k \
		engine/domain/ai_utility.k \
		engine/domain/ai_grid.k \
		engine/domain/ai_eqs.k \
		engine/domain/agent_protocol.k \
		engine/domain/audio_bank.k \
		engine/domain/selection.k \
		engine/domain/net_lockstep.k \
		engine/domain/type_registry.k \
		engine/domain/semantic_layers.k \
		engine/domain/resource_db.k \
		engine/domain/scene_inherit.k \
		engine/domain/render_server.k \
		engine/domain/surface_shader.k \
		engine/domain/material_graph.k \
		engine/domain/task_plan.k \
		engine/domain/world_stream.k \
		engine/domain/ui_control.k \
		engine/domain/export_preset.k \
		engine/domain/culling.k \
		engine/domain/signal_bus.k \
		engine/domain/scene_runtime.k \
		engine/domain/anim_state.k \
		engine/domain/ik.k \
		engine/domain/trigger_volume.k \
		engine/domain/verlet_sim.k \
		engine/domain/audio_dsp.k \
		engine/domain/audio_music.k \
		engine/domain/net_bitstream.k \
		engine/domain/net_rollback.k \
		engine/domain/net_interest.k \
		engine/domain/meshlet.k \
		engine/domain/ai_goap.k \
		engine/domain/ai_perception.k \
		engine/domain/gameplay_tags.k \
		engine/domain/sequencer.k \
		engine/domain/procgen_wfc.k \
		engine/domain/sdf_scene.k \
		engine/domain/vsm_pages.k \
		engine/domain/niagara_fx.k \
		engine/domain/anim_motion_match.k \
		engine/domain/anim_retarget.k \
		engine/domain/morph_target.k \
		engine/domain/fracture.k \
		engine/domain/ktx2.k \
		engine/domain/virtual_tex.k \
		engine/domain/audio_metasound.k \
		engine/domain/net_iris.k \
		engine/domain/net_prediction.k \
		engine/domain/gizmo.k \
		engine/domain/pcg_graph.k \
		engine/domain/blueprint_vm.k \
		engine/domain/pak_archive.k \
		engine/domain/groom_hair.k \
		engine/domain/landscape_lod.k \
		engine/domain/mass_crowd.k \
		engine/domain/state_tree.k \
		engine/domain/chaos_vehicle.k \
		engine/domain/chaos_field.k \
		engine/domain/save_game.k \
		engine/domain/enhanced_input.k \
		engine/domain/loc_table.k \
		engine/domain/bvh_gpu.k \
		engine/domain/audio_acoustics.k \
		engine/domain/world_ofpa.k \
		engine/domain/asset_cooker.k \
		engine/domain/camera_rig.k \
		engine/domain/smart_object.k \
		engine/domain/water_buoyancy.k \
		engine/domain/spline_mesh.k \
		engine/domain/replay_stream.k \
		engine/domain/pso_cache.k \
		engine/domain/node_graph_ui.k \
		engine/domain/usd_ascii.k \
		engine/domain/irradiance_probe.k \
		engine/domain/gas_abilities.k \
		engine/domain/time_of_day.k \
		engine/domain/pose_warp.k \
		engine/domain/biome_foliage.k \
		engine/domain/narrative_graph.k \
		engine/domain/inventory_craft.k \
		engine/domain/audio_synth.k \
		engine/domain/anim_montage.k \
		engine/domain/xpbd_joints.k \
		engine/domain/net_lobby.k \
		engine/domain/squad_tactics.k \
		engine/domain/data_curves.k \
		engine/domain/post_volume.k \
		engine/domain/mesh_slice.k \
		engine/domain/ballistics.k \
		engine/domain/voice_chat.k \
		engine/domain/patch_manifest.k \
		engine/domain/gameplay_meta.k \
		engine/domain/ai_diagnostics.k \
		engine/domain/ai_playtest.k \
		engine/domain/physics_ccd.k \
		engine/domain/audio_convolve.k \
		engine/domain/het_volume.k \
		engine/domain/restir_lights.k \
		engine/domain/ai_scene_diff.k \
		engine/domain/facial_rig.k \
		engine/domain/surface_cards.k \
		engine/domain/asset_stream.k \
		engine/domain/trimesh_bvh.k \
		engine/domain/audio_stream.k \
		engine/domain/ai_director.k \
		engine/domain/substrate_slab.k \
		engine/domain/anim_dynamics.k \
		engine/domain/gameplay_cues.k \
		engine/domain/nav_hpa.k \
		engine/domain/movie_queue.k \
		engine/domain/post_accessibility.k \
		engine/domain/control_rig.k \
		engine/domain/debris_sleep.k \
		engine/domain/attr_aggregator.k \
		engine/domain/rep_graph.k \
		engine/domain/celestial_sky.k \
		engine/domain/mesh_uv_check.k \
		engine/domain/audio_ducking.k \
		engine/domain/asset_registry.k \
		engine/domain/stream_sources.k \
		engine/domain/world_ir.k \
		engine/domain/mesh_obj.k \
		engine/domain/model_pipe.k \
		engine/domain/net_udp.k \
		engine/domain/net_sync.k \
		engine/domain/destruction.k \
		engine/domain/scene_tree.k \
		engine/domain/solid_model.k \
		engine/domain/acceptance.k \
		engine/domain/timing.k \
		engine/domain/learning.k \
		engine/domain/animation.k \
		engine/domain/sensing.k \
		engine/domain/ui_theme.k \
		engine/domain/input.k \
		engine/domain/lifecycle.k \
		engine/domain/audio_hdr.k \
		engine/domain/spatial.k \
		engine/domain/session.k \
		engine/domain/undo_redo.k \
		engine/domain/input_map.k \
		engine/domain/materials.k \
		engine/domain/char_body.k \
		engine/domain/skeleton.k \
		engine/domain/machine.k \
		engine/domain/audio_bus.k \
		engine/domain/particles.k \
		engine/domain/tween.k \
		engine/domain/subd.k \
		engine/domain/tex_canvas.k \
		engine/domain/geometry.k \
		engine/domain/geometry_kit.k \
		engine/domain/rdg_graph.k \
		engine/domain/nanite_stream.k \
		engine/domain/mesh_sdf_bake.k \
		engine/domain/compress_lz.k \
		engine/domain/ddc_cache.k \
		engine/domain/hdr_exr.k \
		engine/domain/usd_stage.k \
		engine/domain/anim_inertial.k \
		engine/domain/net_secure_session.k \
		engine/domain/crash_report.k \
		engine/domain/sky_lut.k \
		engine/domain/async_io_ring.k \
		engine/domain/gameplay_tick.k \
		engine/domain/dedicated_server.k; do \
		echo "==> k verify $$f"; \
		$(K) verify "$$f" $(KFLAGS) --solver builtin --stats; \
	done

$(OUT)/mcp_smoke_tests: engine/tests/mcp_smoke_tests.k $(ENGINE_MODULES) Makefile
	$(guest)

mcp-smoke: $(OUT)/mcp_smoke_tests
	$(KRUN) run -- $(abspath $<)

verify-tla-ai:
	@set -e; \
	JAVA_BIN="$${JAVA:-/opt/homebrew/opt/openjdk/bin/java}"; \
	JAR="$${TLA2TOOLS_JAR:-$$HOME/.cache/model-check-design/tla2tools-1.7.4.jar}"; \
	MCD="$${DMOKA_SKILLS:-$$HOME/.gemini/config/plugins/dmoka-skills/skills}/model-check-design/scripts/model-check-design.sh"; \
	for pair in \
		"specs/tla/LockstepSync.tla:specs/tla/LockstepSync.cfg" \
		"specs/tla/LockstepSync.tla:specs/tla/LockstepSyncLarger.cfg" \
		"specs/tla/AgentTransaction.tla:specs/tla/AgentTransaction.cfg" \
		"specs/tla/AgentTransaction.tla:specs/tla/AgentTransactionLarger.cfg" \
		"specs/tla/ChunkTerrainSync.tla:specs/tla/ChunkTerrainSync.cfg" \
		"specs/tla/ChunkTerrainSync.tla:specs/tla/ChunkTerrainSyncLarger.cfg" \
		"specs/tla/TaskGraphBarrier.tla:specs/tla/TaskGraphBarrier.cfg" \
		"specs/tla/TaskGraphBarrier.tla:specs/tla/TaskGraphBarrierLarger.cfg" \
		"specs/tla/ResourceLruEviction.tla:specs/tla/ResourceLruEviction.cfg" \
		"specs/tla/ResourceLruEviction.tla:specs/tla/ResourceLruEvictionLarger.cfg" \
		"specs/tla/ClusterBufferLifecycle.tla:specs/tla/ClusterBufferLifecycle.cfg" \
		"specs/tla/ClusterBufferLifecycle.tla:specs/tla/ClusterBufferLifecycleLarger.cfg" \
		"specs/tla/SignalDispatchCycle.tla:specs/tla/SignalDispatchCycle.cfg" \
		"specs/tla/SignalDispatchCycle.tla:specs/tla/SignalDispatchCycleLarger.cfg" \
		"specs/tla/AnimStateMachine.tla:specs/tla/AnimStateMachine.cfg" \
		"specs/tla/AnimStateMachine.tla:specs/tla/AnimStateMachineLarger.cfg" \
		"specs/tla/RollbackNetcode.tla:specs/tla/RollbackNetcode.cfg" \
		"specs/tla/RollbackNetcode.tla:specs/tla/RollbackNetcodeLarger.cfg" \
		"specs/tla/InterestReplication.tla:specs/tla/InterestReplication.cfg" \
		"specs/tla/InterestReplication.tla:specs/tla/InterestReplicationLarger.cfg" \
		"specs/tla/GoapPlannerTermination.tla:specs/tla/GoapPlannerTermination.cfg" \
		"specs/tla/GoapPlannerTermination.tla:specs/tla/GoapPlannerTerminationLarger.cfg" \
		"specs/tla/WfcPropagation.tla:specs/tla/WfcPropagation.cfg" \
		"specs/tla/WfcPropagation.tla:specs/tla/WfcPropagationLarger.cfg" \
		"specs/tla/NaniteClusterDag.tla:specs/tla/NaniteClusterDag.cfg" \
		"specs/tla/NaniteClusterDag.tla:specs/tla/NaniteClusterDagLarger.cfg" \
		"specs/tla/VsmPagePool.tla:specs/tla/VsmPagePool.cfg" \
		"specs/tla/VsmPagePool.tla:specs/tla/VsmPagePoolLarger.cfg" \
		"specs/tla/LumenCacheSync.tla:specs/tla/LumenCacheSync.cfg" \
		"specs/tla/LumenCacheSync.tla:specs/tla/LumenCacheSyncLarger.cfg" \
		"specs/tla/VirtualTexStream.tla:specs/tla/VirtualTexStream.cfg" \
		"specs/tla/VirtualTexStream.tla:specs/tla/VirtualTexStreamLarger.cfg" \
		"specs/tla/AudioBusGraph.tla:specs/tla/AudioBusGraph.cfg" \
		"specs/tla/AudioBusGraph.tla:specs/tla/AudioBusGraphLarger.cfg" \
		"specs/tla/LagCompRewind.tla:specs/tla/LagCompRewind.cfg" \
		"specs/tla/LagCompRewind.tla:specs/tla/LagCompRewindLarger.cfg" \
		"specs/tla/NaniteTwoPassHiZ.tla:specs/tla/NaniteTwoPassHiZ.cfg" \
		"specs/tla/NaniteTwoPassHiZ.tla:specs/tla/NaniteTwoPassHiZLarger.cfg" \
		"specs/tla/PieSnapshotLifecycle.tla:specs/tla/PieSnapshotLifecycle.cfg" \
		"specs/tla/PieSnapshotLifecycle.tla:specs/tla/PieSnapshotLifecycleLarger.cfg" \
		"specs/tla/LwcOriginRebase.tla:specs/tla/LwcOriginRebase.cfg" \
		"specs/tla/LwcOriginRebase.tla:specs/tla/LwcOriginRebaseLarger.cfg" \
		"specs/tla/NaniteVisBufferSplit.tla:specs/tla/NaniteVisBufferSplit.cfg" \
		"specs/tla/NaniteVisBufferSplit.tla:specs/tla/NaniteVisBufferSplitLarger.cfg" \
		"specs/tla/VsmShadowCacheCoherence.tla:specs/tla/VsmShadowCacheCoherence.cfg" \
		"specs/tla/VsmShadowCacheCoherence.tla:specs/tla/VsmShadowCacheCoherenceLarger.cfg" \
		"specs/tla/SvtFeedbackBudget.tla:specs/tla/SvtFeedbackBudget.cfg" \
		"specs/tla/SvtFeedbackBudget.tla:specs/tla/SvtFeedbackBudgetLarger.cfg" \
		"specs/tla/PcgGraphDeterminism.tla:specs/tla/PcgGraphDeterminism.cfg" \
		"specs/tla/PcgGraphDeterminism.tla:specs/tla/PcgGraphDeterminismLarger.cfg" \
		"specs/tla/StructuralCollapseGraph.tla:specs/tla/StructuralCollapseGraph.cfg" \
		"specs/tla/StructuralCollapseGraph.tla:specs/tla/StructuralCollapseGraphLarger.cfg" \
		"specs/tla/FroxelTemporalSync.tla:specs/tla/FroxelTemporalSync.cfg" \
		"specs/tla/FroxelTemporalSync.tla:specs/tla/FroxelTemporalSyncLarger.cfg" \
		"specs/tla/BlueprintVmFuelSafety.tla:specs/tla/BlueprintVmFuelSafety.cfg" \
		"specs/tla/BlueprintVmFuelSafety.tla:specs/tla/BlueprintVmFuelSafetyLarger.cfg" \
		"specs/tla/PakAssetIntegrity.tla:specs/tla/PakAssetIntegrity.cfg" \
		"specs/tla/PakAssetIntegrity.tla:specs/tla/PakAssetIntegrityLarger.cfg" \
		"specs/tla/AutoExposureAdapt.tla:specs/tla/AutoExposureAdapt.cfg" \
		"specs/tla/AutoExposureAdapt.tla:specs/tla/AutoExposureAdaptLarger.cfg" \
		"specs/tla/LumenTemporalReproj.tla:specs/tla/LumenTemporalReproj.cfg" \
		"specs/tla/LumenTemporalReproj.tla:specs/tla/LumenTemporalReprojLarger.cfg" \
		"specs/tla/StateTreeTransition.tla:specs/tla/StateTreeTransition.cfg" \
		"specs/tla/StateTreeTransition.tla:specs/tla/StateTreeTransitionLarger.cfg" \
		"specs/tla/LandscapeLodStitch.tla:specs/tla/LandscapeLodStitch.cfg" \
		"specs/tla/LandscapeLodStitch.tla:specs/tla/LandscapeLodStitchLarger.cfg" \
		"specs/tla/PakOverlayPriority.tla:specs/tla/PakOverlayPriority.cfg" \
		"specs/tla/PakOverlayPriority.tla:specs/tla/PakOverlayPriorityLarger.cfg" \
		"specs/tla/SaveGameMigration.tla:specs/tla/SaveGameMigration.cfg" \
		"specs/tla/SaveGameMigration.tla:specs/tla/SaveGameMigrationLarger.cfg" \
		"specs/tla/EnhancedInputStack.tla:specs/tla/EnhancedInputStack.cfg" \
		"specs/tla/EnhancedInputStack.tla:specs/tla/EnhancedInputStackLarger.cfg" \
		"specs/tla/GpuBvhTraversal.tla:specs/tla/GpuBvhTraversal.cfg" \
		"specs/tla/GpuBvhTraversal.tla:specs/tla/GpuBvhTraversalLarger.cfg" \
		"specs/tla/AssetCookReachability.tla:specs/tla/AssetCookReachability.cfg" \
		"specs/tla/AssetCookReachability.tla:specs/tla/AssetCookReachabilityLarger.cfg" \
		"specs/tla/OfpaActorMerge.tla:specs/tla/OfpaActorMerge.cfg" \
		"specs/tla/OfpaActorMerge.tla:specs/tla/OfpaActorMergeLarger.cfg" \
		"specs/tla/SmartObjectLease.tla:specs/tla/SmartObjectLease.cfg" \
		"specs/tla/SmartObjectLease.tla:specs/tla/SmartObjectLeaseLarger.cfg" \
		"specs/tla/ReplayScrubDeterminism.tla:specs/tla/ReplayScrubDeterminism.cfg" \
		"specs/tla/ReplayScrubDeterminism.tla:specs/tla/ReplayScrubDeterminismLarger.cfg" \
		"specs/tla/TlasBlasTraversal.tla:specs/tla/TlasBlasTraversal.cfg" \
		"specs/tla/TlasBlasTraversal.tla:specs/tla/TlasBlasTraversalLarger.cfg" \
		"specs/tla/NodeGraphAcyclic.tla:specs/tla/NodeGraphAcyclic.cfg" \
		"specs/tla/NodeGraphAcyclic.tla:specs/tla/NodeGraphAcyclicLarger.cfg" \
		"specs/tla/GasAbilityCooldown.tla:specs/tla/GasAbilityCooldown.cfg" \
		"specs/tla/GasAbilityCooldown.tla:specs/tla/GasAbilityCooldownLarger.cfg" \
		"specs/tla/ClothTearConstraint.tla:specs/tla/ClothTearConstraint.cfg" \
		"specs/tla/ClothTearConstraint.tla:specs/tla/ClothTearConstraintLarger.cfg" \
		"specs/tla/InventoryCraftAtomicity.tla:specs/tla/InventoryCraftAtomicity.cfg" \
		"specs/tla/InventoryCraftAtomicity.tla:specs/tla/InventoryCraftAtomicityLarger.cfg" \
		"specs/tla/QuestDagProgression.tla:specs/tla/QuestDagProgression.cfg" \
		"specs/tla/QuestDagProgression.tla:specs/tla/QuestDagProgressionLarger.cfg" \
		"specs/tla/FootLockHysteresis.tla:specs/tla/FootLockHysteresis.cfg" \
		"specs/tla/FootLockHysteresis.tla:specs/tla/FootLockHysteresisLarger.cfg" \
		"specs/tla/LobbyHostMigration.tla:specs/tla/LobbyHostMigration.cfg" \
		"specs/tla/LobbyHostMigration.tla:specs/tla/LobbyHostMigrationLarger.cfg" \
		"specs/tla/MontageNotifyOrder.tla:specs/tla/MontageNotifyOrder.cfg" \
		"specs/tla/MontageNotifyOrder.tla:specs/tla/MontageNotifyOrderLarger.cfg" \
		"specs/tla/XpbdJointBreakMonotonic.tla:specs/tla/XpbdJointBreakMonotonic.cfg" \
		"specs/tla/XpbdJointBreakMonotonic.tla:specs/tla/XpbdJointBreakMonotonicLarger.cfg" \
		"specs/tla/BallisticsEnergyBound.tla:specs/tla/BallisticsEnergyBound.cfg" \
		"specs/tla/BallisticsEnergyBound.tla:specs/tla/BallisticsEnergyBoundLarger.cfg" \
		"specs/tla/VoiceJitterOrder.tla:specs/tla/VoiceJitterOrder.cfg" \
		"specs/tla/VoiceJitterOrder.tla:specs/tla/VoiceJitterOrderLarger.cfg" \
		"specs/tla/PatchAtomicCommit.tla:specs/tla/PatchAtomicCommit.cfg" \
		"specs/tla/PatchAtomicCommit.tla:specs/tla/PatchAtomicCommitLarger.cfg" \
		"specs/tla/AiAuditGate.tla:specs/tla/AiAuditGate.cfg" \
		"specs/tla/AiAuditGate.tla:specs/tla/AiAuditGateLarger.cfg" \
		"specs/tla/PlaytestBudgetBound.tla:specs/tla/PlaytestBudgetBound.cfg" \
		"specs/tla/PlaytestBudgetBound.tla:specs/tla/PlaytestBudgetBoundLarger.cfg" \
		"specs/tla/CcdToiMonotonic.tla:specs/tla/CcdToiMonotonic.cfg" \
		"specs/tla/CcdToiMonotonic.tla:specs/tla/CcdToiMonotonicLarger.cfg" \
		"specs/tla/RestirReservoirInv.tla:specs/tla/RestirReservoirInv.cfg" \
		"specs/tla/RestirReservoirInv.tla:specs/tla/RestirReservoirInvLarger.cfg" \
		"specs/tla/FacialBlendNormalized.tla:specs/tla/FacialBlendNormalized.cfg" \
		"specs/tla/FacialBlendNormalized.tla:specs/tla/FacialBlendNormalizedLarger.cfg" \
		"specs/tla/ScenePatchAtomic.tla:specs/tla/ScenePatchAtomic.cfg" \
		"specs/tla/ScenePatchAtomic.tla:specs/tla/ScenePatchAtomicLarger.cfg" \
		"specs/tla/AssetResidencyBudget.tla:specs/tla/AssetResidencyBudget.cfg" \
		"specs/tla/AssetResidencyBudget.tla:specs/tla/AssetResidencyBudgetLarger.cfg" \
		"specs/tla/TriMeshRefitSafety.tla:specs/tla/TriMeshRefitSafety.cfg" \
		"specs/tla/TriMeshRefitSafety.tla:specs/tla/TriMeshRefitSafetyLarger.cfg" \
		"specs/tla/AudioStreamRingInv.tla:specs/tla/AudioStreamRingInv.cfg" \
		"specs/tla/AudioStreamRingInv.tla:specs/tla/AudioStreamRingInvLarger.cfg" \
		"specs/tla/AnimDynamicsConeInv.tla:specs/tla/AnimDynamicsConeInv.cfg" \
		"specs/tla/AnimDynamicsConeInv.tla:specs/tla/AnimDynamicsConeInvLarger.cfg" \
		"specs/tla/GameplayCueRefCount.tla:specs/tla/GameplayCueRefCount.cfg" \
		"specs/tla/GameplayCueRefCount.tla:specs/tla/GameplayCueRefCountLarger.cfg" \
		"specs/tla/MovieQueueLifecycle.tla:specs/tla/MovieQueueLifecycle.cfg" \
		"specs/tla/MovieQueueLifecycle.tla:specs/tla/MovieQueueLifecycleLarger.cfg" \
		"specs/tla/ControlRigOrderInv.tla:specs/tla/ControlRigOrderInv.cfg" \
		"specs/tla/ControlRigOrderInv.tla:specs/tla/ControlRigOrderInvLarger.cfg" \
		"specs/tla/DebrisSleepBudget.tla:specs/tla/DebrisSleepBudget.cfg" \
		"specs/tla/DebrisSleepBudget.tla:specs/tla/DebrisSleepBudgetLarger.cfg" \
		"specs/tla/RepGraphBudgetInv.tla:specs/tla/RepGraphBudgetInv.cfg" \
		"specs/tla/RepGraphBudgetInv.tla:specs/tla/RepGraphBudgetInvLarger.cfg" \
		"specs/tla/MeshQaGateInv.tla:specs/tla/MeshQaGateInv.cfg" \
		"specs/tla/MeshQaGateInv.tla:specs/tla/MeshQaGateInvLarger.cfg" \
		"specs/tla/AudioVoiceStealInv.tla:specs/tla/AudioVoiceStealInv.cfg" \
		"specs/tla/AudioVoiceStealInv.tla:specs/tla/AudioVoiceStealInvLarger.cfg" \
		"specs/tla/StreamSourceUnionInv.tla:specs/tla/StreamSourceUnionInv.cfg" \
		"specs/tla/StreamSourceUnionInv.tla:specs/tla/StreamSourceUnionInvLarger.cfg" \
		"specs/tla/RdgTransientAlias.tla:specs/tla/RdgTransientAlias.cfg" \
		"specs/tla/RdgTransientAlias.tla:specs/tla/RdgTransientAliasLarger.cfg" \
		"specs/tla/NanitePageStream.tla:specs/tla/NanitePageStream.cfg" \
		"specs/tla/NanitePageStream.tla:specs/tla/NanitePageStreamLarger.cfg" \
		"specs/tla/WorldPartitionDiskSync.tla:specs/tla/WorldPartitionDiskSync.cfg" \
		"specs/tla/WorldPartitionDiskSync.tla:specs/tla/WorldPartitionDiskSyncLarger.cfg" \
		"specs/tla/NetSecureSession.tla:specs/tla/NetSecureSession.cfg" \
		"specs/tla/NetSecureSession.tla:specs/tla/NetSecureSessionLarger.cfg" \
		"specs/tla/RdgAsyncBarrier.tla:specs/tla/RdgAsyncBarrier.cfg" \
		"specs/tla/RdgAsyncBarrier.tla:specs/tla/RdgAsyncBarrierLarger.cfg" \
		"specs/tla/AsyncIoRing.tla:specs/tla/AsyncIoRing.cfg" \
		"specs/tla/AsyncIoRing.tla:specs/tla/AsyncIoRingLarger.cfg" \
		"specs/tla/GameplayTickOrder.tla:specs/tla/GameplayTickOrder.cfg" \
		"specs/tla/GameplayTickOrder.tla:specs/tla/GameplayTickOrderLarger.cfg"; do \
		spec="$${pair%%:*}"; cfg="$${pair#*:}"; \
		JAVA="$$JAVA_BIN" TLA2TOOLS_JAR="$$JAR" bash "$$MCD" "$$spec" --config "$$cfg"; \
	done

verify-tla-mutants:
	python3 tools/check_tla_mutants.py

bench:
	@mkdir -p build
	$(K) build benchmarks/ai_native_bench.k $(KFLAGS) -O2 -o build/ai_native_bench
	./build/ai_native_bench

gpu-box-views-test:
	@if test -n "$(MATERIAL_CAPTURE)" && test -z "$(CAPTURE)"; then echo "MATERIAL_CAPTURE requires CAPTURE" >&2; exit 1; fi
	python3 -B tools/compare_box_views_test.py
	python3 -B tools/compare_materials_test.py
	mkdir -p build
	$(K) build engine/tests/box_views_e2e.k $(KFLAGS) -o build/box_views
	./build/box_views $(if $(CAPTURE),--capture "$(CAPTURE)") $(if $(MATERIAL_CAPTURE),--materials "$(MATERIAL_CAPTURE)")

gpu-hiz-test:
	@mkdir -p build
	$(K) build engine/tests/gpu_hiz_e2e.k $(KFLAGS) -o build/gpu_hiz_e2e
	./build/gpu_hiz_e2e

gpu-vnext-test:
	@mkdir -p build
	$(K) build games/voyager/tests/gpu_vnext_e2e_tests.k $(KFLAGS) -o build/gpu_vnext_e2e_tests
	./build/gpu_vnext_e2e_tests

ue5-parity-test:
	@mkdir -p build
	$(K) build games/voyager/tests/gpu_ue5_parity_e2e_tests.k $(KFLAGS) -o build/gpu_ue5_parity_e2e_tests
	./build/gpu_ue5_parity_e2e_tests

ue5-production-test:
	@mkdir -p build
	$(K) build games/voyager/tests/ue5_production_e2e_tests.k $(KFLAGS) -o build/ue5_production_e2e_tests
	./build/ue5_production_e2e_tests

ue5-v2-slice-test:
	@mkdir -p build
	$(K) build games/voyager/tests/ue5_v2_vertical_slice_e2e.k $(KFLAGS) -o build/ue5_v2_vertical_slice_e2e
	./build/ue5_v2_vertical_slice_e2e
	$(K) build tools/kx_cook.k $(KFLAGS) -o build/kx_cook
	./build/kx_cook

ue5-v3-test:
	@mkdir -p build
	$(K) build games/voyager/tests/ue5_v3_full_integration_e2e.k $(KFLAGS) -o build/ue5_v3_full_integration_e2e
	./build/ue5_v3_full_integration_e2e
	$(K) build tools/kx_cook.k $(KFLAGS) -o build/kx_cook
	./build/kx_cook --world games/voyager/scenes/bite_size_town.kxworld --out build/ship_town_tmp --platform macos-arm64 --ddc build/ship_town_tmp/ddc --verify
	rm -rf build/ship_town_tmp build/v3_e2e_tmp

kx-server-test:
	@mkdir -p build
	$(K) build tools/kx_server.k $(KFLAGS) -o build/kx_server
	./build/kx_server --self-test $(if $(REPORT),--report "$(REPORT)")

# Explicit release-gate alias. `kx_server --self-test` is a live 64-endpoint
# UDP pressure run with deterministic loss, jitter, duplicate and reordering.
kx-server-pressure-test: kx-server-test

network-pressure-regression:
	$(MAKE) --no-print-directory kx-server-pressure-test REPORT=build/network-pressure.json
	$(MAKE) --no-print-directory network-gate REPORT=build/network-pressure.json
	python3 -B tools/validate_network_report_test.py --report build/network-pressure.json

network-gate:
	@test -n "$(REPORT)" || (echo "REPORT=<network.json> is required" >&2; exit 2)
	python3 -B tools/validate_network_report.py --report "$(REPORT)"

gpu-bench:
	@mkdir -p build
	$(K) build benchmarks/gpu_frame_bench.k $(KFLAGS) -O2 -o build/gpu_frame_bench
	./build/gpu_frame_bench $(if $(REPORT),--report "$(REPORT)") $(if $(BACKEND),--backend "$(BACKEND)") $(if $(FRAMES),--frames "$(FRAMES)") $(if $(HARDWARE_EVIDENCE),--hardware-evidence)

net-ue5-test:
	@mkdir -p build
	$(K) build games/voyager/tests/net_ue5_udp_e2e_tests.k $(KFLAGS) -o build/net_ue5_udp_e2e_tests
	./build/net_ue5_udp_e2e_tests

mcp-daemon-test:
	@mkdir -p build
	$(K) build tools/kx_mcp_server.k $(KFLAGS) -O2 -o build/kx_mcp_server
	@printf '%s\n' \
		'{"jsonrpc":"2.0","id":1,"method":"initialize","params":{}}' \
		'{"jsonrpc":"2.0","id":2,"method":"tools/list","params":{}}' \
		'{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"engine.list_types","arguments":{}}}' \
		'{"jsonrpc":"2.0","id":4,"method":"tools/call","params":{"name":"engine.type_schema","arguments":{"type":"TransformMeta"}}}' \
		'{"jsonrpc":"2.0","id":5,"method":"tools/call","params":{"name":"engine.tx_begin","arguments":{}}}' \
		'{"jsonrpc":"2.0","id":6,"method":"tools/call","params":{"name":"engine.step_sim","arguments":{"ticks":5}}}' \
		'{"jsonrpc":"2.0","id":7,"method":"tools/call","params":{"name":"engine.tx_rollback","arguments":{}}}' \
		'{"jsonrpc":"2.0","id":8,"method":"tools/call","params":{"name":"engine.audit_ui","arguments":{"width":1280,"height":720}}}' \
		'{"jsonrpc":"2.0","id":9,"method":"tools/call","params":{"name":"engine.compile_surface_shader","arguments":{"snippet":"OUT.roughness = 0.25;"}}}' \
		'{"jsonrpc":"2.0","id":10,"method":"tools/call","params":{"name":"engine.inspect_capabilities","arguments":{}}}' \
		'{"jsonrpc":"2.0","id":11,"method":"tools/call","params":{"name":"engine.audit_world","arguments":{}}}' \
		'{"jsonrpc":"2.0","id":12,"method":"tools/call","params":{"name":"engine.run_playtest","arguments":{"ticks":64}}}' \
		'{"jsonrpc":"2.0","id":13,"method":"tools/call","params":{"name":"engine.set_time_of_day","arguments":{"time_sec":43200,"cloud_cover":0.4}}}' \
		'{"jsonrpc":"2.0","id":14,"method":"tools/call","params":{"name":"engine.set_post_grade","arguments":{"temperature":0.5,"contrast":1.2,"saturation":1.15}}}' \
		'{"jsonrpc":"2.0","id":15,"method":"tools/call","params":{"name":"engine.slice_mesh_preview","arguments":{"plane_y":0.0}}}' \
		'{"jsonrpc":"2.0","id":16,"method":"tools/call","params":{"name":"engine.simulate_ballistics","arguments":{"speed":550,"grazing_deg":12,"thickness":0.15}}}' \
		'{"jsonrpc":"2.0","id":17,"method":"tools/call","params":{"name":"engine.compile_node_graph","arguments":{"r":0.9,"g":0.5,"b":0.2}}}' \
		'{"jsonrpc":"2.0","id":18,"method":"tools/call","params":{"name":"engine.export_usd","arguments":{}}}' \
		'{"jsonrpc":"2.0","id":19,"method":"tools/call","params":{"name":"engine.set_het_volume","arguments":{"density":0.85,"temp_k":2600}}}' \
		'{"jsonrpc":"2.0","id":20,"method":"tools/call","params":{"name":"engine.eval_restir_lights","arguments":{"lights":256,"candidates":16}}}' \
		'{"jsonrpc":"2.0","id":21,"method":"tools/call","params":{"name":"engine.eval_facial_lipsync","arguments":{"emotion":1,"rms":0.3}}}' \
		'{"jsonrpc":"2.0","id":22,"method":"tools/call","params":{"name":"engine.diff_world_ir","arguments":{}}}' \
		'{"jsonrpc":"2.0","id":23,"method":"tools/call","params":{"name":"engine.serialize_world_ir","arguments":{}}}' \
		'{"jsonrpc":"2.0","id":24,"method":"tools/call","params":{"name":"engine.eval_surface_cards","arguments":{"sun_y":0.9}}}' \
		'{"jsonrpc":"2.0","id":25,"method":"tools/call","params":{"name":"engine.step_asset_streamer","arguments":{"vram_kb":512,"io_kb":512}}}' \
		'{"jsonrpc":"2.0","id":26,"method":"tools/call","params":{"name":"engine.raycast_deformable_mesh","arguments":{"lift_y":1.5}}}' \
		'{"jsonrpc":"2.0","id":27,"method":"tools/call","params":{"name":"engine.stream_audio_adpcm","arguments":{"samples":64}}}' \
		'{"jsonrpc":"2.0","id":28,"method":"tools/call","params":{"name":"engine.run_ai_director","arguments":{"hp_pct":40,"luma_pct":15}}}' \
		'{"jsonrpc":"2.0","id":29,"method":"tools/call","params":{"name":"engine.eval_substrate_slab","arguments":{"film_nm":480,"ndotv":0.6}}}' \
		'{"jsonrpc":"2.0","id":30,"method":"tools/call","params":{"name":"engine.step_anim_dynamics","arguments":{"bones":8,"wind_x":4.5}}}' \
		'{"jsonrpc":"2.0","id":31,"method":"tools/call","params":{"name":"engine.dispatch_gameplay_cue","arguments":{"tag":101,"dist":12.0}}}' \
		'{"jsonrpc":"2.0","id":32,"method":"tools/call","params":{"name":"engine.plan_nav_hpa","arguments":{"use_zipline":1}}}' \
		'{"jsonrpc":"2.0","id":33,"method":"tools/call","params":{"name":"engine.step_movie_queue","arguments":{"frames":2,"warmup":2}}}' \
		'{"jsonrpc":"2.0","id":34,"method":"tools/call","params":{"name":"engine.eval_accessibility","arguments":{"cvd_mode":1,"strength":1.0}}}' \
		'{"jsonrpc":"2.0","id":35,"method":"tools/call","params":{"name":"engine.eval_control_rig","arguments":{"ground_y":0.0,"twist":1.2}}}' \
		'{"jsonrpc":"2.0","id":36,"method":"tools/call","params":{"name":"engine.step_debris_pool","arguments":{"budget":4,"spawn":6}}}' \
		'{"jsonrpc":"2.0","id":37,"method":"tools/call","params":{"name":"engine.eval_attr_aggregator","arguments":{"base":100000,"add":20000}}}' \
		'{"jsonrpc":"2.0","id":38,"method":"tools/call","params":{"name":"engine.gather_rep_graph","arguments":{"budget":4,"radius":1}}}' \
		'{"jsonrpc":"2.0","id":39,"method":"tools/call","params":{"name":"engine.eval_celestial_sky","arguments":{"sun_elev":-15.0,"kp":7}}}' \
		'{"jsonrpc":"2.0","id":40,"method":"tools/call","params":{"name":"engine.audit_mesh_uv","arguments":{"open_hole":0}}}' \
		'{"jsonrpc":"2.0","id":41,"method":"tools/call","params":{"name":"engine.step_audio_ducking","arguments":{"max_voices":2,"dialogue":1}}}' \
		'{"jsonrpc":"2.0","id":42,"method":"tools/call","params":{"name":"engine.query_asset_registry","arguments":{"req_tags":1,"excl_tags":4}}}' \
		'{"jsonrpc":"2.0","id":43,"method":"tools/call","params":{"name":"engine.eval_stream_sources","arguments":{"drone_on":1}}}' \
		'{"jsonrpc":"2.0","id":44,"method":"tools/call","params":{"name":"engine.rdg_inspect","arguments":{"profile":"desktop","w":1280,"h":720}}}' \
		'{"jsonrpc":"2.0","id":45,"method":"tools/call","params":{"name":"engine.rdg_set_profile","arguments":{"profile":"mobile"}}}' \
		'{"jsonrpc":"2.0","id":46,"method":"tools/call","params":{"name":"engine.nanite_stream_stats","arguments":{"slots":2}}}' \
		'{"jsonrpc":"2.0","id":47,"method":"tools/call","params":{"name":"engine.bake_mesh_sdf","arguments":{"half_extent":2.0}}}' \
		'{"jsonrpc":"2.0","id":48,"method":"tools/call","params":{"name":"engine.compile_material_glsl","arguments":{"r":0.2,"g":0.8,"b":0.9}}}' \
		'{"jsonrpc":"2.0","id":49,"method":"tools/call","params":{"name":"engine.ddc_stats","arguments":{"budget_kb":256}}}' \
		'{"jsonrpc":"2.0","id":50,"method":"tools/call","params":{"name":"engine.usd_compose_stage","arguments":{"override_x":9.0}}}' \
		'{"jsonrpc":"2.0","id":51,"method":"tools/call","params":{"name":"engine.ofpa_stream_radius","arguments":{"radius":50.0}}}' \
		'{"jsonrpc":"2.0","id":52,"method":"tools/call","params":{"name":"engine.sculpt_terrain","arguments":{"x":0.0,"z":0.0,"radius":4.0,"delta":1.5}}}' \
		'{"jsonrpc":"2.0","id":53,"method":"tools/call","params":{"name":"engine.motion_match_query","arguments":{"target_x":15.0}}}' \
		'{"jsonrpc":"2.0","id":54,"method":"tools/call","params":{"name":"engine.fabrik_solve","arguments":{"tx":0.8,"ty":0.9}}}' \
		'{"jsonrpc":"2.0","id":55,"method":"tools/call","params":{"name":"engine.net_secure_status","arguments":{"clients":64}}}' \
		'{"jsonrpc":"2.0","id":56,"method":"tools/call","params":{"name":"engine.sky_lut_eval","arguments":{"alt_km":0.5,"cos_z":0.5}}}' \
		'{"jsonrpc":"2.0","id":57,"method":"tools/call","params":{"name":"engine.crash_diag_export","arguments":{"reason":"audit"}}}' \
		'{"jsonrpc":"2.0","id":58,"method":"tools/call","params":{"name":"engine.cook_project","arguments":{"payload_bytes":1024}}}' \
		| ./build/kx_mcp_server > build/mcp_daemon_out.jsonl
	@python3 -c 'import json; lines=[json.loads(l) for l in open("build/mcp_daemon_out.jsonl")]; assert len(lines)==58; assert all("result" in x and "error" not in x for x in lines); cap=json.loads(lines[9]["result"]["content"][0]["text"]); tc=cap["tools_count"]; rt=cap["reflected_types"]; assert tc==65 and rt>=42; rdg=json.loads(lines[43]["result"]["content"][0]["text"]); assert rdg["culled"]>=1 and rdg["cross_fences"]>=1; ns=json.loads(lines[45]["result"]["content"][0]["text"]); assert ns["evictions"]==1 and ns["root_pinned"]; mm=json.loads(lines[52]["result"]["content"][0]["text"]); assert mm["pruned_frames"]>200; net=json.loads(lines[54]["result"]["content"][0]["text"]); assert net["clients"]==64 and net["replay_blocked"] and net["epoch"]==2; ck=json.loads(lines[57]["result"]["content"][0]["text"]); assert ck["reachable"]==2 and ck["pruned"]==1 and ck["patch_ver"]==2; print(f"ok kx_mcp_server live stdio daemon ({len(lines)} JSON-RPC 2.0 roundtrips, {tc} tools, {rt} reflected types verified)")'
