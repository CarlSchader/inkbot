// Synthetic notebook and scripted local XHR. No tablet captures or live bridge.
import QtQuick 2.15
import QtTest 1.3
import ".."

Item {
    width: 2160
    height: 2160
    Item {
        id: host
        readonly property var rmSceneView: paper
        readonly property bool rmAllowQtGrab: true
        Item {
            id: paper
            anchors.fill: parent
            property var document
            property int page: 0
            property int presses: 0
            // A silent native pan without a QML notify signal.
            property var stateOfPaper: ({pan: 0})
            readonly property rect pageBorderRect: Qt.rect(0, 0, width, height)
            function viewToScene(p) { return Qt.point(p.x - width / 2, p.y + stateOfPaper.pan) }
            MouseArea { anchors.fill: parent; onPressed: paper.presses++ }
        }
    }
    Component {
        id: component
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
                        xhr.responseText = JSON.stringify(value)
                        xhr.readyState = XMLHttpRequest.DONE
                        xhr.onreadystatechange()
                    }
                }
                return xhr
            }
        }
    }
    TestCase {
        name: "Dock"
        when: windowShown
        property var chat
        property var panel
        property var grip
        readonly property string session: "a".repeat(32)
        readonly property var side: ({dock: "side", side: 0, bottom: 0})
        readonly property var below: ({dock: "bottom", side: 0, bottom: 0})
        readonly property var all: ({text: true, library: true, images: true})

        function init() {
            host.width = 1404
            host.height = 1872
            paper.presses = 0
            paper.stateOfPaper.pan = 0
            paper.document = {id: "11111111-1111-4111-8111-111111111111", visibleName: "Sketches", pageCount: 3}
            chat = createTemporaryObject(component, host)
            panel = control("chatPanel")
            grip = control("resizeHandle")
            chat.opened = true
        }
        function cleanup() {
            chat.opened = false
            compare(chat.sent.length, 0, "Unexpected request")
        }
        function control(name) {
            const item = findChild(chat, name)
            verify(!!item, name)
            return item
        }
        function take(path) {
            const xhr = chat.sent.shift()
            verify(!!xhr, "Missing " + path)
            compare(xhr.url, "http://127.0.0.1:47831" + path)
            compare(xhr.method, path === "/health" ? "GET" : "POST")
            if (xhr.method === "POST") compare(xhr["Content-Type"], "application/json")
            return xhr
        }
        function health(layout = side, extra = {}) {
            const xhr = take("/health")
            compare(xhr["X-InkBot-Layout"], "1")
            compare(xhr["X-InkBot-Web"], "2")
            const info = {ok: true, session: session, demo: false, provider: "chatgpt", version: "0.10.0",
                          updates: false, webEngine: "exa", webSearch: true, webPending: false,
                          documents: true, documentAccess: all, documentActions: true}
            if (layout !== null) info.layout = layout
            xhr.reply(Object.assign(info, extra))
        }
        function save(expected) {
            tryVerify(() => chat.sent.length > 0, 1000)
            const xhr = take("/v1/layout")
            compare(JSON.parse(xhr.body), Object.assign({session: session}, expected))
            xhr.reply(expected)
            verify(!chat.layoutSaving && !chat.layoutError)
        }
        function inside(name) {
            const item = control(name)
            const p = item.mapToItem(panel, 0, 0)
            verify(item.visible && item.width > 0 && item.height > 0 && p.x >= -1 && p.y >= -1
                   && p.x + item.width <= panel.width + 1 && p.y + item.height <= panel.height + 1,
                   name + " outside panel: " + p + " " + item.width + "×" + item.height)
            return item
        }
        function tap(name) {
            const entry = control(name).sourceSheet
            if (entry && !chat.sheet) tap(entry + "Button")
            waitForRendering(chat, 45)
            const button = inside(name)
            verify(button.enabled, name)
            mouseClick(button)
        }
        function drag(dy, finger) {
            waitForRendering(chat, 80)
            const x = Math.round(grip.width / 2), y = Math.round(panel.y + grip.height / 2)
            const height = panel.height
            const touch = touchEvent(host)
            if (finger) touch.press(0, host, x, y).commit()
            else mousePress(host, x, y)
            try {
                if (finger) touch.move(0, host, x, y + dy).commit()
                else mouseMove(host, x, y + dy)
                verify(panel.resizing && !chat.canSend && !control("dockToggle").enabled)
                tryVerify(() => control("resizeGuide").visible, 500)
                compare(panel.height, height, "Do not reflow while the Marker is held")
                keyClick(Qt.Key_Return, Qt.ControlModifier)
                verify(!chat.sent.length, "Do not save samples or submit during a resize")
            } finally {
                if (finger) touch.release(0, host, x, y + dy).commit()
                else mouseRelease(host, x, y + dy)
            }
            verify(!panel.resizing && !control("resizeGuide").visible)
            compare(panel.y + panel.height, host.height)
        }

        function test_rememberBoth() {
            health({dock: "side", side: 4200, bottom: 4000})
            compare(panel.width, Math.round(1404 * 0.42))
            tap("dockToggle")
            save({dock: "bottom", side: 4200, bottom: 4000})
            compare(panel.height, Math.round(1872 * 0.4))
            chat.draft = "Keep this"
            const old = panel.height
            drag(-125, false)
            compare(panel.height, old + 125)
            const saved = {dock: "bottom", side: 4200, bottom: Math.round(10000 * panel.height / host.height)}
            save(saved)
            chat.opened = false
            chat.opened = true
            health(saved)
            compare(panel.height, old + 125)
            host.width = 1872
            host.height = 1404
            compare(panel.height, Math.round(1404 * saved.bottom / 10000))
            compare(chat.draft, "Keep this")
            tap("dockToggle")
            save({dock: "side", side: 4200, bottom: saved.bottom})
            compare(panel.width, Math.round(1872 * 0.42))
            verify(!paper.presses)
        }

        function test_clampAndReset() {
            health({dock: "bottom", side: 5100, bottom: 9999}, {demo: true, provider: "demo"})
            compare(panel.height, panel.maximumHeight)
            compare(panel.heightRatio, 0.9999)
            drag(1200, true)
            compare(panel.height, panel.minimumHeight)
            save({dock: "bottom", side: 5100, bottom: Math.round(10000 * panel.height / host.height)})
            for (let i = 0; i < 2; ++i) touchEvent(grip).press(0).commit().release(0).commit()
            tryCompare(panel, "height", panel.defaultHeight)
            save({dock: "bottom", side: 5100, bottom: 0})
            compare(paper.presses, 0)
        }

        function test_interrupted() {
            health(below)
            const x = Math.round(host.width / 2), y = Math.round(panel.y + grip.height / 2)
            mousePress(host, x, y)
            mouseMove(host, x, y - 60)
            verify(control("resizeGuide").visible)
            host.width -= 80
            mouseRelease(host, x, y - 80)
            verify(!control("resizeGuide").visible && !chat.layoutSaving)
            compare(panel.heightRatio, 0)
            mouseClick(host, 15, panel.y - 1)
            compare(paper.presses, 1)
        }

        function test_legacyAndInvalid_data() {
            return [{tag: "legacy", layout: null}, {tag: "dock", layout: {dock: "top", side: 0, bottom: 0}},
                    {tag: "type", layout: {dock: "bottom", side: "0", bottom: 0}},
                    {tag: "large", layout: {dock: "bottom", side: 0, bottom: 10000}}]
        }
        function test_legacyAndInvalid(row) {
            health(row.layout)
            verify(!chat.layoutAvailable && !chat.bottomDocked)
            tap("dockToggle")
            verify(chat.bottomDocked && !!chat.layoutError && !chat.layoutSaving)
            chat.opened = false
            chat.opened = true
            health(row.layout)
            verify(chat.bottomDocked)
        }

        function test_coalesceAndStaleHealth() {
            health()
            tap("dockToggle")
            const first = take("/v1/layout")
            tap("dockToggle")
            tap("dockToggle")
            drag(-96, false)
            verify(chat.bottomDocked && !chat.sent.length)
            const desired = {dock: "bottom", side: 0, bottom: Math.round(720 * 10000 / 1872)}
            first.reply(below)
            chat.opened = false
            chat.opened = true
            save(desired)
            health(side) // The open check raced the new save.
            verify(chat.bottomDocked)
            compare(panel.height, 720)
        }

        function test_unsaved_data() { return ["malformed", "busy", "restart", "disk"].map(tag => ({tag: tag})) }
        function test_unsaved(row) {
            health()
            chat.draft = "Keep"
            tap("dockToggle")
            const xhr = take("/v1/layout")
            if (row.tag === "restart") {
                chat.opened = false
                chat.opened = true
                health(side, {session: "b".repeat(32)})
                verify(xhr.aborted && chat.changed)
                xhr.reply(below)
                verify(chat.changed && !chat.canSend)
            } else {
                xhr.reply(side, row.tag === "malformed" ? 200 : row.tag === "busy" ? 423 : 503)
                verify(!chat.busy && !chat.layoutSaving && chat.canSend && !!chat.layoutError)
                verify(control("chatError").text.includes("layout"))
                chat.opened = false
                chat.opened = true
                health(side)
                verify(chat.bottomDocked, "Failed save must not undo a local choice")
                tap("dockToggle")
                save(side)
            }
            compare(chat.draft, "Keep")
        }

        function test_deferredWhileReplying() {
            health()
            chat.draft = "Question"
            chat.send()
            verify(!grip.enabled && !control("dockToggle").enabled)
            health(below) // The Send check must never change the layout.
            verify(!chat.bottomDocked)
            const post = take("/v1/chat")
            tap("dockToggle")
            verify(chat.bottomDocked && chat.layoutSaving && !chat.sent.length)
            tap("stop")
            verify(post.aborted && chat.draft === "Question")
            save(below)
        }

        function test_deferredUntilPenUp_data() {
            return ["before", "after", "close"].map(tag => ({tag: tag}))
        }
        function test_deferredUntilPenUp(row) {
            health()
            chat.draft = "Question"
            chat.send()
            health()
            const post = take("/v1/chat")
            tap("dockToggle")
            tap("inkMode")
            const pad = inside("inkSurface")
            if (row.tag === "after") post.reply({reply: "Done"})
            mousePress(pad, 25, 25)
            if (row.tag !== "after") post.reply({reply: "Done"})
            wait(180) // Let even an already scheduled settle timer fire.
            const early = chat.sent.length > 0
            verify(chat.penDown)
            mouseRelease(pad, 60, 40)
            if (row.tag === "close") chat.opened = false
            save(below)
            verify(!early, "No deferred settings write until pen-up")
            verify(chat.hasInk && chat.messages.length === 2)
        }

        function test_sessionChanged() {
            health()
            tap("dockToggle")
            take("/v1/layout").reply({}, 409)
            verify(chat.changed && !chat.layoutSaving && !chat.layoutAvailable && !chat.canSend)
        }

        function test_discardQueuedSave() {
            health()
            chat.draft = "Question"
            chat.send()
            health()
            const post = take("/v1/chat")
            tap("dockToggle")
            verify(chat.layoutSaving && !chat.sent.length)
            chat.opened = false
            chat.opened = true
            health(side, {session: "c".repeat(32)})
            verify(chat.changed && post.aborted && !chat.layoutSaving && !chat.layoutAvailable)
            post.reply({reply: "Late"})
            verify(!chat.messages.length && !chat.sent.length)
        }

        function test_dockWhileWriting() {
            health(below)
            tap("inkMode")
            waitForRendering(chat, 50)
            const pad = control("inkSurface")
            const button = control("menuButton")
            const held = touchEvent(button)
            held.press(0).commit()
            verify(button.pressed)
            mousePress(pad, 10, 10)
            verify(pad.writing && !button.enabled && !grip.enabled)
            mouseRelease(pad, 70, 60)
            held.release(0).commit()
            const original = panel.height
            const dragGrip = touchEvent(grip)
            mousePress(pad, 30, 20)
            dragGrip.press(0).commit()
            dragGrip.move(0, grip, grip.width / 2, -80).commit()
            dragGrip.release(0, grip, grip.width / 2, -80).commit()
            mouseRelease(pad, 40, 25)
            compare(panel.height, original)
            verify(chat.bottomDocked && !chat.sheet && chat.hasInk && !chat.layoutSaving && !chat.sent.length && !paper.presses)
        }

        function test_bottomResizeInvalidatesGrants() {
            health(below)
            chat.draft = "What is this?"
            tap("attachView")
            drag(-75, false)
            save({dock: "bottom", side: 0, bottom: Math.round(699 * 10000 / host.height)})
            verify(!chat.attachView && chat.canSend)
            tap("circle")
            mouseDrag(control("selectionSurface"), 100, 100, 75, 65)
            tap("documentAccess")
            tap("selectionImages")
            tap("accessDone")
            drag(45, true)
            save({dock: "bottom", side: 0, bottom: Math.round(654 * 10000 / host.height)})
            verify(chat.needsSelection && !chat.canSend && !control("selectionImages").selected)
            keyClick(Qt.Key_Return, Qt.ControlModifier)
            compare(chat.draft, "What is this?")
            compare(chat.sent.length, 0)
        }

        function test_silentPanBeforeCapture() {
            health(below)
            chat.draft = "Keep this"
            tap("attachView")
            chat.send()
            paper.stateOfPaper.pan = 0.25
            health(below)
            verify(!chat.busy && !chat.sent.length && !!chat.errorText)
            compare(chat.draft, "Keep this")
        }

        function test_heldPenAndReader() {
            health()
            chat.mode = "ink"
            const pad = control("inkSurface")
            mousePress(pad, 20, 40)
            try {
                verify(!control("dockToggle").enabled && !grip.enabled)
                keyClick(Qt.Key_Return, Qt.ControlModifier)
                verify(!chat.sent.length)
            } finally {
                mouseRelease(pad, 80, 50)
            }
            chat.mode = "read"
            chat.messages = [{role: "user", text: "Question"}, {role: "assistant", text: "An answer line.\n".repeat(160)}]
            const list = control("transcript")
            tryVerify(() => list.contentHeight > list.height * 3)
            mouseDrag(list, 100, 400, 0, -280, Qt.LeftButton, Qt.NoModifier, 200)
            tryVerify(() => !list.moving && !!list.parent.bookmark)
            const position = list.contentY / list.contentHeight
            tap("dockToggle")
            save(below)
            tryVerify(() => Math.abs(list.contentY / list.contentHeight - position) < 0.02)
            verify(!list.parent.following && chat.hasInk)
            tap("dockToggle")
            save(side)
            tryVerify(() => Math.abs(list.contentY / list.contentHeight - position) < 0.02)
        }

        function test_updateWarning() {
            host.width = 1696
            host.height = 954
            health(below, {updates: true})
            const update = {current: "0.10.0", latest: "1.0.0", automatic: true, notify: false, state: "available"}
            take("/v1/update").reply(update)
            tap("updates")
            tap("updateDownload")
            take("/v1/update").reply(Object.assign({}, update, {state: "ready", ticket: "b".repeat(32)}))
            waitForRendering(chat, 65)
            const details = inside("updateDetails")
            const warning = inside("updateMessage")
            verify(warning.mapToItem(details, 0, warning.height).y <= details.height)
            verify(inside("updateSaved").enabled && !inside("updateInstall").enabled)
        }

        function test_boundedConsentAndDraft() {
            health()
            chat.draft = "Draft"
            tap("inkMode")
            const pad = control("inkSurface")
            mouseDrag(pad, 40, 28, 90, 55)
            const saved = JSON.stringify(pad.snapshot())
            tap("attachView")
            verify(chat.attachView)
            tap("dockToggle")
            save(below)
            verify(!chat.attachView && chat.canSend)
            compare(JSON.stringify(pad.snapshot()), saved)
            tap("circle")
            const surface = control("selectionSurface")
            mouseDrag(surface, host.width - 160, 100, 100, 85)
            tap("documentAccess")
            tap("selectionImages")
            tap("accessDone")
            tap("dockToggle")
            save(side)
            verify(chat.needsSelection && !chat.canSend && !control("selectionImages").selected)
            tap("clearSelection")
            compare(chat.draft, "Draft")
            compare(JSON.stringify(pad.snapshot()), saved)
            chat.send()
            health()
            const xhr = take("/v1/chat")
            const body = JSON.parse(xhr.body)
            verify(!body.pageImage && !body.documents.selection && body.documents.library && body.documents.images
                   && body.webSearch === true && body.webEngine === "exa")
            compare(JSON.stringify(body.messages[0].ink), saved)
            xhr.reply({reply: "OK"})
        }

        function test_reflow_data() {
            return [{tag: "pro", w: 1620, h: 2160}, {tag: "portrait", w: 1404, h: 1872},
                    {tag: "landscape", w: 1872, h: 1404}, {tag: "move", w: 954, h: 1696},
                    {tag: "flat", w: 1696, h: 954}, {tag: "compact", w: 480, h: 720},
                    {tag: "small-wide", w: 800, h: 600}, {tag: "preview", w: 1000, h: 760},
                    {tag: "phone", w: 360, h: 640}, {tag: "short", w: 360, h: 480}]
        }
        function test_reflow(row) {
            host.width = row.w
            host.height = row.h
            health(below)
            chat.historySupported = true
            chat.history.session = session
            chat.history.document = chat.documentId()
            chat.showUsage = true
            chat.draft = "Draft"
            chat.errorText = "A long error. ".repeat(20)
            for (const ratio of [0, 0.01, 0.9999]) {
                panel.heightRatio = ratio
                compare(panel.width, row.w)
                compare(panel.x, 0)
                compare(panel.y + panel.height, row.h)
                verify(panel.y >= row.h * 0.22)
                for (const mode of ["type", "ink", "read"]) {
                    chat.mode = mode
                    waitForRendering(chat, 50)
                    for (const name of ["providerButton", "historyButton", "menuButton", "closeChat", "sharingButton",
                                        "toolsButton", "typeMode", "inkMode", "readMode", "send", "chatError"]) inside(name)
                    for (const name of ["providerStatus", "historyStatusLabel", "webSummary", "documentAccessSummary", "webDisclosure"]) {
                        const item = inside(name)
                        verify(item.contentWidth <= item.width + 1 && item.contentHeight <= item.height + 1, name)
                    }
                    if (mode === "type") { inside("key_q"); inside("key_Back"); inside("key_Enter") }
                    if (mode === "ink") { inside("undoInk"); inside("inkSurface") }
                    if (mode === "read") verify(inside("transcript").height > chat.em * 3)
                }
            }
            verify(!chat.layoutSaving)
            panel.heightRatio = 0.01
            tap("menuButton")
            for (const name of ["dockToggle", "updates", "newChat", "manageUsage", "usageUrl"]) inside(name)
            tap("sheetBack")
            tap("sharingButton")
            for (const name of ["documentAccess", "webButton", "historySettingsLink"]) inside(name)
            tap("sheetBack")
            tap("toolsButton")
            for (const name of ["circle", "attachView", "quickActions"]) inside(name)
            tap("quickActions")
            inside("quickProofread")
            tap("quickTranslate")
            const editor = inside("languageEditor")
            verify(inside("addTranslation").mapToItem(editor, 0, 0).y < 0)
            tap("quickBack")
            tap("quickBack")
            tap("webButton")
            inside("webToggle")
            tap("webBack")
            tap("updates")
            inside("updateDetails")
            tap("updateBack")
            tap("historyButton")
            inside("historyToggle")
            tap("historyBack")
            compare(paper.presses, 0)
        }
    }
}
