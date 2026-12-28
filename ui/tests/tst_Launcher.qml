// Synthetic paper and toolbar geometry only. No tablet screenshots or bridge.
import QtQuick 2.15
import QtTest 1.3
import ".."

Item {
    width: 2160
    height: 2160
    Rectangle {
        id: paper
        width: 1404
        height: 1872
        color: "white"
        property var toolbar: rail
        readonly property var rmSceneView: paper
        readonly property bool rmAllowQtGrab: true
        MouseArea {
            anchors.fill: parent
            onPressed: test.pagePresses++
        }
        Rectangle {
            id: rail
            property int position: 3
            property bool expanded: true
            property int thickness: 112
            readonly property bool horizontal: position === 0 || position === 2
            x: position === 1 ? paper.width - width : 0
            y: position === 2 ? paper.height - height : 0
            width: horizontal ? paper.width : thickness
            height: horizontal ? thickness : paper.height
            MouseArea {
                anchors.fill: parent
                onPressed: test.systemPresses++
            }
        }
        KeyButton {
            id: launcher
            inkChat: true
            inkChatView: paper
            text: "InkBot"
            selected: true
        }
    }
    Component {
        id: panel
        ChatOverlay { function checkHealth() {} }
    }
    // QtTest crops the physical window. Only inspect the top strip.
    Item {
        id: frame
        width: paper.width * Screen.devicePixelRatio
        height: 300 * Screen.devicePixelRatio
    }
    SignalSpy { id: clicks; target: launcher; signalName: "clicked" }
    SignalSpy { id: paints; target: test.mark; signalName: "painted" }
    TestCase {
        id: test
        name: "Launcher"
        when: windowShown
        property int pagePresses: 0
        property int systemPresses: 0
        property var mark: null
        function init() {
            paper.width = 1404
            paper.height = 1872
            paper.toolbar = rail
            rail.position = 3
            rail.thickness = 112
            rail.expanded = rail.visible = true
            launcher.visible = launcher.enabled = true
            launcher.inkChatBusy = false
            mark = findChild(launcher, "inkChatMark")
            verify(mark && mark.visible && launcher.visible)
            pagePresses = systemPresses = 0
            clicks.clear()
        }

        function dimensions() {
            return [{tag: "portrait", w: 1404, h: 1872}, {tag: "landscape", w: 1872, h: 1404},
                    {tag: "paper pro", w: 1620, h: 2160}, {tag: "pro wide", w: 2160, h: 1620},
                    {tag: "move", w: 954, h: 1696}, {tag: "move wide", w: 1696, h: 954},
                    {tag: "compact", w: 480, h: 720}, {tag: "small wide", w: 800, h: 600}]
        }
        function test_placement_data() { return dimensions() }
        function test_placement(size) {
            paper.width = size.w
            paper.height = size.h
            const slot = Math.min(112, Math.max(56, Math.round(Math.min(size.w, size.h) * 0.12)))
            rail.thickness = slot
            const center = () => launcher.x + launcher.width / 2
            verify(launcher.width >= 48 && launcher.width <= 96 && launcher.width === launcher.height)
            verify(launcher.x >= 0 && launcher.x + launcher.width <= size.w)
            verify(launcher.y > slot && launcher.y <= slot + 8 && launcher.y + launcher.height <= size.h)
            verify(Math.abs(center() - (size.w - slot / 2)) <= 1)
            rail.position = 1
            verify(launcher.x + launcher.width < rail.x, "Avoid the expanded right rail")
            mouseClick(rail, rail.width / 2, launcher.y + 5)
            compare(systemPresses, 1)
            rail.expanded = false
            verify(Math.abs(center() - (size.w - slot / 2)) <= 1)
            rail.expanded = true
            rail.visible = false
            verify(Math.abs(center() - (size.w - slot / 2)) <= 1)
            rail.position = 0
            rail.visible = true
            mouseClick(rail, center(), slot / 2)
            compare(systemPresses, 2)
            rail.position = 2
            verify(Math.abs(center() - (size.w - slot / 2)) <= 1)
            compare(clicks.count, 0)
        }

        function test_toolbarFallback() {
            rail.visible = false
            for (const unknown of [null, {}, {position: "right"}, {position: 1, width: NaN}]) {
                paper.toolbar = unknown
                compare(launcher.x + launcher.width / 2, 1236)
                compare(launcher.y + launcher.height / 2, 167)
            }
            paper.toolbar = rail
            rail.visible = true
            rail.thickness = 180
            rail.position = 1
            verify(launcher.x + launcher.width < rail.x)
            rail.position = 0
            verify(launcher.y > rail.height)
        }

        function test_panel() {
            launcher.visible = false
            const chat = createTemporaryObject(panel, paper)
            const tab = findChild(chat, "chatTab")
            verify(tab.visible && tab.inkChat)
            compare(tab.text, "InkBot")
            const bounds = () => [tab.x, tab.y, tab.width, tab.height]
            const before = bounds()
            findChild(chat, "chatPanel").widthRatio = 0.75
            compare(bounds(), before)
            chat.bottomDocked = true
            chat.preparing = true
            verify(tab.inkChatBusy && tab.enabled)
            compare(bounds(), before)
            chat.preparing = false
            mouseClick(tab)
            verify(chat.opened && !tab.visible)
            verify(findChild(chat, "providerStatus").visible && findChild(chat, "closeChat").visible)
            compare(pagePresses, 0)
            chat.opened = false
            rail.position = 1
            verify(tab.visible && tab.x + tab.width < rail.x)
        }

        function test_input() {
            compare(launcher.text, "InkBot")
            compare(launcher.Accessible.role, Accessible.Button)
            compare(launcher.Accessible.name, "InkBot")
            mousePress(launcher)
            verify(launcher.pressed && !clicks.count)
            mouseRelease(launcher)
            compare(clicks.count, 1)
            // The clear margin is part of the finger target; nothing else is.
            touchEvent(launcher).press(0, launcher, 3, 3).commit().release(0, launcher, 3, 3).commit()
            compare(clicks.count, 2)
            mouseDrag(launcher, launcher.width / 2, launcher.height / 2, -180, 90)
            compare(clicks.count, 2)
            compare(pagePresses, 0)
            mouseClick(paper, launcher.x - 2, launcher.y + 10)
            mouseClick(paper, 1296, 354) // No stale target at the old text button.
            compare(pagePresses, 2)
            launcher.inkChatBusy = true
            compare(launcher.Accessible.name, "InkBot")
            verify(launcher.Accessible.description.includes("working"))
            launcher.Accessible.pressAction()
            compare(clicks.count, 3)
            launcher.visible = false
            mouseClick(paper, launcher.x + 10, launcher.y + 10)
            compare(pagePresses, 3)
        }

        function matchesMark(busy, pressed) {
            const image = grabImage(frame)
            const scale = image.width / paper.width
            function ink(x, y) {
                const p = image.pixel(Math.floor((launcher.x + launcher.width * x / 64) * scale),
                                      Math.floor((launcher.y + launcher.height * y / 64) * scale))
                return pressed ? p.r > 0.7 : p.r < 0.3
            }
            if (!ink(32, 14) || !ink(17, 54) || !ink(32, 45))
                return false
            return busy ? !ink(19, 29) && !ink(32, 29) && !ink(45, 29) && ink(25, 29) && ink(13, 34) :
                          !ink(13, 34) && !ink(27, 21) && !ink(29, 36) && !ink(41, 26) && !ink(51, 30)
        }
        function test_pixels_data() { return dimensions() }
        function test_pixels(size) {
            paper.width = size.w
            paper.height = size.h
            tryVerify(() => matchesMark(false, false), 1500, "Bubble, tail or stroke missing")
            launcher.inkChatBusy = true
            tryVerify(() => matchesMark(true, false), 1500, "Missing busy dots")
            mousePress(launcher)
            try {
                tryVerify(() => matchesMark(true, true), 1500, "Missing press feedback")
            } finally {
                mouseRelease(launcher)
            }
        }
        function test_busyIsStatic() {
            launcher.inkChatBusy = true
            tryVerify(() => matchesMark(true, false))
            waitForRendering(launcher, 100)
            paints.clear()
            wait(300)
            compare(paints.count, 0, "A busy launcher must not animate")
        }
    }
}
