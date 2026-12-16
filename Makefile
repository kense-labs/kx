K ?= k
ZIG ?= zig
KRUN ?= $(if $(wildcard ../krun/build/krun),../krun/build/krun,krun)
ifneq ($(wildcard ../knix/build/knix),)
export KRUN_KNIX_BIN ?= $(abspath ../knix/build/knix)
endif
ARCH ?= $(if $(filter arm64 aarch64,$(shell uname -m)),aarch64,x86_64)
OUT := build/$(ARCH)
CORE := $(wildcard src/*/*.k)
SOURCES := $(CORE) $(wildcard examples/*/*/*.k)
RUN = $(KRUN) run -- $(abspath $(OUT)/kx)

.PHONY: all check demo run test replay
all: $(OUT)/kx

$(OUT)/kx $(OUT)/tests $(OUT)/battle $(OUT)/train $(OUT)/duel_tests: $(wildcard examples/*/*/*.k)

$(OUT)/%: %.k $(CORE) Makefile
	mkdir -p $(OUT)
	$(K) --standalone -O2 -o $@.c $<
	$(ZIG) cc -target $(ARCH)-linux-musl -static -fPIE -O2 -DK_STACK_RESERVE=8388608 $@.c -o $@

check:
	$(K) check kx.k
	$(K) check tests.k
	$(K) check engine_tests.k
	$(K) check train.k
	$(K) check live.k
	$(K) check arena.k
	$(K) check battle.k
	$(K) check desktop.k
	$(K) check duel_tests.k
	$(K) check lan_tests.k
	$(K) check motion_tests.k
	$(K) check art_tests.k
	$(K) check controls_tests.k
	$(K) check sound_tests.k

demo: all
	@$(RUN) demo

run: all
	@$(RUN)

test: check engine-test duel-test motion-test lan-test $(OUT)/tests replay train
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
engine-test: $(OUT)/engine_tests architecture.k
	$(K) run architecture.k -- $(CORE)
	$(KRUN) run -- $(abspath $(OUT)/engine_tests)

PORT ?= 18765
HOST ?= 0.0.0.0
# The default route may belong to a VPN on macOS.
LAN_IP ?= $(shell if test "$$(uname -s)" = Darwin; then ipconfig getifaddr en0 2>/dev/null || ipconfig getifaddr en1 2>/dev/null; fi)
.PHONY: arena
build/arena: arena.k $(SOURCES)
	mkdir -p build
	$(K) build arena.k -o $@

arena: desktop

.PHONY: room-host
room-host: build/arena $(OUT)/battle
	@build/arena "$(KRUN)" "$(abspath $(OUT)/battle)" "$(HOST)" "$(PORT)" "$(LAN_IP)"

.PHONY: duel-test
duel-test: $(OUT)/duel_tests
	$(KRUN) run -- $(abspath $(OUT)/duel_tests)

.PHONY: lan-test
lan-test: build/arena $(OUT)/battle
	$(K) run lan_tests.k -- "$(abspath build/arena)" "$(KRUN)" "$(abspath $(OUT)/battle)"

APP := build/KXArena.app
RES := $(APP)/Contents/Resources
.PHONY: desktop bundle
desktop: bundle
	open -n "$(APP)"

bundle: build/desktop build/arena $(OUT)/battle
	mkdir -p "$(APP)/Contents/MacOS" "$(RES)/assets"
	cp packaging/Game.icns "$(RES)/"
	mkdir -p "$(RES)/licenses"
	cp LICENSE "$(RES)/licenses/KX"
	cp "$$(dirname "$$(command -v $(K))")"/pkg/gfx/LICENSE* "$(RES)/licenses/"
	cp packaging/Info.plist "$(APP)/Contents/"
	cp build/desktop "$(APP)/Contents/MacOS/KXArena"
	cp assets/*.png "$(RES)/assets/"
	cp build/arena $(OUT)/battle "$(RES)/"
	cp "$$(command -v $(KRUN))" "$(RES)/krun"
	cp "$${KRUN_KNIX_BIN:-$$(command -v knix)}" "$(RES)/knix"
	codesign --force --deep --sign - "$(APP)"

build/desktop: desktop.k $(SOURCES)
	mkdir -p build
	$(K) build desktop.k -o $@

.PHONY: desktop-test
desktop-test: bundle
	$(K) run controls_tests.k
	"$(APP)/Contents/MacOS/KXArena" --smoke

.PHONY: motion-test desktop-audio-test
motion-test:
	$(K) run motion_tests.k

desktop-audio-test: bundle
	$(K) run sound_tests.k
	"$(APP)/Contents/MacOS/KXArena" --smoke --audio --alternate

.PHONY: art-test
art-test:
	mkdir -p build
	$(K) run art_tests.k
