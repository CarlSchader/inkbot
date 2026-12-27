import QtQuick 2.15
import QtTest 1.3
import ".."

Item {
    width: 720
    height: 2000

    Rectangle {
        id: view
        width: 640
        height: host.height
        color: "#00ff00"
        property var document
        property int page: 2
        property var pageBorderRect: null
        property var scroll: ({x: -30}) // no notify signal when panning
        property string mapping: ""
        function viewToScene(p) {
            if (mapping === "throw") throw new Error("Unsupported")
            if (mapping === "nan" && p.y > 0 && p.x === 0) return {x: NaN, y: 0}
            if (mapping === "infinite") return {x: Infinity, y: 0}
            if (mapping === "huge") return Qt.point(p.x + 1e10, p.y)
            if (mapping === "flat") return Qt.point(0, p.y)
            if (mapping === "skew") return Qt.point(p.x / 2 + p.y / 4, p.y / 2 - p.x / 4)
            if (mapping === "flip") return Qt.point((300 - p.x) / 2 + scroll.x, p.y / 2 + 10)
            return Qt.point(p.x / 2 + scroll.x, p.y / 2 + 10)
        }
        Rectangle {
            x: 100; y: 80
            width: 60; height: 80
            color: "black"
        }
        // Hidden notebook regions, deliberately unlike the exposed page or panel.
        Rectangle {
            x: chatPanel.x - view.x; width: view.width - x; height: view.height
            color: "#ff0000"
        }
        Rectangle { width: -view.x; height: view.height; color: "#ff0000" }
        Rectangle { width: view.width; height: -view.y; color: "#ff0000" }
        MouseArea {
            anchors.fill: parent
            onPressed: test.presses++
        }
    }

    // Simulate a DeviceSceneView that exposes the native method despite not
    // supporting layers. A call is a failure even if its return is ignored.
    Item {
        id: tablet
        anchors.fill: view
        property var document: view.document
        property int page: view.page
        property int attempts: 0
        function viewToScene(p) { return view.viewToScene(p) }
        function grabToImage(callback) { ++attempts; return false }
    }

    Item {
        id: host
        width: 640; height: 480
        Rectangle {
            id: chatPanel
            x: 300; width: parent.width - x; height: parent.height
            color: "#0000ff"
        }
        PageContext {
            id: context
            anchors.fill: parent
            active: true
            sceneView: view
            panel: chatPanel
        }
    }

    Image {
        id: decoded
        visible: false
        cache: false
        smooth: false
        width: 300; height: 480
    }
    TestCase {
        id: test
        name: "PageContext"
        when: windowShown
        property int presses: 0
        property int calls: 0
        property var fields
        property string failure

        function receive(result, error) {
            fields = result
            failure = error
            calls++
        }
        function initTestCase() {
            // A tablet or an older Loader that omits the flag is safe by default.
            compare(context.allowQtGrab, false)
            compare(context.rendererSupported, false)
            verify(!context.supportsLayers(GraphicsInfo.Unknown))
            verify(!context.supportsLayers(GraphicsInfo.Null))
            verify(!context.supportsLayers(-1))
        }
        function init() {
            context.allowQtGrab = true
            view.document = {id: "private-id", visibleName: "Notes", pageCount: 12}
            view.scroll.x = -30
            view.page = 2
            view.mapping = ""
            view.pageBorderRect = null
            view.width = 640
            host.width = 640
            view.x = 0
            view.y = 0
            host.height = 480
            chatPanel.x = 300
            context.sceneView = view
            context.active = true
            calls = 0
            presses = 0
            failure = ""
            fields = null
        }
        function cleanup() {
            context.cancel()
            context.active = false
            decoded.visible = false
            decoded.source = ""
        }
        function test_metadata() {
            compare(context.label, "Notes · p. 3/12 · x -30 y 10 · 150×240")
            compare(context.canCapture, true)
            view.page = 5
            compare(context.pageText, "p. 6/12")
            view.scroll.x = -90
            // Send must not use the last polled viewport.
            context.prepare(false, receive)
            compare(calls, 1)
            compare(failure, "")
            compare(fields, {context: {title: "Notes", page: 6, pages: 12,
                    viewport: {x: -90, y: 10, width: 150, height: 240}}})
            tryCompare(context, "viewportText", "x -90 y 10 · 150×240", 2000)
        }
        function test_documentRegion_data() {
            // Fit and zoom bounds measured on a synthetic PDF. Both rectangles
            // are in view pixels; the scene coordinates deliberately differ.
            return [
                {tag: "fit", border: Qt.rect(0, 0, 1404, 1872), region: [0, 0, 618/1404, 1]},
                {tag: "pinch", border: Qt.rect(-416, -1245, 3127, 4169),
                 region: [416/3127, 1245/4169, 1034/3127, 3117/4169]},
                {tag: "pan", border: Qt.rect(-416, 0, 3127, 4169),
                 region: [416/3127, 0, 1034/3127, 1872/4169]},
                {tag: "margins", border: Qt.rect(200, 100, 500, 900), region: [0, 0, 418/500, 1]},
                {tag: "offscreen", border: Qt.rect(700, 0, 500, 900)},
                {tag: "empty", border: Qt.rect(0, 0, 0, 0)},
                {tag: "nan", border: {x: NaN, y: 0, width: 5, height: 5}},
                {tag: "flip", border: Qt.rect(0, 0, 1404, 1872)},
                {tag: "skew", border: Qt.rect(0, 0, 1404, 1872)}
            ]
        }
        function test_documentRegion(row) {
            host.width = view.width = 1404
            host.height = 1872
            chatPanel.x = 618
            view.pageBorderRect = row.border
            view.mapping = row.tag
            const book = "658393d0-ac71-4e4d-9d34-b4e147ac1654"
            const sheet = "3135be93-d88b-4abd-84c4-8f5fdbe9d04e"
            view.document = {id: "{" + book + "}", visibleName: "Example", pageCount: 8,
                             idForPage: i => i === 2 ? sheet.toUpperCase() : null}
            context.prepare(false, receive)
            compare(fields.documents, undefined, "No grant must mean no local read hint")
            const ordinary = fields.context
            context.prepare(false, receive, {library: false, images: false})
            compare(fields.context, ordinary)
            compare(fields.documents.id, book)
            compare(fields.documents.pageId, sheet)
            const r = fields.documents.region
            if (row.region)
                compare([r.left, r.top, r.right, r.bottom], row.region)
            else
                compare(r, undefined)
        }
        function test_invalidIdentifiers() {
            for (const id of ["not-an-id", "/not/a/document", "00000000-0000-0000-0000-000000000000",
                              "{3135be93-d88b-4abd-84c4-8f5fdbe9d04e"]) {
                view.document = {id, visibleName: "Example"}
                context.prepare(false, receive, {library: false, images: false})
                compare(fields.documents, undefined)
                context.prepare(false, receive, {library: true, images: false})
                compare(fields.documents, {id: "", library: true, images: false})
            }
        }
        function test_cornerBounds() {
            view.mapping = "skew"
            context.prepare(false, receive)
            compare(fields.context.viewport, {x: 0, y: -75, width: 270, height: 315})
        }
        function test_tabletDoesNotGrab() {
            context.sceneView = tablet
            context.allowQtGrab = false
            compare(context.rendererSupported, false)
            compare(context.canCapture, false)
            context.prepare(false, receive)
            compare(fields, {context: {title: "Notes", page: 3, pages: 12,
                    viewport: {x: -30, y: 10, width: 150, height: 240}}})
            context.prepare(true, receive)
            compare(calls, 2, "Reject before scheduling the native grab")
            compare(fields, null)
            verify(failure.includes("unavailable"))
            compare(context.pending, null)
            compare(tablet.attempts, 0)
            // Positive control: the same mock would receive the call if opted in.
            context.allowQtGrab = true
            context.prepare(true, receive)
            compare(tablet.attempts, 1)
        }
        function test_noContext() {
            context.sceneView = null
            compare(context.label, "Page context unavailable")
            compare(context.canCapture, false)
            context.prepare(false, receive)
            compare(fields, {})
            context.prepare(true, receive)
            compare(fields, null)
            verify(failure.length > 0)
        }
        function test_documentBounds() {
            view.document = {visibleName: "🙂".repeat(130), pageCount: 10000001}
            view.page = -1
            const key = context.documentKey
            context.prepare(false, receive)
            compare(fields.context.title, "🙂".repeat(128))
            compare(fields.context.pages, undefined)
            compare(fields.context.page, undefined)
            view.document = {visibleName: "", pageCount: 2}
            verify(context.documentKey !== key, "Distinct documents without IDs must still disarm capture")
            view.page = 2
            context.prepare(false, receive)
            compare(fields.context.title, undefined)
            compare(fields.context.page, undefined)
            compare(fields.context.pages, 2)
        }
        function test_invalidView_data() {
            return ["throw", "nan", "infinite", "huge", "flat", "covered"].map(tag => ({tag: tag}))
        }
        function test_invalidView(row) {
            view.mapping = row.tag
            if (row.tag === "covered") chatPanel.x = 0
            context.prepare(false, receive)
            compare(fields, {context: {title: "Notes", page: 3, pages: 12}})
            context.prepare(true, receive)
            compare(fields, null, "Never downgrade an opted-in image to metadata only")
            verify(failure.includes("Attach view"))
        }
        function test_capture_data() {
            return [{tag: "standard"}, {tag: "overhanging"}, {tag: "downscale"}]
        }
        function test_capture(row) {
            if (row.tag === "overhanging") { view.x = -40; view.y = -24 }
            if (row.tag === "downscale") host.height = 2000
            context.prepare(true, receive)
            mouseClick(view, 70, 60)
            compare(presses, 1, "PageContext must not consume notebook input")
            tryCompare(test, "calls", 1)
            compare(failure, "")
            verify(fields.pageImage.startsWith("data:image/png;base64,"))
            compare(fields.context.viewport, {x: -30 - view.x / 2, y: 10 - view.y / 2,
                    width: 150, height: (host.height + view.y) / 2})
            decoded.source = fields.pageImage
            tryCompare(decoded, "status", Image.Ready)
            verify(decoded.sourceSize.width <= 1536 && decoded.sourceSize.height <= 1536)
            if (row.tag === "downscale")
                verify(decoded.sourceSize.height >= 1534)
            else
                compare(decoded.sourceSize.width, Math.round(300 * decoded.Screen.devicePixelRatio))
            decoded.visible = true
            verify(waitForRendering(decoded))
            const image = grabImage(decoded)
            const inkY = (120 + view.y) * image.height / (host.height + view.y)
            compare(image.pixel(130 + view.x, Math.round(inkY)), Qt.color("black"))
            for (const x of [0, image.width - 1]) {
                for (const y of [0, Math.floor(image.height / 2), image.height - 1])
                    compare(image.pixel(x, y), Qt.color("#00ff00"), "Only exposed notebook pixels: " + x + "," + y)
            }
        }
        function test_changedWhileGrabbing_data() {
            return ["page", "document", "geometry", "pan", "flip", "border", "renderer"].map(tag => ({tag: tag}))
        }
        function test_changedWhileGrabbing(row) {
            context.prepare(true, receive)
            if (row.tag === "page") { view.page++; view.page-- }
            if (row.tag === "document") view.document = {id: "other", visibleName: "Notes", pageCount: 12}
            if (row.tag === "geometry") chatPanel.x -= 20
            if (row.tag === "pan") view.scroll.x += 5
            if (row.tag === "flip") view.mapping = "flip"
            if (row.tag === "border") view.pageBorderRect = Qt.rect(10, 20, 500, 640)
            if (row.tag === "renderer") context.allowQtGrab = false
            tryCompare(test, "calls", 1)
            compare(fields, null)
            verify(failure.includes("changed"))
        }
        function test_cancelThenRetry() {
            context.prepare(true, receive)
            context.cancel()
            view.page++
            context.prepare(true, receive)
            tryCompare(test, "calls", 1)
            compare(failure, "")
            compare(fields.context.page, view.page + 1)
            verify(!!fields.pageImage)
        }
    }
}
