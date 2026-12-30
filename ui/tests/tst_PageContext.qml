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
        transformOrigin: Item.TopLeft
        transform: Scale { id: projection }
        property var document
        property int page: 2
        property var pageBorderRect: null
        property var goToPageId: null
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
            if (mapping === "stretch") return Qt.point(p.x / 2 + scroll.x, p.y + 10)
            return Qt.point(p.x / 2 + scroll.x, p.y / 2 + 10)
        }
        Rectangle {
            x: 100; y: 80
            width: 60; height: 80
            color: "black"
        }
        // Mark hidden pixels red, independently of PageContext's calculations.
        readonly property real zoom: scale || 1
        Rectangle {
            x: (host.x + (context.bottomDocked ? host.width : chatPanel.x) - view.x) / view.zoom
            width: view.width - x; height: view.height; color: "#ff0000"
        }
        Rectangle {
            y: (host.y + (context.bottomDocked ? chatPanel.y : host.height) - view.y) / view.zoom
            width: view.width; height: view.height - y; color: "#ff0000"
        }
        Rectangle { width: (host.x - view.x) / view.zoom; height: view.height; color: "#ff0000" }
        Rectangle { width: view.width; height: (host.y - view.y) / view.zoom; color: "#ff0000" }
        MouseArea {
            anchors.fill: parent
            onPressed: test.presses++
        }
        MultiPointTouchArea {
            anchors.fill: parent
            mouseEnabled: false
            onPressed: test.touches++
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
        property var pageBorderRect: view.pageBorderRect
        function viewToScene(p) { return view.viewToScene(p) }
        function grabToImage(callback) { ++attempts; return false }
    }

    Item {
        id: host
        width: 640; height: 480
        Rectangle {
            id: chatPanel
            x: 300; width: parent.width - x; height: parent.height - y
            color: "#0000ff"
            MouseArea { anchors.fill: parent; onPressed: test.panelPresses++ }
            MultiPointTouchArea {
                anchors.fill: parent
                mouseEnabled: false
                onPressed: test.panelPresses++
            }
        }
        PageContext {
            id: context
            anchors.fill: parent
            active: true
            sceneView: view
            panel: chatPanel
            onSelectionError: function(message) { test.gestureError = message }
        }
    }

    // QtTest crops a physical window image to the item's logical dimensions.
    // Fit the decoded PNG in that crop and make transparency obvious in blue.
    Rectangle {
        id: preview
        visible: false
        width: Math.round(decoded.width * Screen.devicePixelRatio)
        height: Math.round(decoded.height * Screen.devicePixelRatio)
        color: "blue"
        Image {
            id: decoded
            cache: false
            smooth: false
            width: 300; height: 480
        }
    }
    TestCase {
        id: test
        name: "PageContext"
        when: windowShown
        property int presses: 0
        property int touches: 0
        property int panelPresses: 0
        property int calls: 0
        property var fields
        property string failure
        property string gestureError
        property var keys
        property var navigated
        readonly property string bookId: "d61ea075-7026-4e3a-97ae-4c806886156e"
        readonly property string sheetId: "a646a8ee-3098-409c-9785-134e09223a11"
        readonly property var selectedGrant: ({selection: true, library: false, images: false})
        readonly property var surface: findChild(context, "selectionSurface")
        readonly property var outline: findChild(context, "selectionBox")

        function receive(result, error) {
            fields = result
            failure = error
            calls++
        }
        function initTestCase() {
            // A tablet or an older Loader that omits the flag is safe by default.
            compare(context.allowQtGrab, false)
            compare(context.bottomDocked, false)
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
            view.rotation = 0
            view.scale = 1
            projection.yScale = 1
            view.mapping = ""
            view.goToPageId = null
            gestureError = ""
            navigated = []
            view.pageBorderRect = null
            view.width = 640
            host.width = 640
            view.x = 0
            view.y = 0
            host.height = 480
            host.x = host.y = 0
            chatPanel.x = 300
            chatPanel.y = chatPanel.rotation = 0
            context.bottomDocked = false
            context.sceneView = view
            context.active = true
            calls = 0
            presses = touches = panelPresses = 0
            failure = ""
            fields = null
        }
        function cleanup() {
            context.clearSelection()
            context.cancel()
            context.active = false
            preview.visible = false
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
                {tag: "skew", border: Qt.rect(0, 0, 1404, 1872)},
                {tag: "stretch", border: Qt.rect(0, 0, 1404, 1872)}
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
        function selectable() {
            // Like QUuid, these keys have distinct native values and a braced
            // string representation. Navigation must pass back the native key.
            keys = ["10000000-0000-4000-8000-000000000001", "10000000-0000-4000-8000-000000000002", sheetId]
                .map(id => ({toString: () => "{" + id.toUpperCase() + "}"}))
            view.document = {id: bookId, visibleName: "Notes", pageCount: 3,
                             idForPage: i => test.keys[i], pageForId: key => test.keys.indexOf(key)}
            view.goToPageId = function(key) {
                test.navigated.push(key)
                view.page = test.keys.indexOf(key)
            }
            view.pageBorderRect = Qt.rect(0, 0, 640, 480)
            verify(context.canSelect)
        }

        function drawBox() {
            verify(context.startSelection())
            mousePress(host, 100, 100)
            mouseMove(host, 150, 60)
            mouseMove(host, 210, 130)
            mouseMove(host, 160, 140)
            mouseRelease(host, 100, 100)
            verify(context.hasSelection && !context.selecting && !context.selectionContact)
        }

        // QtTest grabs a crop of the physical window. This point starts on
        // blank green paper, then falls on the black top edge of the box.
        function outlinePixel() {
            const dpr = context.Screen.devicePixelRatio
            return grabImage(context).pixel(Math.round(112 * dpr), Math.round(62 * dpr))
        }

        function test_selectionAndLivePage() {
            selectable()
            verify(!surface.enabled && !outline.visible)
            waitForRendering(context, 150)
            compare(outlinePixel(), Qt.color("#00ff00"))
            mouseClick(host, 70, 60)
            compare(presses, 1)
            verify(context.startSelection())
            compare(surface.width, chatPanel.x)
            verify(context.selecting && surface.enabled)
            mousePress(host, 100, 100)
            try {
                mouseMove(host, 150, 60)
                verify(context.selectionContact && outline.visible)
                compare([outline.x, outline.y, outline.width, outline.height], [100, 60, 50, 40])
                waitForRendering(context, 150)
                compare(outlinePixel(), Qt.color("black"), "Live feedback before lift")
                mouseMove(host, 210, 130)
                mouseMove(host, 160, 140)
            } finally {
                mouseRelease(host, 100, 100)
            }
            verify(context.hasSelection && !context.selecting && !context.selectionContact && !surface.enabled)
            compare([outline.x, outline.y, outline.width, outline.height], [100, 60, 110, 80])
            waitForRendering(context, 150)
            compare(outlinePixel(), Qt.color("black"), "Outlined area persists after lift")
            compare(presses, 1, "Selection press leaked through to the notebook")
            compare(gestureError, "")
            for (const images of [false, true]) {
                context.prepare(false, receive, {selection: true, library: false, images})
                compare(failure, "")
                compare(fields, {
                    context: {title: "Notes", page: 3, pages: 3, viewport: {x: 20, y: 40, width: 55, height: 40}},
                    documents: {id: bookId, pageId: sheetId, selection: true, library: false, images,
                                region: {left: 100/640, top: 60/480, right: 210/640, bottom: 140/480},
                                pageAspect: 480/640}
                })
            }
            mouseClick(host, 110, 120)
            compare(presses, 2, "Finished box must be passive")
            context.clearSelection()
            verify(!context.hasSelection && !outline.visible && !surface.enabled)
        }

        function test_selectionMappedMarginsAndZoom() {
            selectable()
            view.x = 20
            view.y = 10
            view.pageBorderRect = Qt.rect(-320, -240, 1280, 960)
            drawBox()
            context.prepare(false, receive, selectedGrant)
            compare(fields.context.viewport, {x: 10, y: 35, width: 55, height: 40})
            compare(fields.documents.region, {left: 400/1280, top: 290/960, right: 510/1280, bottom: 370/960})
            compare(fields.pageImage, undefined)
            context.clearSelection()
            view.scale = 0.5
            view.pageBorderRect = Qt.rect(0, 0, 640, 480)
            drawBox()
            context.prepare(false, receive, selectedGrant)
            compare(fields.context.viewport, {x: 50, y: 60, width: 110, height: 80})
            compare(fields.documents.region, {left: 160/640, top: 100/480, right: 380/640, bottom: 260/480})
        }

        function dock() {
            context.bottomDocked = true
            chatPanel.x = 0
            chatPanel.y = 300
        }

        function test_reviewSource_data() {
            return [{tag: "side"}, {tag: "bottom"}]
        }
        function test_reviewSource(row) {
            selectable()
            const below = row.tag === "bottom"
            if (below) dock()
            const owner = "session:thread:draft:grant"
            view.pageBorderRect = Qt.rect(80, 40, 400, 360)
            const whole = context.reviewSource("whole", false, owner)
            verify(!!whole && context.sameReviewSource(whole, owner))
            compare([whole.id, whole.pageId, whole.page, whole.pages], [bookId, sheetId, 3, 3])
            verify(!whole.viewport && !whole.region && whole.pageAspect === undefined && !whole.image && !JSON.stringify(whole).includes("Notes"))
            compare(context.reviewSource("whole", true, owner), null)
            compare(context.reviewSource("box", false, owner), null)
            const area = context.reviewSource("area", true, owner)
            verify(area.image && context.sameReviewSource(area, owner))
            compare(area.region, {left: 0, top: 0, right: below ? 1 : 220/400, bottom: below ? 260/360 : 1})
            compare(area.viewport, {x: 10, y: 30, width: below ? 200 : 110, height: below ? 130 : 180})
            compare(area.pageAspect, 360/400)
            verify(!context.sameReviewSource(area, owner + ":changed"))
            drawBox()
            verify(!context.sameReviewSource(area, owner) && !context.sameReviewSource(whole, owner))
            const box = context.reviewSource("box", false, owner)
            compare(box.viewport, {x: 20, y: 40, width: 55, height: 40})
            compare(box.region, {left: 20/400, top: 20/360, right: 130/400, bottom: 100/360})
            compare(box.pageAspect, 360/400)
            verify(context.sameReviewSource(box, owner))
            view.scroll.x += 0.25 // no notification before confirmation
            verify(!context.sameReviewSource(box, owner))
            compare(context.reviewSource("area", false, owner), null)
            context.clearSelection()
            verify(!context.sameReviewSource(whole, owner))
            view.mapping = "flip"
            compare(context.reviewSource("area", false, owner), null)
            view.mapping = "stretch"
            compare(context.reviewSource("area", false, owner), null)
            verify(!!context.reviewSource("whole", false, owner))
            view.document.id = sheetId
            compare(context.reviewSource("whole", false, owner), null)
            compare(context.pending, null)
        }

        function test_scrolledPageAspect() {
            selectable()
            const owner = "session:thread:draft:grant"
            // Vertically scrolled continuous notebook page: height expanded 3x while width stays fixed.
            view.pageBorderRect = Qt.rect(0, -1000, 640, 1920)
            const area = context.reviewSource("area", true, owner)
            verify(!!area && context.sameReviewSource(area, owner))
            compare(area.region, {left: 0, top: 1000/1920, right: 300/640, bottom: 1480/1920})
            compare(area.viewport, {x: -30, y: 10, width: 150, height: 240})
            compare(area.pageAspect, 1920/640)
            drawBox()
            const box = context.reviewSource("box", true, owner)
            verify(!!box && context.sameReviewSource(box, owner))
            compare(box.region, {left: 100/640, top: 1060/1920, right: 210/640, bottom: 1140/1920})
            compare(box.pageAspect, 1920/640)
            context.prepare(false, receive, selectedGrant)
            compare(failure, "")
            compare(fields.documents.region, {left: 100/640, top: 1060/1920, right: 210/640, bottom: 1140/1920})
            compare(fields.documents.pageAspect, 1920/640)
            // Expanding scroll further invalidates both review source and selection.
            view.pageBorderRect = Qt.rect(0, -1000, 640, 2100)
            verify(!context.sameReviewSource(box, owner))
            context.prepare(false, receive, selectedGrant)
            compare(fields, null)
            verify(!context.hasSelection)
        }

        function test_bottomMappedViewportAndSelection() {
            selectable()
            dock()
            host.x = 40
            host.y = 20
            view.scale = 2
            view.pageBorderRect = Qt.rect(-160, -120, 800, 600)
            context.prepare(false, receive, {library: false, images: false})
            compare(fields.context.viewport, {x: -20, y: 15, width: 160, height: 75})
            compare(fields.documents.region, {left: 180/800, top: 130/600, right: 500/800, bottom: 280/600})
            compare(context.viewportText, "x -20 y 15 · 160×75")
            verify(context.startSelection())
            compare([surface.width, surface.height], [host.width, chatPanel.y])
            // This entire gesture would be covered by the default side panel.
            mouseDrag(host, 440, 40, 180, 200)
            verify(context.hasSelection)
            compare([outline.x, outline.y, outline.width, outline.height], [440, 40, 180, 200])
            context.prepare(false, receive, selectedGrant)
            compare(fields.context.viewport, {x: 90, y: 25, width: 45, height: 50})
            compare(fields.documents.region, {left: 400/800, top: 150/600, right: 490/800, bottom: 250/600})
            compare(fields.documents.pageId, sheetId)
            compare(fields.pageImage, undefined)
        }

        function test_bottomInputIsolation() {
            selectable()
            dock()
            mouseClick(host, 500, 150)
            compare(presses, 1)
            verify(context.startSelection())
            mouseClick(host, 500, 310)
            const finger = touchEvent(host)
            finger.press(0, host, 500, 440).commit().release(0, host, 500, 440).commit()
            tryCompare(test, "panelPresses", 2, 500, "Panel controls remain live below the selection surface")
            mouseDrag(host, 430, 170, 100, 220)
            verify(!context.hasSelection && !context.selecting && !!gestureError)
            compare(panelPresses, 2, "A drag out of bounds must not reach the panel")
            verify(context.startSelection())
            finger.press(0, host, 400, 80).commit().move(0, host, 560, 200).commit()
            finger.release(0, host, 560, 200).commit()
            tryCompare(context, "hasSelection", true)
            compare([outline.width, outline.height], [160, 120])
            compare([presses, touches, panelPresses], [1, 0, 2])
        }

        function test_bottomInvalidGeometry_data() {
            return ["side", "wrongDock", "inset", "covered", "panelRotation", "rotation", "collapsed", "singular"].map(tag => ({tag}))
        }
        function test_bottomInvalidGeometry(row) {
            selectable()
            dock()
            if (row.tag === "side") context.bottomDocked = false
            if (row.tag === "wrongDock") { chatPanel.x = 300; chatPanel.y = 0 }
            if (row.tag === "inset") chatPanel.x = 1
            if (row.tag === "covered") chatPanel.y = 0
            if (row.tag === "panelRotation") chatPanel.rotation = 3
            if (row.tag === "rotation") view.rotation = 5
            if (row.tag === "collapsed") view.scale = 0
            if (row.tag === "singular") projection.yScale = 0
            context.refresh()
            verify(!context.canSelect && !context.canCapture && !context.startSelection())
            context.prepare(false, receive, {library: false, images: false})
            compare(fields.context, {title: "Notes", page: 3, pages: 3})
            compare(fields.documents.region, undefined)
            context.prepare(true, receive)
            compare(fields, null)
        }

        function test_bottomStale_data() {
            return ["toggle", "resize", "rotate", "shift", "pan", "border"].map(tag => ({tag}))
        }
        function test_bottomStale(row) {
            selectable()
            dock()
            // A small view stays fully exposed while the grip or host moves.
            view.scale = 0.5
            if (row.tag === "border") view.pageBorderRect = Qt.rect(10, 10, 500, 360)
            function move() {
                if (row.tag === "toggle") { context.bottomDocked = false; context.bottomDocked = true }
                if (row.tag === "resize") chatPanel.y -= 10
                if (row.tag === "rotate") { view.rotation = 180; view.rotation = 0 }
                if (row.tag === "shift") view.x += 1
                if (row.tag === "pan") view.scroll.x += 0.25
                if (row.tag === "border") view.pageBorderRect = Qt.rect(view.pageBorderRect.x + 1, 10, 500, 360)
            }
            verify(context.startSelection())
            mousePress(host, 100, 100)
            try {
                move()
                mouseMove(host, 160, 160)
                verify(!context.selecting && context.selectionContact && !!gestureError)
            } finally {
                mouseRelease(host, 170, 170)
            }
            verify(!context.hasSelection && !context.selectionContact && !surface.enabled)
            compare([presses, panelPresses], [0, 0])
            drawBox()
            move()
            context.prepare(false, receive, selectedGrant)
            verify(!fields && !context.hasSelection)
            context.prepare(true, receive)
            verify(!!context.pending)
            move()
            tryCompare(test, "calls", 2)
            verify(!fields && failure.includes("changed") && !context.pending)
        }

        function test_selectionNoNativeCaptureOrPageKey() {
            selectable()
            context.sceneView = tablet
            context.allowQtGrab = false
            view.document = {id: bookId, visibleName: "Notes", pageCount: 3}
            const before = tablet.attempts
            drawBox()
            for (const grant of [null, {}, {selection: true, library: true, images: true}]) {
                context.prepare(false, receive, grant)
                compare(fields, null, "Never widen to a normal or library request")
            }
            context.prepare(true, receive, selectedGrant)
            compare(fields, null, "No Attach view while selecting")
            context.prepare(false, receive, selectedGrant)
            compare(fields.documents.pageId, undefined)
            verify(fields.documents.selection && !fields.documents.images && !fields.pageImage)
            compare(tablet.attempts, before)
            context.clearSelection()
            context.prepare(false, receive, selectedGrant)
            compare(fields, null, "No selection fallback after clear")
        }

        function test_selectionTouchAndPinch() {
            selectable()
            verify(context.startSelection())
            const finger = touchEvent(host)
            finger.press(0, host, 24, 28).commit()
            finger.move(0, host, 120, 136).commit()
            tryVerify(() => context.selectionContact && outline.visible)
            finger.release(0, host, 120, 136).commit()
            tryCompare(context, "hasSelection", true)
            // A touch's local origin may move by part of one pixel at a
            // fractional display scale, but its measured size must not change.
            compare([Math.round(outline.x), Math.round(outline.y), outline.width, outline.height], [24, 28, 96, 108])
            verify(context.startSelection())
            finger.press(0, host, 30, 50).commit()
            finger.stationary(0).press(1, host, 70, 90).commit()
            tryVerify(() => !context.selecting && context.selectionContact)
            finger.release(0, host, 32, 50).release(1, host, 70, 90).commit()
            tryCompare(context, "selectionContact", false)
            verify(!context.hasSelection && !!gestureError)
            compare(presses, 0)
            compare(touches, 0, "No underlying notebook touch or pinch")
            mouseClick(host, 40, 70)
            compare(presses, 1)
            finger.press(0, host, 50, 70).commit()
            finger.release(0, host, 50, 70).commit()
            tryCompare(test, "touches", 1, 500, "Notebook gets the next normal touch")
        }

        function test_cancelOnHiddenAndReopen() {
            selectable()
            verify(context.startSelection())
            mousePress(host, 50, 60)
            mouseMove(host, 120, 160)
            context.active = false
            mouseRelease(host, 140, 170)
            context.active = true
            verify(!context.selecting && !context.hasSelection && !context.selectionContact)
            compare(presses, 0)
            drawBox()
        }

        function test_invalidSelection_data() {
            return ["flip", "skew", "stretch", "throw", "nan", "emptyBorder", "invalidKey", "missingId", "offPage", "rotation"].map(tag => ({tag}))
        }
        function test_invalidSelection(row) {
            selectable()
            if (row.tag === "rotation") view.rotation = 5
            else if (row.tag === "invalidKey") keys[2] = "not-a-key"
            else if (row.tag === "emptyBorder") view.pageBorderRect = null
            else if (row.tag === "offPage") view.pageBorderRect = Qt.rect(310, 20, 80, 100)
            else if (row.tag === "missingId") view.document = {visibleName: "Notes", pageCount: 3}
            else view.mapping = row.tag
            context.refresh()
            verify(!context.canSelect && !context.startSelection())
            verify(!!gestureError && !surface.enabled)
            context.prepare(false, receive, selectedGrant)
            compare(fields, null)
        }

        function test_canceledGesture_data() {
            return ["tiny", "outside", "margin", "clear", "motion", "transient", "many"].map(tag => ({tag}))
        }
        function test_canceledGesture(row) {
            selectable()
            if (row.tag === "margin")
                view.pageBorderRect = Qt.rect(60, 0, 500, 480)
            verify(context.startSelection())
            mousePress(host, 100, 100)
            try {
                if (row.tag === "outside") mouseMove(host, 350, 120)
                if (row.tag === "margin") mouseMove(host, 30, 200)
                if (row.tag === "clear") context.clearSelection()
                if (row.tag === "motion") view.scroll.x += 60
                if (row.tag === "transient") {
                    view.scroll.x += 60
                    mouseMove(host, 165, 130)
                    view.scroll.x -= 60
                }
                if (row.tag === "many") {
                    for (let i = 0; i < 4100; ++i)
                        surface.sample(Qt.point(100 + i % 20, 180))
                }
                verify(context.selectionContact)
                context.prepare(false, receive, {library: false, images: false})
                compare(fields, null, "No ordinary request with the Marker still held")
                if (!["tiny", "motion"].includes(row.tag))
                    verify(!context.selecting && surface.enabled, "Keep the original grab after rejecting")
            } finally {
                mouseRelease(host, row.tag === "tiny" ? 103 : 190, 190)
            }
            verify(!context.selecting && !context.hasSelection && !context.selectionContact && !surface.enabled)
            if (row.tag !== "clear") verify(!!gestureError)
            compare(presses, 0)
        }

        function test_staleSelection_data() {
            return ["page", "pageKey", "document", "sameUuid", "mutatedId", "pan", "zoom", "resize", "rotate", "hide"].map(tag => ({tag}))
        }
        function test_staleSelection(row) {
            selectable()
            drawBox()
            if (row.tag === "page") { view.page--; view.page++ }
            if (row.tag === "pageKey") keys[2] = keys[1]
            if (row.tag === "document") view.document = {id: sheetId, visibleName: "Notes", pageCount: 3}
            if (row.tag === "sameUuid") view.document = Object.assign({}, view.document)
            if (row.tag === "mutatedId") view.document.id = sheetId
            if (row.tag === "pan") view.scroll.x += 15 // no notify: must resample at Send
            if (row.tag === "zoom") view.pageBorderRect = Qt.rect(-320, -240, 1280, 960)
            if (row.tag === "resize") chatPanel.x -= 15
            if (row.tag === "rotate") view.rotation = 180
            if (row.tag === "hide") { context.active = false; context.active = true }
            context.prepare(false, receive, selectedGrant)
            compare(fields, null)
            verify(!!failure && !context.hasSelection && !context.selecting)
            if (row.tag === "page" || row.tag === "document") verify(!!gestureError)
        }

        function test_jumpByNativeIdOnly() {
            selectable()
            const target = context.pageKey(1)
            verify(!!target && context.canJump)
            compare(target, "10000000-0000-4000-8000-000000000001")
            for (const n of [0, -1, 4, 1.2, "1", NaN, undefined]) {
                compare(context.pageKey(n), "")
                verify(!context.jumpToPage(n, bookId, target))
            }
            verify(!context.jumpToPage(1, sheetId, target))
            verify(!context.jumpToPage(1, bookId, ""))
            verify(!context.jumpToPage(1, bookId, sheetId))
            verify(context.jumpToPage(1, bookId, target))
            compare(view.page, 0)
            compare(navigated.length, 1)
            verify(navigated[0] === keys[0], "Never convert the native page key before invoking the view")
            verify(context.jumpToPage(1, bookId, target))
            compare(navigated.length, 1, "Already there")
            view.page = 2
            const reordered = keys[0]
            keys[0] = keys[1]
            keys[1] = reordered
            verify(!context.jumpToPage(1, bookId, target))
            verify(!context.jumpToPage(2, bookId, sheetId))
            compare(navigated.length, 1)
            view.goToPageId = null
            verify(!context.canJump && !context.jumpToPage(2, bookId, target))
            view.goToPageId = function() { throw new Error("Unavailable") }
            verify(!context.jumpToPage(2, bookId, target))
            view.goToPageId = () => false
            verify(!context.jumpToPage(2, bookId, target))
            compare(view.page, 2, "No fallback assignment to the current page")
            view.document.pageForId = () => -1
            compare(context.pageKey(2), "")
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
            dock()
            verify(!context.rendererSupported && !context.canCapture)
            context.prepare(true, receive)
            verify(!fields && !context.pending && failure.includes("unavailable"))
            compare(tablet.attempts, 0, "Bottom mode is not a new tablet capture path")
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
            verify(failure.includes("Tools + → Remove view"))
        }
        function test_capture_data() {
            return [{tag: "standard"}, {tag: "overhanging"}, {tag: "downscale"},
                    {tag: "bottom", bottom: true}, {tag: "bottomZoom", bottom: true},
                    {tag: "bottomFraction", bottom: true}, {tag: "bottomWide", bottom: true}]
        }
        function test_capture(row) {
            if (row.tag === "overhanging") { view.x = -40; view.y = -24 }
            if (row.tag === "downscale") host.height = 2000
            if (row.bottom) dock()
            if (row.tag === "bottomZoom") { view.x = -40; view.y = -24; view.scale = 2 }
            if (row.tag === "bottomFraction") { view.x = -23; view.y = -17; view.scale = 1.25 }
            if (row.tag === "bottomWide") host.width = view.width = 2000
            const w = (row.bottom ? host.width : chatPanel.x) / view.scale
            const h = (row.bottom ? chatPanel.y : host.height + view.y) / view.scale
            context.prepare(true, receive)
            mouseClick(view, 70, 60)
            compare(presses, 1, "PageContext must not consume notebook input")
            tryCompare(test, "calls", 1)
            compare(failure, "")
            verify(fields.pageImage.startsWith("data:image/png;base64,"))
            compare(fields.context.viewport, {x: -30 - view.x / (2 * view.scale), y: 10 - view.y / (2 * view.scale),
                    width: w / 2, height: h / 2})
            decoded.source = fields.pageImage
            tryCompare(decoded, "status", Image.Ready)
            verify(decoded.sourceSize.width <= 1536 && decoded.sourceSize.height <= 1536)
            if (row.tag === "downscale")
                verify(decoded.sourceSize.height >= 1534)
            else if (row.tag === "bottomWide")
                verify(decoded.sourceSize.width >= 1534)
            else {
                compare(decoded.sourceSize.width, Math.round(w * decoded.Screen.devicePixelRatio))
                compare(decoded.sourceSize.height, Math.round(h * decoded.Screen.devicePixelRatio))
            }
            preview.visible = true
            verify(waitForRendering(decoded))
            const image = grabImage(preview)
            // The threaded render loop may grab additional physical pixels
            // beyond the displayed PNG. Sample the decoded extent, not padding.
            const inkX = (130 + view.x / view.scale) * preview.width / w
            const inkY = (120 + view.y / view.scale) * preview.height / h
            compare(image.pixel(Math.round(inkX), Math.round(inkY)), Qt.color("black"))
            for (const x of [0, preview.width - 1]) {
                for (const y of [0, Math.floor(preview.height / 2), preview.height - 1])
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
