RELAY := fixtures/relay
RELAY_FILES := $(wildcard $(RELAY)/*/*.k)
RELAY_ENTRY := $(wildcard $(RELAY)/bin/*.k $(RELAY)/tests/*.k)
RELAY_DEPS := $(ENGINE_MODULES) $(filter-out $(RELAY_ENTRY),$(RELAY_FILES)) Makefile $(RELAY)/relay.mk
RUN_RELAY = $(KRUN) run -- $(abspath $(OUT)/relay)

.PHONY: demo run live train replay relay-test
$(OUT)/relay $(OUT)/train: $(OUT)/%: $(RELAY)/bin/%.k $(RELAY_DEPS)
	$(guest)
$(OUT)/relay_tests: $(RELAY)/tests/tests.k $(RELAY_DEPS)
	$(guest)
build/live: $(RELAY)/bin/live.k $(RELAY_DEPS)
	mkdir -p build
	$(K) build $< $(KFLAGS) -o $@ >&2

demo: $(OUT)/relay
	@$(RUN_RELAY) demo
run: $(OUT)/relay
	@$(RUN_RELAY)
live: $(OUT)/relay build/live
	@build/live "$(KRUN)" "$(abspath $<)"
train: $(OUT)/train
	@$(KRUN) run -- $(abspath $<)
replay: $(OUT)/relay build/live
	$(RUN_RELAY) < $(RELAY)/actions.txt > $(OUT)/trace.jsonl
	diff -u $(RELAY)/trace.jsonl $(OUT)/trace.jsonl
	build/live "$(KRUN)" "$(abspath $<)" < $(RELAY)/actions.txt > $(OUT)/live.jsonl
	diff -u $(RELAY)/trace.jsonl $(OUT)/live.jsonl
relay-test: $(OUT)/relay_tests replay train
	$(KRUN) run -- $(abspath $<)
