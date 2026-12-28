// Count actual per-bubble rich layout changes, not wall time. A dock change
// can present many intermediate widths and text sizes in a single event.
import QtQuick 2.15
import QtTest 1.3
import ".."

Rectangle {
    id: surface
    width: 1024
    height: 760
    color: "white"
    Transcript {
        id: thread
        documentKey: "11111111-1111-4111-8111-111111111111"
        pageCount: 8
        canJump: true
    }
    QtObject {
        id: changing
        property string role: "assistant"
        property string text: "**Initial**"
        property bool pending: false
    }
    Item {
        id: frame
        width: surface.width * Screen.devicePixelRatio
        height: surface.height * Screen.devicePixelRatio
    }
    TestCase {
        name: "ReflowWork"
        when: windowShown
        property var list

        function init() {
            list = findChild(thread, "transcript")
            thread.visible = true
            thread.width = 720
            thread.height = 490
            thread.em = 22
            thread.partial = ""
            thread.messages = []
            tryCompare(list, "contentHeight", 0)
        }
        function bubbles() {
            return list.contentItem.children[0].children.filter(item => !!item.modelData)
        }
        function history(count) {
            const rows = []
            for (let i = 0; i < count; ++i) {
                rows.push({role: "user", text: "Question " + i},
                          {role: "assistant", text: "## Reply " + i + "\n" +
                             "Compare **these routes** and check the map. ".repeat(4) +
                             "\n> A `note` with \\(x^2\\).",
                           sources: ["Page 1", "Page 2", "Page 3", "Page 4", "Page 5", "Page 6"],
                           sourceDocumentKey: thread.documentKey, sourcePages: [1, 2, 3, 4, 5, 6]})
            }
            return rows
        }
        function resize() {
            thread.width = 912
            thread.em = 34
            thread.width = 530
            thread.em = 18
            thread.width = 480
            thread.em = 21
        }
        function test_oneLayoutPerReply_data() {
            return [{tag: "visible"}, {tag: "under a sheet", hidden: true}, {tag: "canceled", cancel: true}]
        }
        function test_oneLayoutPerReply(data) {
            thread.messages = history(20)
            tryVerify(() => list.contentHeight > list.height * 20 && list.contentY > 0)
            const rows = bubbles(), row = rows[23]
            compare(rows.length, 40)
            list.contentY = row.y + row.height / 4
            thread.following = false
            thread.rememberPosition()
            const counts = rows.map(() => 0)
            rows.forEach((item, i) => item.layoutChanged.connect(() => ++counts[i]))
            thread.visible = !data.hidden
            resize()
            if (data.cancel) {
                thread.width = 720
                thread.em = 22
            }
            wait(0) // drain queued reflow even when there is no new paint
            if (data.hidden) {
                verify(counts.every(n => n === 0), "Hidden replies should not be reformatted")
                thread.visible = true
            }
            if (!data.cancel) tryVerify(() => counts[23] > 0)
            thread.reflow()
            const current = bubbles()
            compare(current.length, rows.length)
            for (let i = 0; i < rows.length; ++i) {
                compare(current[i], rows[i], "Replaced bubble " + i)
                compare(counts[i], rows[i].mine || data.cancel ? 0 : 1, "Reformatted bubble " + i)
            }
            verify(!thread.following && Math.abs(list.contentY - row.y - row.height / 4) < 2)
            verify(!!findChild(row, "sourcePage5"), "Lost the sixth source after reflow")
            const expected = thread.format(row.modelData.text, (list.width - thread.inset) * 0.93 - 2 * row.padding)
            compare(row.layout, expected)
        }
        function test_liveAndChangedContent() {
            thread.messages = [changing]
            const row = bubbles()[0]
            verify(!!row.layout)
            changing.pending = true
            thread.partial = "**Still literal**"
            compare(row.layout, null)
            compare(findChild(row, "liveReply").text, thread.partial)
            resize()
            thread.reflow()
            compare(row.layout, null)
            changing.text = "**New**"
            changing.pending = false
            verify(row.layout.runs.some(run => run.text === "New"))
            changing.text = "Plain replacement"
            compare(row.layout, null)
            changing.text = "**Last**"
            verify(row.layout.runs.some(run => run.text === "Last"))
            changing.role = "user"
            compare(row.layout, null)
            changing.role = "assistant"
            verify(row.layout.runs.some(run => run.text === "Last"))
            thread.em = 23
            thread.reflow()
            const before = row.padding
            thread.em = 24
            compare(row.padding, before) // Same available width, different glyph metrics.
            tryVerify(() => row.layout.runs.some(run => run.text === "Last" && run.size === 24))
        }
        function test_rolloverMatchesFreshPixels() {
            const rows = history(20)
            thread.messages = rows
            tryVerify(() => list.contentY > 0)
            resize()
            const next = rows.slice(2).concat([{role: "user", text: "Next"},
                {role: "assistant", text: "**Fresh answer**\n" + "Check the next line.\n".repeat(40)}])
            thread.messages = next
            const last = bubbles()[39]
            tryVerify(() => Math.abs(last.y - list.contentY) <= 1 && !!findChild(last, "replyRun"))
            verify(!list.atYEnd)
            const rendered = grabImage(frame)
            thread.messages = []
            tryCompare(list, "contentHeight", 0)
            verify(!rendered.equals(grabImage(frame)))
            thread.messages = next
            tryVerify(() => Math.abs(bubbles()[39].y - list.contentY) <= 1 && list.contentY > 0)
            tryVerify(() => rendered.equals(grabImage(frame)), 1000, "Queued resize left a stale or mis-sized reply")
        }
    }
}
