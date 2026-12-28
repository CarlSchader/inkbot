// Started by TestHistoryPanel only. Verify the private fixture before the
// overlay opens and can send anything to a bridge on the fixed app port.
import QtQuick 2.15
import QtTest 1.3
import "../ui"

Item {
    id: host
    width: 1404
    height: 1872
    readonly property bool rmAllowQtGrab: true
    readonly property var rmSceneView: page

    Rectangle {
        id: page
        anchors.fill: parent
        color: "white"
        property int page: 0
        property bool beta: false
        property string bookA
        property string bookB
        property bool missingTitle: false
        property var document: ({
            id: beta ? bookB : bookA, visibleName: missingTitle ? "" : "SAME_TITLE", pageCount: 5,
            idForPage: i => "33333333-3333-4333-8333-33333333333" + (i + 1)
        })
        function viewToScene(p) { return p }
        Rectangle { x: 30; y: 40; width: 70; height: 60; color: "black" }
    }

    ChatOverlay { id: chat }

    TestCase {
        name: "HistoryPanel"
        when: windowShown
        property var history

        function fixture(path = "") {
            const xhr = new XMLHttpRequest()
            xhr.open("GET", "http://127.0.0.1:47831/fixture" + path)
            xhr.send()
            tryVerify(() => xhr.readyState === XMLHttpRequest.DONE, 5000, "Fixture not ready")
            compare(xhr.status, path ? 204 : 200)
            return path ? null : JSON.parse(xhr.responseText)
        }

        function control(name) {
            let item
            tryVerify(() => {
                item = findChild(chat, name)
                return item && item.visible && item.enabled
            }, 3000, "Inactive " + name)
            return item
        }

        function tap(name) {
            waitForRendering(chat, 80)
            mouseClick(control(name))
        }

        function newChat() {
            tap("menuButton")
            tap("newChat")
        }

        function loaded(count, remember = true) {
            tryVerify(() => !chat.busy && !chat.checking && history.available && !!history.revision
                      && history.document === page.document.id && !history.pending
                      && history.remember === remember && chat.messages.length === count,
                      6000, "Expected a loaded document and its own saving preference")
            verify(!history.error && !chat.changed)
            control("historyButton")
        }

        function send(text) {
            const revision = history.revision
            chat.draft = text
            tryCompare(chat, "canSend", true)
            tap("send")
            tryVerify(() => !chat.busy && !history.pending && chat.messages.length >= 2
                      && chat.messages[chat.messages.length - 2].text === text
                      && (!history.remember || history.revision !== revision), 12000,
                      "Expected the completed pair and its local acknowledgement")
            verify(!chat.errorText && !history.error)
        }

        function seed() {
            loaded(0)
            tap("inkMode")
            const pad = control("inkSurface")
            pad.addPoint(Qt.point(pad.width / 4, pad.height / 4), true)
            pad.addPoint(Qt.point(pad.width / 2, pad.height / 2), false)
            compare(pad.pointCount, 2)
            tap("toolsButton")
            tap("attachView") // real offscreen image of the synthetic rectangle
            verify(chat.attachView)
            send("FIRST_ALPHA")
            loaded(2)
            verify(!chat.attachView)
            chat.draft = "UNSENT_DRAFT"
            page.page++
            tryVerify(() => control("contextIndicator").text.includes("p. 2"))
            compare(chat.draft, "UNSENT_DRAFT")
            compare(chat.messages.length, 2)

            // Switch while a real request is in flight. The mock completion is
            // released only once the document ID changes, or canceled first.
            chat.draft = "HOLD_ALPHA"
            tryCompare(chat, "canSend", true)
            tap("send")
            fixture("/started")
            verify(chat.busy)
            chat.draft = "UNSENT_DRAFT"
            page.beta = true
            fixture("/release")
            loaded(0)
            verify(!chat.draft && !chat.hasInk && !chat.partial && !chat.otherDraft)
            send("FIRST_BETA")
            loaded(2)
        }

        function restore() {
            loaded(2)
            const first = chat.messages[0]
            compare(first.text, "FIRST_ALPHA")
            compare(JSON.stringify(first.ink.strokes), "[[[360,180],[720,360]]]")
            verify(chat.messages[1].text === "## Alpha\n\n**Stored** \\(x^2\\)", "The raw reply changed")
            verify(!chat.draft && !chat.hasInk && !chat.attachView && !first.includedView)
            send("FOLLOW_ALPHA")
            newChat()
            compare(chat.messages.length, 4, "First tap must not delete")
            tap("historyConfirm")
            loaded(0)
            page.beta = true
            loaded(2)
            compare(chat.messages[0].text, "FIRST_BETA")
            tap("historyButton")
            tap("historyToggle")
            verify(history.remember && chat.messages.length === 2)
            tap("historyConfirm")
            tryVerify(() => !history.pending && !history.remember)
            if (history.editing)
                tap("historyBack")
            loaded(0, false)
        }

        function recordThreads() {
            loaded(0)
            page.page = 2
            chat.draft = "A_PAGE3"
            tap("send")
            fixture("/started")
            page.page = 3 // Finishes on 4, but only 3 and 5 belong to A.
            fixture("/release")
            loaded(2)
            const a = history.thread
            page.page = 4
            send("A_PAGE5")
            compare(history.thread, a)
            newChat()
            loaded(0)
            verify(!history.thread)
            send("B_PAGE5")
            verify(a && history.thread && history.thread !== a)
            page.beta = true
            loaded(0)
            send("OTHER_DOC")
        }

        function rows(expected) {
            const list = findChild(chat, "historyList")
            tryVerify(() => !history.pending && list.count === expected.length && expected.every((text, i) => {
                const row = list.itemAtIndex(i)
                return row && row.text.startsWith(text)
            }), 4000, "Unexpected chats or page associations")
            verify(!history.error && !findChild(chat, "historyRefresh").visible)
            return list
        }

        function pick(list, index) {
            waitForRendering(chat, 80)
            mouseClick(list.itemAtIndex(index))
        }

        function resumeThread() {
            loaded(2)
            compare(chat.messages[0].text, "B_PAGE5")
            chat.draft = "UNSENT_DRAFT"
            tap("historyButton")
            rows(["B_PAGE5", "A_PAGE3"])
            tap("historyAll")
            pick(rows(["OTHER_DOC", "B_PAGE5", "A_PAGE3"]), 0)
            compare(control("historyPreview").messages[0].text, "OTHER_DOC")
            verify(control("historyReadOnly").text.includes("Read only"))
            for (const name of ["historyContinue", "historyDelete"]) {
                const button = findChild(chat, name)
                verify(!button || !button.visible || !button.enabled)
            }
            keyClick(Qt.Key_Return, Qt.ControlModifier)
            tap("historyBack")
            tap("historyDocument")
            rows(["B_PAGE5", "A_PAGE3"])
            tap("historyChooseDocument")
            const books = rows(["SAME_TITLE", "SAME_TITLE"])
            verify(books.itemAtIndex(0).text !== books.itemAtIndex(1).text)
            verify(books.itemAtIndex(1).subtitle.includes("Current document"))
            pick(books, 0)
            rows(["OTHER_DOC"])
            tap("historyBack")
            compare(chat.messages[0].text, "B_PAGE5")
            compare(chat.draft, "UNSENT_DRAFT")
            tap("toolsButton")
            tap("attachView")
            verify(chat.attachView)

            tap("historyButton")
            tap("historyPage")
            rows(["B_PAGE5", "A_PAGE3"])
            tap("historyChoosePage")
            pick(rows(["Page 3", "Page 5"]), 0)
            pick(rows(["A_PAGE3"]), 0)
            tap("historyContinue")
            tap("historyCancel")
            verify(chat.attachView && chat.draft === "UNSENT_DRAFT")
            compare(chat.messages[0].text, "B_PAGE5")
            tap("historyContinue")
            tap("historyConfirm")
            loaded(4)
            verify(!chat.attachView && !chat.draft && !chat.hasInk && !chat.otherDraft)
            compare(chat.messages[2].text, "A_PAGE5")

            chat.draft = "A_RESUMED"
            tap("send")
            fixture("/started")
            const menu = findChild(chat, "menuButton")
            const start = findChild(chat, "newChat")
            verify(history.pending && !start.enabled && menu.visible && !menu.enabled)
            mouseClick(menu)
            verify(!chat.sheet && !start.visible, "Cannot switch during a save")
            fixture("/release")
            tryVerify(() => !chat.busy && !!history.error)
            page.page = 1 // Retry from page 2 must still tag page 5, only once.
            tap("historyButton")
            tap("historyRetry")
            loaded(6)
        }

        function checkThreads(phase) {
            if (phase === "record") return recordThreads()
            if (phase === "resume") return resumeThread()
            if (phase === "foreign") {
                loaded(0)
                tap("historyButton")
                tap("historyAll")
                rows([])
            } else if (phase === "delete") {
                loaded(6)
                tap("historyButton")
                tap("historyPage")
                tap("historyChoosePage")
                pick(rows(["Page 3", "Page 5"]), 1)
                const list = rows(["A_PAGE3", "B_PAGE5"])
                verify(list.itemAtIndex(0).subtitle.includes("Saved"))
                pick(list, 1)
                tap("historyDelete")
                tap("historyCancel")
                tap("historyDelete")
                tap("historyConfirm")
                loaded(6) // Deleting B never replaces A.
                compare(chat.messages[4].text, "A_RESUMED")
            } else if (phase === "disable") {
                loaded(6)
                newChat()
                loaded(0)
                send("FRESH_CHAT")
                tap("historyButton")
                rows(["FRESH_CHAT", "A_PAGE3"])
                tap("historySettings")
                tap("historyToggle")
                verify(control("historyStatus").text.toLowerCase().includes("all chats"))
                tap("historyConfirm")
                loaded(0, false)
            } else if (phase === "disabled") {
                loaded(0, false)
                page.beta = true
                loaded(2)
                compare(chat.messages[0].text, "OTHER_DOC")
            } else if (phase === "oldBrowse") {
                loaded(2)
                tap("historyButton")
                rows(["OLD_QUESTION"])
                tap("historyPage")
                tap("historyChoosePage")
                pick(rows(["Page unknown"]), 0)
                rows(["OLD_QUESTION"])
            } else if (phase === "oldResume") {
                loaded(2)
                send("OLD_FOLLOW")
            } else {
                compare(phase, "migrated")
                loaded(4)
                tap("historyButton")
                tap("historyPage")
                rows(["OLD_QUESTION"])
            }
        }

        function test_history() {
            const token = Qt.application.arguments.find(arg => /^thread-[0-9a-f]{32}$/.test(arg))
            if (!token)
                skip("Run via the isolated TestHistoryPanel fixture")
            const setup = fixture()
            verify(setup.token === token, "Not the expected test bridge")
            const phase = setup.phase
            if (phase === "delete") {
                host.width = 480
                host.height = 720
            }
            page.bookA = setup.a
            page.bookB = setup.b
            page.beta = phase === "optout" || phase === "verify"
            page.missingTitle = phase === "oldBrowse"
            if (!setup.legacy) page.page = 4
            history = findChild(chat, "historyPanel")
            chat.opened = true
            tryCompare(chat, "checking", false)
            compare(chat.historyThreads, !setup.legacy)
            if (!setup.legacy && phase !== "fill" && phase !== "window") {
                checkThreads(phase)
            } else if (phase === "seed") {
                seed()
            } else if (phase === "other" || phase === "rekey") {
                loaded(0)
                compare(chat.provider, phase === "other" ? "demo" : "custom")
                page.beta = true
                loaded(0)
            } else if (phase === "restore") {
                restore()
            } else if (phase === "optout") {
                loaded(0, false)
                send("OFF_BETA")
                tap("historyButton")
                tap("historyToggle")
                tryVerify(() => !history.pending && history.remember)
                if (history.editing)
                    tap("historyBack")
                send("FUTURE_BETA")
            } else if (phase === "verify") {
                loaded(2)
                compare(chat.messages[0].text, "FUTURE_BETA")
                page.beta = false
                loaded(0) // Alpha was cleared, not disabled
            } else if (phase === "fill") {
                loaded(0)
                for (let i = 100; i < 120; i++)
                    send("ROW_" + i)
                loaded(40)
            } else {
                compare(phase, "window")
                loaded(40)
                const grip = control("resizeHandle"), panel = control("chatPanel")
                const width = panel.width
                mouseDrag(grip, grip.width / 2, grip.height / 2, -60, 0)
                tryVerify(() => panel.width > width && !chat.layoutSaving)
                verify(!chat.layoutError)
                compare(chat.messages[0].text, "ROW_100")
                send("ROW_120")
                send("ROW_121")
                loaded(40)
                compare(chat.messages[0].text, "ROW_102")
            }
        }
    }
}
