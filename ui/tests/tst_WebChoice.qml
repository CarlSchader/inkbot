// Exercise Exa Web v2 negotiation, first-use choice, conflict/lost-ack recovery,
// fast taps/shortcuts and tight layouts against scripted local replies only.
import QtQuick 2.15
import QtTest 1.3
import ".."

Item {
    width: 1920
    height: 2200
    Item {
        id: host
        readonly property bool rmAllowQtGrab: true
        readonly property var rmSceneView: paper
        Item {
            id: paper
            anchors.fill: parent
            readonly property rect pageBorderRect: Qt.rect(0, 0, width, height)
            property int page: 0
            property var document
            property var ids
            function viewToScene(p) { return Qt.point(p.x - width / 2, p.y) }
        }
    }
    Component {
        id: panelComponent
        ChatOverlay {
            property var sent: []
            function createRequest() {
                const xhr = {
                    open: function(method, url) { xhr.method = method; xhr.url = url },
                    setRequestHeader: function(name, value) {
                        xhr[name] = xhr[name] === undefined ? value : xhr[name] + ", " + value
                    },
                    send: function(body) { xhr.body = body; sent.push(xhr) },
                    abort: function() { xhr.aborted = true },
                    reply: function(result, status = 200) {
                        xhr.status = status
                        xhr.responseText = typeof result === "string" ? result : JSON.stringify(result)
                        xhr.readyState = XMLHttpRequest.DONE
                        xhr.onreadystatechange()
                    }
                }
                return xhr
            }
        }
    }

    TestCase {
        name: "WebChoice"
        when: windowShown
        property var chat
        readonly property string book: "11111111-1111-4111-8111-111111111111"
        readonly property string first: "22222222-2222-4222-8222-222222222222"
        readonly property string session: "a".repeat(32)

        function init() {
            host.width = 1404
            host.height = 1872
            paper.page = 0
            paper.ids = [first]
            paper.document = {visibleName: "Notes", id: book, pageCount: 1, idForPage: i => paper.ids[i]}
            chat = createTemporaryObject(panelComponent, host)
            chat.opened = true
        }
        function cleanup() {
            chat.opened = false
            compare(chat.sent.length, 0, "Unexpected request")
        }
        function webFlags(mode) {
            if (mode === "on") return {webEngine: "exa", webSearch: true, webPending: false}
            if (mode === "off") return {webEngine: "exa", webSearch: false, webPending: false}
            if (mode === "pending") return {webEngine: "exa", webSearch: false, webPending: true}
            return {}
        }
        function take(path) {
            const xhr = chat.sent.shift()
            verify(!!xhr, "Missing " + path)
            compare(xhr.url, "http://127.0.0.1:47831" + path)
            return xhr
        }
        function health(extra = {}) {
            const xhr = take("/health")
            compare(xhr["X-InkBot-Web"], "2")
            xhr.reply(Object.assign({ok: true, session: session, demo: false, provider: "custom",
                                     documents: true, documentActions: true}, extra))
        }
        function control(name) {
            const item = findChild(chat, name)
            verify(!!item, name)
            return item
        }
        function tap(name) {
            const item = control(name)
            if (item.sourceSheet && !chat.sheet) tap(item.sourceSheet + "Button")
            verify(item.visible && item.enabled, name)
            waitForRendering(chat, 30)
            mouseClick(item)
        }
        function rectInHost(item) {
            const p = item.mapToItem(host, 0, 0)
            return {x: p.x, y: p.y, r: p.x + item.width, b: p.y + item.height, w: item.width, h: item.height}
        }
        function overlaps(a, b) {
            return a.x < b.r - 0.5 && b.x < a.r - 0.5 && a.y < b.b - 0.5 && b.y < a.b - 0.5
        }
        function checkInside(item, container, label) {
            verify(item.visible && item.width > 0 && item.height > 0, label + " visible")
            const r = rectInHost(item)
            const c = rectInHost(container)
            verify(r.x >= c.x - 1 && r.y >= c.y - 1 && r.r <= c.r + 1 && r.b <= c.b + 1,
                   label + " outside panel: " + JSON.stringify(r) + " vs " + JSON.stringify(c))
            return r
        }

        function test_firstChoiceFlow_data() {
            return [
                {tag: "useExa", trigger: "send", accept: true},
                {tag: "keepOff", trigger: "send", accept: false},
                {tag: "useExaShortcut", trigger: "shortcut", accept: true},
                {tag: "keepOffShortcut", trigger: "shortcut", accept: false},
                {tag: "useExaFromSharing", trigger: "sharing", accept: true},
                {tag: "keepOffFromSharing", trigger: "sharing", accept: false}
            ]
        }
        function test_firstChoiceFlow(row) {
            health(webFlags("pending"))
            verify(chat.web.available && chat.web.needsChoice && !chat.web.allowed && !chat.web.unconfirmed && !chat.web.pending)
            compare(chat.web.choiceState, "pending")
            compare(control("webSummary").text, "Web: Choose")
            verify(control("webDisclosure").text.includes("Web is off until you choose Exa."))

            chat.draft = "Check notes"
            chat.mode = "ink"
            const pad = control("inkSurface")
            mouseDrag(pad, 30, 30, 50, 20)
            const savedInk = JSON.stringify(pad.snapshot())
            chat.mode = "type"

            if (row.trigger === "send") {
                tap("send")
            } else if (row.trigger === "shortcut") {
                chat.forceActiveFocus()
                keyClick(Qt.Key_Return, Qt.ControlModifier)
            } else {
                tap("sharingButton")
                compare(control("webButton").text, "Web: Choose")
                verify(control("webButton").detail.includes("Exa"))
                tap("webButton")
            }

            verify(chat.web.editing && !chat.busy && !chat.preparing)
            compare(chat.sent.length, 0, "Opening first-use choice must not call health, web or chat")
            compare(control("webToggle").text, "Use Exa")
            compare(control("webKeepOff").text, "Keep Web off")
            compare(control("webBack").text, "Back")
            const details = control("webDetails").text
            verify(details.includes("Exa replaces DuckDuckGo") && details.includes("no fallback")
                   && details.includes("IP address") && details.includes("date filter")
                   && details.includes("private details") && details.includes("OpenRouter")
                   && details.includes("without sending") && details.includes("document access"))

            // Ctrl+Enter inside the Web sheet must never send or save.
            keyClick(Qt.Key_Return, Qt.ControlModifier)
            compare(chat.sent.length, 0)

            // Back and Escape dismiss without saving or sending.
            tap("webBack")
            verify(!chat.web.editing && chat.web.needsChoice && !chat.web.allowed && chat.draft === "Check notes")
            compare(JSON.stringify(pad.snapshot()), savedInk)
            compare(chat.sent.length, 0)

            if (row.trigger === "sharing") tap("webButton")
            else tap("send")
            verify(chat.web.editing)
            keyClick(Qt.Key_Escape)
            verify(!chat.web.editing && chat.web.needsChoice && !chat.web.allowed)
            compare(chat.sent.length, 0)

            // Now confirm the choice.
            if (row.trigger === "sharing") tap("webButton")
            else if (row.trigger === "shortcut") keyClick(Qt.Key_Return, Qt.ControlModifier)
            else tap("send")
            verify(chat.web.editing)
            tap(row.accept ? "webToggle" : "webKeepOff")

            const save = take("/v1/web")
            compare(save["Content-Type"], "application/json")
            compare(save["X-InkBot-Web"], undefined)
            compare(save["X-InkBot-Web-Status"], undefined)
            compare(JSON.parse(save.body), row.accept
                ? {session: session, enabled: true, webEngine: "exa", expected: "pending"}
                : {session: session, enabled: false})

            // While save is in flight: buttons disabled, Escape/Ctrl+Enter ignored.
            verify(chat.web.pending && chat.busy && !chat.web.allowed && !chat.web.needsChoice)
            compare(control("webToggle").text, "Saving…")
            verify(!control("webToggle").enabled && !control("webBack").enabled && !control("webKeepOff").visible)
            keyClick(Qt.Key_Escape)
            keyClick(Qt.Key_Return, Qt.ControlModifier)
            verify(chat.web.editing && chat.sent.length === 0)

            save.reply(row.accept ? {enabled: true, webEngine: "exa"} : {enabled: false})
            verify(!chat.web.editing && !chat.web.pending && !chat.web.unconfirmed && !chat.web.needsChoice && !chat.busy)
            compare(chat.web.choiceState, row.accept ? "on" : "off")
            compare(chat.web.allowed, row.accept)
            compare(chat.sent.length, 0, "Confirming Web choice must return to draft without auto-sending")
            compare(chat.draft, "Check notes")
            compare(JSON.stringify(pad.snapshot()), savedInk)
            compare(control("webSummary").text, row.accept ? "Web: On" : "Web: Off")

            // Fresh explicit Send now proceeds with the confirmed preference.
            tap("send")
            health(webFlags(row.accept ? "on" : "off"))
            const turn = take("/v1/chat")
            const body = JSON.parse(turn.body)
            compare(body.webSearch, row.accept ? true : undefined)
            compare(body.webEngine, row.accept ? "exa" : undefined)
            compare(turn["X-InkBot-Web-Status"], row.accept ? "1" : undefined)
            turn.reply({reply: "Done"})
        }

        function test_quietAndLegacyStates_data() {
            return [
                {tag: "savedOff", flags: {webEngine: "exa", webSearch: false, webPending: false}, available: true, choice: "off"},
                {tag: "alreadyOn", flags: {webEngine: "exa", webSearch: true, webPending: false}, available: true, choice: "on"},
                {tag: "demo", flags: {demo: true, provider: "demo", webEngine: "exa", webSearch: false, webPending: true}, available: false, choice: "unavailable"},
                {tag: "legacyV1On", flags: {webSearch: true}, available: false, choice: "unavailable"},
                {tag: "legacyV1Off", flags: {webSearch: false}, available: false, choice: "unavailable"},
                {tag: "wrongEngine", flags: {webEngine: "duckduckgo", webSearch: false, webPending: true}, available: false, choice: "unavailable"},
                {tag: "contradictory", flags: {webEngine: "exa", webSearch: true, webPending: true}, available: false, choice: "unavailable"},
                {tag: "missingPending", flags: {webEngine: "exa", webSearch: true}, available: false, choice: "unavailable"},
                {tag: "nonBoolSearch", flags: {webEngine: "exa", webSearch: 1, webPending: false}, available: false, choice: "unavailable"}
            ]
        }
        function test_quietAndLegacyStates(row) {
            health(row.flags)
            compare(chat.web.available, row.available)
            compare(chat.web.choiceState, row.choice)
            verify(!chat.web.needsChoice)
            compare(chat.web.allowed, row.choice === "on")
            if (!row.available) {
                compare(control("webSummary").text, "Web unavailable")
                chat.web.editing = true
                verify(!chat.web.editing, "Unavailable Web panel must refuse to open")
            }
            chat.draft = "Quiet question"
            tap("send")
            verify(!chat.web.editing, "Non-pending states must not interrupt ordinary Send")
            health(row.flags)
            const xhr = take("/v1/chat")
            const body = JSON.parse(xhr.body)
            compare(body.webSearch, row.choice === "on" ? true : undefined)
            compare(body.webEngine, row.choice === "on" ? "exa" : undefined)
            xhr.reply({reply: "OK"})

            if (row.tag === "savedOff") {
                tap("webButton")
                compare(control("webToggle").text, "Use Exa")
                verify(!control("webKeepOff").visible)
                tap("webToggle")
                const enable = take("/v1/web")
                compare(JSON.parse(enable.body), {session: session, enabled: true, webEngine: "exa", expected: "off"})
                enable.reply({enabled: true, webEngine: "exa"})
                verify(chat.web.allowed && chat.web.choiceState === "on" && !chat.web.editing)
            }
        }

        function test_stale412AndLostAckRecovery_data() {
            return [
                "conflict412FromPending",
                "conflict412FromOff",
                "lostAckClosed",
                "lostAckMalformedThen412",
                "externalResetToOn",
                "healthChangedWhileUnconfirmed"
            ].map(tag => ({tag: tag}))
        }
        function test_stale412AndLostAckRecovery(row) {
            const start = row.tag === "conflict412FromOff" ? "off" : "pending"
            health(webFlags(start))
            chat.draft = "Keep draft"

            if (row.tag === "externalResetToOn") {
                // Another panel enabled Exa; health must not widen this panel.
                chat.opened = false
                chat.opened = true
                health(webFlags("on"))
                verify(!chat.web.allowed && !chat.web.unconfirmed && !chat.web.needsChoice)
                compare(chat.web.choiceState, "on")
                compare(control("webSummary").text, "Web: Off")
                tap("sharingButton")
                compare(control("webButton").text, "Web: Off")
                verify(control("webButton").detail.includes("saved On") && control("webButton").detail.includes("Tap to review"))
                tap("sheetBack")
                // Ordinary Web-off Send must stay unblocked.
                tap("send")
                health(webFlags("on"))
                const plain = take("/v1/chat")
                verify(!plain.body.includes("webSearch") && !plain.body.includes("webEngine"))
                plain.reply({reply: "OK"})
                // Opening Web offers Save Off first, then Use Exa.
                tap("webButton")
                verify(!control("webToggle").visible && control("webKeepOff").visible && control("webError").visible)
                compare(control("webKeepOff").text, "Save Off")
                tap("webKeepOff")
                const offReq = take("/v1/web")
                compare(JSON.parse(offReq.body), {session: session, enabled: false})
                offReq.reply({enabled: false})
                verify(!chat.web.allowed && !chat.web.unconfirmed && chat.web.choiceState === "off")
                tap("webButton")
                compare(control("webToggle").text, "Use Exa")
                tap("webToggle")
                const onReq = take("/v1/web")
                compare(JSON.parse(onReq.body), {session: session, enabled: true, webEngine: "exa", expected: "off"})
                onReq.reply({enabled: true, webEngine: "exa"})
                verify(chat.web.allowed && chat.web.choiceState === "on")
                return
            }

            tap("webButton")
            tap("webToggle")
            const firstSave = take("/v1/web")
            compare(JSON.parse(firstSave.body), {session: session, enabled: true, webEngine: "exa", expected: start})

            if (row.tag === "conflict412FromPending" || row.tag === "conflict412FromOff") {
                firstSave.reply({error: "Web access changed."}, 412)
                verify(!chat.web.allowed && chat.web.unconfirmed && !chat.web.needsChoice)
                verify(!control("webToggle").visible, "412 conflict must not offer a blind retry loop")
                verify(control("webKeepOff").visible && control("webKeepOff").selected)
                compare(control("webKeepOff").text, "Save Off instead")
                verify(control("webError").visible && control("webError").text.includes("Save Off instead"))
                // Dismissing must still allow ordinary Web-off Send (no sticky lock).
                tap("webBack")
                tap("send")
                const synced = row.tag === "conflict412FromPending" ? "off" : "on"
                health(webFlags(synced))
                verify(!chat.busy && !chat.sent.length && chat.errorText.includes("Web"))
                tap("send")
                health(webFlags(synced))
                const plain = take("/v1/chat")
                verify(!plain.body.includes("webSearch") && !plain.body.includes("webEngine"))
                plain.reply({reply: "OK"})
                tap("webButton")
                verify(!control("webToggle").visible && control("webKeepOff").visible)
            } else if (row.tag === "lostAckClosed") {
                chat.opened = false
                verify(firstSave.aborted)
                chat.opened = true
                // Bridge actually persisted On before the panel closed.
                health(webFlags("on"))
                firstSave.reply({enabled: true, webEngine: "exa"}) // Late reply ignored.
                verify(!chat.web.allowed && chat.web.unconfirmed && !chat.web.needsChoice)
                compare(chat.web.choiceState, "on")
                // Ordinary Web-off chat remains unblocked.
                tap("send")
                health(webFlags("on"))
                const plain = take("/v1/chat")
                verify(!plain.body.includes("webSearch") && !plain.body.includes("webEngine"))
                plain.reply({reply: "OK"})
                tap("webButton")
                verify(!control("webToggle").visible && control("webKeepOff").visible && control("webError").visible)
                compare(control("webKeepOff").text, "Save Off instead")
            } else if (row.tag === "lostAckMalformedThen412") {
                firstSave.reply({enabled: true}) // Legacy v1 ACK missing webEngine -> rejected.
                verify(!chat.web.allowed && chat.web.unconfirmed)
                compare(control("webToggle").text, "Retry turning on")
                compare(control("webKeepOff").text, "Save Off instead")
                tap("webToggle")
                const retry = take("/v1/web")
                compare(JSON.parse(retry.body), {session: session, enabled: true, webEngine: "exa", expected: "pending"})
                retry.reply({error: "Web access changed."}, 412)
                verify(!control("webToggle").visible && control("webKeepOff").visible)
                compare(control("webKeepOff").text, "Save Off instead")
            } else if (row.tag === "healthChangedWhileUnconfirmed") {
                firstSave.reply({error: "Disk full"}, 503)
                verify(control("webToggle").visible && control("webKeepOff").visible)
                tap("webBack")
                // Another panel saved Off before next health.
                chat.opened = false
                chat.opened = true
                health(webFlags("off"))
                tap("webButton")
                verify(!control("webToggle").visible, "Changed bridge state must block blind retry")
                verify(control("webKeepOff").visible && control("webError").visible)
                compare(control("webKeepOff").text, "Save Off instead")
            }

            // Explicit Save Off instead recovers cleanly, then fresh Use Exa succeeds.
            tap("webKeepOff")
            verify(chat.web.pending && control("webToggle").visible && !control("webToggle").enabled)
            compare(control("webToggle").text, "Saving…")
            const offSave = take("/v1/web")
            compare(JSON.parse(offSave.body), {session: session, enabled: false})
            offSave.reply({enabled: false})
            verify(!chat.web.editing && !chat.web.unconfirmed && !chat.web.allowed && chat.web.choiceState === "off")

            tap("webButton")
            compare(control("webToggle").text, "Use Exa")
            tap("webToggle")
            const onSave = take("/v1/web")
            compare(JSON.parse(onSave.body), {session: session, enabled: true, webEngine: "exa", expected: "off"})
            onSave.reply({enabled: true, webEngine: "exa"})
            verify(!chat.web.editing && !chat.web.unconfirmed && chat.web.allowed && chat.web.choiceState === "on")
        }

        function test_invalidAcksFailClosed_data() {
            return [
                {tag: "v1OnAck", enable: true, status: 200, reply: {enabled: true}},
                {tag: "wrongEngineAck", enable: true, status: 200, reply: {enabled: true, webEngine: "duckduckgo"}},
                {tag: "extraOnAck", enable: true, status: 200, reply: {enabled: true, webEngine: "exa", extra: 1}},
                {tag: "offOnEnableAck", enable: true, status: 200, reply: {enabled: false, webEngine: "exa"}},
                {tag: "extraOffAck", enable: false, status: 200, reply: {enabled: false, webEngine: "exa"}},
                {tag: "trueOnOffAck", enable: false, status: 200, reply: {enabled: true}},
                {tag: "invalidJson", enable: true, status: 200, reply: "{bad"},
                {tag: "server503", enable: true, status: 503, reply: {error: "SECRET_PATH"}},
                {tag: "busy423", enable: true, status: 423, reply: {error: "Locked"}},
                {tag: "stale409", enable: true, status: 409, reply: {error: "Changed"}}
            ]
        }
        function test_invalidAcksFailClosed(row) {
            health(webFlags("pending"))
            tap("webButton")
            tap(row.enable ? "webToggle" : "webKeepOff")
            const xhr = take("/v1/web")
            xhr.reply(row.reply, row.status)
            verify(!chat.web.allowed && !chat.web.pending)
            if (row.tag === "stale409") {
                verify(chat.changed && !chat.web.editing && !chat.web.available)
                return
            }
            verify(chat.web.unconfirmed && chat.web.editing && control("webError").visible)
            verify(!control("webError").text.includes("SECRET_PATH"))
            tap("webBack")
        }

        function test_rapidTapsShortcutsModesAndHeldContact() {
            health(webFlags("pending"))
            chat.draft = "Rapid check"
            chat.mode = "ink"
            const pad = control("inkSurface")
            mouseDrag(pad, 25, 25, 45, 25)
            const inkBefore = JSON.stringify(pad.snapshot())

            // Fast double-tap at Send's coordinates: first opens sheet, second must not hit Use Exa or Keep Web off.
            const sendRect = rectInHost(control("send"))
            const sx = sendRect.x + sendRect.w / 2
            const sy = sendRect.y + sendRect.h / 2
            mouseClick(host, sx, sy)
            verify(chat.web.editing && chat.sent.length === 0)
            mouseClick(host, sx, sy)
            verify(chat.web.editing && chat.sent.length === 0, "Double-tap on Send must not trigger a Web choice")

            // Held touch on Use Exa invalidated by panel resize before release.
            waitForRendering(chat, 30)
            const toggle = control("webToggle")
            const finger = touchEvent(toggle)
            finger.press(0).commit()
            verify(toggle.pressed)
            host.width = 1200
            waitForRendering(chat, 30)
            finger.release(0).commit()
            compare(chat.sent.length, 0, "Resize must invalidate held Use Exa contact")

            // Held touch on Keep Web off invalidated by Escape + reopen under finger.
            const keep = control("webKeepOff")
            const finger2 = touchEvent(keep)
            finger2.press(0).commit()
            verify(keep.pressed)
            keyClick(Qt.Key_Escape)
            verify(!chat.web.editing)
            tap("send")
            verify(chat.web.editing)
            finger2.release(0).commit()
            compare(chat.sent.length, 0, "Reopened sheet must invalidate held Keep Web off contact")

            // Fast double-tap on Use Exa issues strictly one /v1/web request.
            const tRect = rectInHost(control("webToggle"))
            const tx = tRect.x + tRect.w / 2
            const ty = tRect.y + tRect.h / 2
            mouseClick(host, tx, ty)
            mouseClick(host, tx, ty)
            compare(chat.sent.length, 1)
            const save = take("/v1/web")

            // Shortcuts while in flight do nothing; after ack, mode + text + ink remain intact.
            keyClick(Qt.Key_Return, Qt.ControlModifier)
            keyClick(Qt.Key_Escape)
            compare(chat.sent.length, 0)
            save.reply({enabled: true, webEngine: "exa"})
            verify(!chat.web.editing && chat.web.allowed && chat.mode === "ink")
            compare(chat.draft, "Rapid check")
            compare(JSON.stringify(pad.snapshot()), inkBefore)
            compare(chat.sent.length, 0)

            // Also verify Read mode with draft preserves mode across pending intercept.
            chat.opened = false
            chat.opened = true
            health(webFlags("on"))
            tap("webButton")
            tap("webToggle")
            take("/v1/web").reply({enabled: false})
            chat.mode = "read"
            tap("send")
            health(webFlags("off"))
            take("/v1/chat").reply({reply: "Done"})
        }

        function test_responsiveLayoutAndNoSendOverlap_data() {
            const profiles = [
                {tag: "pro", w: 1620, h: 2160},
                {tag: "rm2", w: 1404, h: 1872},
                {tag: "landscape", w: 1872, h: 1404},
                {tag: "move", w: 954, h: 1696},
                {tag: "flat", w: 1696, h: 954},
                {tag: "smallWide", w: 800, h: 600},
                {tag: "minSplit", w: 576, h: 720},
                {tag: "compact", w: 480, h: 720},
                {tag: "phone", w: 360, h: 640},
                {tag: "short", w: 360, h: 480}
            ]
            const rows = []
            for (const p of profiles) {
                rows.push({tag: p.tag + "-side", w: p.w, h: p.h, bottom: false, ratio: 0.01})
                rows.push({tag: p.tag + "-bottomMin", w: p.w, h: p.h, bottom: true, ratio: 0.01})
                rows.push({tag: p.tag + "-bottomDefault", w: p.w, h: p.h, bottom: true, ratio: 0})
            }
            return rows
        }
        function test_responsiveLayoutAndNoSendOverlap(row) {
            host.width = row.w
            host.height = row.h
            health(webFlags("pending"))
            const panel = control("chatPanel")
            chat.bottomDocked = row.bottom
            if (row.bottom) panel.heightRatio = row.ratio
            else panel.widthRatio = row.ratio
            chat.draft = "Layout check"
            waitForRendering(chat, 40)

            const sendRect = checkInside(control("send"), panel, "send")
            tap("send")
            verify(chat.web.editing)
            waitForRendering(chat, 40)

            // 1. Pending choice (two side-by-side buttons).
            const backR = checkInside(control("webBack"), panel, "webBack")
            const leadR = checkInside(control("webLead"), panel, "webLead")
            const toggleR = checkInside(control("webToggle"), panel, "webToggle")
            const keepR = checkInside(control("webKeepOff"), panel, "webKeepOff")
            const scroll = control("webDetailsScroll")
            verify(scroll.height >= 0)
            verify(!overlaps(backR, leadR) && !overlaps(leadR, toggleR) && !overlaps(toggleR, keepR),
                   "Pending controls must not overlap")
            verify(!overlaps(toggleR, sendRect), "Use Exa must not overlap Send: " + JSON.stringify(toggleR) + " vs " + JSON.stringify(sendRect))
            verify(!overlaps(keepR, sendRect), "Keep Web off must not overlap Send: " + JSON.stringify(keepR) + " vs " + JSON.stringify(sendRect))

            // 2. Failed enable (two buttons + pinned webError).
            tap("webToggle")
            take("/v1/web").reply({error: "Disk"}, 503)
            waitForRendering(chat, 40)
            const retryR = checkInside(control("webToggle"), panel, "retry webToggle")
            const insteadR = checkInside(control("webKeepOff"), panel, "retry webKeepOff")
            const errR = checkInside(control("webError"), panel, "retry webError")
            verify(!overlaps(retryR, insteadR) && !overlaps(retryR, errR) && !overlaps(insteadR, errR),
                   "Error recovery controls must not overlap")

            // 3. 412 conflict (single Save Off instead + pinned webError).
            tap("webToggle")
            take("/v1/web").reply({error: "Changed"}, 412)
            waitForRendering(chat, 40)
            verify(!control("webToggle").visible)
            const offOnlyR = checkInside(control("webKeepOff"), panel, "conflict webKeepOff")
            const conflictErrR = checkInside(control("webError"), panel, "conflict webError")
            verify(!overlaps(offOnlyR, conflictErrR), "Conflict error must not overlap Save Off")
            tap("webBack")
        }
    }
}
