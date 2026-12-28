// Test the actual controls with scripted responses, no network or release assets.
import QtQuick 2.15
import QtTest 1.3
import ".."

Item {
    width: 2160
    height: 2160
    Item {
        id: host
        readonly property bool rmAllowQtGrab: true
        readonly property var rmSceneView: notebook
        Item {
            id: notebook
            anchors.fill: parent
            readonly property var document: ({id: "22222222-2222-4222-8222-222222222222", visibleName: "Private notebook"})
            readonly property int page: 0
            function viewToScene(p) { return p }
            MouseArea { anchors.fill: parent; onPressed: test.pagePresses++ }
        }
    }
    Component {
        id: component
        ChatOverlay {
            property var requests: []
            function createRequest() {
                const xhr = {
                    open: function(method, url) { xhr.method = method; xhr.url = url },
                    setRequestHeader: function(k, v) { xhr[k] = v },
                    send: function(body) { xhr.body = body; requests.push(xhr) },
                    abort: function() { xhr.aborted = true },
                    reply: function(status, result) {
                        xhr.status = status
                        xhr.responseText = JSON.stringify(result)
                        xhr.readyState = XMLHttpRequest.DONE
                        xhr.onreadystatechange()
                    }
                }
                return xhr
            }
        }
    }
    TestCase {
        id: test
        name: "Updates"
        when: windowShown
        property var chat
        property var panel
        property int pagePresses: 0
        readonly property string session: "a".repeat(32)
        readonly property string ticket: "b".repeat(32)
        readonly property string latest: "1.0.0"

        function init() {
            host.width = 1404
            host.height = 1872
            pagePresses = 0
            chat = createTemporaryObject(component, host)
            panel = control("updatePanel")
            chat.opened = true
        }
        function cleanup() {
            chat.opened = false
            compare(chat.requests.length, 0, "Unexpected request")
        }
        function control(name) {
            const target = findChild(chat, name)
            verify(!!target, name)
            return target
        }
        function tap(name) {
            const item = control(name)
            if (item.sourceSheet && !chat.sheet) tap(item.sourceSheet + "Button")
            waitForRendering(chat, 80) // Positioners polish after state changes.
            verify(item.enabled && item.visible, name + " not active")
            const p = item.mapToItem(host, 0, 0)
            verify(p.x >= 0 && p.x + item.width <= host.width + 1 && p.y >= 0
                   && p.y + item.height <= host.height + 1, name + " outside viewport")
            mouseClick(item)
        }
        function request(path) {
            const xhr = chat.requests.shift()
            verify(!!xhr, "Missing " + path)
            compare(xhr.url, "http://127.0.0.1:47831" + path)
            compare(xhr.method, path === "/health" ? "GET" : "POST")
            return xhr
        }
        function health(provider = "custom", supported = true, id = session) {
            const get = request("/health")
            compare(get["X-InkBot-Updates"], chat.preparing ? undefined : "1")
            const result = {ok: true, provider: provider, demo: provider === "demo", session: id, documents: true}
            if (supported !== null && !chat.preparing) {
                result.version = "0.6.0"
                result.updates = supported
            }
            get.reply(200, result)
        }
        function take(action, extras = {}) {
            const xhr = request("/v1/update")
            compare(xhr["Content-Type"], "application/json")
            // In particular: no title, viewport, IDs, grants, messages or drafts.
            compare(JSON.parse(xhr.body), Object.assign({session: session, action: action}, extras))
            return xhr
        }
        function state(name, fields = {}) {
            const view = {current: "0.6.0", state: name, notify: name === "available", automatic: chat.provider !== "demo"}
            if (["available", "downloading", "ready"].includes(name)) {
                view.latest = latest
                view.notes = "<b>Release notes</b>\nA small improvement."
                view.bytes = 7000000
            }
            if (name === "ready") view.ticket = ticket
            return Object.assign(view, fields)
        }
        function offer(fields = {}) {
            health()
            take("open").reply(200, state("available", fields))
            verify(!panel.editing && !panel.pending)
            tap("updates")
            verify(panel.editing && !chat.composing)
        }
        function download() {
            tap("updateDownload")
            return take("download", {version: latest})
        }

        function test_legacyAndManaged() {
            health("custom", null)
            tap("menuButton")
            verify(!control("updates").visible)
            chat.opened = false
            chat.opened = true
            health("custom", false)
            tap("updates")
            verify(control("updateVersion").text.includes("0.6.0"))
            verify(control("updateMessage").text.includes("package manager"))
            for (const name of ["updateCheck", "updateAutomatic", "updateDownload", "updateInstall"])
                verify(!control(name).visible, name)
            tap("updateBack")
        }

        function test_checkDoesNotInterruptChat() {
            health()
            const check = take("open")
            verify(!chat.busy && panel.pending && !panel.editing)
            chat.draft = "Private question"
            chat.send()
            health() // Submit does not trigger a second update check.
            const model = request("/v1/chat")
            verify(!JSON.parse(model.body).updates)
            check.reply(200, state("checking"))
            tryVerify(() => chat.requests.length === 1, 2000)
            take("status").reply(200, state("available"))
            const button = control("updates")
            verify(control("menuButton").text.includes("Update"))
            verify(button.selected && button.text.includes(latest) && !button.enabled)
            verify(chat.busy && control("stop").visible && !panel.editing)
            model.reply(200, {reply: "Private reply"})
            verify(button.enabled && chat.messages.length === 2)
            tap("updates")
            mousePress(notebook, 15, 30)
            mouseRelease(notebook, 15, 30)
            compare(pagePresses, 1)
            tap("updateLater")
            take("later").reply(200, state("available", {notify: false}))
            verify(!button.selected && !panel.editing && chat.messages.length === 2)
            chat.newChat()
            health()
            take("status").reply(200, state("available", {notify: false}))
            verify(!button.selected)
        }

        function test_demoExplicitOnly() {
            health("demo")
            take("status").reply(200, state("idle"))
            tap("updates")
            verify(!control("updateAutomatic").visible && !panel.automatic)
            tap("updateCheck")
            take("check").reply(200, state("available"))
            verify(!panel.notice && control("updateDownload").visible)
            compare(control("updateNotes").textFormat, Text.PlainText)
            verify(control("updateNotes").text.includes("<b>Release notes</b>"))
            tap("updateBack")
            chat.draft = "Demo"
            chat.send()
            health("demo")
            request("/v1/chat").reply(200, {reply: "Demo reply"})
        }

        function test_preferenceAndManualCheck() {
            const outcome = "The previous version was restored."
            offer({lastResult: outcome})
            compare(control("updateLastResult").text, outcome)
            tap("updateAutomatic")
            take("disable").reply(200, state("available", {automatic: false, notify: false, lastResult: outcome}))
            verify(!panel.automatic && !panel.notice)
            tap("updateCheck")
            take("check").reply(200, state("current", {automatic: false, lastResult: outcome}))
            compare(control("updateLastResult").text, outcome)
            verify(!panel.automatic && !control("updateDownload").visible)
            tap("updateAutomatic")
            take("enable").reply(200, state("current"))
            verify(panel.automatic)
            keyClick(Qt.Key_Escape)
            verify(chat.opened && !panel.editing)
        }

        function test_disableDuringCheck() {
            health()
            take("open").reply(200, state("checking"))
            tap("updates")
            tap("updateAutomatic")
            take("disable").reply(200, state("idle", {automatic: false}))
            verify(control("updateCheck").enabled && !panel.automatic)
            tap("updateCheck")
            take("check").reply(200, state("error", {automatic: false, message: "Check Wi-Fi."}))
            compare(control("updateMessage").text, "Check Wi-Fi.")
            tap("updateBack")
            chat.draft = "Keep writing"
            verify(chat.canSend && !chat.errorText)
        }

        function test_stableControlsBetweenStrokes() {
            health()
            take("open").reply(200, state("available"))
            chat.mode = "ink"
            const pad = control("inkSurface")
            const buttons = ["send", "undoInk", "clearInk", "menuButton", "toolsButton", "sharingButton"].map(control)
            function appearance(button) {
                const label = button.children.find(child => child instanceof Text)
                return [String(button.color), String(button.border.color), String(label.color)]
            }
            const empty = appearance(buttons[0])
            verify(!buttons[0].enabled && !buttons[1].enabled && !buttons[2].enabled)
            mouseClick(pad, 12, 15)
            const ready = buttons.map(appearance)
            verify(chat.canSend && ready[0][0] !== empty[0])
            for (let i = 0; i < 3; i++) {
                mousePress(pad, 25, 25 + i)
                try {
                    verify(pad.writing && !chat.canSend)
                    for (let j = 0; j < buttons.length; j++) {
                        verify(!buttons[j].enabled, buttons[j].objectName)
                        compare(appearance(buttons[j]), ready[j], buttons[j].objectName)
                    }
                    keyClick(Qt.Key_Return, Qt.ControlModifier)
                    verify(!chat.preparing && !chat.requests.length)
                } finally {
                    mouseRelease(pad, 40, 40 + i)
                }
                verify(chat.canSend && buttons.every(button => button.enabled))
                compare(buttons.map(appearance), ready)
            }
            compare(pad.strokes.length, 4)
            chat.draft = "a".repeat(4097)
            verify(!chat.canSend && !buttons[0].enabled)
            compare(appearance(buttons[0]), empty, "A genuinely disabled action must still look disabled")
            chat.draft = ""
            tap("clearInk")
            compare(appearance(buttons[0]), empty)
            verify(!chat.canSend && !buttons[1].enabled && !buttons[2].enabled)
        }

        function test_draftInkAndGrants() {
            health()
            take("open").reply(200, state("available"))
            chat.draft = "Next question"
            chat.mode = "ink"
            const pad = control("inkSurface")
            mousePress(pad, 20, 20)
            verify(pad.writing && !control("updates").enabled)
            mouseRelease(pad, 40, 40)
            const sketch = JSON.stringify(pad.snapshot())
            tap("documentAccess")
            verify(!control("updates").visible)
            tap("searchLibrary")
            tap("savedImages")
            tap("accessDone")
            chat.attachView = true
            tap("updates")
            verify(!chat.attachView && !control("documentAccess").selected && !control("send").visible)
            keyClick(Qt.Key_Return, Qt.ControlModifier)
            verify(!chat.canSend && !chat.busy && !chat.requests.length)
            tap("updateBack")
            compare(chat.draft, "Next question")
            compare(JSON.stringify(pad.snapshot()), sketch)
            verify(chat.canSend)
        }

        function test_replacedTicket_data() { return [{tag: "updateSaved"}, {tag: "updateInstall"}] }
        function test_replacedTicket(row) {
            offer()
            download().reply(200, state("ready"))
            const install = row.tag === "updateInstall"
            if (install) tap("updateSaved")
            const button = control(row.tag)
            waitForRendering(chat, 70)
            const finger = touchEvent(button)
            finger.press(0).commit()
            verify(button.pressed)
            tap("updateCancel")
            take("cancel").reply(200, state("available"))
            download().reply(200, state("ready", {ticket: "c".repeat(32)}))
            if (install) tap("updateSaved")
            finger.release(0).commit()
            verify(panel.ready && !panel.installing && !chat.requests.length)
            compare(panel.saved, install)
        }

        function test_cancelAndClose() {
            offer()
            download().reply(200, state("downloading"))
            verify(!control("updateInstall").visible)
            tryVerify(() => chat.requests.length === 1, 2000)
            take("status").reply(200, state("downloading"))
            tap("updateCancel")
            take("cancel").reply(200, state("available"))
            download().reply(200, state("ready"))
            verify(control("updateInstall").visible && !control("updateInstall").enabled)
            tap("updateSaved")
            chat.opened = false
            verify(!panel.info && !panel.saved && !panel.pending && !panel.editing)
            chat.opened = true
            health()
            take("open").reply(200, state("ready"))
            tap("updates")
            verify(!control("updateInstall").enabled, "Reopen must not restore confirmation")
            keyClick(Qt.Key_Escape)
            take("cancel").reply(200, state("available"))
            const late = download()
            chat.opened = false
            chat.opened = true
            health()
            const fresh = take("open")
            late.reply(200, state("ready"))
            verify(late.aborted && !panel.info && !panel.ready)
            fresh.reply(409, {error: "Changed"})
            verify(chat.changed && !panel.editing && !control("updates").visible)
        }

        function test_install_data() {
            return ["confirmed", "ambiguous", "badAck", "rejected", "newSession", "offline"].map(tag => ({tag: tag}))
        }
        function test_install(row) {
            chat.draft = "Keep this until restart"
            offer()
            download().reply(200, state("ready"))
            const install = control("updateInstall")
            verify(!install.enabled && install.text === "Install & restart")
            verify(control("updateMessage").text.includes("Save your work"))
            verify(control("updateMessage").text.includes("Unsaved chats and drafts will be lost."))
            mouseClick(install)
            tap("updateSaved")
            keyClick(Qt.Key_Return, Qt.ControlModifier)
            verify(!chat.requests.length && !chat.canSend)
            tap("updateInstall")
            const job = take("install", {version: latest, ticket: ticket})
            verify(!panel.info && !panel.saved && panel.installing && chat.busy)
            if (row.tag === "rejected") {
                job.reply(410, {error: "Ticket expired. Check again."})
                verify(!panel.installing && !chat.busy && !install.visible)
                verify(control("updateMessage").text.includes("expired"))
                return
            }
            if (row.tag === "ambiguous") job.reply(0, null)
            else if (row.tag === "badAck") job.reply(200, {})
            else job.reply(200, state("installing"))
            keyClick(Qt.Key_Escape)
            panel.post("install")
            chat.send()
            verify(panel.installing && !install.visible && !control("updateBack").visible)
            verify(control("updateStatus").text.includes("Restarting the notebook interface"))
            compare(chat.requests.length, 0)
            panel.recovery = true // Advance the waiting screen without a real restart.
            tap("updateRecover")
            if (row.tag === "newSession") {
                const next = "c".repeat(32)
                health("chatgpt", true, next)
                verify(chat.changed && !chat.canSend && chat.session === session && chat.provider === "custom")
                const receipt = request("/v1/update")
                compare(JSON.parse(receipt.body), {session: next, action: "status"})
                receipt.reply(200, state("ready", {lastResult: "The previous version was restored."}))
                verify(control("updateLastResult").text.includes("restored"))
                verify(!panel.info.ticket && !control("updateCheck").visible && !control("updateSaved").visible)
                tap("updateBack")
                verify(chat.changed && !chat.canSend)
            } else if (row.tag === "offline") {
                request("/health").reply(0, null)
                verify(control("updateMessage").text.includes("Could not confirm"))
            } else {
                health()
                take("status").reply(200, state("error", {message: "Job failed. Try desktop setup."}))
                verify(control("updateMessage").text.includes("desktop setup"))
            }
            compare(chat.draft, "Keep this until restart")
            verify(!panel.installing && !chat.busy && !install.visible)
        }

        function test_badStatus_data() {
            return [{tag:"wrong version", fields:{current:"0.5.0"}}, {tag:"older", fields:{latest:"0.5.0"}},
                    {tag:"bad ticket", fields:{ticket:"private"}}, {tag:"missing ticket", fields:{ticket:null}},
                    {tag:"unrecognized", fields:{state:"surprise"}}]
        }
        function test_badStatus(row) {
            offer()
            download().reply(200, state("ready", row.fields))
            verify(!panel.info && panel.stateName === "error" && !control("updateInstall").visible)
            tap("updateBack")
            chat.draft = "Question"
            verify(chat.canSend)
        }

        function test_layout_data() {
            return [{tag:"portrait", w:1404, h:1872}, {tag:"wide", w:1872, h:1404},
                    {tag:"pro", w:1620, h:2160}, {tag:"move", w:954, h:1696},
                    {tag:"move wide", w:1696, h:954}, {tag:"compact", w:480, h:720},
                    {tag:"compact wide", w:800, h:600}]
        }
        function test_layout(row) {
            host.width = row.w
            host.height = row.h
            const notes = "<b>Plain text</b>\n" + "Summary.\n".repeat(62)
            offer({notes: notes})
            const details = control("updateDetails")
            tryVerify(() => details.height > 0 && details.contentHeight > details.height)
            mouseDrag(details, 40, details.height * 0.75, 0, -details.height * 0.45)
            tryVerify(() => details.contentY > 5)
            download().reply(200, state("ready"))
            verify(!details.moving && details.contentY === 0, "Stop scrolling before showing the warning")
            waitForRendering(chat, 100)
            const warning = control("updateMessage")
            const p = warning.mapToItem(details, 0, 0)
            verify(warning.visible && p.y >= 0 && p.y + warning.height <= details.height,
                   "The entire warning must be visible before confirmation")
            tap("updateSaved")
            verify(details.contentHeight <= details.height && details.contentY === 0)
            tap("updateCancel")
            take("cancel").reply(200, state("available"))
            tap("updateBack")
            const title = control("providerStatus"), button = control("menuButton")
            verify(title.contentWidth <= title.width + 1 && title.mapToItem(button, title.width, 0).x <= 0)
            tap("menuButton")
            verify(control("updates").visible && control("updates").y > control("newChat").y)
            tap("sheetBack")
            verify(chat.canEdit && !chat.busy)
        }
    }
}
