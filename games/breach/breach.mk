BREACH := games/breach
BREACH_FILES := $(wildcard $(BREACH)/*/*.k)
BREACH_ENTRY := $(wildcard $(BREACH)/bin/*.k $(BREACH)/tests/*.k)
BREACH_DEPS := $(ENGINE_MODULES) $(filter-out $(BREACH_ENTRY),$(BREACH_FILES)) Makefile $(BREACH)/breach.mk

.PHONY: breach breach-server breach-test breach-bundle leak-test

build/breach: $(BREACH)/bin/breach.k $(BREACH_DEPS)
	mkdir -p build
	$(K) build $< $(KFLAGS) -o $@

build/breach_server: $(BREACH)/bin/breach_server.k $(BREACH_DEPS)
	mkdir -p build
	$(K) build $< $(KFLAGS) -o $@

build/resource_leak_tests: $(BREACH)/tests/resource_leak_tests.k $(BREACH_DEPS)
	mkdir -p build
	$(K) build $< $(KFLAGS) -o $@

$(OUT)/breach_kernel: $(BREACH)/bin/breach_kernel.k $(ENGINE_MODULES) Makefile $(BREACH)/breach.mk
	$(guest)

breach: build/breach
	./build/breach

breach-server: build/breach_server $(OUT)/breach_kernel
	./build/breach_server "$(KRUN)" "$(abspath $(OUT)/breach_kernel)" 0.0.0.0 18766

breach-bundle: build/breach build/breach_server $(OUT)/breach_kernel $(BREACH)/packaging/Info.plist
	rm -rf build/KX-Breach.app
	mkdir -p build/KX-Breach.app/Contents/MacOS build/KX-Breach.app/Contents/Resources
	cp $(BREACH)/packaging/Info.plist build/KX-Breach.app/Contents/Info.plist
	cp build/breach build/KX-Breach.app/Contents/MacOS/KX-Breach
	cp build/breach_server build/KX-Breach.app/Contents/MacOS/breach_server
	cp $(OUT)/breach_kernel build/KX-Breach.app/Contents/Resources/breach_kernel
	cp LICENSE build/KX-Breach.app/Contents/Resources/LICENSE
	@if [ -x "$(KRUN)" ]; then cp "$(KRUN)" build/KX-Breach.app/Contents/Resources/krun; fi
	@if [ -n "$(KRUN_KNIX_BIN)" ] && [ -x "$(KRUN_KNIX_BIN)" ]; then cp "$(KRUN_KNIX_BIN)" build/KX-Breach.app/Contents/Resources/knix; fi
	@if [ "$$(uname -s)" = "Darwin" ]; then codesign --force --deep --sign - build/KX-Breach.app; fi
	@echo "built build/KX-Breach.app"

leak-test: build/resource_leak_tests build/breach build/breach_server $(OUT)/breach_kernel
	python3 tools/check_leaks.py "$(abspath build/resource_leak_tests)" "$(abspath build/breach)" "$(abspath build/breach_server)" "$(KRUN)" "$(abspath $(OUT)/breach_kernel)"

# Run the physics/audio suite as a native executable. Loading the graphics
# package into the compiler process registers two SDL Cocoa runtimes on macOS.
breach-test: build/breach build/breach_server build/breach_tests $(OUT)/breach_kernel leak-test
	./build/breach_tests
	$(K) run $(BREACH)/tests/udp_sync_e2e_tests.k $(KFLAGS)
	$(K) run $(BREACH)/tests/sync_e2e_tests.k $(KFLAGS) -- "$(abspath build/breach_server)" "$(KRUN)" "$(abspath $(OUT)/breach_kernel)"
	./build/breach --smoke --frames 100 --before build/breach_before.png --after build/breach_after.png
