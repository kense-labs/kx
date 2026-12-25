ROBOT := sim/robot
ROBOT_FILES := $(wildcard $(ROBOT)/*/*.k)
ROBOT_ENTRY := $(wildcard $(ROBOT)/bin/*.k $(ROBOT)/tests/*.k)
ROBOT_DATA := $(wildcard $(ROBOT)/scenes/*.json $(ROBOT)/tasks/*.jsonl)

.PHONY: robot robot-test robot-render-test robot-verify
robot: build/kx

build/kx: $(ROBOT)/bin/kx.k $(ROBOT_FILES) $(ROBOT_DATA) $(ENGINE_MODULES) $(ROBOT)/robot.mk Makefile k.lock
	mkdir -p build
	$(K) build $< $(KFLAGS) -o $@

build/robot_lifecycle: $(ROBOT)/tests/lifecycle.k $(ROBOT_FILES) $(ROBOT_DATA) $(ENGINE_MODULES) $(ROBOT)/robot.mk k.lock
	mkdir -p build
	$(K) build $< $(KFLAGS) -o $@

# Check local K contracts and enumerate physical histories independently of the legacy proofs.
robot-verify: build/kx robot-contracts
	python3 $(ROBOT)/tests/verify_checkpoints.py $(abspath $<)
	python3 $(ROBOT)/tests/verify_pairs.py $(abspath $<)
	python3 $(ROBOT)/tests/verify_switches.py $(abspath $<)

# Every CPU case gets its own make target so -j controls concurrency.
# The render and MCP suites below have their own arguments and GPU setup.
ROBOT_SPECIAL := studio_test close_camera_test mcp_test robot_world_test
ROBOT_CASES := $(filter-out $(ROBOT_SPECIAL),$(basename $(notdir $(wildcard $(ROBOT)/tests/*_test.py))))
ROBOT_TARGETS := $(addprefix robot-case-,$(ROBOT_CASES))
.PHONY: $(ROBOT_TARGETS)
$(ROBOT_TARGETS): robot-case-%: $(ROBOT)/tests/%.py build/kx
	python3 "$<" $(if $(filter depth_limits_test instructions_test,$*),,"$(abspath build/kx)")

robot-test: build/kx build/robot_lifecycle $(ROBOT_TARGETS)
	./build/robot_lifecycle
	python3 $(ROBOT)/examples/pick.py --kx "$(abspath $<)" --episodes 4

robot-render-test: build/kx
	python3 $(ROBOT)/tests/robot_test.py $(abspath $<) --render
	python3 $(ROBOT)/tests/visual_only_test.py $(abspath $<) --gpu
	python3 $(ROBOT)/tests/close_camera_test.py $(abspath $<)
	python3 $(ROBOT)/tests/studio_test.py $(abspath $<)

.PHONY: robot-contracts
robot-contracts:
	python3 $(ROBOT)/tests/verify_contracts.py "$(K)"
