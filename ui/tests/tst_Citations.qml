// No firmware or network: only document-bound metadata, never label text, navigates.
import QtQuick 2.15
import QtTest 1.3
import ".."

Rectangle {
    width: 1120
    height: 900
    color: "white"
    MouseArea {
        anchors.fill: parent
        onPressed: test.pagePresses++
    }
    Item {
        id: dock
        anchors.right: parent.right
        width: thread.width
        height: thread.height
        MouseArea {
            anchors.fill: parent
            preventStealing: true
        }
        Transcript { id: thread }
    }
    SignalSpy {
        id: jumps
        target: thread
        signalName: "sourceTapped"
    }
    TestCase {
        id: test
        name: "Citations"
        when: windowShown
        property int pagePresses: 0
        readonly property string book: "11111111-1111-4111-8111-111111111111"
        readonly property string other: "22222222-2222-4222-8222-222222222222"
        readonly property string page: "33333333-3333-4333-8333-333333333333"
        readonly property string label: "<b>Example</b> · page 9"

        function reply(overrides = {}) {
            return Object.assign({role: "assistant", text: "Read page 7.", sources: [label],
                                  sourceDocumentKey: book, sourcePages: [3], sourcePageKeys: [page]}, overrides)
        }
        function init() {
            thread.messages = []
            thread.partial = ""
            thread.tailWebStatus = ""
            thread.width = 640
            thread.height = 760
            thread.em = 24
            thread.enabled = true
            thread.documentKey = book
            thread.pageCount = 12
            thread.canJump = true
            pagePresses = 0
            jumps.clear()
        }
        function cleanup() {
            compare(pagePresses, 0, "A source gesture leaked to the exposed page")
        }
        function target(name) {
            const item = findChild(thread, name)
            verify(item && item.visible && item.width > 0 && item.height > 0, name)
            return item
        }

        function test_mixed() {
            const message = reply({sources: [label, "Other · page 5", "Another credit", "Web · 2026-01-02 · Page 4 · example.invalid"],
                                   sourcePages: [3, 0, 6, 0], sourcePageKeys: [page, "", other, ""]})
            thread.messages = [{role: "user", text: "Question", includedSelection: true}, message]
            waitForRendering(thread, 150)
            verify(target("userLabel").text.includes("SELECTION"))
            const first = target("sourcePage0"), last = target("sourcePage2")
            verify(!findChild(thread, "sourcePage1"))
            compare(target("sourceText0").text, label)
            compare(target("sourceText0").textFormat, Text.PlainText)
            mouseClick(target("assistantMessage"))
            mouseClick(target("sourceText1"))
            verify(!findChild(thread, "sourcePage3"))
            mouseClick(target("sourceText3"))
            compare(jumps.count, 0)
            compare(first.Accessible.role, Accessible.Button)
            verify(first.Accessible.name.startsWith("Go to page 3:"), "Do not parse the label for a page")
            mousePress(first)
            verify(first.pressed && !jumps.count)
            mouseRelease(first)
            compare(jumps.count, 1)
            compare(jumps.signalArguments[0][0], 1)
            verify(thread.messages[jumps.signalArguments[0][0]] === message)
            compare(jumps.signalArguments[0][1], 0)
            touchEvent(last).press(0).commit().release(0).commit()
            compare(jumps.count, 2)
            compare(jumps.signalArguments[1][1], 2)
            last.Accessible.pressAction()
            compare(jumps.count, 3)
            compare(jumps.signalArguments[2][1], 2)
        }

        function test_passive_data() {
            return [
                {tag: "old bridge", fields: {sourcePages: undefined}},
                {tag: "other book", fields: {sourcePages: [0]}},
                {tag: "unbound", fields: {sourceDocumentKey: ""}},
                {tag: "different document", fields: {sourceDocumentKey: other}},
                {tag: "missing target", fields: {sourcePages: []}},
                {tag: "misaligned", fields: {sourcePages: [0, 1]}},
                {tag: "not a list", fields: {sourcePages: "3"}},
                {tag: "string", fields: {sourcePages: ["3"]}},
                {tag: "fraction", fields: {sourcePages: [2.5]}},
                {tag: "negative", fields: {sourcePages: [-1]}},
                {tag: "out of range", fields: {sourcePages: [13]}},
                {tag: "unknown length", count: 0},
                {tag: "unavailable", disabled: true}
            ]
        }
        function test_passive(row) {
            thread.canJump = !row.disabled
            if (row.count === 0) thread.pageCount = 0
            thread.messages = [reply(row.fields)]
            waitForRendering(thread, 100)
            verify(!findChild(thread, "sourcePage0"))
            const credit = findChild(thread, "sourceText0") || target("sourceLabels")
            compare(credit.textFormat, Text.PlainText)
            verify(credit.text.includes(label))
            mouseClick(credit)
            compare(jumps.count, 0)
        }

        function test_onlyFinalAssistantCredits() {
            const text = "[Go to page 3](https://example.invalid/)\nSources: page 3"
            for (const message of [reply({role: "user", text}), reply({pending: true}),
                                   {role: "assistant", text}]) {
                thread.messages = [message]
                waitForRendering(thread, 100)
                verify(!findChild(thread, "sourcePage0") && !findChild(thread, "sourceLabels"))
                mouseClick(target(message.pending ? "liveReply" :
                                  message.role === "user" ? "userMessage" : "assistantMessage"))
            }
            compare(jumps.count, 0)
        }

        function test_webNotice() {
            thread.messages = [{role: "assistant", pending: true}]
            thread.partial = "First words"
            const live = target("liveReply")
            verify(!findChild(thread, "webStatus"))
            thread.tailWebStatus = "unavailable"
            compare(target("webStatus").text, "Web search unavailable")
            compare(target("liveReply"), live, "Do not replace an unpainted prefix")
            compare(live.text, "First words")
            thread.messages = [{role: "assistant", text: "First words and more", webStatus: "unavailable"}]
            thread.tailWebStatus = ""
            compare(target("webStatus").text, "Web search unavailable")
            thread.messages = [reply({webStatus: "empty"})]
            compare(target("webStatus").text, "No web results")
            compare(target("webStatus").textFormat, Text.PlainText)
            for (const item of [{status: "limited", label: "Exa rate limit reached"},
                                {status: "denied", label: "Exa access denied"}]) {
                thread.messages = [{role: "assistant", pending: true}]
                thread.partial = "First words"
                thread.tailWebStatus = item.status
                compare(target("webStatus").text, item.label)
                compare(target("webStatus").textFormat, Text.PlainText)
                thread.messages = [reply({webStatus: item.status})]
                thread.tailWebStatus = ""
                compare(target("webStatus").text, item.label)
                compare(target("webStatus").textFormat, Text.PlainText)
            }
            for (const status of [null, false, ["unavailable"], "<img src='file:///never-read'>"]) {
                thread.messages = [{role: "assistant", text: "OK", webStatus: status}]
                verify(!findChild(thread, "webStatus"))
            }
            thread.messages = [{role: "user", text: "Question", webStatus: "empty"}]
            verify(!findChild(thread, "webStatus"))
        }

        function test_dragOntoNotebook() {
            thread.messages = [reply()]
            waitForRendering(thread, 100)
            const item = target("sourcePage0")
            mouseDrag(item, 30, item.height / 2, -180, 0)
            compare(jumps.count, 0)
        }

        function test_interrupted_data() {
            return ["document", "range", "capability", "replace", "disabled"].map(tag => ({tag: tag}))
        }
        function test_interrupted(row) {
            thread.messages = [reply()]
            waitForRendering(thread, 100)
            const item = target("sourcePage0")
            const p = item.mapToItem(thread, item.width / 2, item.height / 2)
            mousePress(item)
            if (row.tag === "document") thread.documentKey = other
            if (row.tag === "range") thread.pageCount = 2
            if (row.tag === "capability") thread.canJump = false
            if (row.tag === "replace") thread.messages = [reply({sourcePages: [8]})]
            if (row.tag === "disabled") thread.enabled = false
            mouseRelease(thread, p.x, p.y)
            compare(jumps.count, 0)
        }

        function dense() {
            const labels = ["Long title ".repeat(15), "x".repeat(180), "Book · page 3",
                            "Other · chapter 1", "Another title ".repeat(12), "Book · page 6"]
            return reply({sources: labels, sourcePages: [1, 2, 3, 0, 5, 6]})
        }

        function test_scroll_data() { return [{tag: "touch"}, {tag: "mouse"}] }
        function test_scroll(row) {
            thread.width = 330
            thread.height = 330
            thread.em = 19
            thread.messages = [dense()]
            const list = target("transcript")
            tryVerify(() => list.contentHeight > list.height)
            const first = target("sourcePage0")
            const p = first.mapToItem(list, first.width / 2, first.height / 2)
            verify(p.y > 90 && p.y < list.height)
            if (row.tag === "touch") {
                const finger = touchEvent(list)
                finger.press(0, list, p.x, p.y).commit()
                finger.move(0, list, p.x, p.y - 30).commit()
                finger.move(0, list, p.x, p.y - 85).commit()
                finger.release(0, list, p.x, p.y - 90).commit()
            } else {
                mouseDrag(list, p.x, p.y, 0, -90)
            }
            tryVerify(() => list.contentY > 15, 1000, "Swipe starting on a credit must scroll")
            compare(jumps.count, 0)
        }

        function test_sourcesDoNotMoveReader() {
            const answer = "Some lines of text.\n".repeat(100)
            thread.messages = [{role: "assistant", pending: true}]
            thread.partial = answer
            const list = target("transcript")
            tryVerify(() => list.contentHeight > 2 * list.height && list.atYEnd)
            mouseDrag(list, 100, 200, 0, 200)
            tryVerify(() => !list.moving && !list.atYEnd)
            const position = list.contentY
            const finalReply = dense()
            finalReply.text = answer
            thread.messages = [finalReply]
            thread.partial = ""
            waitForRendering(thread, 100)
            waitForRendering(thread, 100)
            compare(list.contentY, position, "Source labels below the answer should not move the reader")
        }

        function test_denseReflow() {
            const rows = []
            for (let i = 0; i < 20; ++i)
                rows.push({role: "user", text: "Question"}, dense())
            thread.messages = rows
            const list = target("transcript")
            const bubbles = list.contentItem.children[0].children.filter(item => !!item.modelData)
            tryVerify(() => list.contentY > 0 && list.contentHeight > 10 * list.height)
            const last = bubbles[bubbles.length - 1]
            for (const w of [305, 840, 396]) {
                thread.width = w
                waitForRendering(thread, 100)
                tryVerify(() => !!findChild(last, "sourcePage0"), 700, "Latest answer lost after reflow")
                const visible = bubbles.filter(item => !!findChild(item, "sourcePage0"))
                verify(visible.length < 8, "Only nearby rows need interactive items")
                for (const i of [0, 1, 2, 4, 5]) {
                    const item = findChild(last, "sourcePage" + i)
                    const text = findChild(last, "sourceText" + i)
                    verify(item.height >= 2 * thread.em && item.width < w)
                    verify(text.contentWidth <= text.width + 1 && text.contentHeight <= item.height)
                }
            }
            const current = bubbles[17]
            list.contentY = current.y + current.height * 0.25
            thread.following = false
            thread.rememberPosition()
            thread.width = 720
            waitForRendering(thread, 100)
            tryVerify(() => Math.abs(list.contentY - current.y - current.height * 0.25) < 3,
                      700, "The reader’s position moved while wrapping labels")
            const height = list.contentHeight
            thread.canJump = false
            waitForRendering(thread, 100)
            compare(list.contentHeight, height, "A temporary navigation lock cannot reflow the conversation")
        }
    }
}
