// Desktop Qt delivers normal input through an ancestor clip, but the Paper
// Pro UI also masked native ink under the raw, scrolled-away row rectangles.
// Check both the bounds and the paint when the outer clips are unavailable.
import QtQuick 2.15
import QtTest 1.3
import ".."

Rectangle {
    id: page
    width: 760
    height: 720
    color: "white"
    property int strokes: 0
    MouseArea {
        anchors.fill: parent
        onPressed: ++page.strokes
    }
    Item {
        id: dock
        x: 16
        y: 240
        width: 728
        height: 204
        MouseArea { anchors.fill: parent; preventStealing: true }
        Transcript {
            id: thread
            anchors.fill: parent
            em: 21
            documentKey: "11111111-1111-4111-8111-111111111111"
            pageCount: 7
            canJump: true
        }
    }
    Item {
        id: frame
        width: page.width * Screen.devicePixelRatio
        height: page.height * Screen.devicePixelRatio
    }
    TestCase {
        name: "ProjectedPage"
        when: windowShown
        property var list
        SignalSpy { id: jumps; target: thread; signalName: "sourceTapped" }

        function init() {
            list = findChild(thread, "transcript")
            list.clip = thread.clip = true
            thread.messages = []
            thread.partial = ""
            dock.height = 204
            page.strokes = 0
            jumps.clear()
            tryCompare(list, "contentHeight", 0) // let the previous model finish leaving the Column
        }
        function credits() {
            return {role: "assistant", text: "See these pages.", sourceDocumentKey: thread.documentKey,
                    sources: ["One", "Two", "Three", "Four", "Five", "Six"], sourcePages: [1, 2, 3, 4, 5, 6]}
        }
        function layers(item) {
            if (!item.visible) return 0
            if (item instanceof Rectangle) {
                const r = item.mapToItem(list, 0, 0, item.width, item.height)
                verify(r.y >= -1 && r.y + r.height <= list.height + 1,
                       "Projected background at " + r + " outside height " + list.height)
                return 1
            }
            let count = 0
            for (const child of item.children) count += layers(child)
            return count
        }
        function checkPaper() {
            const image = grabImage(frame)
            const scale = image.height / page.height
            let inside = 0, outside = 0
            for (let y = 0; y < image.height; y += 5) {
                const local = y / scale - dock.y
                for (let x = 0; x < image.width; x += 5) {
                    if (image.red(x, y) > 215) continue
                    if (local < -1 || local > dock.height + 1) ++outside
                    else ++inside
                }
            }
            verify(inside > 0, "The visible transcript disappeared")
            compare(outside, 0, "A partial row painted outside the chat")
        }
        function test_footprint_data() {
            const demo = []
            for (let i = 0; i < 9; ++i)
                demo.push({role: "user", text: "q"}, {role: "assistant",
                           text: "Offline demo: received your text with context. Nothing was sent to an AI service."})
            return [
                {tag: "nine pairs", rows: demo},
                {tag: "long", rows: [{role: "assistant", text: "Long answer line.\n".repeat(60)}]},
                {tag: "live", rows: [{role: "assistant", pending: true}], partial: "A first prefix.\n".repeat(40)},
                {tag: "rich", rows: [{role: "assistant", text: "> **Example** with `code` and notes.\n".repeat(16)}]},
                {tag: "ink", rows: [{role: "user", text: "Sketch", ink: {width: 1440, height: 720,
                       strokes: [[[10, 10], [1420, 700]], [[1420, 10], [10, 700]]]}}]},
                {tag: "citations", rows: [credits()]}
            ]
        }
        function test_footprint(row) {
            thread.messages = row.rows
            thread.partial = row.partial || ""
            tryVerify(() => list.contentHeight > list.height)
            thread.following = false
            const height = list.contentHeight
            // Force the loss of both outer clips. A viewport-sized background
            // alone cannot hide a multi-screen reply, ink or offscreen credit.
            list.clip = thread.clip = false
            for (const fraction of [1, 0.5, 0]) {
                dock.height = fraction === 0.5 ? 140 : 204
                list.contentY = (height - list.height) * fraction
                waitForRendering(thread, 80)
                compare(list.contentHeight, height, "Row culling must not change the scroll range")
                verify(layers(list.contentItem) > 0)
                checkPaper()
            }
        }
        function test_heldCredit() {
            thread.messages = [credits()]
            tryVerify(() => list.contentHeight > list.height + 120)
            thread.following = false
            list.contentY = list.contentHeight - list.height
            const last = findChild(thread, "sourcePage5")
            tryVerify(() => last.visible && last.enabled)
            const target = last.mapToItem(page, last.width / 2, last.height / 2)
            const touch = touchEvent(page)
            touch.press(0, page, target.x, target.y).commit()
            verify(last.pressed)
            const bottom = list.contentY
            list.contentY = bottom - 120
            verify(last.mapToItem(list, 0, 0).y > list.height)
            list.contentY = bottom
            touch.release(0, page, target.x, target.y).commit()
            compare(jumps.count, 0, "A held tap followed an offscreen source back into view")
            mouseClick(last)
            compare(jumps.count, 1)
            list.contentY = bottom - 120
            mouseClick(last) // Same screen point as a projected credit, below the dock.
            compare(page.strokes, 1)
            compare(jumps.count, 1)
        }
    }
}
