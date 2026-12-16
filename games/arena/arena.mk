GAME := games/arena
GAME_FILES := $(wildcard $(GAME)/*/*.k)
GAME_ENTRY := $(wildcard $(GAME)/bin/*.k $(GAME)/tests/*.k)
GAME_DEPS := $(ENGINE_MODULES) $(filter-out $(GAME_ENTRY),$(GAME_FILES)) Makefile $(GAME)/arena.mk
APP := build/三国·风云再起.app
RES := $(APP)/Contents/Resources
PORT ?= 18765
HOST ?= 0.0.0.0
LAN_IP ?= $(shell if test "$$(uname -s)" = Darwin; then ipconfig getifaddr en0 2>/dev/null || ipconfig getifaddr en1 2>/dev/null; fi)
.PHONY: arena desktop bundle room-host duel-test motion-test lan-test art-test desktop-test desktop-audio-test

build/desktop build/arena: build/%: $(GAME)/bin/%.k $(GAME_DEPS)
	mkdir -p build
	$(K) build $< $(KFLAGS) -o $@
$(OUT)/battle: $(GAME)/bin/battle.k $(GAME_DEPS)
	$(guest)
$(OUT)/duel_tests: $(GAME)/tests/duel_tests.k $(GAME_DEPS)
	$(guest)

arena: desktop
desktop: bundle
	open -n "$(APP)"
room-host: build/arena $(OUT)/battle
	@build/arena "$(KRUN)" "$(abspath $(OUT)/battle)" "$(HOST)" "$(PORT)" "$(LAN_IP)"

bundle: build/desktop build/arena $(OUT)/battle
	mkdir -p "$(APP)/Contents/MacOS" "$(RES)/assets" "$(RES)/licenses"
	cp $(GAME)/packaging/Game.icns "$(RES)/"
	cp LICENSE "$(RES)/licenses/KX"
	cp "$$(dirname "$$(command -v $(K))")"/pkg/gfx/LICENSE* "$(RES)/licenses/"
	cp $(GAME)/packaging/Info.plist "$(APP)/Contents/"
	cp build/desktop "$(APP)/Contents/MacOS/三国·风云再起"
	rm -f "$(RES)/assets/"*.png
	cp $(GAME)/assets/*.png "$(RES)/assets/"
	cp build/arena $(OUT)/battle "$(RES)/"
	cp "$$(command -v $(KRUN))" "$(RES)/krun"
	cp "$${KRUN_KNIX_BIN:-$$(command -v knix)}" "$(RES)/knix"
	codesign --force --deep --sign - "$(APP)"

duel-test: $(OUT)/duel_tests
	$(KRUN) run -- $(abspath $<)
motion-test:
	$(K) run $(GAME)/tests/energy_tests.k $(KFLAGS)
	$(K) run $(GAME)/tests/advance_tests.k $(KFLAGS)
	$(K) run $(GAME)/tests/technique_tests.k $(KFLAGS)
	$(K) run $(GAME)/tests/motion_tests.k $(KFLAGS)
lan-test: build/arena $(OUT)/battle
	$(K) run $(GAME)/tests/lan_tests.k $(KFLAGS) -- "$(abspath build/arena)" "$(KRUN)" "$(abspath $(OUT)/battle)"
desktop-test: bundle
	$(K) run $(GAME)/tests/controls_tests.k $(KFLAGS)
	"$(APP)/Contents/MacOS/三国·风云再起" --smoke
desktop-audio-test: bundle
	$(K) run $(GAME)/tests/sound_tests.k $(KFLAGS)
	"$(APP)/Contents/MacOS/三国·风云再起" --smoke --audio --alternate
art-test:
	mkdir -p build
	cd $(GAME) && $(K) run tests/art_tests.k $(KFLAGS)
