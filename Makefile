GO ?= go
ZIG ?= zig
QMLTESTRUNNER ?= qmltestrunner
VBUILD ?= vbuild
VBUILD_KEY_NAME ?= inkbot-dev
SETUP_BUNDLE ?= dist/inkbot-0.20.0.tar.gz
SETUP_OUTPUT ?= dist/inkbot-setup
VELLUM_EPOCH = $(or $(SOURCE_DATE_EPOCH),$(shell git log -1 --format=%ct -- packages/inkbot/VELBUILD 2>/dev/null),0)
BUNDLE := dist/inkbot-bundle
UI := ui/ChatOverlay.qml ui/DocumentAccess.qml ui/InkPad.qml ui/KeyButton.qml ui/PageContext.qml ui/RmShot.qml ui/TextKeyboard.qml ui/Transcript.qml ui/Updates.qml
TABLET := tablet/inkbot.sh tablet/inkbot.qmd tablet/inkbot.service
FILES := inkbot-armv7 inkbot-arm64 inkbot-pdf-armv7 inkbot-pdf-arm64 LICENSE README.md $(UI) $(notdir $(TABLET))

.PHONY: package armv7 arm64 setup test-setup vellum vellum-aarch64 vellum-armv7 demo test integration clean

# Build on the host only. The archive is an allowlist, not a copy of the checkout.
package: armv7 arm64
	mkdir -p $(BUNDLE)/ui
	cp $(UI) $(BUNDLE)/ui/
	cp $(TABLET) LICENSE README.md $(BUNDLE)/
	tar --format=ustar -czf dist/inkbot.tar.gz -C dist $(addprefix inkbot-bundle/,$(FILES))

# Pin the exact archive being released, never a different local rebuild.
setup:
	bash installer/build.sh "$(SETUP_BUNDLE)" "$(SETUP_OUTPUT)"

# Host PTY tests need Python 3. The tablet mock also needs Linux stat -c,
# sha256sum, hexdump, awk, cmp, tar, and Bash (no devices, network or root).
test-setup:
	bash tests/check-setup.sh
ifeq ($(shell uname -s),Linux)
	sh tests/check-standalone.sh
endif

armv7: TARGET := GOARCH=arm GOARM=7
arm64: TARGET := GOARCH=arm64
armv7 arm64:
	mkdir -p $(BUNDLE)
	CGO_ENABLED=0 GOOS=linux $(TARGET) \
		$(GO) build -trimpath -ldflags='-s -w' -o $(BUNDLE)/inkbot-$@ ./cmd/inkbot
	ZIG="$(ZIG)" sh cmd/inkbot-pdf/build.sh $@ $(BUNDLE)/inkbot-pdf-$@

# vbuild shares signing keys and abuild.conf. Keep both targets in one serial
# recipe even under make -j; never mount the checkout in the build container.
vellum: VELLUM_ARCHES := aarch64 armv7
vellum-aarch64: VELLUM_ARCHES := aarch64
vellum-armv7: VELLUM_ARCHES := armv7
vellum vellum-aarch64 vellum-armv7:
	@set -eu; \
	work=$$(mktemp -d); \
	trap 'rm -rf "$$work"' EXIT; \
	cp packages/inkbot/VELBUILD "$$work/"; \
	export VBUILD_KEY_NAME='$(VBUILD_KEY_NAME)' SOURCE_DATE_EPOCH='$(VELLUM_EPOCH)' REPODEST="$$work/dist"; \
	for arch in $(VELLUM_ARCHES); do \
		CARCH=$$arch "$(VBUILD)" -C "$$work" all; \
		mkdir -p "dist/$$arch"; \
		cp "$$work/dist/$$arch"/inkbot-*.apk "dist/$$arch/"; \
	done; \
	cp "$$HOME/.config/vbuild/$$VBUILD_KEY_NAME.rsa.pub" dist/; \
	CARCH=$$arch "$(VBUILD)" -C "$$work" clean

demo:
	CGO_ENABLED=0 $(GO) run ./cmd/inkbot -demo

test:
	CGO_ENABLED=0 $(GO) test ./...

integration:
	QT_QPA_PLATFORM=offscreen QT_QUICK_BACKEND=software $(QMLTESTRUNNER) -input ui/tests
	GO="$(GO)" QMLTESTRUNNER="$(QMLTESTRUNNER)" ./tests/integration.sh
ifeq ($(shell uname -s),Linux)
	PATH="$$(dirname "$$(command -v "$(GO)")"):$$PATH" CGO_ENABLED=0 GOTOOLCHAIN=local GOPROXY=off \
		$(GO) test -tags=integration -count=1 ./tests
	QMLTESTRUNNER="$(QMLTESTRUNNER)" CGO_ENABLED=0 GOTOOLCHAIN=local GOPROXY=off \
		$(GO) test -tags=integration -run '^Test(Update|History|Actions|Context|Connections|CustomProfiles|Drafts|Study|ExportPdf|LibrarySearch|SemanticSearch)Panel$$' -count=1 ./cmd/inkbot
endif

clean:
	rm -rf $(BUNDLE) dist/inkbot.tar.gz
	rm -f dist/aarch64/inkbot-[0-9]*.apk dist/armv7/inkbot-[0-9]*.apk
