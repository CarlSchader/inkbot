import QtQuick 2.15
import QtTest 1.3
import ".."

Item {
    width: 2160
    height: 2160
    Item {
        id: host
        readonly property var rmSceneView: notebook
        readonly property bool rmAllowQtGrab: true
        Rectangle {
            id: notebook
            anchors.fill: parent
            property var document: ({id: "12345678-1111-4111-8111-aaaaaaaaaaaa", visibleName: "Notes", pageCount: 3})
            property int page: 1
            readonly property rect pageBorderRect: Qt.rect(0, 0, width, height)
            function viewToScene(p) { return Qt.point(p.x / 2 - 10, p.y / 2 + 20) }
            MouseArea {
                anchors.fill: parent
                onPressed: test.pagePresses++
                onReleased: test.pageReleases++
            }
        }
    }
    Component {
        id: component
        ChatOverlay {
            // Local layout fixture only; no bridge or provider.
            function checkHealth() {}
        }
    }
    RmShot {
        id: broker
        page: QtObject {
            property bool visible: true
            property bool active: true
            property bool bottomDocked: false
            property bool allowQtGrab: false
        }
        function foreground() { return true }
        function loadBroker() { return page }
        function request(action, body, callback) {
            if (action !== "health") test.fail("Unexpected screenshot request")
            callback({ok: true, rmShot: true})
        }
    }
    TestCase {
        id: test
        name: "Resize"
        when: windowShown
        property var chat
        property var panel
        property var grip
        property var context
        property int pagePresses: 0
        property int pageReleases: 0

        function control(name) {
            const item = findChild(chat, name)
            verify(!!item, name)
            return item
        }
        function tap(name) {
            const item = control(name)
            if (item.sourceSheet && !chat.sheet) tap(item.sourceSheet + "Button")
            waitForRendering(chat, 50)
            verify(item.visible && item.enabled, name)
            mouseClick(item)
        }
        function init() {
            host.width = 1404
            host.height = 1872
            pagePresses = pageReleases = 0
            chat = createTemporaryObject(component, host)
            panel = control("chatPanel")
            grip = control("resizeHandle")
            context = chat.children.find(child => child instanceof PageContext)
            chat.opened = true
            chat.finishHealth({ok: true, provider: "custom", demo: false, session: "a".repeat(32),
                               documents: true, updates: false, version: "0.7.0"})
            verify(grip.visible && grip.enabled)
            tryVerify(() => control("key_w").x > 0 && control("send").parent.x > 0)
        }
        function cleanup() {
            chat.opened = false
            compare(pagePresses, pageReleases, "Unbalanced page contact")
        }
        function drag(dx) {
            const x = Math.round(panel.x + grip.width / 2)
            const y = Math.round(host.height / 2)
            const oldWidth = panel.width
            mousePress(host, x, y)
            try {
                verify(panel.resizing && !chat.canSend)
                mouseMove(host, x + dx, y)
                compare(panel.width, oldWidth, "A drag must not continuously reflow the panel")
                verify(control("resizeGuide").visible)
            } finally {
                mouseRelease(host, x + dx, y)
            }
            verify(!panel.resizing && !control("resizeGuide").visible)
            compare(panel.x + panel.width, host.width)
        }
        function reset() {
            mouseDoubleClickSequence(grip, grip.width / 2, grip.height / 2)
            compare(panel.width, panel.defaultWidth)
        }
        function test_dragAndContext() {
            const original = {left: 0, top: 0, right: 618, bottom: 1872}
            compare(panel.width, 786)
            compare(broker.bounds(notebook, panel, context.current.rect), original)
            tap("documentAccess")
            verify(!grip.visible)
            tryVerify(() => control("savedImages").y > control("searchLibrary").y)
            mouseClick(control("searchLibrary"))
            mouseClick(control("savedImages"))
            mouseClick(control("accessDone"))
            verify(control("documentAccess").selected)
            tap("attachView")
            verify(chat.attachView)
            drag(-160)
            compare(panel.width, 946)
            compare(pagePresses, 0)
            verify(!chat.attachView && !control("documentAccess").selected)
            compare(broker.bounds(notebook, panel, context.current.rect), null, "No rm-shot at an uncalibrated width")
            compare(context.viewportText, "x -10 y 20 · 229×936")
            let fields
            context.prepare(false, result => { fields = result }, {library: false, images: false})
            compare(fields.context.viewport.width, panel.x / 2)
            compare(fields.documents.region.right, panel.x / host.width)
            compare(fields.pageImage, undefined)
            reset()
            compare(broker.bounds(notebook, panel, context.current.rect), original)
        }
        function test_touchAndRotation() {
            const x = Math.round(panel.x + grip.width / 2)
            const finger = touchEvent(host)
            finger.press(0, host, x, 890).commit()
            finger.move(0, host, x - 120, 890).commit()
            finger.release(0, host, x - 120, 890).commit()
            tryCompare(panel, "width", 906)
            compare(pagePresses, 0)
            chat.opened = false
            chat.opened = true
            compare(panel.width, 906)
            host.width = 1872
            host.height = 1404
            compare(panel.width, Math.round(906 * 1872 / 1404))
            host.height = 700
            compare(panel.width, panel.maximumWidth)
            host.width = 1404
            host.height = 1872
            compare(panel.width, 906)
            reset()
        }
        function test_doubleTap() {
            drag(140)
            verify(panel.width !== panel.defaultWidth)
            for (let i = 0; i < 2; ++i)
                touchEvent(grip).press(0).commit().release(0).commit()
            tryCompare(panel, "width", panel.defaultWidth, 500)
            compare(pagePresses, 0)
        }
        function test_interruptedDrag() {
            const x = Math.round(panel.x + grip.width / 2)
            mousePress(host, x, 900)
            try {
                mouseMove(host, x - 120, 900)
                verify(control("resizeGuide").visible)
                host.height -= 100
                verify(!control("resizeGuide").visible)
            } finally {
                mouseRelease(host, x - 120, 900)
            }
            compare(panel.width, panel.defaultWidth)
            compare(pagePresses, 0)
        }
        function test_contactIsolationAndDraft() {
            mouseClick(control("key_q"))
            compare(chat.draft, "q")
            mouseClick(control("inkMode"))
            const ink = control("inkSurface")
            mousePress(ink, 30, 45)
            verify(ink.writing && !grip.enabled)
            mouseMove(ink, 190, 130)
            mouseRelease(ink, 200, 130)
            const strokes = JSON.stringify(ink.snapshot())
            chat.messages = [{role: "user", text: "Earlier"}, {role: "assistant", text: "Reply"}]
            const history = JSON.stringify(chat.messages)
            drag(150)
            compare(panel.width, 636)
            compare(chat.draft, "q")
            compare(JSON.stringify(ink.snapshot()), strokes)
            compare(JSON.stringify(chat.messages), history)
            compare(pagePresses, 0)
            // A contact begun even one pixel outside the grip remains on the page.
            mouseDrag(host, panel.x - 1, 800, 90, 0)
            compare(pagePresses, 1)
            compare(panel.width, 636)
            mouseClick(control("typeMode"))
            tryVerify(() => control("key_w").visible && control("key_w").x < control("key_w").width * 1.2)
            mouseClick(control("key_w"))
            compare(chat.draft, "qw")
        }
        function test_rotationWhilePreparing() {
            chat.draft = "do not submit"
            chat.attachView = true
            chat.send() // The fake health check never completes.
            verify(chat.preparing && !grip.enabled)
            host.height -= 100
            verify(!chat.preparing && !chat.attachView && !chat.request && !context.pending)
            compare(chat.draft, "do not submit")
            verify(chat.errorText.length > 0)
        }
        function test_modalAndInterrupted() {
            const original = panel.width
            tap("updates")
            verify(!grip.visible)
            mouseDrag(host, panel.x + 4, 900, -100, 0)
            compare(panel.width, original)
            mouseClick(control("updateBack"))
            verify(grip.enabled)
            chat.draft = "Unsaved"
            chat.attachView = true
            chat.preparing = true
            context.viewPreview = "data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABAQAAAAA3bvkkAAAACklEQVQI12NgAAAAAgAB4iG8MwAAAABJRU5ErkJggg=="
            verify(chat.reviewingView && !grip.enabled)
            host.width -= 1
            verify(!chat.reviewingView && !chat.preparing && !chat.attachView && !context.viewPreview)
            compare(chat.draft, "Unsaved")
            compare(pagePresses, 0)
        }
        function test_limits_data() {
            return [{tag: "portrait", w: 1404, h: 1872, initial: 786},
                    {tag: "landscape", w: 1872, h: 1404, initial: 861},
                    {tag: "pro", w: 1620, h: 2160, initial: 907},
                    {tag: "move", w: 954, h: 1696, initial: 630},
                    {tag: "move-landscape", w: 1696, h: 954, initial: 780},
                    {tag: "compact", w: 480, h: 720, initial: 352},
                    {tag: "wide", w: 800, h: 600, initial: 368}]
        }
        function test_limits(row) {
            host.width = row.w
            host.height = row.h
            compare(panel.width, row.initial)
            // Show the widest combination without requesting any account or
            // history data. The controls must leave a clear grip at both ends.
            chat.historySupported = true
            chat.provider = "chatgpt"
            chat.showUsage = true
            for (const narrow of [true, false]) {
                const x = Math.round(panel.x + grip.width / 2)
                drag(narrow ? row.w - x - 1 : 1 - x)
                compare(panel.width, narrow ? panel.minimumWidth : panel.maximumWidth)
                verify(panel.width >= 320 && panel.x >= host.width * 0.22)
                waitForRendering(chat, 50)
                for (const name of ["key_q", "key_Back", "send", "inkMode", "toolsButton", "menuButton", "closeChat",
                                    "sharingButton", "historyButton", "providerStatus", "documentAccessSummary"]) {
                    const item = control(name)
                    const p = item.mapToItem(panel, 0, 0)
                    verify(item.visible && item.width > 0 && item.height > 0 && p.x >= grip.width - 1
                           && p.x + item.width <= panel.width + 1 && p.y >= 0 && p.y + item.height <= panel.height + 1,
                           name + " outside the resized panel")
                }
                for (const button of ["menuButton", "sharingButton"]) {
                    tap(button)
                    waitForRendering(chat, 50)
                    for (const name of button === "menuButton" ? ["newChat", "updates", "manageUsage"] : ["documentAccess"]) {
                        const item = control(name), p = item.mapToItem(panel, 0, 0)
                        verify(item.visible && p.x >= grip.width - 1 && p.x + item.width <= panel.width + 1
                               && p.y >= 0 && p.y + item.height <= panel.height + 1, name)
                    }
                    tap("sheetBack")
                }
            }
            compare(pagePresses, 0)
            reset()
            compare(panel.width, row.initial)
        }
    }
}
