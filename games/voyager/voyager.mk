VOYAGER := games/voyager
VOYAGER_FILES := $(wildcard $(VOYAGER)/*/*.k)
VOYAGER_ENTRY := $(wildcard $(VOYAGER)/bin/*.k $(VOYAGER)/tests/*.k)
VOYAGER_DEPS := $(ENGINE_MODULES) $(filter-out $(VOYAGER_ENTRY),$(VOYAGER_FILES)) Makefile $(VOYAGER)/voyager.mk

.PHONY: voyager voyager-test

build/kx_world: $(VOYAGER)/bin/kx_world.k $(VOYAGER_DEPS)
	mkdir -p build
	$(K) build $< $(KFLAGS) -o $@

build/voyager_tests: $(VOYAGER)/tests/voyager_tests.k $(VOYAGER_DEPS)
	mkdir -p build
	$(K) build $< $(KFLAGS) -o $@

voyager: build/kx_world
	./build/kx_world --world $(VOYAGER)/scenes/wet_forest_rally.kxworld

voyager-test: build/kx_world build/voyager_tests
	./build/voyager_tests
	python3 -B $(VOYAGER)/tests/cli_test.py ./build/kx_world
	./build/kx_world --world $(VOYAGER)/scenes/wet_forest_rally.kxworld --render-all --out-dir build/voyager_out/rally --warmup 12 --aovs beauty,normal,gtao,ssgi,ssr --report build/voyager_out/rally/report.json
	./build/kx_world --world $(VOYAGER)/scenes/bite_size_town.kxworld --render-all --out-dir build/voyager_out/town --warmup 12 --sim-frames 20 --aovs beauty,gtao,ssgi --report build/voyager_out/town/report.json
