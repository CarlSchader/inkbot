// Synthetic DocumentView, uiContainer, duck-typed Toolbar and scripted local XHR.
// No tablet captures, firmware files or live bridge.
import QtQuick 2.15
import QtTest 1.3
import ".."

Item {
    id: root
    width: 1404
    height: 1872

    // Mock DocumentView hierarchy matching Paper Pro OS 3.27.1.0 (#137):
    // chat.parent (Loader) -> chat.parent.parent (DocumentView) -> docRoot.uiContainer.children
    Item {
        id: docRoot
        width: 1404
        height: 1872
        property Item uiContainer: container
        Item {
            id: scene
            anchors.fill: parent
            property var document: ({id: "11111111-1111-4111-8111-111111111111", visibleName: "Notes", pageCount: 4})
            property int page: 0
            property int presses: 0
            readonly property rect pageBorderRect: Qt.rect(0, 0, width, height)
            function viewToScene(p) { return p }
            MouseArea { anchors.fill: parent; onPressed: scene.presses++ }
        }
        Item {
            id: container
            anchors.fill: parent
        }
        Item {
            id: overlayLoader
            anchors.fill: parent
            z: 10000
            readonly property var rmSceneView: scene
            readonly property bool rmAllowQtGrab: true
        }
    }

    Component {
        id: toolbarConfigComponent
        Item {
            property bool expanded: true
            property var toolbarConfiguration: ({side: "left"})
        }
    }

    Component {
        id: toolbarProviderComponent
        Item {
            property bool expanded: true
            property var toolbarProvider: ({kind: "native"})
        }
    }

    Component {
        id: unrelatedExpandedComponent
        Item {
            property bool expanded: false
        }
    }

    Component {
        id: invalidExpandedComponent
        Item {
            property string expanded: "false"
            property var toolbarConfiguration: ({})
        }
    }

    Component {
        id: overlayComponent
        ChatOverlay {
            property var sent: []
            function createRequest() {
                const xhr = {
                    open: function(method, url) { xhr.method = method; xhr.url = url },
                    setRequestHeader: function(name, value) { xhr[name] = value },
                    send: function(body) { xhr.body = body; sent.push(xhr) },
                    abort: function() { xhr.aborted = true },
                    reply: function(value, status = 200) {
                        xhr.status = status
                        xhr.responseText = typeof value === "string" ? value : JSON.stringify(value)
                        xhr.readyState = XMLHttpRequest.DONE
                        xhr.onreadystatechange()
                    }
                }
                return xhr
            }
        }
    }

    TestCase {
        name: "ToolbarLauncher"
        when: windowShown
        readonly property string session: "a".repeat(32)
        readonly property var sideLayout: ({dock: "side", side: 0, bottom: 0})

        function init() {
            docRoot.uiContainer = container
            scene.presses = 0
            scene.page = 0
        }

        function makeEnv(toolbarComp) {
            const bar = toolbarComp ? createTemporaryObject(toolbarComp, container) : null
            const chat = createTemporaryObject(overlayComponent, overlayLoader)
            verify(!!chat)
            return {bar: bar, chat: chat}
        }

        function control(chat, name) {
            const item = findChild(chat, name)
            verify(!!item, "Missing " + name)
            return item
        }

        function take(chat, path) {
            tryVerify(() => chat.sent.length > 0, 1000, "Missing request for " + path)
            const xhr = chat.sent.shift()
            compare(xhr.url, "http://127.0.0.1:47831" + path)
            compare(xhr.method, path === "/health" ? "GET" : "POST")
            if (xhr.method === "POST") compare(xhr["Content-Type"], "application/json")
            return xhr
        }

        function replyHealth(chat, launcher, extra = {}) {
            const xhr = take(chat, "/health")
            compare(xhr["X-InkBot-Launcher"], "1")
            compare(xhr["X-InkBot-Layout"], "1")
            const info = {
                ok: true, session: session, demo: true, provider: "demo",
                version: "0.17.0", updates: false,
                layout: sideLayout
            }
            if (launcher !== undefined) info.launcher = launcher
            xhr.reply(Object.assign(info, extra))
        }

        function tap(chat, name) {
            const item = control(chat, name)
            if (item.sourceSheet && !chat.sheet) tap(chat, item.sourceSheet + "Button")
            waitForRendering(chat, 45)
            verify(item.visible && item.enabled, "Cannot tap " + name)
            mouseClick(item)
        }

        function test_defaultOff_data() {
            return [{tag: "toolbarConfiguration", comp: toolbarConfigComponent},
                    {tag: "toolbarProvider", comp: toolbarProviderComponent}]
        }
        function test_defaultOff(row) {
            const env = makeEnv(row.comp)
            const chat = env.chat, bar = env.bar, tab = control(chat, "chatTab")
            // Cold-start startup probe runs once when toolbar is detected.
            const probe = take(chat, "/health")
            compare(probe["X-InkBot-Launcher"], "1")
            probe.reply({ok: true, session: session, demo: true, provider: "demo", launcher: {hideWithToolbar: false}})

            verify(chat.nativeToolbarDetected, "Expected duck-typed Toolbar to be detected")
            compare(chat.hideLauncherWithToolbar, false)
            verify(tab.visible)

            bar.expanded = false
            compare(chat.nativeToolbarExpanded, false)
            verify(tab.visible, "Default OFF must keep launcher visible when toolbar collapses")

            bar.expanded = true
            compare(chat.nativeToolbarExpanded, true)
            verify(tab.visible)
            compare(chat.sent.length, 0)
        }

        function test_optInSyncAndNeverUsesVisible_data() {
            return [{tag: "toolbarConfiguration", comp: toolbarConfigComponent},
                    {tag: "toolbarProvider", comp: toolbarProviderComponent}]
        }
        function test_optInSyncAndNeverUsesVisible(row) {
            const env = makeEnv(row.comp)
            const chat = env.chat, bar = env.bar
            const tab = control(chat, "chatTab")

            // Open immediately before startup probe ticks -> zero redundant probe.
            chat.opened = true
            replyHealth(chat, {hideWithToolbar: false})
            compare(chat.launcherAvailable, true)
            compare(chat.hideLauncherWithToolbar, false)

            tap(chat, "menuButton")
            const toggle = control(chat, "launcherToggle")
            verify(toggle.visible && toggle.enabled && !toggle.selected)
            compare(toggle.text, "Hide launcher with toolbar: Off")

            tap(chat, "launcherToggle")
            compare(chat.hideLauncherWithToolbar, true)
            compare(toggle.text, "Hide launcher with toolbar: On")
            verify(toggle.selected)

            const saveReq = take(chat, "/v1/launcher")
            compare(JSON.parse(saveReq.body), {session: session, hideWithToolbar: true})
            saveReq.reply({hideWithToolbar: true})
            verify(!chat.launcherSaving && !chat.launcherError)

            tap(chat, "sheetBack")
            tap(chat, "closeChat")
            verify(!chat.opened && tab.visible)

            // Toolbar.visible MUST NOT hide the launcher while expanded is true.
            bar.visible = false
            verify(tab.visible, "Must never bind to Toolbar.visible")
            bar.visible = true
            verify(tab.visible)

            // Collapsing Toolbar.expanded hides launcher synchronously (even with Toolbar.visible === true).
            const cx = Math.round(tab.x + tab.width / 2)
            const cy = Math.round(tab.y + tab.height / 2)
            bar.expanded = false
            verify(!tab.visible, "Launcher must hide when opt-in is ON and Toolbar.expanded is false")
            compare(scene.presses, 0)
            // Tapping where the launcher used to be must pass through to the page.
            mouseClick(scene, cx, cy)
            compare(scene.presses, 1)
            verify(!chat.opened)

            // Expanding Toolbar restores launcher immediately and lets user open InkBot.
            bar.expanded = true
            verify(tab.visible, "Launcher must reappear when Toolbar.expanded becomes true")
            mouseClick(tab)
            verify(chat.opened)
            compare(scene.presses, 1)
            replyHealth(chat, {hideWithToolbar: true})
            compare(chat.hideLauncherWithToolbar, true)
            chat.opened = false
            compare(chat.sent.length, 0)
        }

        function test_coldStartProbeBeforeOpen_data() {
            return [{tag: "saved-on-collapsed", expanded: false, status: 200,
                     reply: {ok: true, session: "a".repeat(32), demo: true, provider: "demo", launcher: {hideWithToolbar: true}},
                     wantPref: true, wantVisible: false},
                    {tag: "saved-on-expanded", expanded: true, status: 200,
                     reply: {ok: true, session: "a".repeat(32), demo: true, provider: "demo", launcher: {hideWithToolbar: true}},
                     wantPref: true, wantVisible: true},
                    {tag: "offline-fail-open", expanded: false, status: 0, reply: "",
                     wantPref: false, wantVisible: true},
                    {tag: "legacy-bridge-fail-open", expanded: false, status: 200,
                     reply: {ok: true, session: "a".repeat(32), demo: true, provider: "demo"},
                     wantPref: false, wantVisible: true},
                    {tag: "malformed-type-fail-open", expanded: false, status: 200,
                     reply: {ok: true, session: "a".repeat(32), demo: true, provider: "demo", launcher: {hideWithToolbar: "true"}},
                     wantPref: false, wantVisible: true},
                    {tag: "extra-field-fail-open", expanded: false, status: 200,
                     reply: {ok: true, session: "a".repeat(32), demo: true, provider: "demo", launcher: {hideWithToolbar: true, extra: 1}},
                     wantPref: false, wantVisible: true},
                    {tag: "bad-session-fail-open", expanded: false, status: 200,
                     reply: {ok: true, session: "not-hex", demo: true, provider: "demo", launcher: {hideWithToolbar: true}},
                     wantPref: false, wantVisible: true}]
        }
        function test_coldStartProbeBeforeOpen(row) {
            const env = makeEnv(toolbarConfigComponent)
            env.bar.expanded = row.expanded
            const chat = env.chat, tab = control(chat, "chatTab")
            // Before probe completes, always fail open (visible).
            verify(tab.visible)
            const probe = take(chat, "/health")
            compare(probe["X-InkBot-Launcher"], "1")
            compare(probe["X-InkBot-Updates"], undefined)
            probe.reply(row.reply, row.status)
            compare(chat.hideLauncherWithToolbar, row.wantPref)
            compare(tab.visible, row.wantVisible)
            if (row.wantPref && !row.expanded) {
                env.bar.expanded = true
                verify(tab.visible)
            }
            compare(chat.sent.length, 0)
        }

        function test_strictFailOpenMissingHierarchy() {
            // 1) ChatOverlay directly inside root (no uiContainer on parent/grandparent).
            const standalone = createTemporaryObject(overlayComponent, root)
            standalone.hideLauncherWithToolbar = true
            verify(!standalone.nativeToolbarDetected)
            verify(standalone.nativeToolbarExpanded)
            verify(control(standalone, "chatTab").visible)
            wait(10)
            compare(standalone.sent.length, 0, "Must not probe when no native toolbar is detected")

            // 2) DocumentView with null uiContainer.
            docRoot.uiContainer = null
            const chatNoContainer = createTemporaryObject(overlayComponent, overlayLoader)
            chatNoContainer.hideLauncherWithToolbar = true
            verify(!chatNoContainer.nativeToolbarDetected)
            verify(chatNoContainer.nativeToolbarExpanded)
            verify(control(chatNoContainer, "chatTab").visible)

            // 3) DocumentView with uiContainer containing only non-matching children.
            docRoot.uiContainer = container
            createTemporaryObject(unrelatedExpandedComponent, container)
            createTemporaryObject(invalidExpandedComponent, container)
            const chatNoToolbar = createTemporaryObject(overlayComponent, overlayLoader)
            chatNoToolbar.hideLauncherWithToolbar = true
            verify(!chatNoToolbar.nativeToolbarDetected)
            verify(chatNoToolbar.nativeToolbarExpanded)
            verify(control(chatNoToolbar, "chatTab").visible)

            // Opening Menu on missing toolbar still clearly explains fail-open state.
            chatNoToolbar.opened = true
            replyHealth(chatNoToolbar, {hideWithToolbar: true})
            tap(chatNoToolbar, "menuButton")
            const toggle = control(chatNoToolbar, "launcherToggle")
            verify(toggle.visible && toggle.detail.includes("stays visible"))
            chatNoToolbar.opened = false
            verify(control(chatNoToolbar, "chatTab").visible)
            compare(chatNoToolbar.sent.length, 0)
        }

        function test_strictFailOpenAmbiguousAndDynamicRemoval() {
            const env = makeEnv(toolbarConfigComponent)
            const bar1 = env.bar, chat = env.chat
            const tab = control(chat, "chatTab")

            const probe = take(chat, "/health")
            probe.reply({ok: true, session: session, demo: true, provider: "demo", launcher: {hideWithToolbar: true}})
            bar1.expanded = false
            verify(chat.nativeToolbarDetected && !tab.visible)

            // Adding a second matching Toolbar child makes lookup ambiguous -> immediate fail-open!
            const bar2 = createTemporaryObject(toolbarProviderComponent, container)
            bar2.expanded = false
            tryVerify(() => !chat.nativeToolbarDetected)
            verify(chat.nativeToolbarExpanded, "Ambiguous toolbar (2 matching children) must fail open")
            verify(tab.visible, "Launcher must immediately reappear on ambiguity")

            // Removing the extra child restores unique toolbar sync.
            bar2.destroy()
            tryVerify(() => chat.nativeToolbarDetected)
            verify(!tab.visible)

            // Clearing uiContainer at runtime immediately fails open.
            docRoot.uiContainer = null
            tryVerify(() => !chat.nativeToolbarDetected)
            verify(tab.visible, "Clearing uiContainer must fail open")
            docRoot.uiContainer = container
            tryVerify(() => chat.nativeToolbarDetected)
            verify(!tab.visible)

            // Destroying the unique Toolbar while collapsed immediately fails open.
            bar1.destroy()
            tryVerify(() => !chat.nativeToolbarDetected)
            verify(chat.nativeToolbarExpanded && tab.visible, "Destroying Toolbar must fail open")
            compare(chat.sent.length, 0)
        }

        function test_panelOpenNeverLockedOutOnToolbarCollapse() {
            const env = makeEnv(toolbarConfigComponent)
            const chat = env.chat, bar = env.bar
            const tab = control(chat, "chatTab")
            const panel = control(chat, "chatPanel")

            chat.opened = true
            replyHealth(chat, {hideWithToolbar: true})
            verify(chat.opened && panel.visible && !tab.visible)

            // Collapsing the native toolbar while panel is open MUST NOT close or disable the panel.
            bar.expanded = false
            verify(chat.opened && panel.visible, "Collapsing toolbar must never close an open panel")
            verify(control(chat, "closeChat").visible && control(chat, "closeChat").enabled)
            verify(control(chat, "menuButton").visible && control(chat, "menuButton").enabled)
            chat.draft = "Still usable"
            verify(chat.canSend)

            // Closing the panel while toolbar is still collapsed hides the launcher cleanly.
            tap(chat, "closeChat")
            verify(!chat.opened && !panel.visible && !tab.visible)

            // Expanding the toolbar restores the launcher so user is never locked out.
            bar.expanded = true
            verify(tab.visible)
            mouseClick(tab)
            verify(chat.opened && panel.visible)
            replyHealth(chat, {hideWithToolbar: true})

            // Toggling setting Off while toolbar is collapsed immediately guarantees launcher shows on close.
            bar.expanded = false
            tap(chat, "launcherToggle")
            take(chat, "/v1/launcher").reply({hideWithToolbar: false})
            tap(chat, "sheetBack")
            tap(chat, "closeChat")
            verify(!chat.opened && tab.visible, "Turning opt-in Off must show launcher even with collapsed toolbar")
            compare(chat.sent.length, 0)
        }

        function test_errorsLegacyCoalescingAndLayoutIsolation() {
            const env = makeEnv(toolbarConfigComponent)
            const chat = env.chat

            // Legacy bridge without launcher field -> local-only session fallback with clear error.
            chat.opened = true
            replyHealth(chat, undefined)
            verify(!chat.launcherAvailable && !chat.hideLauncherWithToolbar)
            tap(chat, "launcherToggle")
            verify(chat.hideLauncherWithToolbar && !!chat.launcherError && !chat.launcherSaving)
            compare(chat.sent.length, 0, "Must not POST /v1/launcher to legacy bridge")
            tap(chat, "sheetBack")
            verify(control(chat, "chatError").text.includes("panel only"))

            // Upgrade / reconnect to bridge supporting launcher + layout.
            chat.opened = false
            chat.opened = true
            replyHealth(chat, {hideWithToolbar: false})
            // Dirty unsaved local choice is preserved across health refresh.
            verify(chat.hideLauncherWithToolbar && chat.launcherAvailable)

            // Coalesce rapid toggles while first save is in flight.
            tap(chat, "launcherToggle") // Off
            const first = take(chat, "/v1/launcher")
            compare(JSON.parse(first.body), {session: session, hideWithToolbar: false})
            tap(chat, "launcherToggle") // On
            tap(chat, "launcherToggle") // Off
            tap(chat, "launcherToggle") // On
            compare(chat.sent.length, 0)
            first.reply({hideWithToolbar: false})
            const second = take(chat, "/v1/launcher")
            compare(JSON.parse(second.body), {session: session, hideWithToolbar: true})
            second.reply({hideWithToolbar: true})
            verify(!chat.launcherSaving && !chat.launcherError && chat.hideLauncherWithToolbar)

            // Layout save remains strictly 3 fields and independent of launcher setting.
            tap(chat, "dockToggle")
            const layoutReq = take(chat, "/v1/layout")
            compare(JSON.parse(layoutReq.body), {session: session, dock: "bottom", side: 0, bottom: 0})
            layoutReq.reply({dock: "bottom", side: 0, bottom: 0})
            verify(!chat.layoutSaving && !chat.layoutError)

            // 503 failure keeps local choice and surfaces error cleanly.
            tap(chat, "launcherToggle")
            take(chat, "/v1/launcher").reply({error: "disk"}, 503)
            verify(!chat.hideLauncherWithToolbar && !!chat.launcherError && !chat.launcherSaving)

            // 409 session mismatch triggers bridgeChanged().
            tap(chat, "launcherToggle")
            take(chat, "/v1/launcher").reply({}, 409)
            verify(chat.changed && !chat.launcherAvailable && !chat.launcherSaving && !chat.canSend)

            chat.opened = false
            compare(chat.sent.length, 0)
        }

        function test_deferredWhileReplyingAndPenDown() {
            const env = makeEnv(toolbarConfigComponent)
            const chat = env.chat
            chat.opened = true
            replyHealth(chat, {hideWithToolbar: false})

            // Start a chat request; Send preflight health must never override launcher state.
            chat.draft = "Question"
            chat.send()
            replyHealth(chat, {hideWithToolbar: true})
            compare(chat.hideLauncherWithToolbar, false, "Send preflight must not flip launcher setting")
            const chatReq = take(chat, "/v1/chat")

            // Toggle while request is in flight -> queued, not posted yet.
            tap(chat, "launcherToggle")
            verify(chat.hideLauncherWithToolbar && chat.launcherSaving && !chat.sent.length)
            tap(chat, "sheetBack")

            // Hold pen on ink pad while reply finishes -> still deferred until pen-up.
            tap(chat, "inkMode")
            const pad = control(chat, "inkSurface")
            mousePress(pad, 25, 25)
            chatReq.reply({reply: "Offline demo: received your text."})
            wait(160)
            const sentWhilePenDown = chat.sent.length > 0
            verify(chat.penDown)
            mouseRelease(pad, 60, 40)
            verify(!sentWhilePenDown, "Deferred launcher save must wait for pen-up")
            const saveReq = take(chat, "/v1/launcher")
            compare(JSON.parse(saveReq.body), {session: session, hideWithToolbar: true})
            saveReq.reply({hideWithToolbar: true})
            verify(!chat.launcherSaving && !chat.launcherError)

            chat.opened = false
            compare(chat.sent.length, 0)
        }

        function test_staleReleaseGuardOnLauncherToggle() {
            const env = makeEnv(toolbarConfigComponent)
            const chat = env.chat
            chat.opened = true
            replyHealth(chat, {hideWithToolbar: false})
            tap(chat, "menuButton")
            const toggle = control(chat, "launcherToggle")
            waitForRendering(chat, 50)
            const held = touchEvent(toggle)
            held.press(0).commit()
            verify(toggle.pressed)
            tap(chat, "sheetBack")
            tap(chat, "menuButton")
            held.release(0).commit()
            compare(chat.hideLauncherWithToolbar, false, "Stale held press must not toggle launcher setting")
            compare(chat.sent.length, 0)
            chat.opened = false
        }

        function test_menuFitAcrossProfiles_data() {
            return [{tag: "portrait-side", w: 1404, h: 1872, bottom: false},
                    {tag: "landscape-bottom", w: 1872, h: 1404, bottom: true},
                    {tag: "move-side", w: 954, h: 1696, bottom: false},
                    {tag: "move-bottom", w: 1696, h: 954, bottom: true},
                    {tag: "compact-side", w: 480, h: 720, bottom: false},
                    {tag: "small-wide-bottom", w: 800, h: 600, bottom: true}]
        }
        function test_menuFitAcrossProfiles(row) {
            docRoot.width = row.w
            docRoot.height = row.h
            try {
                const env = makeEnv(toolbarConfigComponent)
                const chat = env.chat
                chat.opened = true
                replyHealth(chat, {hideWithToolbar: false})
                chat.bottomDocked = row.bottom
                tap(chat, "menuButton")
                const panel = control(chat, "chatPanel")
                const toggle = control(chat, "launcherToggle")
                const p = toggle.mapToItem(panel, 0, 0)
                verify(toggle.visible && toggle.width > 0 && toggle.height > 0
                       && p.x >= -1 && p.y >= -1
                       && p.x + toggle.width <= panel.width + 1
                       && p.y + toggle.height <= panel.height + 1,
                       "launcherToggle outside panel in " + row.tag)
                chat.opened = false
                compare(chat.sent.length, 0)
            } finally {
                docRoot.width = 1404
                docRoot.height = 1872
            }
        }

        Component {
            id: realLoaderComponent
            Loader {
                anchors.fill: parent
                z: 10000
                readonly property var rmSceneView: scene
                readonly property bool rmAllowQtGrab: true
                sourceComponent: overlayComponent
            }
        }

        function test_realLoaderHierarchy() {
            // Mirrors tablet/inkbot.qmd: DocumentView -> Loader { z: 10000; source: "ChatOverlay.qml" }
            const bar = createTemporaryObject(toolbarConfigComponent, container)
            const ldr = createTemporaryObject(realLoaderComponent, docRoot)
            tryCompare(ldr, "status", Loader.Ready, 2000)
            const chat = ldr.item
            verify(!!chat)
            tryVerify(() => chat.nativeToolbarDetected, 1000, "Real Loader must detect DocumentView uiContainer Toolbar")
            const probe = take(chat, "/health")
            compare(probe["X-InkBot-Launcher"], "1")
            probe.reply({ok: true, session: session, demo: true, provider: "demo", launcher: {hideWithToolbar: true}})
            const tab = control(chat, "chatTab")
            verify(tab.visible)
            bar.expanded = false
            verify(!tab.visible)
            bar.expanded = true
            verify(tab.visible)
            compare(chat.sent.length, 0)
            // Ensure real Loader cleans up cleanly before bar destruction.
            ldr.active = false
        }
    }
}
