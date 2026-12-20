BREACH := games/breach
BREACH_FILES := $(wildcard $(BREACH)/*/*.k)
BREACH_ENTRY := $(wildcard $(BREACH)/bin/*.k $(BREACH)/tests/*.k)
BREACH_DEPS := $(ENGINE_MODULES) $(filter-out $(BREACH_ENTRY),$(BREACH_FILES)) Makefile $(BREACH)/breach.mk

.PHONY: breach breach-server breach-test

build/breach: $(BREACH)/bin/breach.k $(BREACH_DEPS)
	mkdir -p build
	$(K) build $< $(KFLAGS) -o $@

build/breach_server: $(BREACH)/bin/breach_server.k $(BREACH_DEPS)
	mkdir -p build
	$(K) build $< $(KFLAGS) -o $@

$(OUT)/breach_kernel: $(BREACH)/bin/breach_kernel.k $(ENGINE_MODULES) Makefile $(BREACH)/breach.mk
	$(guest)

breach: build/breach
	./build/breach

breach-server: build/breach_server $(OUT)/breach_kernel
	./build/breach_server "$(KRUN)" "$(abspath $(OUT)/breach_kernel)" 0.0.0.0 18766

breach-test: build/breach build/breach_server $(OUT)/breach_kernel
	$(K) run $(BREACH)/tests/breach_tests.k $(KFLAGS)
	$(K) run $(BREACH)/tests/sync_e2e_tests.k $(KFLAGS) -- "$(abspath build/breach_server)" "$(KRUN)" "$(abspath $(OUT)/breach_kernel)"
	./build/breach --smoke --frames 100 --before build/breach_before.png --after build/breach_after.png
