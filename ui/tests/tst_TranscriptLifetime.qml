// The tablet loads the overlay from a local file. A queued resize can run
// after Loader has invalidated the delegates but before it deletes them.
import QtQuick 2.15
import QtTest 1.3

Item {
    width: 960
    height: 520
    Loader {
        id: reader
        active: false
        height: parent.height
        source: "../Transcript.qml"
    }
    TestCase {
        name: "TranscriptLifetime"
        when: windowShown
        property var list

        function init() {
            failOnWarning(/invalid context|during delayed function evaluation/)
            reader.width = 960
            reader.visible = true
            reader.active = true
            compare(reader.status, Loader.Ready)
            const rows = []
            for (let i = 0; i < 9; ++i)
                rows.push({role: "user", text: "Question " + i}, {role: "assistant",
                           text: "An answer that wraps differently when the reader comes back to a narrower panel."})
            reader.item.messages = rows
            list = findChild(reader.item, "transcript")
            tryVerify(() => list.contentHeight > 2 * list.height && list.atYEnd)
        }
        function cleanup() {
            list = null
            reader.active = false
        }
        function test_unloadBeforeReflow() {
            reader.width = 460
            reader.active = false
            wait(0) // Drain the queued reflow with the Loader already inactive.
            compare(reader.item, null)
        }
        function test_hiddenResize() {
            const extent = list.contentHeight
            mouseDrag(list, 140, 90, 0, 230, Qt.LeftButton, Qt.NoModifier, 30)
            tryVerify(() => !list.moving && !list.parent.following && !list.atYEnd && list.contentY > 0)
            const top = list.contentY, stack = list.contentItem.children[0]
            const row = stack.children.find(b => b.modelData && b.y + b.height > top)
            const offset = (top - row.y) / row.height
            reader.visible = false
            reader.width = 460
            wait(0) // As when a sheet hides the transcript during rotation.
            verify(!list.visible && list.width === 460)
            reader.visible = true
            tryVerify(() => list.contentHeight > extent && !list.parent.following
                      && Math.abs(row.y + row.height * offset - list.contentY) <= 2)
            reader.width = 960
            tryVerify(() => !list.parent.following && Math.abs(list.contentY - top) <= 2)
        }
    }
}
