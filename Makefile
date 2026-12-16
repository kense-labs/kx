K ?= k
ZIG ?= zig
KRUN ?= $(if $(wildcard ../krun/build/krun),../krun/build/krun,krun)
ifneq ($(wildcard ../knix/build/knix),)
export KRUN_KNIX_BIN ?= $(abspath ../knix/build/knix)
endif
ARCH ?= $(if $(filter arm64 aarch64,$(shell uname -m)),aarch64,x86_64)
OUT := build/$(ARCH)
SOURCES := $(wildcard src/*.k examples/*.k)
RUN = $(KRUN) run -- $(abspath $(OUT)/kx)

.PHONY: all check demo run test replay
all: $(OUT)/kx

$(OUT)/%: %.k $(SOURCES) Makefile
	mkdir -p $(OUT)
	$(K) --standalone -O2 -o $@.c $<
	$(ZIG) cc -target $(ARCH)-linux-musl -static -fPIE -O2 -DK_STACK_RESERVE=8388608 $@.c -o $@

check:
	$(K) check kx.k
	$(K) check tests.k
	$(K) check engine_tests.k
	$(K) check train.k
	$(K) check live.k

demo: all
	@$(RUN) demo

run: all
	@$(RUN)

test: check engine-test $(OUT)/tests replay train
	$(KRUN) run -- $(abspath $(OUT)/tests)

replay: all build/live
	$(RUN) < examples/actions.txt > $(OUT)/trace.jsonl
	diff -u examples/trace.jsonl $(OUT)/trace.jsonl
	build/live "$(KRUN)" "$(abspath $(OUT)/kx)" < examples/actions.txt > $(OUT)/live.jsonl
	diff -u examples/trace.jsonl $(OUT)/live.jsonl

.PHONY: train
train: $(OUT)/train
	@$(KRUN) run -- $(abspath $(OUT)/train)

.PHONY: live
build/live: live.k $(SOURCES)
	mkdir -p build
	$(K) build live.k -o $@ >&2

live: all build/live
	@build/live "$(KRUN)" "$(abspath $(OUT)/kx)"

.PHONY: engine-test
engine-test: $(OUT)/engine_tests
	$(KRUN) run -- $(abspath $(OUT)/engine_tests)
