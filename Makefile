# Each context owns its executables and checks. K resolves imports from
# the workspace root, including for entry points under bin/ and tests/.
ifneq ($(wildcard /opt/homebrew/bin),)
export PATH := /opt/homebrew/bin:$(PATH)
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
ENGINE_MODULES := $(filter-out engine/tests/%,$(CORE))
.DEFAULT_GOAL := all

.PHONY: all check boundaries engine-test test verify verify-frozen agent mcp mcp-test
all: $(OUT)/engine_tests

# Build a pure K simulation or test guest for KRun.
# Reserve x18 on aarch64 so large binaries never exhaust Knix's Darwin x18 trampoline pool.
define guest
	mkdir -p $(OUT)
	$(K) $(KFLAGS) --standalone -O2 -o $@.c $<
	$(ZIG) cc -target $(ARCH)-linux-musl $(GUEST_ARCH_FLAGS) -static -fPIE $(GUEST_C_OPT) -DK_STACK_RESERVE=8388608 $@.c -o $@
endef

# KRun 2.2.0 on macOS arm64 showed layout-dependent failures for the
# large engine test guest. Align functions to 64 bytes and keep Zig 0.14.1
# undefined-behavior checks active with direct traps. Also run native debug.
# Honor GUEST_C_OPT overrides and leave game and relay builds untouched.
ifeq ($(shell uname -s)-$(ARCH),Darwin-aarch64)
ifeq ($(origin GUEST_C_OPT),file)
$(OUT)/engine_tests: GUEST_C_OPT = -O0 -falign-functions=64 -fsanitize=undefined -fsanitize-trap=undefined
endif
endif
$(OUT)/engine_tests: engine/tests/engine_tests.k $(ENGINE_MODULES) Makefile
	$(guest)

engine-test: $(OUT)/engine_tests
	$(K) run engine/tests/engine_tests.k $(KFLAGS) --debug
	$(K) run tools/architecture.k $(KFLAGS) -- $(CORE)
	$(KRUN) run -- $(abspath $<)

# An engine checkout does not need a training fixture or showcase game.
-include fixtures/relay/relay.mk
-include games/breach/breach.mk
-include games/voyager/voyager.mk
-include sim/robot/robot.mk

boundaries:
	$(K) audit
	$(K) run tools/architecture.k $(KFLAGS) -- $(CORE) $(RELAY_FILES) $(BREACH_FILES) $(VOYAGER_FILES) $(ROBOT_FILES)

check: boundaries
	$(K) check $(KFLAGS)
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

test: mcp-test voyager-test check engine-test relay-test breach-test regression-test asset-render-test robot-test robot-render-test udp-game-test

# Build once for MCP clients. Reserve stdout for JSON-RPC, including on a fresh build.
agent: build/kx build/kx_world

mcp:
	@$(MAKE) --no-print-directory agent >&2 && exec python3 -B tools/kx_mcp.py

mcp-test: agent
	python3 -B games/voyager/tests/world_mcp_test.py --kx "$(abspath build/kx)" --world "$(abspath build/kx_world)"
	python3 -B sim/robot/tests/mcp_test.py --kx "$(abspath build/kx)"
	python3 -B sim/robot/tests/mcp_test.py --kx "$(abspath build/kx)" --world "$(abspath build/kx_world)"
	python3 -B sim/robot/tests/robot_world_test.py "$(abspath build/kx)" "$(abspath build/kx_world)"

verify:
	python3 -B verification/current-v7.py --jobs 3

verify-frozen:
	python3 verification/verify.py
