// Desktop-only visual review. run.sh stages the exact runtime beside this
// test in a private network namespace. Never run the Loader on a live page.
pragma ComponentBehavior: Bound
import QtQuick 2.15
import QtTest 1.3

Item {
    width: 2160
    height: 2160
    FocusScope {
        id: page
        Rectangle {
            id: scene
            anchors.fill: parent
            color: "#fcfcfc"
            clip: true
            readonly property int em: Math.round(Math.min(width, height) / 44)
            readonly property var document: ({id: "11111111-1111-4111-8111-111111111111", visibleName: "Field atlas",
                                              pageCount: 36, idForPage: i => "00000000-0000-4000-8000-" + (100000000001 + i)})
            property int page: 11
            readonly property rect pageBorderRect: Qt.rect(0, 0, width, height)
            function goToPageId(id) { ++qa.jumps }
            function viewToScene(p) { return Qt.point(30 + p.x / 2, 80 + p.y / 2) }
            Repeater {
                model: 48
                Rectangle {
                    required property int index
                    x: scene.em * 1.2
                    width: scene.width - 2 * x
                    height: 1
                    y: Math.round(scene.em * (3.8 + 1.68 * index))
                    color: "#d4d4d4"
                }
            }
            Column {
                x: scene.em * 1.8
                y: scene.em * 1.5
                spacing: scene.em
                Text { text: "FIELD ATLAS   /   12"; font.pixelSize: scene.em; font.bold: true; font.letterSpacing: 2 }
                Text { text: "Reading a ridge"; font.pixelSize: Math.round(scene.em * 1.45); font.bold: true }
                Canvas {
                    width: Math.min(0.385 * scene.width, 18 * scene.em)
                    height: width / 2
                    onPaint: {
                        const c = getContext("2d")
                        c.reset()
                        c.scale(width / 1440, height / 720)
                        c.lineWidth = 7
                        c.lineJoin = "round"
                        for (const line of qa.sketch) {
                            c.beginPath()
                            c.moveTo(line[0][0], line[0][1])
                            for (const [x, y] of line.slice(1)) c.lineTo(x, y)
                            c.stroke()
                        }
                    }
                }
                Text { text: "West slope  ·  survey A"; font.pixelSize: scene.em }
            }
            MouseArea { anchors.fill: parent; onPressed: ++qa.events; onWheel: ++qa.events }
            MultiPointTouchArea { anchors.fill: parent; mouseEnabled: false; onPressed: ++qa.events }
        }
        Loader {
            id: loader
            z: 10000
            active: false
            anchors.fill: parent
            readonly property var rmSceneView: scene
            readonly property bool rmAllowQtGrab: true
            source: "../ui/ChatOverlay.qml"
        }
    }
    Item { id: keyboardRegion }
    TestCase {
        id: qa
        name: "Visual"
        when: windowShown
        readonly property var chat: loader.item
        property int events: 0
        property int jumps: 0
        property bool verified: false
        readonly property var sketch: [
            [[70,580],[160,470],[237,335],[344,151],[402,108],[489,223],[543,260],[677,402],[742,360],[887,137],[959,71],[1022,122],[1150,324],[1269,475],[1367,580]],
            [[209,389],[345,244],[404,208],[520,318],[673,462],[871,300],[955,199],[1082,335],[1245,499]],
            [[169,500],[344,363],[420,364],[661,520],[908,388],[979,342],[1144,460]],
            [[70,608],[398,595],[717,606],[1021,598],[1354,613]],
            [[678,80],[709,126],[717,179],[708,239],[690,318],[661,278],[690,318],[728,290]]
        ]

        function initTestCase() {
            const nonce = Qt.application.arguments.find(s => /^visual-[0-9a-f]{32}$/.test(s))
            if (!nonce) skip("Run via tests/visual/run.sh")
            const xhr = new XMLHttpRequest()
            xhr.open("GET", "http://127.0.0.1:47831/" + nonce)
            xhr.send()
            tryVerify(() => xhr.readyState === XMLHttpRequest.DONE)
            compare(xhr.status, 200)
            compare(JSON.parse(xhr.responseText).nonce, nonce)
            verified = true
        }
        function cleanup() {
            loader.active = false
            jumps = events = 0
        }
        function item(name) {
            const child = findChild(chat, name)
            verify(child && child.visible && child.width > 0 && child.height > 0, name)
            return child
        }
        function tap(name) {
            const child = item(name)
            verify(child.enabled, name)
            touchEvent(child).press(0).commit().release(0).commit()
        }
        function draw(pad) {
            const sx = pad.width / 1440, sy = pad.height / 720
            for (const line of sketch) {
                mousePress(pad, line[0][0] * sx, line[0][1] * sy)
                for (const [x, y] of line.slice(1, -1)) mouseMove(pad, x * sx, y * sy, 2)
                const last = line[line.length - 1]
                mouseRelease(pad, last[0] * sx, last[1] * sy)
            }
            compare(pad.strokes.length, sketch.length)
            tryVerify(() => !pad.writing && chat.hasInk)
        }
        function test_layout_data() {
            const data = []
            for (const [model, w, h] of [["shared", 1404, 1872], ["pro", 1620, 2160], ["move", 954, 1696]]) {
                for (const portrait of [true, false]) {
                    for (const dock of ["side", "bottom"]) {
                        data.push({tag: model + "-" + (portrait ? "portrait" : "landscape") + "-" + dock,
                                   w: portrait ? w : h, h: portrait ? h : w, bottom: dock === "bottom"})
                    }
                }
            }
            return data
        }
        function measure(row, mode, panel, list) {
            const modern = !!findChild(chat, "menuButton")
            const names = modern ? ["providerButton", "historyButton", "menuButton", "sharingButton", "toolsButton"] :
                ["chatTitle", "dockToggle", "updates", "newChat", "circle", "contextIndicator", "attachView",
                 "providerStatus", "modelButton", "historyButton", "documentAccess", "documentAccessSummary", "quickActions", "webButton"]
            names.push("closeChat", "webDisclosure", "transcript", "typeMode", "inkMode", "readMode", "send")
            if (mode === "type") names.push("key_q", "key_p", "key_Back", "key_Shift", "key_123", "key_Enter")
            if (mode === "ink") {
                names.push("inkSurface", "undoInk", "clearInk")
                if (findChild(chat, "fullInk")) names.push("fullInk")
            }
            const boxes = []
            let tapH = Infinity, tapW = Infinity, minLine = Infinity
            function label(text, name) {
                if (!text) return
                verify(!text.truncated && text.contentHeight <= text.height + 1 && text.contentWidth <= text.width + 1,
                       "Clipped label: " + name)
                minLine = Math.min(minLine, Math.floor(text.contentHeight / Math.max(1, text.lineCount)))
            }
            for (const name of names) {
                const child = item(name), box = child.mapToItem(panel, 0, 0, child.width, child.height)
                verify(box.x >= -1 && box.y >= -1 && box.x + box.width <= panel.width + 1
                       && box.y + box.height <= panel.height + 1, "Outside dock: " + name)
                for (const other of boxes) {
                    const a = other.box
                    verify(a.x + a.width <= box.x + 1 || box.x + box.width <= a.x + 1 ||
                           a.y + a.height <= box.y + 1 || box.y + box.height <= a.y + 1, other.name + " overlaps " + name)
                }
                boxes.push({name: name, box: box})
                if (child instanceof Text) label(child, name)
                else if (child.clicked) {
                    tapW = Math.min(tapW, box.width)
                    tapH = Math.min(tapH, box.height)
                    label(child.children.find(c => c instanceof Text && c.visible), name)
                }
            }
            if (modern) {
                for (const name of ["providerStatus", "modelLabel", "historyStatusLabel", "webSummary", "documentAccessSummary"])
                    label(item(name), name)
            }
            const source = item("sourcePage0"), sy = source.mapToItem(list, 0, 0).y
            verify(sy + source.height > 0 && sy < list.height, "Missing source at end of reply")
            const p = panel.mapToItem(page, 0, 0)
            console.log("PROFILE", JSON.stringify({tag: row.tag, mode: mode, w: page.width, h: page.height,
                x: p.x, y: p.y, width: panel.width, height: panel.height, em: chat.em, tapH, tapW, minLine,
                viewHeight: list.height, sourceY: sy, sourceHeight: source.height}))
        }
        function capture(row, mode) {
            const panel = item("chatPanel"), list = item("transcript")
            waitForRendering(page, 100)
            // Canonical framing at the end of the long reply. Test actual
            // scrolling independently below, never by comparing screenshots alone.
            list.cancelFlick()
            list.parent.following = false
            list.contentY = Math.max(0, list.contentHeight - list.height)
            list.parent.rememberPosition()
            tryVerify(() => list.atYEnd && !!findChild(chat, "sourcePage0"))
            waitForRendering(page, 100)
            measure(row, mode, panel, list)
            verify(chat.hasText && chat.hasInk && chat.canSend && !chat.errorText && !findChild(chat, "chatError").visible)
            compare(chat.messages.length, 40)
            const out = Qt.resolvedUrl("../../frames/" + row.tag + "-" + mode + ".png")
            const frame = grabImage(page)
            compare(frame.width, page.width)
            compare(frame.height, page.height)
            frame.save(decodeURIComponent(out.toString().slice("file://".length)))

            const p = panel.mapToItem(page, 0, 0), before = events
            const x = Math.floor((row.bottom ? page.width : p.x) * 0.56), y = Math.floor((row.bottom ? p.y : page.height) * 0.38)
            mouseDrag(scene, x, y, 18, 27)
            mouseWheel(scene, x, y, 0, 120)
            touchEvent(scene).press(0, scene, x, y).commit().release(0, scene, x, y).commit()
            compare(events, before + 3, "Exposed synthetic page")
            mouseWheel(panel, 4, 4, 0, 120)
            touchEvent(panel).press(0, panel, 4, 4).commit().release(0, panel, 4, 4).commit()
            let keys = null
            if (mode === "type") {
                const kb = item("key_q").parent.parent.parent
                const point = kb.mapToItem(page.parent, 0, 0)
                keyboardRegion.x = point.x
                keyboardRegion.y = point.y
                keyboardRegion.width = kb.width
                keyboardRegion.height = kb.height
                keys = grabImage(keyboardRegion)
            }
            const position = list.contentY
            mouseDrag(list, 54, Math.floor(list.height / 3), 0, Math.floor(Math.min(115, list.height / 2)))
            tryVerify(() => !list.moving && position - list.contentY > 8, 1700, "Transcript should scroll")
            compare(events, before + 3, "Panel gesture reached the page")
            compare(jumps, 0, "A drag navigated a credit")
            if (keys) verify(keys.equals(grabImage(keyboardRegion)), "Keyboard changed during scroll")
        }
        function test_layout(row) {
            verify(verified, "Private fixture required")
            page.width = row.w
            page.height = row.h
            loader.active = true
            compare(loader.status, Loader.Ready)
            waitForRendering(page, 100)
            tap("chatTab")
            tryVerify(() => chat.opened && chat.messages.length === 38 && !chat.busy && !chat.checking)
            chat.bottomDocked = row.bottom
            waitForRendering(page, 100)
            verify(chat.historyThreads && chat.history.remember && chat.web.allowed && chat.documentsAvailable && chat.documentActions)
            chat.draft = "How do I recognize the saddle and compare the slopes?"
            tap("send")
            tryVerify(() => !chat.busy && chat.messages.length === 40 && !chat.history.error)
            compare(chat.messages[39].sources.length, 2)
            chat.draft = "Show an unavailable reply"
            tap("send")
            tryVerify(() => !chat.busy && !!chat.errorText && item("send").text === "Retry")
            tap("typeMode")
            waitForRendering(page, 100)
            tap("key_q")
            verify(!chat.errorText && item("send").text === "Send")
            chat.draft = "Label the saddle in my sketch and compare both slopes."
            keyClick(Qt.Key_End)
            tap("inkMode")
            waitForRendering(page, 100)
            draw(item("inkSurface"))
            for (const mode of ["read", "type", "ink"]) {
                tap(mode + "Mode")
                tryCompare(chat, "mode", mode)
                capture(row, mode)
            }
        }
    }
}
