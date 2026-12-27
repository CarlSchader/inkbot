GO ?= go
QMLTESTRUNNER ?= qmltestrunner
BUNDLE := dist/rm-agent-bundle
UI := ui/ChatOverlay.qml ui/InkPad.qml ui/KeyButton.qml ui/PageContext.qml ui/TextKeyboard.qml ui/Transcript.qml
TABLET := tablet/rm-agent.sh tablet/rm-agent.qmd tablet/rm-agent.service
FILES := rm-agent-armv7 rm-agent-arm64 LICENSE README.md $(UI) $(notdir $(TABLET))

.PHONY: package armv7 arm64 demo test integration clean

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

demo:
	CGO_ENABLED=0 $(GO) run ./cmd/rm-agent -demo

test:
	CGO_ENABLED=0 $(GO) test ./...

integration:
	QT_QPA_PLATFORM=offscreen QT_QUICK_BACKEND=software $(QMLTESTRUNNER) -input ui/tests
	GO="$(GO)" QMLTESTRUNNER="$(QMLTESTRUNNER)" ./tests/integration.sh

clean:
	rm -rf $(BUNDLE) dist/rm-agent.tar.gz
