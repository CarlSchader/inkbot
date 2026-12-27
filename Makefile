GO ?= go
QMLTESTRUNNER ?= qmltestrunner
VBUILD ?= vbuild
VBUILD_KEY_NAME ?= rm-agent-dev
VELLUM_EPOCH = $(or $(SOURCE_DATE_EPOCH),$(shell git log -1 --format=%ct -- packages/rm-agent/VELBUILD 2>/dev/null),0)
BUNDLE := dist/rm-agent-bundle
UI := ui/ChatOverlay.qml ui/InkPad.qml ui/KeyButton.qml ui/PageContext.qml ui/TextKeyboard.qml ui/Transcript.qml
TABLET := tablet/rm-agent.sh tablet/rm-agent.qmd tablet/rm-agent.service
FILES := rm-agent-armv7 rm-agent-arm64 LICENSE README.md $(UI) $(notdir $(TABLET))

.PHONY: package armv7 arm64 vellum vellum-aarch64 vellum-armv7 demo test integration clean

# Build on the host only. The archive is an allowlist, not a copy of the checkout.
package: armv7 arm64
	mkdir -p $(BUNDLE)/ui
	cp $(UI) $(BUNDLE)/ui/
	cp $(TABLET) LICENSE README.md $(BUNDLE)/
	tar -czf dist/rm-agent.tar.gz -C dist $(addprefix rm-agent-bundle/,$(FILES))

armv7: TARGET := GOARCH=arm GOARM=7
arm64: TARGET := GOARCH=arm64
armv7 arm64:
	mkdir -p $(BUNDLE)
	CGO_ENABLED=0 GOOS=linux $(TARGET) \
		$(GO) build -trimpath -ldflags='-s -w' -o $(BUNDLE)/rm-agent-$@ ./cmd/rm-agent

# vbuild shares signing keys and abuild.conf. Keep both targets in one serial
# recipe even under make -j; never mount the checkout in the build container.
vellum: VELLUM_ARCHES := aarch64 armv7
vellum-aarch64: VELLUM_ARCHES := aarch64
vellum-armv7: VELLUM_ARCHES := armv7
vellum vellum-aarch64 vellum-armv7:
	@set -eu; \
	work=$$(mktemp -d); \
	trap 'rm -rf "$$work"' EXIT; \
	cp packages/rm-agent/VELBUILD "$$work/"; \
	export VBUILD_KEY_NAME='$(VBUILD_KEY_NAME)' SOURCE_DATE_EPOCH='$(VELLUM_EPOCH)' REPODEST="$$work/dist"; \
	for arch in $(VELLUM_ARCHES); do \
		CARCH=$$arch "$(VBUILD)" -C "$$work" all; \
		mkdir -p "dist/$$arch"; \
		cp "$$work/dist/$$arch"/rm-agent-*.apk "dist/$$arch/"; \
	done; \
	cp "$$HOME/.config/vbuild/$$VBUILD_KEY_NAME.rsa.pub" dist/; \
	CARCH=$$arch "$(VBUILD)" -C "$$work" clean

demo:
	CGO_ENABLED=0 $(GO) run ./cmd/rm-agent -demo

test:
	CGO_ENABLED=0 $(GO) test ./...

integration:
	QT_QPA_PLATFORM=offscreen QT_QUICK_BACKEND=software $(QMLTESTRUNNER) -input ui/tests
	GO="$(GO)" QMLTESTRUNNER="$(QMLTESTRUNNER)" ./tests/integration.sh

clean:
	rm -rf $(BUNDLE) dist/rm-agent.tar.gz
	rm -f dist/aarch64/rm-agent-[0-9]*.apk dist/armv7/rm-agent-[0-9]*.apk
