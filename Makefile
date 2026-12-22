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
GUEST_ARCH_FLAGS := $(if $(filter aarch64,$(ARCH)),-mcpu=generic+reserve_x18,)
OUT := build/$(ARCH)
KFLAGS := --offline --locked --stdlib $(CURDIR)
CORE := $(wildcard engine/*/*.k)
ENGINE_MODULES := $(filter-out engine/tests/%,$(CORE))
.DEFAULT_GOAL := all

.PHONY: all check boundaries engine-test test verify
all: $(OUT)/engine_tests

# Build a pure K simulation or test guest for KRun.
# Reserve x18 on aarch64 so large binaries never exhaust Knix's Darwin x18 trampoline pool.
define guest
	mkdir -p $(OUT)
	$(K) $(KFLAGS) --standalone -O2 -o $@.c $<
	$(ZIG) cc -target $(ARCH)-linux-musl $(GUEST_ARCH_FLAGS) -static -fPIE -O2 -DK_STACK_RESERVE=8388608 $@.c -o $@
endef

$(OUT)/engine_tests: engine/tests/engine_tests.k $(ENGINE_MODULES) Makefile
	$(guest)

engine-test: $(OUT)/engine_tests
	$(K) run tools/architecture.k $(KFLAGS) -- $(CORE)
	$(KRUN) run -- $(abspath $<)

# An engine checkout does not need a training fixture or showcase game.
-include fixtures/relay/relay.mk
-include games/breach/breach.mk
-include games/voyager/voyager.mk

boundaries:
	$(K) audit
	$(K) run tools/architecture.k $(KFLAGS) -- $(CORE) $(RELAY_FILES) $(BREACH_FILES) $(VOYAGER_FILES)

check: boundaries
	$(K) check $(KFLAGS)
	@set -e; for file in engine/tests/*.k $(RELAY_ENTRY) $(BREACH_ENTRY) $(VOYAGER_ENTRY); do $(K) check "$$file" $(KFLAGS); done

test: check engine-test relay-test breach-test voyager-test

verify:
	python3 verification/verify.py
