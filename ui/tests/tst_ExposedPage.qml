// Synthetic DocumentView with the same focus scope and sibling Loader as the
// QMD. Exercise input delivery, not the tablet's native document engine.
import QtQuick 2.15
import QtTest 1.3
import ".."

Item {
    width: 1872
    height: 1872
    FocusScope {
        id: book
        focus: true
        property bool savedBottom: false
        Item {
            id: sceneView
            anchors.fill: parent
            readonly property var document: ({id: "11111111-1111-4111-8111-111111111111", visibleName: "Study", pageCount: 4})
            readonly property rect pageBorderRect: Qt.rect(0, 0, width, height)
            property int page: 0
            function viewToScene(p) { return p }
            property string tool: "pen"
            MouseArea {
                id: pen
                anchors.fill: parent
                visible: sceneView.tool === "pen"
                preventStealing: true
                property int presses: 0
                property int moves: 0
                property int releases: 0
                property int wheels: 0
                onPressed: { ++presses; forceActiveFocus() }
                onPositionChanged: if (pressed) ++moves
                onReleased: ++releases
                onWheel: function(wheel) { ++wheels; wheel.accepted = true }
            }
            TextEdit {
                id: selection
                anchors.fill: parent
                visible: sceneView.tool === "select"
                font.pixelSize: 22
                text: "Select words on this notebook page. ".repeat(300)
                wrapMode: TextEdit.WrapAnywhere
                selectByMouse: true
                activeFocusOnPress: true
                readOnly: true
            }
            Flickable {
                id: scroll
                anchors.fill: parent
                visible: sceneView.tool === "scroll"
                contentHeight: 4 * height
                boundsBehavior: Flickable.StopAtBounds
                flickableDirection: Flickable.VerticalFlick
            }
            PinchHandler {
                id: zoom
                enabled: sceneView.tool === "zoom"
                target: null
            }
        }
        Loader {
            id: loader
            anchors.fill: parent
            z: 10000
            active: false
            readonly property var rmSceneView: sceneView
            sourceComponent: ChatOverlay {
                function checkHealth() {
                    finishHealth({ok: true, provider: "demo", demo: true, session: "a".repeat(32),
                                  layout: {dock: book.savedBottom ? "bottom" : "side", side: 0, bottom: 0}})
                }
                // Acknowledge local dock changes without contacting a bridge.
                function createRequest() {
                    const xhr = {
                        open: function(method, url) { xhr.url = url },
                        setRequestHeader: function() {}, abort: function() {},
                        send: function(body) {
                            const layout = JSON.parse(body)
                            delete layout.session
                            xhr.responseText = JSON.stringify(layout)
                            xhr.status = xhr.url.endsWith("/v1/layout") ? 200 : 404
                            xhr.readyState = XMLHttpRequest.DONE
                            xhr.onreadystatechange()
                        }
                    }
                    return xhr
                }
            }
        }
    }
    TestCase {
        name: "ExposedPage"
        when: windowShown
        readonly property var chat: loader.item
        property var panel

        function control(name) {
            const item = findChild(chat, name)
            verify(item && item.visible && item.enabled, name)
            return item
        }
        function tap(name) {
            const button = control(name)
            touchEvent(button).press(0).commit().release(0).commit()
        }
        function cleanup() {
            loader.active = false
            sceneView.tool = "pen"
        }
        function open(bottom) {
            book.width = 1404
            book.height = 1872
            book.savedBottom = bottom
            loader.active = true
            tap("chatTab")
            compare(chat.bottomDocked, bottom)
            panel = control("chatPanel")
        }

        // Dispatch in host coordinates. Both contacts and their whole path
        // are in the exposed rectangle, including near the right edge.
        function exercise(fx, fy) {
            const x = Math.round(fx * (chat.bottomDocked ? book.width : panel.x))
            const y = Math.round(fy * (chat.bottomDocked ? panel.y : book.height))
            const label = (chat.bottomDocked ? "Bottom" : "Side") + " " + chat.mode + " @ " + x + "," + y
            sceneView.tool = "pen"
            const down = pen.presses, up = pen.releases, moves = pen.moves, wheels = pen.wheels
            mousePress(book, x, y)
            mouseMove(book, x - 70, y - 100)
            mouseRelease(book, x - 70, y - 100)
            compare(pen.presses, down + 1, label)
            compare(pen.releases, up + 1, label)
            verify(pen.moves > moves && pen.activeFocus, label + " pen")
            mouseWheel(book, x, y, 0, -120)
            compare(pen.wheels, wheels + 1, label)

            sceneView.tool = "select"
            selection.deselect()
            mousePress(book, x, y)
            mouseMove(book, x - 70, y)
            mouseRelease(book, x - 70, y)
            verify(selection.activeFocus && selection.selectedText.length > 0, label + " text selection")

            sceneView.tool = "scroll"
            scroll.contentY = book.height
            const finger = touchEvent(book)
            finger.press(0, book, x, y).commit()
            for (const dy of [20, 45, 80, 100]) {
                wait(20) // deliver distinct moving frames, not a single compressed tap
                finger.move(0, book, x, y - dy).commit()
            }
            finger.release(0, book, x, y - 100).commit()
            verify(scroll.contentY > book.height + 20, label + " scroll")
            scroll.cancelFlick()

            sceneView.tool = "zoom"
            const pinch = touchEvent(book)
            pinch.press(0, book, x, y).press(1, book, x - 120, y - 120).commit()
            for (const d of [16, 32, 46]) {
                wait(10)
                pinch.move(0, book, x - d, y - d).move(1, book, x - 120 + d, y - 120 + d).commit()
            }
            const pinching = zoom.active
            pinch.release(0, book, x - 46, y - 46).release(1, book, x - 74, y - 74).commit()
            verify(pinching && !zoom.active, label + " pinch")
            sceneView.tool = "pen"
        }

        function test_firstOpenAndSwitch_data() {
            return [{tag: "saved Bottom", bottom: true}, {tag: "Side", bottom: false}]
        }
        function test_firstOpenAndSwitch(row) {
            open(row.bottom)
            exercise(0.78, 0.55)
            tap("key_q")
            compare(chat.draft, "q")
            chat.messages = [{role: "user", text: "Question"}, {role: "assistant", text: "Answer line.\n".repeat(190)}]
            chat.draft = "Draft line.\n".repeat(120)
            for (const mode of ["type", "read"]) {
                chat.mode = mode
                const list = control("transcript")
                tryVerify(() => list.contentHeight > list.height * 2)
                list.contentY = list.contentHeight - list.height
                exercise(0.94, 0.88)
                const before = chat.bottomDocked
                tap("menuButton")
                waitForRendering(chat, 50)
                tap("dockToggle")
                compare(chat.bottomDocked, !before)
                exercise(0.5, 0.38)
                const width = book.width
                book.width = book.height
                book.height = width
                exercise(0.75, 0.6)
            }
        }
        function test_grabsEndAtLift() {
            open(true)
            tap("inkMode")
            const down = pen.presses
            mousePress(control("inkSurface"), 40, 40)
            mouseMove(book, 900, panel.y - 60)
            mouseRelease(book, 900, panel.y - 60)
            verify(chat.hasInk && !chat.penDown)
            compare(pen.presses, down)
            const y = panel.y + control("resizeHandle").height / 2
            mousePress(book, 700, y)
            mouseMove(book, 700, y - 75)
            mouseRelease(book, 700, y - 75)
            verify(panel.y < y - 60 && !panel.resizing)
            compare(pen.presses, down)
            exercise(0.85, 0.92)

            // Circle is deliberately modal for one path only. Its visible
            // result must not block the next gesture, even within the box.
            const context = chat.children.find(item => item instanceof PageContext)
            verify(context.startSelection())
            const before = pen.presses
            mousePress(book, 160, 130)
            mouseMove(book, 380, 300)
            mouseRelease(book, 380, 300)
            verify(context.hasSelection && !context.selectionContact)
            compare(pen.presses, before)
            exercise(0.2, 0.2)
            context.clearSelection()
            exercise(0.6, 0.5)
        }
    }
}
