// TestActionsPanel supplies the only bridge. Check the nonce before opening
// the overlay, so running this file alone can never send a real question.
import QtQuick 2.15
import QtTest 1.3
import "../ui"

Item {
    width: 1404
    height: 1872
    readonly property var rmSceneView: scene
    readonly property bool rmAllowQtGrab: true
    Rectangle {
        id: scene
        anchors.fill: parent
        property int page: 1
        property var document: null
        property int jumps: 0
        readonly property rect pageBorderRect: Qt.rect(0, 0, width, height)
        function viewToScene(p) { return Qt.point(p.x - width / 2, p.y) }
        function goToPageId(key) {
            ++jumps
            page = document.pageForId(key)
        }
        // Same two strokes as the synthetic saved page. Only one is circled.
        property int offset: 0
        Rectangle { x: scene.offset + 150; y: 280; width: 250; height: 3; color: "black" }
        Rectangle { x: scene.offset + 520; y: 180; width: 3; height: 200; color: "black" }
    }
    ChatOverlay { id: chat }
    TestCase {
        name: "ActionsPanel"
        when: windowShown

        function fixture() {
            const xhr = new XMLHttpRequest()
            xhr.open("GET", "http://127.0.0.1:47831/fixture")
            xhr.send()
            tryVerify(() => xhr.readyState === XMLHttpRequest.DONE, 5000)
            compare(xhr.status, 200)
            return JSON.parse(xhr.responseText)
        }
        function control(name) {
            let item
            tryVerify(() => {
                item = findChild(chat, name)
                return !!item && item.visible && item.enabled
            }, 3000, "Inactive " + name)
            return item
        }
        function tap(name) {
            const item = control(name)
            waitForRendering(chat, 80)
            mouseClick(item)
        }
        function choose(sheet, name) {
            tap(sheet + "Button")
            tryCompare(chat, "sheet", sheet)
            tap(name)
        }
        function submit(count) {
            tap("send")
            tryVerify(() => !chat.busy && !chat.checking && chat.messages.length === count,
                      8000, "Expected reply and history acknowledgment")
            verify(!chat.errorText && !chat.history.error)
        }

        function test_actions() {
            const token = Qt.application.arguments.find(s => /^actions-[0-9a-f]{32}$/.test(s))
            if (!token)
                skip("Run via TestActionsPanel")
            const book = fixture()
            verify(book.token === token, "Not the expected fixture")
            if (!book.id) {
                webPreference(book.phase)
                return
            }
            scene.document = {id: book.id, visibleName: "Stencil", pageCount: book.pages.length,
                              idForPage: n => book.pages[n], pageForId: key => book.pages.indexOf(key)}
            if (book.phase === "selectionBottom")
                scene.offset = 800
            tap("chatTab")
            if (book.phase === "setBottom")
                chooseBottom()
            else if (book.phase === "selectionBottom")
                restoreDock(book.layout)
            else if (book.phase === "selection")
                selectionAndCitation()
            else
                documentPreferences(book)
        }

        function savedLayout(writes) {
            tryVerify(() => !chat.layoutSaving && !chat.busy && !chat.checking)
            verify(chat.layoutAvailable && !chat.layoutError)
            const state = fixture()
            compare(state.layouts, writes, "Only save on toggle or drag release")
            return state.layout
        }

        function resizeDock(dx, dy, writes) {
            const grip = control("resizeHandle")
            const x = grip.width / 2, y = grip.height / 2
            mousePress(grip, x, y)
            try {
                mouseMove(grip, x + dx, y + dy)
                control("resizeGuide")
                compare(fixture().layouts, writes, "No writes during a drag")
            } finally {
                mouseRelease(grip, x + dx, y + dy)
            }
            return savedLayout(writes + 1)
        }

        function chooseBottom() {
            compare(savedLayout(0), {dock: "side", side: 0, bottom: 0})
            const panel = control("chatPanel")
            chat.draft = "Local draft"
            tap("inkMode")
            mouseClick(control("inkSurface"), 50, 50)
            const side = resizeDock(80, 0, 0).side
            compare(side, Math.round(panel.width * 10000 / scene.width))
            choose("menu", "dockToggle")
            compare(savedLayout(2), {dock: "bottom", side, bottom: 0})
            const saved = resizeDock(0, -85, 2)
            compare(saved.side, side)
            compare(saved.bottom, Math.round(panel.height * 10000 / scene.height))
            verify(chat.hasInk && chat.draft === "Local draft")
            choose("menu", "newChat")
            tap("historyConfirm")
            compare(savedLayout(3), saved)
            verify(chat.bottomDocked && !chat.hasInk && !chat.draft)
        }

        function restoreDock(saved) {
            compare(savedLayout(0), saved)
            const panel = control("chatPanel")
            const context = chat.children.find(c => c instanceof PageContext)
            verify(chat.bottomDocked && saved.side > 0 && saved.bottom > 0)
            compare(panel.height, Math.round(scene.height * saved.bottom / 10000))
            tryVerify(() => context.info.viewport?.width === scene.width && context.info.viewport.height === panel.y)
            selectionAndCitation()
            compare(savedLayout(0), saved)
            choose("menu", "dockToggle")
            compare(savedLayout(1), {dock: "side", side: saved.side, bottom: saved.bottom})
            verify(!chat.bottomDocked)
            compare(panel.width, Math.round(scene.width * saved.side / 10000))
            compare(chat.messages.length, 4)
        }

        function setPermission(name, enabled) {
            compare(control(name).selected, !enabled)
            tap(name)
            control("accessDone") // Wait for the server to acknowledge each save.
            compare(control(name).selected, enabled)
        }

        function documentPreferences(book) {
            const phase = book.phase
            if (phase === "defaults" || phase === "noText" || phase === "plain") {
                tryVerify(() => !chat.checking && chat.provider === "openrouter")
                tap(phase === "defaults" ? "providerStatus" : "providerButton")
                compare(control("modelId").text, book.model)
                tap("modelBack")
                verify(control("providerStatus").text.includes("OpenRouter"))
                if (phase === "plain") {
                    tap("sharingButton")
                    verify(!chat.documentsAvailable && !findChild(chat, "documentAccess").visible)
                    tap("sheetBack")
                    chat.draft = "Plain question"
                    submit(2)
                    return
                }
            }
            choose("sharing", "documentAccess")
            compare(control("savedText").selected, phase !== "noText")
            if (phase !== "noText") {
                compare(control("searchLibrary").selected, phase === "defaults" || phase === "noImages")
                compare(control("savedImages").selected, phase === "defaults" || phase === "noLibrary")
            }
            tap("accessDone")
            compare(fixture().chats, 0)
            chat.draft = "Find an acorn"
            submit(2)
            if (phase === "recorder" || phase === "noLibrary")
                return
            choose("sharing", "documentAccess")
            if (phase === "defaults") {
                setPermission("savedImages", false)
            } else if (phase === "noImages") {
                setPermission("searchLibrary", false)
                setPermission("savedImages", true)
                setPermission("savedText", false)
            } else {
                setPermission("savedText", true)
                verify(!control("searchLibrary").selected && control("savedImages").selected)
            }
            tap("accessDone")
        }

        function webPreference(phase) {
            chat.opened = true
            tap("sharingButton")
            const web = control("webButton")
            verify(!chat.documentsAvailable)
            if (phase === "off") {
                compare(web.text, "Web: Off")
                tap("sheetBack")
                chat.draft = "NEW_BRIDGE"
                submit(2)
                return
            }
            compare(phase, "on")
            compare(web.text, "Web: On")
            tap("sheetBack")
            chat.draft = "WEB_REQUEST"
            verify(control("webDisclosure").text.includes("DuckDuckGo"))
            submit(2)
            verify(control("sourceLabels").text.includes("canopy.example.org"))
            verify(!findChild(chat, "sourcePage0"), "A web source is not a page button")
            choose("sharing", "webButton")
            tap("webToggle")
            tap("sharingButton")
            compare(control("webButton").text, "Web: Off")
            tap("sheetBack")
            compare(fixture().chats, 1, "Changing the preference must not send a prompt")
            tap("typeMode")
            chat.draft = "AFTER_TOGGLE"
            submit(4)
        }

        function selectionAndCitation() {
            choose("tools", "circle")
            const surface = control("selectionSurface")
            mousePress(surface, scene.offset + 100, 170)
            for (const p of [[450, 170], [450, 390], [100, 390], [100, 170]])
                mouseMove(surface, scene.offset + p[0], p[1])
            mouseRelease(surface, scene.offset + 100, 170)
            verify(findChild(chat, "selectionBox").visible && !surface.enabled)
            choose("sharing", "documentAccess")
            verify(!control("selectionImages").selected)
            tap("selectionImages")
            tap("accessDone")
            choose("tools", "quickActions")
            tap("quickExplain")
            verify(chat.draft.startsWith("Explain the selection"))
            chat.draft += " EDITED_ACTION"
            compare(fixture().chats, 0, "A quick action must only prepare a draft")
            submit(2)
            compare(chat.messages[1].sources, ["Stencil · page 2"])
            scene.page = 0
            tap("sourcePage0")
            compare(scene.jumps, 1)
            compare(scene.page, 1, "A tap on page 2 must resolve its native key")
            compare(fixture().chats, 1, "Citation navigation is local")

            // Force an actual reload. Only the raw conversation should return.
            const saved = scene.document
            scene.document = null
            compare(chat.messages.length, 0)
            scene.document = saved
            tryVerify(() => !chat.busy && chat.messages.length === 2)
            verify(!chat.messages[0].includedSelection && !chat.messages[1].sources && !chat.messages[1].sourcePages)
            tap("typeMode")
            chat.draft = "FOLLOW_UP"
            submit(4)
        }
    }
}
