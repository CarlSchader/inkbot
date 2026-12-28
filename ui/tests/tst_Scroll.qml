// Exercise Qt's real touch threshold, release velocity and bounds adjustment.
// Never set contentY or following: an assignment bypasses those transitions.
import QtQuick 2.15
import QtTest 1.3
import ".."

Item {
    width: 1404
    height: 1872
    readonly property var rmSceneView: book
    Item {
        id: book
        anchors.fill: parent
        property int page: 0
        readonly property var document: ({id: "11111111-1111-4111-8111-111111111111", visibleName: "Book", pageCount: 4})
        function viewToScene(p) { return p }
    }
    Component {
        id: panel
        ChatOverlay {
            property var sent: []
            function createRequest() {
                const xhr = {
                    open: function(method, url) { xhr.url = url },
                    setRequestHeader: function() {},
                    send: function(text) { xhr.body = text; sent.push(xhr) },
                    abort: function() {},
                    receive: function(data, live = false) {
                        xhr.status = 200
                        xhr.responseText = (xhr.responseText || "") + JSON.stringify(data) + "\n"
                        xhr.readyState = live ? XMLHttpRequest.LOADING : XMLHttpRequest.DONE
                        xhr.onreadystatechange()
                    }
                }
                return xhr
            }
        }
    }
    TestCase {
        id: test
        name: "Scroll"
        when: windowShown
        property var chat
        property var list: null
        property real furthest
        readonly property string active: "b".repeat(32)
        readonly property string revision: "1".repeat(32)
        readonly property var rows: {
            const entries = []
            for (let i = 0; i < 12; ++i)
                entries.push({role: "user", text: "Question " + i}, {role: "assistant", text: "Reply " + i + "\nAnother line"})
            return entries
        }
        SignalSpy { id: moved; target: test.list; signalName: "movementEnded" }
        Connections {
            target: test.list
            function onContentYChanged() {
                test.furthest = Math.max(test.furthest, test.list.contentHeight - test.list.height - test.list.contentY)
            }
        }
        function take(path, action) {
            const xhr = chat.sent.shift()
            verify(!!xhr, "Missing " + path)
            compare(xhr.url, "http://127.0.0.1:47831" + path)
            if (action) compare(JSON.parse(xhr.body).action, action)
            return xhr
        }
        function health(stream) {
            take("/health").receive({ok: true, provider: "custom", demo: false, session: "a".repeat(32),
                                     history: true, historyThreads: true, streaming: stream, requestId: "e".repeat(32)})
        }
        function start(bottom, preview = false) {
            chat = createTemporaryObject(panel, test.parent)
            chat.bottomDocked = bottom
            // Exercise a tall Bottom dock where the status shares the reply lane.
            if (bottom) findChild(chat, "chatPanel").heightRatio = 0.68
            chat.opened = true
            health(false)
            take("/v1/history", "load").receive({remember: true, thread: active, revision: revision, messages: rows})
            compare(chat.mode, "read")
            waitForRendering(chat, 100)
            if (preview) {
                chat.showHistory(false)
                const item = {current: true, document: "d".repeat(32), title: "Book", thread: active, revision: revision,
                              preview: "Question 0", updated: 123456789, page: 1, active: true}
                take("/v1/history", "list").receive({items: [item], more: false, partial: false})
                const history = findChild(chat, "historyList")
                tryVerify(() => !!history.itemAtIndex(0))
                mouseClick(history.itemAtIndex(0))
                take("/v1/history", "preview").receive(Object.assign({}, item, {messages: rows}))
            }
            list = findChild(preview ? findChild(chat, "historyPreview") : chat, "transcript")
            tryVerify(() => list.visible && list.height > 200 && list.contentHeight > list.height && list.atYEnd)
        }
        function cleanup() {
            list = null
            chat.opened = false
            test.parent.width = 1404
            test.parent.height = 1872
            compare(chat.sent.length, 0)
        }
        function drag(offsets, delay, held) {
            waitForRendering(chat, 60)
            const finger = touchEvent(list), y = Math.floor(list.height / 2)
            moved.clear()
            furthest = 0
            finger.press(0, list, 120, y).commit()
            for (const dy of offsets) {
                wait(delay)
                finger.move(0, list, 120, y + dy).commit()
            }
            wait(delay)
            if (held) held()
            finger.release(0, list, 120, y + offsets[offsets.length - 1]).commit()
            tryVerify(() => moved.count > 0 && !list.moving, 1500, "No completed flick")
        }
        function verifyLatest() {
            const stack = list.contentItem.children[0]
            tryVerify(() => list.atYEnd && list.parent.following && Math.abs(stack.height - list.height - list.contentY) <= 2,
                      1000, "Must reach the real newest row without trailing space")
        }
        property int tailEpoch: 0
        function test_idleTail_data() { return [{tag: "side"}, {tag: "bottom", bottom: true}] }
        function test_idleTail(data) {
            start(!!data.bottom)
            // An imperative null write removes this binding even on desktop Qt
            // where it doesn't emit the redundant model change seen on tablet.
            let observed = -1
            chat.tail = Qt.binding(function() {
                observed = test.tailEpoch
                return null
            })
            compare(observed, tailEpoch)
            const before = list.contentY
            drag([12, 24, 36, 48, 60, 72], 20)
            verify(list.contentY < before - 20 && !list.atYEnd && !list.parent.following)
            ++tailEpoch
            compare(observed, tailEpoch, "Scrolling must not assign a missing preview tail")
        }
        function test_activeTail() {
            start(false)
            chat.draft = "Burst"
            chat.send()
            health(true)
            const post = take("/v1/chat"), answer = "A reply in many pieces. ".repeat(24).trim()
            post.responseText = answer.match(/\S+\s*/g).map(delta => JSON.stringify({delta}) + "\n").join("")
            post.receive({reply: answer})
            verify(chat.tail && !chat.request && !chat.turn)
            // Hold the display timer so only the reading gesture can clear it.
            const timer = chat.data.find(c => c instanceof Timer && c.running && c.interval === 100)
            verify(!!timer)
            timer.interval = 30000
            take("/v1/history", "append").receive({remember: true, revision: "2".repeat(32), thread: active})
            tryVerify(() => !!chat.tail && list.parent.sawPartial && list.atYEnd)
            drag([12, 24, 36, 48, 60, 72], 20)
            verify(!chat.tail && !timer.running && !list.parent.following)
            compare(chat.messages[chat.messages.length - 1].text, answer)
        }
        function test_lift_data() {
            return [{tag: "chat"}, {tag: "quick", delay: 7}, {tag: "bottom", bottom: true},
                    {tag: "history", preview: true}, {tag: "bottom-history", bottom: true, preview: true}]
        }
        function test_lift(data) {
            start(!!data.bottom, !!data.preview)
            // Finger travels down to read earlier text, easing back just before lift.
            drag([14, 24, 38, 54, 46, 38, 30], data.delay || 12)
            verify(furthest > 15, "The transcript must actually move off the end")
            verify(!list.atYEnd && !list.parent.following && list.contentHeight - list.height - list.contentY > 3,
                   "Release reversed the reader's scroll")
            drag([-24, -44, -64, -88], 20)
            verifyLatest()
        }
        function reply(stream) {
            chat.draft = "Next question"
            chat.send()
            health(stream)
            const post = take("/v1/chat")
            if (stream) {
                post.receive({delta: "My reply"}, true)
                tryVerify(() => list.parent.sawPartial && list.atYEnd)
            } else {
                post.receive({reply: "My reply"})
                verify(chat.history.pending)
                tryVerify(() => list.atYEnd)
            }
            waitForRendering(chat, 100)
            return post
        }
        function test_midDragSave() {
            start(false)
            reply(false)
            const save = take("/v1/history", "append")
            drag([7, 14, 21, 28], 25, function() {
                verify(list.dragging)
                const top = list.contentY, height = list.height
                save.receive({remember: true, revision: "2".repeat(32), thread: active})
                tryVerify(() => list.height > height)
                waitForRendering(chat, 80)
                verify(Math.abs(top - list.contentY) <= 2, "Clamped before lift")
            })
            verify(!list.parent.following)
            drag([-24, -44, -64, -88], 20)
            verifyLatest()
        }
        function test_web_data() {
            return [{tag: "unused", label: "Model didn’t use Web"}, {tag: "rejected", label: "Web query not sent"}]
        }
        function test_web(data) {
            start(false)
            const thread = list.parent, prior = rows.slice(0, -1), final = rows[rows.length - 1]
            thread.messages = prior.concat([{role: "assistant", pending: true}])
            thread.partial = final.text
            tryVerify(() => thread.sawPartial && list.atYEnd)
            drag([7, 14, 21, 28], 25)
            const top = list.contentY, height = list.contentHeight
            thread.tailWebStatus = data.tag
            for (const live of [true, false]) {
                if (!live) {
                    thread.messages = prior.concat([Object.assign({}, final, {webStatus: data.tag})])
                    thread.tailWebStatus = ""
                }
                waitForRendering(chat, 100)
                const label = findChild(thread, "webStatus")
                verify(label && label.visible && label.textFormat === Text.PlainText && label.contentWidth <= label.width + 1)
                compare(label.text, data.label)
                compare(list.contentHeight, height)
                compare(list.contentY, top)
                verify(!thread.following)
            }
            thread.messages = thread.messages.concat(rows.slice(0, 2))
            waitForRendering(chat, 100)
            verify(!findChild(thread, "webStatus"), "Only the latest turn gets a quiet non-search note")
        }
        function test_webBounds_data() {
            return [{tag: "narrow", w: 480, h: 720}, {tag: "landscape", w: 1872, h: 1404, bottom: true}]
        }
        function test_webBounds(data) {
            start(false)
            test.parent.width = data.w
            test.parent.height = data.h
            chat.bottomDocked = !!data.bottom
            const panel = findChild(chat, "chatPanel"), thread = list.parent
            panel.widthRatio = panel.heightRatio = 0.1
            const reply = {role: "assistant", text: "Yes", webStatus: "unused"}
            thread.messages = [reply]
            const stack = list.contentItem.children[0]
            waitForRendering(chat, 100)
            const note = findChild(thread, "webStatus"), bubble = stack.children[0]
            verify(note && note.visible && note.width > 0 && note.contentWidth <= note.width + 1)
            verify(note.mapToItem(bubble, 0, 0).x + note.width <= bubble.width)
            verify(bubble.width < stack.width * 0.93, "A one-word answer shouldn't need a full-width bubble")
            const height = bubble.height
            thread.messages = [reply].concat(rows.slice(0, 2))
            waitForRendering(chat, 100)
            compare(stack.children[0].height, height)
            verify(!findChild(thread, "webStatus"))
            const sources = ["Detailed source ".repeat(10), "Page 4"]
            thread.messages = [Object.assign({}, reply, {sources: sources, webStatus: "rejected"})]
            waitForRendering(chat, 100)
            const credits = findChild(thread, "sourceLabels")
            compare(credits.text, "Sources\n" + sources.join("\n"))
            verify(!credits.truncated && credits.contentWidth <= credits.width + 1)
            compare(findChild(thread, "webStatus").text, "Web query not sent")
        }
        function test_footer_data() {
            return [{tag: "reading"}, {tag: "bottom", bottom: true}, {tag: "following", follow: true},
                    {tag: "bottom-following", bottom: true, follow: true}, {tag: "stream", stream: true}]
        }
        function test_footer(data) {
            start(!!data.bottom)
            const post = reply(!!data.stream), height = list.height
            if (!data.follow) {
                drag([7, 14, 21, 28], 25)
                verify(!list.parent.following && !list.atYEnd)
            }
            const top = list.contentY
            const first = list.contentItem.children[0].children.find(b => b.modelData && b.y + b.height > top)
            const index = first.index, y = first.mapToItem(list, 0, 0).y
            if (data.stream) post.receive({reply: "My reply"})
            take("/v1/history", "append").receive({remember: true, revision: "2".repeat(32), thread: active})
            tryVerify(() => !chat.busy && list.height > height, 1000, "Hiding the footer should free space")
            waitForRendering(chat, 100)
            if (!data.follow) {
                const row = list.contentItem.children[0].children.find(b => b.index === index)
                verify(Math.abs(row.mapToItem(list, 0, 0).y - y) <= 2 && Math.abs(list.contentY - top) <= 2,
                       "First visible row shifted by " + (top - list.contentY) + "px on save")
                verify(!list.parent.following)
                drag([-24, -44, -64, -88], 20)
            }
            verifyLatest()
        }
    }
}
