import QtQuick 2.15

// The loader and DeviceSceneView are siblings. Never grab the window or the
// overlay: only the exposed notebook left of or above the panel may be sent.
Item {
    id: page
    // Sibling below the chat column, above the notebook via the QMD Loader.
    // No input handler is active until Circle is explicitly armed.
    anchors.fill: parent
    property var sceneView: null
    property Item panel
    property bool bottomDocked: false
    property bool active: false
    readonly property real exposedWidth: !panel ? 0 : bottomDocked ? width : Math.max(0, Math.min(width, panel.x))
    readonly property real exposedHeight: !panel ? 0 : bottomDocked ? Math.max(0, Math.min(height, panel.y)) : height

    // Only the desktop preview and tests opt in. xochitl exposes grabToImage
    // but creating a Qt Quick layer can terminate the process before any JS
    // exception or callback. Never probe it on a tablet, even in software mode.
    property bool allowQtGrab: false
    readonly property bool nativeCapture: allowQtGrab && supportsLayers(GraphicsInfo.api)
    // An installed broker alone is not enough: rm-shot is usable only at
    // the exact calibrated side position. Bottom and resized panels stay ineligible.
    readonly property bool rendererSupported: nativeCapture || !!(shot.available && current && current.bounds)
    RmShot {
        id: shot
        page: parent
    }
    function supportsLayers(api) {
        return Number.isInteger(api) && (api === GraphicsInfo.Software || api === GraphicsInfo.OpenGL
                || api === GraphicsInfo.Vulkan || api === GraphicsInfo.Metal
                || api === GraphicsInfo.Direct3D11 || api === GraphicsInfo.Direct3D12)
    }

    readonly property var document: sceneView ? sceneView.document || null : null
    property int documentSerial: 0
    onDocumentChanged: ++documentSerial
    // Local cancellation/reset key only. Do not include it in the request.
    readonly property string documentKey: !document ? "" : document.id ? String(document.id)
                                                                       : "document-" + documentSerial
    readonly property string documentId: document ? uuid(document.id) : ""
    readonly property bool canCapture: !!(current && current.capture)
    readonly property var info: current ? current.context : ({})
    readonly property string titleText: info.title || ""
    readonly property string pageText: info.page ? "p. " + info.page + (info.pages ? "/" + info.pages : "")
                                                 : info.pages ? info.pages + " pages" : ""
    readonly property string viewportText: {
        const box = info.viewport
        return box ? "x " + Math.round(box.x) + " y " + Math.round(box.y) + " · "
                     + Math.round(box.width) + "×" + Math.round(box.height) : ""
    }
    readonly property string label: active ? [titleText, pageText, viewportText].filter(Boolean).join(" · ")
                                             || "Page context unavailable" : ""

    // viewToScene() is a method; a pan/zoom need not emit a property change.
    // Poll for the hint and invalidate stale previews. Send resamples directly.
    property int tick: 0
    readonly property var current: active ? snapshot(tick) : null
    Timer {
        running: page.active
        interval: page.selectionContact ? 150 : 600
        repeat: true
        onTriggered: page.refresh()
    }
    // mapToItem() need not notify when just the divider moves.
    function refresh() {
        ++tick
    }

    function finitePoint(p) {
        return p && Number.isFinite(p.x) && Number.isFinite(p.y)
    }

    // Only local bridge hints use these identifiers. Do not put them in
    // title/viewport metadata, UI labels, or subsequent turns.
    function uuid(value) {
        let id = value ? String(value).toLowerCase() : ""
        if (id.startsWith("{") && id.endsWith("}"))
            id = id.slice(1, -1)
        return id.length === 36 && /^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$/.test(id)
                && id !== "00000000-0000-0000-0000-000000000000" ? id : ""
    }

    // DeviceSceneView.goToPageId takes the document's native key, not the
    // display number. Keep only a normalized snapshot in the local reply.
    readonly property bool canJump: !!(active && documentId && info.page && info.pages
                                       && typeof document.idForPage === "function"
                                       && typeof sceneView.goToPageId === "function")

    function nativePageKey(number) {
        const doc = document
        if (!doc || !sceneView || sceneView.document !== doc || !documentId || uuid(doc.id) !== documentId
                || !Number.isInteger(number) || number < 1
                || !Number.isInteger(doc.pageCount) || doc.pageCount > 10000000 || number > doc.pageCount
                || typeof doc.idForPage !== "function")
            return null
        try {
            const key = doc.idForPage(number - 1)
            const id = uuid(key)
            if (!id || (typeof doc.pageForId === "function" && doc.pageForId(key) !== number - 1))
                return null
            return {key, id}
        } catch (error) { return null }
    }

    function pageKey(number) {
        const target = nativePageKey(number)
        return target ? target.id : ""
    }

    function jumpToPage(number, expectedDocumentId, expectedPageKey) {
        if (!canJump || pending || selectionContact || selecting || hasSelection || documentId !== uuid(expectedDocumentId))
            return false
        const view = sceneView, doc = document
        const target = nativePageKey(number)
        if (!target || target.id !== uuid(expectedPageKey) || view !== sceneView || doc !== document
                || documentId !== uuid(expectedDocumentId))
            return false
        // The actual page change can be asynchronous. Never assign .page,
        // retry, or use openPage with a guessed document-view enum.
        try {
            return view.page === number - 1 || view.goToPageId(target.key) !== false
        } catch (error) { return false }
    }

    function documentRequest(job, access) {
        if (!access || (!documentId && !access.library))
            return null
        const request = {id: documentId, library: access.library === true, images: access.images === true}
        if (documentId && job.context.page) {
            try {
                if (typeof job.doc.idForPage === "function") {
                    const id = uuid(job.doc.idForPage(job.context.page - 1))
                    if (id)
                        request.pageId = id
                }
            } catch (e) { /* Some firmware has only the one-based page number. */ }
            if (job.rect && job.rect.region)
                request.region = job.rect.region
        }
        return request
    }

    // pageBorderRect and the exposed rectangle are both in VIEW pixels,
    // not scene coordinates. Unknown, rotated or anisotropic mappings need page fallback.
    function pageRegion(bounds, rect) {
        if (!bounds || ![bounds.x, bounds.y, bounds.width, bounds.height].every(Number.isFinite)
                || bounds.width <= 0 || bounds.height <= 0)
            return null
        if (!aligned(rect.corners) || !isotropic(rect))
            return null
        const left = Math.max(0, (rect.left - bounds.x) / bounds.width)
        const top = Math.max(0, (rect.top - bounds.y) / bounds.height)
        const right = Math.min(1, (rect.right - bounds.x) / bounds.width)
        const bottom = Math.min(1, (rect.bottom - bounds.y) / bounds.height)
        return left < right && top < bottom ? {left, top, right, bottom} : null
    }

    function title(name) {
        if (typeof name !== "string")
            return ""
        name = name.trim()
        let bytes = 0
        let end = 0
        while (end < name.length) {
            const c = name.codePointAt(end)
            bytes += c < 128 ? 1 : c < 2048 ? 2 : c < 65536 ? 3 : 4
            if (bytes > 512)
                break
            end += c < 65536 ? 1 : 2
        }
        return name.slice(0, end)
    }

    function exposure(view) {
        if (!visible || !view.visible || !view.opacity || view.Window.window !== Window.window
                || !panel || !panel.visible || panel.parent !== parent
                || !(panel.width > 0 && panel.height > 0 && view.width > 0 && view.height > 0 && view.scale > 0)
                || !Number.isFinite(view.width) || !Number.isFinite(view.height)
                || panel.rotation !== 0 || panel.scale !== 1 || (bottomDocked ? panel.x !== 0 : panel.y !== 0))
            return null
        // Keep these binding dependencies even if a transform temporarily
        // invalidates the mapping: mapToItem by itself does not notify us.
        const layout = [bottomDocked, width, height, exposedWidth, exposedHeight,
                        view.x, view.y, view.scale, view.rotation]
        // Don't guess during a dock transition or at an unexpected transform.
        // The grip, menus and keyboard all stay on the panel side of the edge.
        const pane = mapBox(panel, page, 0, 0, panel.width, panel.height)
        if (!pane || pane.left !== (bottomDocked ? 0 : exposedWidth)
                || pane.top !== (bottomDocked ? exposedHeight : 0)
                || pane.right !== width || pane.bottom !== height)
            return null
        // Map the whole opening before clipping: the scene may be inset,
        // scaled or extend beyond the DocumentView hosting the overlay.
        const opening = mapBox(page, view, 0, 0, exposedWidth, exposedHeight)
        // A singular item transform can return plausible coordinates from
        // the inverse mapping. Require the same opening in both directions.
        const check = opening && mapBox(view, page, opening.left, opening.top, opening.right, opening.bottom)
        if (!check || Math.abs(check.left) > 0.001 || Math.abs(check.top) > 0.001
                || Math.abs(check.right - exposedWidth) > 0.001 || Math.abs(check.bottom - exposedHeight) > 0.001)
            return null
        const left = Math.max(0, opening.left), top = Math.max(0, opening.top)
        const right = Math.min(view.width, opening.right), bottom = Math.min(view.height, opening.bottom)
        if (right <= left || bottom <= top)
            return null
        // Stamp the whole layout locally: a small view can stay fully exposed
        // throughout a resize or rotation, with an identical clipped rect.
        return {left, top, right, bottom, width: view.width, height: view.height, opening, layout}
    }

    function viewport(view, rect) {
        if (!rect || typeof view.viewToScene !== "function")
            return null
        const a = view.viewToScene(Qt.point(rect.left, rect.top))
        const b = view.viewToScene(Qt.point(rect.right, rect.top))
        const c = view.viewToScene(Qt.point(rect.right, rect.bottom))
        const d = view.viewToScene(Qt.point(rect.left, rect.bottom))
        if (![a, b, c, d].every(finitePoint))
            return null
        // Keep the corner order locally to notice rotations with identical bounds.
        rect.corners = [a.x, a.y, b.x, b.y, c.x, c.y, d.x, d.y]
        const x = Math.min(a.x, b.x, c.x, d.x)
        const y = Math.min(a.y, b.y, c.y, d.y)
        const width = Math.max(a.x, b.x, c.x, d.x) - x
        const height = Math.max(a.y, b.y, c.y, d.y) - y
        if (Math.abs(x) > 1e9 || Math.abs(y) > 1e9 || width <= 0 || width > 1e9
                || height <= 0 || height > 1e9)
            return null
        return {x: x, y: y, width: width, height: height}
    }

    function snapshot() {
        const info = {}
        const view = sceneView
        const doc = document
        if (doc) {
            const name = title(doc.visibleName)
            if (name)
                info.title = name
            const count = doc.pageCount
            if (Number.isInteger(count) && count > 0 && count <= 10000000)
                info.pages = count
        }
        const index = view ? view.page : undefined
        if (Number.isInteger(index) && index >= 0 && index < (info.pages || 10000000))
            info.page = index + 1
        let rect = null
        try {
            rect = view ? exposure(view) : null
            const box = viewport(view, rect)
            if (box) {
                info.viewport = box
                const border = view.pageBorderRect
                rect.region = pageRegion(border, rect)
                // Moving a page entirely inside the opening leaves its
                // normalized region unchanged. Invalidate stale captures too.
                if (rect.region)
                    rect.border = [border.x, border.y, border.width, border.height]
            }
        } catch (e) {
            // Firmware without a usable coordinate mapping: keep known metadata.
        }
        const bounds = shot.available && info.title && info.pages ? shot.bounds(view, panel, rect) : null
        const capture = active && doc && info.page && info.viewport
                        && (bounds || (nativeCapture && typeof view.grabToImage === "function"))
        return {context: info, capture: !!capture, rect: rect, view: view, doc: doc, key: documentKey,
                bounds: bounds, rawTitle: doc ? doc.visibleName : undefined}
    }

    property var pending: null
    property string viewPreview: ""
    onCurrentChanged: {
        if (pending)
            stillCurrent(pending, current)
        if (selectionFrame && !sameSelectionFrame(current)) {
            if (active)
                rejectSelection(changedSelection)
            else
                clearSelection()
        }
    }

    // A selection is a single gesture's bounding box, not a screenshot, an
    // outline sent to the model, or a permission to read the rest of a page.
    property var selectionFrame: null
    property var selectionCrop: null
    readonly property bool selecting: !!selectionFrame && !selectionCrop
    readonly property bool selectionContact: surface.held
    readonly property bool hasSelection: !!selectionCrop
    readonly property bool canSelect: !!(active && !pending && frame(current))
    readonly property string changedSelection: "Page or view changed. Circle the area again."
    signal selectionError(string message)

    function aligned(c) {
        return c && c.every(Number.isFinite) && c[0] < c[2] && c[1] < c[7]
                && Math.abs(c[0] - c[6]) <= 0.001 && Math.abs(c[1] - c[3]) <= 0.001
                && Math.abs(c[2] - c[4]) <= 0.001 && Math.abs(c[5] - c[7]) <= 0.001
    }

    function isotropic(rect) {
        const c = rect && rect.corners
        const vw = rect ? rect.right - rect.left : 0
        const vh = rect ? rect.bottom - rect.top : 0
        if (!c || !(vw > 0 && vh > 0))
            return false
        const sx = (c[2] - c[0]) / vw, sy = (c[7] - c[1]) / vh
        return Number.isFinite(sx) && Number.isFinite(sy) && sx > 0 && sy > 0
                && Math.abs(sx - sy) <= 0.001 * Math.max(sx, sy)
    }

    function mapBox(from, to, left, top, right, bottom) {
        const a = from.mapToItem(to, left, top)
        const b = from.mapToItem(to, right, top)
        const c = from.mapToItem(to, right, bottom)
        const d = from.mapToItem(to, left, bottom)
        if (!aligned([a.x, a.y, b.x, b.y, c.x, c.y, d.x, d.y]))
            return null
        return {left: a.x, top: a.y, right: c.x, bottom: c.y}
    }

    function frame(job) {
        if (!active || !visible || !job || !job.doc || !job.view || job.view.document !== job.doc
                || !documentId || uuid(job.doc.id) !== documentId || !job.context.page || !job.context.pages
                || !job.rect || !job.rect.region)
            return null
        try {
            const id = typeof job.doc.idForPage === "function" ? pageKey(job.context.page) : undefined
            if (id === "")
                return null // page identity advertised but not verifiable
            const r = job.rect, p = job.view.pageBorderRect
            const paper = {left: Math.max(r.left, p.x), top: Math.max(r.top, p.y),
                           right: Math.min(r.right, p.x + p.width), bottom: Math.min(r.bottom, p.y + p.height)}
            const area = mapBox(job.view, page, paper.left, paper.top, paper.right, paper.bottom)
            if (!area || area.left < -0.001 || area.top < -0.001 || area.right > exposedWidth + 0.001
                    || area.bottom > exposedHeight + 0.001 || area.right - area.left < 12 || area.bottom - area.top < 12)
                return null
            const stamp = JSON.stringify([documentSerial, documentId, id, job.context, r, area])
            return {view: job.view, doc: job.doc, title: job.rawTitle, pageId: id, area, paper, stamp, rect: r}
        } catch (error) { return null }
    }

    function sameSelectionFrame(job) {
        const old = selectionFrame, now = frame(job)
        return !!(old && now && old.view === now.view && old.doc === now.doc
                  && old.title === now.title && old.stamp === now.stamp)
    }

    // A silent pan/zoom could start and finish between polls. Two opposite
    // scene points suffice to detect it on each sample; compare the full
    // frame, page identity and all corners on press, release and Send.
    function stableMapping() {
        try {
            const r = selectionFrame.rect, view = selectionFrame.view
            const a = view.viewToScene(Qt.point(r.left, r.top))
            const c = view.viewToScene(Qt.point(r.right, r.bottom))
            const origin = page.mapToItem(view, 0, 0)
            const edge = page.mapToItem(view, exposedWidth, exposedHeight)
            return origin.x === r.opening.left && origin.y === r.opening.top
                    && edge.x === r.opening.right && edge.y === r.opening.bottom
                    && a.x === r.corners[0] && a.y === r.corners[1]
                    && c.x === r.corners[4] && c.y === r.corners[5]
        } catch (error) { return false }
    }

    function startSelection() {
        if (surface.held || pending)
            return false
        clearSelection()
        selectionFrame = frame(snapshot())
        if (!selectionFrame) {
            selectionError("Can't map this page. Try a supported page or zoom out.")
            return false
        }
        return true
    }

    function clearSelection() {
        selectionFrame = null
        selectionCrop = null
        surface.samples = 0
    }

    function rejectSelection(message) {
        clearSelection()
        selectionError(message)
    }

    // Use the same measured rectangle for PDF coordinates (view pixels
    // relative to pageBorderRect) and notebook ink (actual scene units).
    function paperCrop(view, rect) {
        const border = view.pageBorderRect
        const box = viewport(view, rect)
        const region = box && pageRegion(border, rect)
        if (!region || region.right - region.left <= 0.000002 || region.bottom - region.top <= 0.000002)
            return null
        const pageAspect = border.height / border.width
        if (!Number.isFinite(pageAspect) || pageAspect <= 0 || pageAspect > 1e6)
            return null
        return {viewport: box, region, pageAspect}
    }

    function cropSelection(job) {
        if (!sameSelectionFrame(job) || surface.rightEdge - surface.leftEdge < 12
                || surface.bottomEdge - surface.topEdge < 12)
            return null
        try {
            const r = mapBox(page, job.view, surface.leftEdge, surface.topEdge, surface.rightEdge, surface.bottomEdge)
            return paperCrop(job.view, r)
        } catch (error) { return null }
    }

    // Local-only identity for explicit saved-content review. A completed box
    // never becomes permission to read the visible area or the whole file.
    // Never use the ordinary viewport (it can include margins) as a crop.
    function reviewSource(scope, image, owner) {
        if (!active || !visible || pending || selectionContact || selecting || (scope === "box") !== hasSelection
                || !["whole", "area", "box"].includes(scope) || typeof image !== "boolean" || (scope === "whole" && image)
                || typeof owner !== "string" || !owner)
            return null
        try {
            const job = snapshot(), info = job.context
            if (!documentId || !job.view || !job.doc || job.view.document !== job.doc || uuid(job.doc.id) !== documentId
                    || !info.page || !info.pages || info.pages > 32768)
                return null
            const source = {scope, id: documentId, page: info.page, pages: info.pages, image,
                            stamp: JSON.stringify([owner, documentSerial, bottomDocked, exposedWidth, exposedHeight, job.rect])}
            if (typeof job.doc.idForPage === "function") {
                source.pageId = pageKey(info.page)
                if (!source.pageId)
                    return null
            }
            if (scope === "whole")
                return source
            const measured = frame(job)
            if (!measured)
                return null
            const crop = scope === "area" ? paperCrop(job.view, measured.paper) : cropSelection(job)
            if (!crop || (scope === "box" && JSON.stringify(crop) !== JSON.stringify(selectionCrop)))
                return null
            return Object.assign(source, crop)
        } catch (error) { return null }
    }

    function sameReviewSource(source, owner) {
        return !!source && JSON.stringify(source) === JSON.stringify(reviewSource(source.scope, source.image, owner))
    }

    // Instantiated only while the panel's explicit saved-content review is
    // open. It never changes ordinary document, screenshot or Web grants.
    component SavedReview: Item {
        id: sheet
        required property var host
        required property var paper
        required property int em
        readonly property int gap: Math.max(4, Math.round(em / 2))
        readonly property int button: Math.round(em * 2.25)
        property string scope: "whole"
        property var imageScope: null
        readonly property bool image: !!imageScope
        property var xhr: null
        property var pin: null
        property var result: null
        property string issue: ""
        readonly property bool choosing: !xhr && !result
        readonly property bool exitOnly: choosing && host.reviewOnly && !host.contextReady
        readonly property bool imageReady: !image || (picture.visible && picture.status === Image.Ready
            && picture.width > 0 && picture.height > 0 && picture.sourceSize.width > 0 && picture.sourceSize.height > 0
            && picture.sourceSize.width <= 1536 && picture.sourceSize.height <= 1536)
        readonly property bool foreground: isForeground(Qt.application)
        function isForeground(app) {
            const win = Window.window
            if (!host.opened || !host.activeFocus || !win || !win.visible || !win.active || win.opacity !== 1 || app.state !== Qt.ApplicationActive)
                return false
            for (let item = sheet; item; item = item.parent) {
                if (!item.visible || item.opacity !== 1)
                    return false
            }
            return true
        }
        readonly property bool loaded: foreground && !!result && imageReady && content.height > 0 && content.width > 0
            && (!result.text || (plain.visible && plain.text === result.text && !plain.truncated && plain.contentHeight > 0))
        property bool painted: false
        property bool awaitingFrame: false
        readonly property bool ready: loaded && painted
        onLoadedChanged: if (!loaded) painted = awaitingFrame = false
        // A press must not survive a focus round-trip to the notebook, even
        // if the frame, document and application window are unchanged.
        onForegroundChanged: if (!foreground && (pin || !host.activeFocus)) invalidate()
        // Preview and Send once share a position. Neither a double-tap nor a
        // loaded image alone proves that a review frame reached the window.
        Timer {
            interval: 550
            running: sheet.loaded
            onTriggered: {
                if (!sheet.loaded) return
                sheet.awaitingFrame = true
                sheet.Window.window.update()
            }
        }
        Connections {
            target: sheet.Window.window
            enabled: sheet.awaitingFrame
            function onFrameSwapped() {
                if (sheet.loaded && sheet.awaitingFrame) {
                    sheet.awaitingFrame = false
                    sheet.painted = true
                }
            }
        }
        clip: true
        Component.onCompleted: if (paper.hasSelection) scope = "box"
        Component.onDestruction: if (xhr) detach()

        // Pure comparison: verifyDocument can synchronously destroy this
        // loader. Perform that teardown only as the last action on failure.
        function current() {
            return !!pin && foreground && host.contextEligible && pin.session === host.session
                && scope === pin.source.scope && image === pin.source.image
                && host.liveView() === paper.sceneView && host.currentKey() === host.conversationKey
                && paper.sameReviewSource(pin.source, host.inputScope())
        }

        function invalidate() {
            if (host.verifyDocument())
                host.dismissContext("The page, question or permissions changed. Review again. Nothing sent.")
        }

        function scopeKey() {
            // Focus changes retire the contact, not the stored source stamp.
            return host.tapScope() + ":" + JSON.stringify(paper.reviewSource(scope, image, host.inputScope()))
        }

        function checkImage() {
            if (!image || paper.sameReviewSource(imageScope, host.inputScope())) return true
            imageScope = null
            issue = "The area changed. Check the page before choosing Crop image again."
            return false
        }

        Connections {
            target: sheet.paper
            function onCurrentChanged() {
                if (sheet.pin) {
                    if (!sheet.current()) sheet.invalidate()
                } else if (sheet.image) sheet.checkImage()
            }
        }
        Timer {
            id: expiry
            interval: sheet.result ? 120000 : 12000
            onTriggered: sheet.host.dismissContext("Review timed out. Nothing sent.")
        }

        function discard(ticket) {
            if (!pin || !ticket || typeof ticket !== "string" || !/^[a-f0-9]{64}$/.test(ticket))
                return
            try {
                const x = host.createRequest()
                x.open("POST", "http://127.0.0.1:47831/v1/document-discard")
                x.setRequestHeader("Content-Type", "application/json")
                x.send(JSON.stringify({session: pin.session, ticket}))
            } catch (e) { /* The bridge also expires unclaimed reviews. */ }
        }

        function detach() {
            const x = xhr
            xhr = null
            x.onreadystatechange = function() {}
            x.abort()
        }

        function dispose() {
            expiry.stop()
            if (xhr) detach()
            if (result) discard(result.ticket)
            result = pin = null
        }

        function load() {
            if (!choosing || !foreground || !host.contextReady || !host.verifyDocument() || !checkImage()) return
            const source = paper.reviewSource(scope, image, host.inputScope())
            if (!source) {
                issue = "Cannot map that choice. Check the saved page and try again."
                return
            }
            const question = host.contextQuestion()
            host.reviewOnly = true
            issue = ""
            pin = {source, session: host.session, draft: JSON.stringify(question)}
            const x = host.createRequest()
            xhr = x
            expiry.restart()
            x.onreadystatechange = function() {
                if (x === xhr && x.readyState === XMLHttpRequest.DONE)
                    finish(x.status, x.responseText)
            }
            try {
                x.open("POST", "http://127.0.0.1:47831/v1/document-preview")
                x.setRequestHeader("Content-Type", "application/json")
                x.send(JSON.stringify({session: pin.session, source, message: question}))
            } catch (e) { finish(0, "") }
        }

        function valid(data) {
            if (!data || typeof data.ticket !== "string" || !/^[a-f0-9]{64}$/.test(data.ticket)
                    || !["page", "chapter"].includes(data.unit) || !Number.isInteger(data.units)
                    || data.units < 1 || data.units > 16 || (scope !== "whole" && (data.units !== 1 || data.unit !== "page"))
                    || (scope === "whole" && data.unit === "page" && data.units !== pin.source.pages)
                    || typeof data.text !== "string" || host.utf8Length(data.text) > 32768)
                return false
            return image ? typeof data.image === "string" && data.image.length <= 5592430
                           && data.image.startsWith("data:image/png;base64,iVBORw0KGgo")
                         : data.image === undefined && !!data.text.trim()
        }

        function finish(status, body) {
            expiry.stop()
            xhr = null
            if (status === 409) {
                host.bridgeChanged()
                return
            }
            let data = null
            try { if (body.length <= 6 * 1024 * 1024) data = JSON.parse(body) } catch (e) { /* invalid response */ }
            if (!current() || status !== 200 || !valid(data)) {
                if (data) discard(data.ticket)
                if (!current()) {
                    invalidate()
                    return
                }
                issue = status === 403 ? "Saved text is off or unavailable. Check Document access." :
                        status === 410 ? "This view changed. Review it again." :
                        status === 413 ? "Beyond the review limit. Choose a smaller area." :
                        status === 422 && data && /^(No readable|Every page)/.test(data.error) ?
                            "Missing readable text. For handwriting or scans, choose an area and turn on Crop image." :
                        status === 422 ? "Cannot read this saved content. Save the page and check the view." :
                        "Review unavailable or timed out. Try again."
                pin = null
                return
            }
            result = data
            content.contentY = 0
            expiry.restart()
        }

        // Called only after a fresh health check following Send once.
        function take(question) {
            if (!ready || !current() || JSON.stringify(question) !== pin.draft) return null
            const review = {ticket: result.ticket, source: pin.source}
            result = null // ownership transfers to /v1/chat, not discard
            dispose()
            return review
        }

        Text {
            id: heading
            objectName: "contextHeading"
            width: parent.width
            font.pixelSize: sheet.em
            font.weight: Font.DemiBold
            textFormat: Text.PlainText
            wrapMode: Text.Wrap
            readonly property string draftKind: sheet.host.hasInk ? (sheet.host.hasText ? "Text + ink" : "Ink") : "Text"
            readonly property string sourceKind: !sheet.result ? "" : !sheet.result.image ? "Saved text" :
                sheet.result.text ? "Crop + text below" : "Crop only"
            text: (sheet.result ? "Review for " + sheet.host.assistant + " · " + (sheet.scope === "whole" ?
                       sheet.result.units + " " + sheet.result.unit + (sheet.result.units === 1 ? "" : "s") :
                       sheet.scope === "box" ? "Box including corners" : "Visible area") : "Review saved content") +
                   (sheet.exitOnly ? "" : " · " + draftKind + " draft") +
                   (sheet.result ? " · " + sourceKind + " · Scroll if needed" : "")
        }
        Text {
            id: disclosure
            objectName: "contextDisclosure"
            anchors.top: heading.bottom
            anchors.topMargin: sheet.gap
            width: parent.width
            font.pixelSize: sheet.em
            wrapMode: Text.Wrap
            text: sheet.exitOnly ? "Nothing sent. Leaving review restores normal sharing, including recent chat and allowed tools." :
                  "Sends this draft and reviewed content only. No earlier messages, Web or other document tools." +
                  (sheet.host.history.remember && !sheet.host.history.error ?
                      " History saves your question and reply locally, unencrypted." : "")
        }
        // On a short Bottom panel the chooser itself can scroll. Keep
        // a failed read visible even if the user was at the other end.
        Text {
            id: problem
            objectName: "contextIssue"
            anchors.top: disclosure.bottom
            anchors.topMargin: sheet.gap
            visible: !!text
            width: parent.width
            font.pixelSize: sheet.em
            font.weight: Font.DemiBold
            wrapMode: Text.Wrap
            text: sheet.issue
        }
        Flickable {
            id: content
            objectName: "contextScroll"
            width: parent.width
            anchors.top: problem.visible ? problem.bottom : disclosure.bottom
            anchors.bottom: footer.top
            anchors.topMargin: sheet.gap
            anchors.bottomMargin: sheet.gap
            contentWidth: width
            contentHeight: bodyColumn.height
            boundsBehavior: Flickable.StopAtBounds
            flickableDirection: Flickable.VerticalFlick
            clip: true
            Column {
                id: bodyColumn
                width: content.width
                spacing: sheet.gap
                Row {
                    visible: sheet.choosing && !sheet.exitOnly && sheet.scope !== "box"
                    spacing: sheet.gap
                    readonly property int unit: Math.floor((content.width - 2 * spacing) / 3)
                    KeyButton {
                        objectName: "contextWhole"
                        width: parent.unit; height: sheet.button
                        text: "Whole text"
                        selected: sheet.scope === "whole"
                        pressScope: () => sheet.host.tapScope()
                        onClicked: { sheet.scope = "whole"; sheet.imageScope = null; sheet.issue = "" }
                    }
                    KeyButton {
                        objectName: "contextArea"
                        width: parent.unit; height: sheet.button
                        text: "Visible area"
                        selected: sheet.scope === "area"
                        pressScope: () => sheet.host.tapScope()
                        onClicked: { sheet.scope = "area"; sheet.issue = "" }
                    }
                    KeyButton {
                        objectName: "contextBox"
                        width: parent.unit; height: sheet.button
                        text: "Draw box"
                        enabled: sheet.host.contextReady && sheet.host.documentActions && sheet.paper.canSelect
                        pressScope: () => sheet.host.tapScope()
                        onClicked: {
                            const chat = sheet.host
                            chat.reviewOnly = true
                            chat.dismissContext()
                            chat.circle()
                            chat.needsSelection = true
                        }
                    }
                }
                KeyButton {
                    objectName: "contextCropImage"
                    visible: sheet.choosing && !sheet.exitOnly && sheet.scope !== "whole"
                    enabled: sheet.host.contextReady
                    width: parent.width; height: sheet.button
                    selected: sheet.image
                    text: "Crop image: " + (sheet.image ? "On · once" : "Off")
                    pressScope: () => sheet.scopeKey()
                    onClicked: {
                        const granting = !sheet.image
                        sheet.imageScope = granting ? sheet.paper.reviewSource(sheet.scope, true, sheet.host.inputScope()) : null
                        sheet.issue = granting && !sheet.image ? "Cannot map this area. Check the page and try again." : ""
                    }
                }
                Text {
                    objectName: "contextHint"
                    width: parent.width
                    visible: !!text
                    font.pixelSize: sheet.em
                    wrapMode: Text.Wrap
                    text: sheet.exitOnly ? sheet.host.contextHint :
                          sheet.xhr ? "Reading locally… Nothing sent to the provider." :
                          sheet.result ? (picture.status === Image.Error ? "Cannot display the image. Cancel and retry." : "") :
                          sheet.scope === "whole" ? "All saved text · up to 16 pages or chapters and 32 KiB. No handwriting, scans or separate annotations. Each page or chapter needs text. Draw box uses Circle; tap Review after drawing." :
                          (sheet.scope === "box" ? "The whole box, including corners. " : "Exposed area of this page. ") +
                          "PDF text and optional crop, no separate annotations. Notebook: pen strokes only with Crop image, no typed text."
                }
                Text {
                    width: parent.width
                    visible: sheet.choosing && !sheet.exitOnly
                    font.pixelSize: sheet.em
                    wrapMode: Text.Wrap
                    text: "Saved content may differ from the screen. The PDF text layer can contain invisible text. No OCR."
                }
                KeyButton {
                    objectName: "contextOrdinary"
                    width: parent.width; height: sheet.button
                    visible: sheet.choosing && sheet.host.reviewOnly
                    enabled: sheet.foreground && sheet.host.actionsAvailable
                    text: "Leave review · restore normal sharing"
                    pressScope: () => sheet.host.tapScope()
                    onClicked: {
                        if (!sheet.host.verifyDocument()) return
                        sheet.host.reviewOnly = false
                        sheet.host.dismissContext()
                    }
                }
                Image {
                    id: picture
                    objectName: "contextImage"
                    visible: !!sheet.result && sheet.image
                    source: sheet.result && sheet.image ? sheet.result.image : ""
                    cache: false
                    width: parent.width
                    height: visible && sourceSize.width > 0 ? Math.min(1536, Math.ceil(width * sourceSize.height / sourceSize.width)) : 0
                    fillMode: Image.PreserveAspectFit
                }
                Text {
                    id: plain
                    objectName: "contextText"
                    width: parent.width
                    visible: !!text
                    text: sheet.result ? sheet.result.text : ""
                    textFormat: Text.PlainText
                    wrapMode: Text.Wrap
                    font.pixelSize: sheet.em
                }
            }
        }
        Item {
            id: footer
            anchors.bottom: parent.bottom
            width: parent.width
            height: sheet.button
            readonly property int unit: Math.floor((width - sheet.gap) / 2)
            KeyButton {
                objectName: "contextCancel"
                width: footer.unit; height: parent.height
                text: "Cancel"
                pressScope: () => sheet.host.tapScope()
                onClicked: sheet.host.dismissContext()
            }
            KeyButton {
                objectName: "contextPreview"
                anchors.right: parent.right
                width: footer.unit; height: parent.height
                text: "Preview"
                selected: true
                visible: sheet.choosing
                enabled: sheet.host.contextReady
                pressScope: () => sheet.scopeKey()
                onClicked: sheet.load()
            }
            KeyButton {
                objectName: "contextSendOnce"
                anchors.right: parent.right
                width: footer.unit; height: parent.height
                text: sheet.host.preparing ? "Checking…" : "Send once"
                selected: true
                visible: !!sheet.result
                enabled: sheet.ready && sheet.host.contextReady
                pressScope: () => sheet.host.tapScope()
                onClicked: {
                    if (sheet.current()) sheet.host.confirmContext()
                    else sheet.invalidate()
                }
            }
        }
    }

    Item {
        id: surface
        objectName: "selectionSurface"
        width: page.exposedWidth
        height: page.exposedHeight
        clip: true
        enabled: page.active && (page.selecting || held)
        visible: enabled || page.hasSelection
        property bool mouseDown: false
        property int fingers: 0
        readonly property bool held: mouseDown || fingers > 0
        property int samples: 0
        property real leftEdge: 0
        property real topEdge: 0
        property real rightEdge: 0
        property real bottomEdge: 0
        property real lastX: 0
        property real lastY: 0

        function begin(p) {
            if (!page.selecting)
                return
            if (!page.sameSelectionFrame(page.snapshot())) {
                page.rejectSelection(page.changedSelection)
                return
            }
            samples = 0
            leftEdge = rightEdge = lastX = p.x
            topEdge = bottomEdge = lastY = p.y
            sample(p)
        }

        function sample(p) {
            if (!page.selecting)
                return
            if (!page.stableMapping()) {
                page.rejectSelection(page.changedSelection)
                return
            }
            const area = page.selectionFrame.area
            if (!page.finitePoint(p) || p.x < area.left || p.x > area.right || p.y < area.top || p.y > area.bottom) {
                page.rejectSelection("Keep the entire circle on the exposed page.")
                return
            }
            if (samples >= 4096) {
                page.rejectSelection("Draw a shorter circle.")
                return
            }
            leftEdge = Math.min(leftEdge, p.x)
            rightEdge = Math.max(rightEdge, p.x)
            topEdge = Math.min(topEdge, p.y)
            bottomEdge = Math.max(bottomEdge, p.y)
            // A short scene-graph trail gives immediate Marker feedback without
            // repainting a full-page Canvas. Only four extrema survive lift.
            const line = trace.itemAt(samples % trace.count)
            if (line) {
                const dx = p.x - lastX, dy = p.y - lastY
                line.width = Math.sqrt(dx * dx + dy * dy) + line.height
                line.x = (p.x + lastX - line.width) / 2
                line.y = (p.y + lastY - line.height) / 2
                line.rotation = Math.atan2(dy, dx) * 180 / Math.PI
                line.visible = true
            }
            lastX = p.x
            lastY = p.y
            ++samples
        }

        function end(p) {
            sample(p)
            if (!page.selecting)
                return
            const selected = page.cropSelection(page.snapshot())
            if (selected)
                page.selectionCrop = selected
            else
                page.rejectSelection("Circle a larger area without moving the page.")
        }

        function abort() {
            if (page.selecting)
                page.rejectSelection("Circle canceled. Use one pen or finger.")
        }

        Repeater {
            id: trace
            model: page.selecting ? 96 : 0
            Rectangle {
                visible: false
                color: "black"
                height: 5
                radius: 2
                border.color: "white"
            }
        }
        Rectangle {
            objectName: "selectionBox"
            visible: surface.samples > 0
            x: surface.leftEdge
            y: surface.topEdge
            width: surface.rightEdge - x
            height: surface.bottomEdge - y
            color: "transparent"
            border.color: "white"
            border.width: 5
            Rectangle {
                anchors.fill: parent
                anchors.margins: 1
                color: "transparent"
                border.width: 3
                border.color: "black"
            }
        }

        // xochitl delivers the Marker as mouse events. Also take real touch
        // contacts before the notebook can synthesize a pan, pinch or stroke.
        // Even an invalid path keeps the grab until the original contact ends.
        MouseArea {
            anchors.fill: parent
            acceptedButtons: Qt.AllButtons
            preventStealing: true
            onPressed: function(mouse) {
                surface.mouseDown = true
                if (mouse.button === Qt.LeftButton && surface.fingers === 0)
                    surface.begin(mouse)
                else
                    surface.abort()
            }
            onPositionChanged: function(mouse) { if (pressed) surface.sample(mouse) }
            onReleased: function(mouse) {
                surface.end(mouse)
                surface.mouseDown = false
            }
            onCanceled: { surface.mouseDown = false; surface.abort() }
            onWheel: function(wheel) { wheel.accepted = true }
        }
        MultiPointTouchArea {
            anchors.fill: parent
            mouseEnabled: false
            onGestureStarted: function(gesture) { gesture.grab() }
            onPressed: function(points) {
                surface.fingers += points.length
                if (surface.fingers === 1 && !surface.mouseDown)
                    surface.begin(points[0])
                else
                    surface.abort()
            }
            onUpdated: function(points) { if (points.length === 1) surface.sample(points[0]) }
            onReleased: function(points) {
                if (points.length === 1)
                    surface.end(points[0])
                surface.fingers = Math.max(0, surface.fingers - points.length)
            }
            onCanceled: { surface.fingers = 0; surface.abort() }
        }
    }

    Timer {
        id: deadline
        interval: page.viewPreview ? 90000 : 8000
        onTriggered: page.finish(page.pending, null, page.viewPreview
                                 ? "View confirmation expired. Nothing sent."
                                 : "Page capture timed out. Retry or use Tools + → Remove view.")
    }

    function cancel() {
        deadline.stop()
        const job = pending
        pending = null
        viewPreview = ""
        if (job && job.canvas)
            job.canvas.destroy()
        if (job && job.bounds)
            shot.discard(job)
    }

    function review(job, png) {
        if (!stillCurrent(job))
            return
        viewPreview = png
        deadline.restart()
    }

    function confirmView() {
        const job = pending
        if (job && job.bounds && viewPreview && stillCurrent(job))
            finish(job, {context: job.context, pageImage: viewPreview}, "")
    }

    function cancelView() {
        if (pending && pending.bounds)
            finish(pending, null, "View canceled. Nothing sent.")
    }

    function finish(job, fields, error) {
        if (!job || pending !== job)
            return
        cancel()
        job.callback(fields, error)
    }

    function stillCurrent(job, now = snapshot()) {
        if (pending !== job)
            return false
        if (now && now.capture && now.view === job.view && now.doc === job.doc && now.key === job.key
                && now.rawTitle === job.rawTitle && JSON.stringify(now.bounds) === JSON.stringify(job.bounds)
                && JSON.stringify(now.context) === JSON.stringify(job.context)
                && JSON.stringify(now.rect) === JSON.stringify(job.rect))
            return true
        finish(job, null, "Page or view changed. Check the notebook and retry.")
        return false
    }

    function prepare(includeImage, callback, access = null) {
        const job = snapshot()
        if (selectionContact || selectionFrame || (access && access.selection === true)) {
            // Never turn a stale selection or a lost grant into a wider read.
            if (!hasSelection || selectionContact || !access || access.selection !== true || access.library !== false || includeImage || pending) {
                callback(null, "Check the selection and its permissions. Nothing sent.")
                return
            }
            const crop = cropSelection(job)
            if (!crop || JSON.stringify(crop) !== JSON.stringify(selectionCrop)) {
                clearSelection()
                callback(null, changedSelection)
                return
            }
            const request = {id: documentId, selection: true, library: false,
                             images: access.images === true, region: crop.region, pageAspect: crop.pageAspect}
            if (selectionFrame.pageId)
                request.pageId = selectionFrame.pageId
            job.context.viewport = crop.viewport
            callback({context: job.context, documents: request}, "")
            return
        }
        const documents = documentRequest(job, access)
        function complete(fields, error) {
            if (fields && documents)
                fields.documents = documents
            callback(fields, error)
        }
        if (!includeImage) {
            complete(Object.keys(job.context).length ? {context: job.context} : {}, "")
            return
        }
        if (!rendererSupported) {
            callback(null, "View capture unavailable. Use Tools + → Remove view and retry.")
            return
        }
        if (pending || !job.capture) {
            callback(null, "Cannot capture this view. Retry or use Tools + → Remove view.")
            return
        }
        job.callback = complete
        pending = job
        deadline.restart()
        if (job.bounds) {
            shot.begin(job)
            return
        }
        if (!nativeCapture) {
            finish(job, null, captureError)
            return
        }
        try {
            if (job.view.grabToImage(function(result) {
                if (!page.stillCurrent(job))
                    return
                // Preserve the job's identity across the JS/QML boundary.
                if (result && result.url)
                    job.canvas = crop.createObject(page, {job: Qt.binding(() => job), grab: result})
                if (!job.canvas)
                    page.finish(job, null, page.captureError)
            }))
                return
        } catch (e) {
            // Some scene backends cannot grab a DeviceSceneView.
        }
        finish(job, null, captureError)
    }

    readonly property string captureError: "Cannot read the page. Retry or use Tools + → Remove view."
    // A short-lived invisible canvas keeps the source grab alive until the
    // crop is encoded, then releases both images. No temporary files.
    Component {
        id: crop
        Canvas {
            id: canvas
            required property var job
            required property var grab
            readonly property var owner: parent
            readonly property var rect: job.rect
            readonly property real factor: Math.min(1, Math.floor(1536 / Screen.devicePixelRatio)
                                                        / Math.max(rect.right - rect.left, rect.bottom - rect.top))
            width: Math.max(1, Math.floor((rect.right - rect.left) * factor))
            height: Math.max(1, Math.floor((rect.bottom - rect.top) * factor))
            visible: false
            property bool drawn: false

            Image {
                id: sourceImage
                source: canvas.grab.url
                visible: false
                onStatusChanged: {
                    if (status === Image.Ready)
                        canvas.requestPaint()
                    else if (status === Image.Error)
                        Qt.callLater(canvas.failed)
                }
            }
            function failed() {
                owner.finish(job, null, owner.captureError)
            }
            onAvailableChanged: if (available) requestPaint()
            onPaint: {
                if (drawn || sourceImage.status !== Image.Ready || !owner.stillCurrent(job))
                    return
                try {
                    const dx = sourceImage.sourceSize.width / rect.width
                    const dy = sourceImage.sourceSize.height / rect.height
                    // An edge can snap to a logical view pixel *before*
                    // rasterization. Round inward in both coordinate systems.
                    const left = Math.ceil(Math.ceil(rect.left) * dx)
                    const top = Math.ceil(Math.ceil(rect.top) * dy)
                    const w = Math.floor(Math.floor(rect.right) * dx) - left
                    const h = Math.floor(Math.floor(rect.bottom) * dy) - top
                    if (w > 0 && h > 0) {
                        const ctx = getContext("2d")
                        // Canvas encodes the backing store in device pixels,
                        // not logical units. Never round the source outwards.
                        const dpr = Screen.devicePixelRatio
                        ctx.drawImage(sourceImage, left, top, w, h, 0, 0,
                                      Math.round(width * dpr), Math.round(height * dpr))
                        drawn = true
                        Qt.callLater(encode)
                        return
                    }
                } catch (e) {
                    // Unsupported rendering backend.
                }
                failed()
            }
            function encode() {
                if (!owner.stillCurrent(job))
                    return
                const png = toDataURL("image/png")
                const prefix = "data:image/png;base64,"
                if (!png.startsWith(prefix + "iVBORw0KGgo")) {
                    failed()
                    return
                }
                const padding = png.endsWith("==") ? 2 : png.endsWith("=") ? 1 : 0
                if ((png.length - prefix.length) * 0.75 - padding > 4 * 1024 * 1024) {
                    owner.finish(job, null, "Page image too large. Zoom in or use Tools + → Remove view.")
                    return
                }
                if (owner.stillCurrent(job))
                    owner.finish(job, {context: job.context, pageImage: png}, "")
            }
        }
    }

    // Lightweight per-document Study mode (Quiz me & Flashcards). Strictly enforces
    // Document Access (Saved text ON) for generation; viewing & clearing saved decks stay local.
    component StudyPanel: Item {
        id: study
        objectName: "studyPanel"
        required property int em
        required property bool active
        required property string session
        required property string documentId
        required property string documentTitle
        required property int pageNumber
        required property int pageCount
        required property string pageId
        required property bool savedTextAllowed
        required property bool selectionLocked
        required property bool hasSelection
        required property var selectionPayload
        required property int generateTimeoutMs
        required property var makeRequest
        required property var checkOwner
        required property var readScope
        signal staleSession()

        property bool editing: false
        visible: editing
        property var deck: null
        property int cardIndex: 0
        property bool showAnswer: false
        property bool creating: false
        property string selectedScope: "page"
        property int cardCount: 5
        property var request: null
        property string action: ""
        property string error: ""
        property bool confirmClear: false
        property string ownerSession: ""
        property string ownerDoc: ""

        readonly property bool pending: request !== null
        readonly property bool hasDeck: !!deck && Array.isArray(deck.cards) && deck.cards.length > 0
        readonly property bool viewingDeck: hasDeck && !creating
        readonly property var currentCard: viewingDeck && cardIndex >= 0 && cardIndex < deck.cards.length ? deck.cards[cardIndex] : null
        readonly property string effectiveScope: selectionLocked ? "selection" : selectedScope
        readonly property bool canGenerate: active && !pending && savedTextAllowed && !!documentId && pageNumber > 0
                                            && (!selectionLocked || hasSelection)
        readonly property int gap: Math.max(4, Math.round(em * 0.5))
        readonly property int buttonHeight: Math.round(em * 2.25)
        readonly property var countChoices: [3, 5, 8, 12]

        function syncLayout() {
            studyHeader.forceLayout()
            genColumn.forceLayout()
            deckFooter.forceLayout()
        }

        function plain(text, maxLen = 1024) {
            return typeof text === "string" ? text.slice(0, maxLen)
                .replace(/[\x00-\x08\x0b-\x1f\x7f\u202a-\u202e\u2066-\u2069]/g, " ").trim() : ""
        }

        function validDeck(d) {
            if (d === null) return true
            if (!d || (d.mode !== "quiz" && d.mode !== "flashcards")
                    || !["page", "selection", "chapter"].includes(d.scope)
                    || !Number.isInteger(d.page) || d.page < 0 || d.page > 10000000
                    || typeof d.sourceLabel !== "string" || d.sourceLabel.length > 512
                    || !Number.isSafeInteger(d.updated) || d.updated < 0
                    || !Array.isArray(d.cards) || d.cards.length < 1 || d.cards.length > 12)
                return false
            return d.cards.every(c => !!c && typeof c.front === "string" && c.front.trim().length > 0 && c.front.length <= 512
                                      && typeof c.back === "string" && c.back.trim().length > 0 && c.back.length <= 1024)
        }

        function pressScope() {
            return [readScope ? readScope() : "", session, documentId, effectiveScope, cardCount,
                    cardIndex, showAnswer, creating, confirmClear, width, height].join(":")
        }

        function detach() {
            deadline.stop()
            const xhr = request
            request = null
            action = ""
            if (xhr && xhr.readyState !== XMLHttpRequest.DONE)
                xhr.abort()
        }

        function hide() {
            editing = false
            confirmClear = false
            creating = false
            error = ""
            if (pending)
                detach()
        }

        function reset() {
            detach()
            editing = false
            deck = null
            cardIndex = 0
            showAnswer = false
            creating = false
            selectedScope = "page"
            error = ""
            confirmClear = false
            ownerSession = ""
            ownerDoc = ""
        }

        function open() {
            if (!active || !documentId || !checkOwner())
                return
            editing = true
            error = ""
            confirmClear = false
            showAnswer = false
            creating = false
            selectedScope = selectionLocked ? "selection" : "page"
            post("load", {})
        }

        function generate(mode) {
            if (!canGenerate || !checkOwner() || (mode !== "quiz" && mode !== "flashcards"))
                return
            error = ""
            confirmClear = false
            const scope = effectiveScope
            const extra = {
                mode: mode,
                scope: scope,
                page: pageNumber,
                count: cardCount
            }
            if (pageCount > 0)
                extra.pages = pageCount
            if (pageId)
                extra.pageId = pageId
            if (scope === "selection") {
                const crop = selectionPayload ? selectionPayload() : null
                if (!crop || !crop.region || !crop.viewport || !crop.pageAspect) {
                    error = "Selection changed or unavailable. Circle the area again."
                    return
                }
                extra.region = crop.region
                extra.viewport = crop.viewport
                extra.pageAspect = crop.pageAspect
            }
            post("generate", extra)
        }

        function clearDeck() {
            if (!active || !documentId || pending || !hasDeck || !checkOwner())
                return
            error = ""
            if (!confirmClear) {
                confirmClear = true
                return
            }
            confirmClear = false
            post("clear", {})
        }

        function back() {
            if (pending) {
                detach()
                error = ""
                return
            }
            if (confirmClear) {
                confirmClear = false
                return
            }
            if (creating && hasDeck) {
                creating = false
                error = ""
                return
            }
            hide()
        }

        function post(op, extra) {
            if (!active || !session || !documentId || pending || !checkOwner())
                return
            const body = Object.assign({session: session, id: documentId, action: op}, extra || {})
            ownerSession = session
            ownerDoc = documentId
            action = op
            const xhr = makeRequest()
            request = xhr
            deadline.interval = op === "generate" ? Math.max(45000, generateTimeoutMs) : 5000
            deadline.restart()
            xhr.onreadystatechange = function() {
                if (xhr === request && xhr.readyState === XMLHttpRequest.DONE)
                    finish(op, xhr.status, xhr.responseText)
            }
            try {
                xhr.open("POST", "http://127.0.0.1:47831/v1/study")
                xhr.setRequestHeader("Content-Type", "application/json")
                xhr.setRequestHeader("X-InkBot-Study", "1")
                xhr.send(JSON.stringify(body))
            } catch (e) {
                finish(op, 0, "")
            }
        }

        function finish(op, status, text) {
            const expectedSession = ownerSession
            const expectedDoc = ownerDoc
            detach()
            if (!active || expectedSession !== session || expectedDoc !== documentId || !checkOwner())
                return
            if (status === 409) {
                reset()
                staleSession()
                return
            }
            let result = null
            if (status === 200) {
                try { result = JSON.parse(text) } catch (e) { /* invalid response */ }
            }
            if (op === "load" || op === "generate") {
                if (status === 200 && result && result.deck !== undefined && validDeck(result.deck)) {
                    deck = result.deck
                    cardIndex = 0
                    showAnswer = false
                    creating = false
                    confirmClear = false
                    error = ""
                    cardScroll.contentY = 0
                    return
                }
                if (op === "generate") {
                    error = status === 403 ? "Saved text is off. Turn on Saved text in Sharing › Document access to generate study cards." :
                            status === 422 ? "No readable saved text found for this scope. Save the page or pick another scope." :
                            status === 423 ? "Finish the active request before generating a study deck." :
                            "Could not generate study cards. Check the connection and try again."
                } else {
                    error = "Could not read saved study deck."
                }
                return
            }
            if (op === "clear") {
                if (status === 200 && result && result.ok === true) {
                    deck = null
                    cardIndex = 0
                    showAnswer = false
                    creating = false
                    confirmClear = false
                    error = ""
                    return
                }
                error = "Could not clear saved study deck."
            }
        }

        onActiveChanged: if (!active) reset()
        onSessionChanged: if (ownerSession && session !== ownerSession) reset()
        onDocumentIdChanged: if (ownerDoc && documentId !== ownerDoc) reset()
        onSelectionLockedChanged: if (selectionLocked) selectedScope = "selection"
        Component.onDestruction: detach()
        Timer {
            id: deadline
            interval: 5000
            onTriggered: if (study.pending) study.finish(study.action, 0, "")
        }

        Row {
            id: studyHeader
            width: parent.width
            spacing: study.gap
            Text {
                objectName: "studyTitle"
                width: parent.width - studyBackBtn.width - study.gap
                height: study.buttonHeight
                verticalAlignment: Text.AlignVCenter
                text: study.viewingDeck
                    ? (study.deck.mode === "quiz" ? "Quiz me" : "Flashcards") + " · " + (study.cardIndex + 1) + "/" + study.deck.cards.length
                    : "Study"
                textFormat: Text.PlainText
                elide: Text.ElideRight
                font.pixelSize: Math.round(study.em * 1.22)
                font.weight: Font.DemiBold
            }
            KeyButton {
                id: studyBackBtn
                objectName: "studyBack"
                width: Math.round(study.em * 4.5)
                height: study.buttonHeight
                text: study.pending ? "Cancel" : "Back"
                pressScope: () => study.pressScope()
                onClicked: study.back()
            }
        }

        // Deck view: calm high-contrast e-ink card surface + pinned navigation footer
        Item {
            visible: study.viewingDeck
            anchors.top: studyHeader.bottom
            anchors.topMargin: study.gap
            anchors.bottom: parent.bottom
            width: parent.width

            Text {
                id: deckSource
                objectName: "studySource"
                width: parent.width
                visible: !!text
                text: study.deck ? study.plain(study.deck.sourceLabel, 240) : ""
                textFormat: Text.PlainText
                elide: Text.ElideRight
                font.pixelSize: Math.round(study.em * 0.86)
                color: "#444444"
            }

            Text {
                id: deckError
                objectName: "studyDeckError"
                anchors.top: deckSource.visible ? deckSource.bottom : parent.top
                anchors.topMargin: deckSource.visible ? study.gap : 0
                visible: !!study.error
                width: parent.width
                text: study.error
                textFormat: Text.PlainText
                wrapMode: Text.Wrap
                font.pixelSize: Math.round(study.em * 0.9)
                font.weight: Font.DemiBold
            }

            Rectangle {
                id: cardBox
                objectName: "studyCard"
                anchors.top: deckError.visible ? deckError.bottom : deckSource.visible ? deckSource.bottom : parent.top
                anchors.topMargin: study.gap
                anchors.bottom: deckFooter.top
                anchors.bottomMargin: study.gap
                width: parent.width
                color: "white"
                border.width: Math.max(2, Math.round(study.em * 0.1))
                border.color: "black"
                radius: Math.round(study.em * 0.3)

                Flickable {
                    id: cardScroll
                    anchors.fill: parent
                    anchors.margins: Math.round(study.em * 0.8)
                    contentWidth: width
                    contentHeight: cardContent.height
                    clip: true
                    boundsBehavior: Flickable.StopAtBounds
                    flickableDirection: Flickable.VerticalFlick
                    Column {
                        id: cardContent
                        width: cardScroll.width
                        spacing: study.gap
                        Text {
                            width: parent.width
                            text: study.deck && study.deck.mode === "quiz" ? "QUESTION" : "FRONT"
                            textFormat: Text.PlainText
                            font.pixelSize: Math.round(study.em * 0.78)
                            font.weight: Font.DemiBold
                            font.letterSpacing: study.em * 0.06
                            color: "#444444"
                        }
                        Text {
                            objectName: "studyFront"
                            width: parent.width
                            text: study.currentCard ? study.plain(study.currentCard.front, 512) : ""
                            textFormat: Text.PlainText
                            wrapMode: Text.Wrap
                            font.pixelSize: Math.round(study.em * 1.12)
                            font.weight: Font.DemiBold
                        }
                        Rectangle {
                            visible: study.showAnswer
                            width: parent.width
                            height: Math.max(1, Math.round(study.em * 0.06))
                            color: "#888888"
                        }
                        Text {
                            visible: study.showAnswer
                            width: parent.width
                            text: study.deck && study.deck.mode === "quiz" ? "ANSWER" : "BACK"
                            textFormat: Text.PlainText
                            font.pixelSize: Math.round(study.em * 0.78)
                            font.weight: Font.DemiBold
                            font.letterSpacing: study.em * 0.06
                            color: "#444444"
                        }
                        Text {
                            objectName: "studyBackText"
                            visible: study.showAnswer
                            width: parent.width
                            text: study.currentCard ? study.plain(study.currentCard.back, 1024) : ""
                            textFormat: Text.PlainText
                            wrapMode: Text.Wrap
                            font.pixelSize: study.em
                        }
                    }
                }
            }

            Column {
                id: deckFooter
                anchors.bottom: parent.bottom
                width: parent.width
                spacing: study.gap
                Column {
                    visible: study.confirmClear
                    width: parent.width
                    spacing: study.gap
                    Text {
                        width: parent.width
                        text: "Clear this saved study deck from the tablet?"
                        textFormat: Text.PlainText
                        wrapMode: Text.Wrap
                        font.pixelSize: Math.round(study.em * 0.94)
                        font.weight: Font.DemiBold
                    }
                    Row {
                        width: parent.width
                        spacing: study.gap
                        KeyButton {
                            objectName: "studyClearCancel"
                            width: Math.floor((parent.width - study.gap) / 2)
                            height: study.buttonHeight
                            text: "Cancel"
                            enabled: !study.pending
                            pressScope: () => study.pressScope()
                            onClicked: study.confirmClear = false
                        }
                        KeyButton {
                            objectName: "studyClearConfirm"
                            width: parent.width - Math.floor((parent.width - study.gap) / 2) - study.gap
                            height: study.buttonHeight
                            selected: true
                            text: "Clear deck"
                            enabled: !study.pending
                            pressScope: () => study.pressScope()
                            onClicked: study.clearDeck()
                        }
                    }
                }
                Row {
                    visible: !study.confirmClear
                    width: parent.width
                    spacing: study.gap
                    readonly property int navW: Math.round(study.em * 4.5)
                    KeyButton {
                        objectName: "studyPrev"
                        width: parent.navW
                        height: study.buttonHeight
                        text: "Prev"
                        enabled: !study.pending && study.cardIndex > 0
                        pressScope: () => study.pressScope()
                        onClicked: {
                            study.cardIndex -= 1
                            study.showAnswer = false
                            cardScroll.contentY = 0
                        }
                    }
                    KeyButton {
                        objectName: "studyReveal"
                        width: parent.width - 2 * parent.navW - 2 * study.gap
                        height: study.buttonHeight
                        selected: !study.showAnswer
                        text: study.showAnswer ? "Hide answer" : "Show answer"
                        enabled: !study.pending && !!study.currentCard
                        pressScope: () => study.pressScope()
                        onClicked: study.showAnswer = !study.showAnswer
                    }
                    KeyButton {
                        objectName: "studyNext"
                        width: parent.navW
                        height: study.buttonHeight
                        text: "Next"
                        enabled: !study.pending && study.viewingDeck && study.cardIndex < study.deck.cards.length - 1
                        pressScope: () => study.pressScope()
                        onClicked: {
                            study.cardIndex += 1
                            study.showAnswer = false
                            cardScroll.contentY = 0
                        }
                    }
                }
                Row {
                    visible: !study.confirmClear
                    width: parent.width
                    spacing: study.gap
                    KeyButton {
                        objectName: "studyNew"
                        width: Math.floor((parent.width - study.gap) / 2)
                        height: study.buttonHeight
                        text: "New deck"
                        enabled: !study.pending
                        pressScope: () => study.pressScope()
                        onClicked: {
                            study.creating = true
                            study.error = ""
                            study.confirmClear = false
                        }
                    }
                    KeyButton {
                        objectName: "studyClear"
                        width: parent.width - Math.floor((parent.width - study.gap) / 2) - study.gap
                        height: study.buttonHeight
                        text: "Clear deck"
                        enabled: !study.pending && study.hasDeck
                        pressScope: () => study.pressScope()
                        onClicked: study.clearDeck()
                    }
                }
            }
        }

        // Generator view: scope, count, Document Access notice, Quiz me / Flashcards
        Flickable {
            visible: !study.viewingDeck
            anchors.top: studyHeader.bottom
            anchors.topMargin: study.gap
            anchors.bottom: parent.bottom
            width: parent.width
            contentWidth: width
            contentHeight: genColumn.height
            clip: true
            boundsBehavior: Flickable.StopAtBounds
            flickableDirection: Flickable.VerticalFlick

            Column {
                id: genColumn
                width: parent.width
                spacing: study.gap
                Text {
                    width: parent.width
                    visible: !!text
                    text: (study.documentTitle ? study.plain(study.documentTitle, 160) : "Current document") +
                          (study.pageNumber > 0 ? " · p. " + study.pageNumber + (study.pageCount > 0 ? "/" + study.pageCount : "") : "")
                    textFormat: Text.PlainText
                    elide: Text.ElideRight
                    font.pixelSize: study.em
                    font.weight: Font.DemiBold
                }
                Text {
                    objectName: "studyNotice"
                    width: parent.width
                    text: study.pending ? (study.action === "generate" ? "Generating study cards from saved text…" :
                                           study.action === "clear" ? "Clearing saved deck…" : "Loading saved deck…") :
                          study.error ? study.error :
                          !study.savedTextAllowed ? "Saved text is off. Turn on Saved text in Sharing › Document access to generate study cards." :
                          study.selectionLocked ? "Using your circled box only (saved text). Clear selection in Tools to study the full page." :
                          "Uses saved text only (no images, library search, Web, or chat history). Deck saves locally on this tablet."
                    textFormat: Text.PlainText
                    wrapMode: Text.Wrap
                    font.pixelSize: Math.round(study.em * 0.92)
                    font.weight: (study.error || !study.savedTextAllowed) ? Font.DemiBold : Font.Normal
                }
                Row {
                    visible: !study.selectionLocked && !study.pending
                    width: parent.width
                    spacing: study.gap
                    readonly property int count: study.hasSelection ? 3 : 2
                    readonly property int unit: Math.floor((width - (count - 1) * spacing) / count)
                    KeyButton {
                        objectName: "studyScopePage"
                        width: parent.unit
                        height: study.buttonHeight
                        text: "This page"
                        selected: study.selectedScope === "page"
                        enabled: study.savedTextAllowed && !study.pending
                        pressScope: () => study.pressScope()
                        onClicked: { study.selectedScope = "page"; study.error = "" }
                    }
                    KeyButton {
                        objectName: "studyScopeChapter"
                        width: parent.unit
                        height: study.buttonHeight
                        text: "Chapter"
                        selected: study.selectedScope === "chapter"
                        enabled: study.savedTextAllowed && !study.pending
                        pressScope: () => study.pressScope()
                        onClicked: { study.selectedScope = "chapter"; study.error = "" }
                    }
                    KeyButton {
                        objectName: "studyScopeSelection"
                        visible: study.hasSelection
                        width: parent.unit
                        height: study.buttonHeight
                        text: "Selection"
                        selected: study.selectedScope === "selection"
                        enabled: study.savedTextAllowed && !study.pending
                        pressScope: () => study.pressScope()
                        onClicked: { study.selectedScope = "selection"; study.error = "" }
                    }
                }
                Row {
                    id: countRow
                    visible: !study.pending
                    width: parent.width
                    spacing: study.gap
                    readonly property int countBtnW: Math.round(study.em * 2.9)
                    Text {
                        width: Math.max(0, countRow.width - 4 * (countRow.countBtnW + study.gap))
                        height: study.buttonHeight
                        verticalAlignment: Text.AlignVCenter
                        text: "Cards"
                        textFormat: Text.PlainText
                        font.pixelSize: Math.round(study.em * 0.94)
                        font.weight: Font.DemiBold
                    }
                    Repeater {
                        model: study.countChoices
                        delegate: KeyButton {
                            required property int modelData
                            objectName: "studyCount_" + modelData
                            width: countRow.countBtnW
                            height: study.buttonHeight
                            text: String(modelData)
                            selected: study.cardCount === modelData
                            enabled: study.savedTextAllowed && !study.pending
                            pressScope: () => study.pressScope()
                            onClicked: study.cardCount = modelData
                        }
                    }
                }
                Row {
                    width: parent.width
                    spacing: study.gap
                    KeyButton {
                        objectName: "studyQuiz"
                        width: Math.floor((parent.width - study.gap) / 2)
                        height: Math.round(study.em * 2.6)
                        selected: true
                        text: "Quiz me"
                        enabled: study.canGenerate
                        pressScope: () => study.pressScope()
                        onClicked: study.generate("quiz")
                    }
                    KeyButton {
                        objectName: "studyFlashcards"
                        width: parent.width - Math.floor((parent.width - study.gap) / 2) - study.gap
                        height: Math.round(study.em * 2.6)
                        selected: true
                        text: "Flashcards"
                        enabled: study.canGenerate
                        pressScope: () => study.pressScope()
                        onClicked: study.generate("flashcards")
                    }
                }
                KeyButton {
                    objectName: "studyReturnDeck"
                    visible: study.hasDeck && study.creating && !study.pending
                    width: parent.width
                    height: study.buttonHeight
                    text: "Back to saved deck"
                    pressScope: () => study.pressScope()
                    onClicked: { study.creating = false; study.error = "" }
                }
            }
        }
    }

    // Preview & save the latest assistant reply as a brand-new standalone PDF.
    // Never modifies any existing notebook or .rm file; requires explicit Preview + Save confirmation.
    component ExportPdfPanel: Item {
        id: pdf
        objectName: "exportPdfPanel"
        required property int em
        property bool wide: false
        required property bool active
        required property bool canCancel
        required property string session
        required property string sourceDocId
        required property var makeRequest
        required property var checkOwner
        required property var readScope
        signal staleSession()
        signal exported(string title, int pages, string folderLabel)

        property bool editing: false
        visible: editing
        property string replyText: ""
        property string questionText: ""
        property string titleText: ""
        property bool editingTitle: false
        property bool includeQuestion: false
        property string ticket: ""
        property string previewTitle: ""
        property int previewPages: 0
        property int previewBytes: 0
        property string previewFolder: ""
        property string previewText: ""
        property bool previewStale: false
        property var savedDoc: null
        property var request: null
        property string action: ""
        property string ownerSession: ""
        property string error: ""

        readonly property bool pending: request !== null
        readonly property bool hasValidPreview: !!ticket && !previewStale && previewPages > 0 && !savedDoc
        readonly property bool titleValid: titleText.length <= 120 && !/[\x00-\x1f\x7f]/.test(titleText)
        readonly property int gap: Math.max(4, Math.round(em * 0.5))
        readonly property int buttonHeight: Math.round(em * 2.25)
        readonly property int sideWidth: wide ? Math.min(Math.round(width * 0.44), Math.round(em * 28)) : width
        readonly property int kbdWidth: wide ? Math.min(Math.round(width * 0.56), Math.round(em * 34)) : width

        function syncLayout() {
            exportHeader.forceLayout()
            exportControlsCol.forceLayout()
            exportFooter.forceLayout()
        }

        function plain(text, maxLen = 256) {
            return typeof text === "string" ? text.slice(0, maxLen)
                .replace(/[\x00-\x09\x0b-\x1f\x7f\u202a-\u202e\u2066-\u2069]/g, " ").trim() : ""
        }

        function plainMultiline(text, maxLen = 65536) {
            return typeof text === "string" ? text.slice(0, maxLen)
                .replace(/[\x00-\x08\x0b-\x0c\x0e-\x1f\x7f\u202a-\u202e\u2066-\u2069]/g, "") : ""
        }

        function formatBytes(n) {
            if (!Number.isInteger(n) || n < 0) return ""
            return n < 1024 ? n + " B" : (n / 1024).toFixed(1) + " KiB"
        }

        function validTicket(v) {
            return typeof v === "string" && /^[0-9a-f]{64}$/.test(v)
        }

        function validUuid(v) {
            return typeof v === "string" && /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i.test(v)
        }

        function pressScope() {
            return [readScope ? readScope() : "", session, sourceDocId, editingTitle, includeQuestion,
                    hasValidPreview, !!savedDoc, width, height].join(":")
        }

        function detach() {
            deadline.stop()
            const xhr = request
            request = null
            action = ""
            if (xhr && xhr.readyState !== XMLHttpRequest.DONE)
                xhr.abort()
        }

        function discardTicket() {
            expiry.stop()
            const id = ticket
            const sid = ownerSession || session
            ticket = ""
            if (!validTicket(id) || !sid || !canCancel || session !== sid)
                return
            try {
                const xhr = makeRequest()
                xhr.open("POST", "http://127.0.0.1:47831/v1/export-pdf")
                xhr.setRequestHeader("Content-Type", "application/json")
                xhr.setRequestHeader("X-InkBot-Export", "1")
                xhr.send(JSON.stringify({session: sid, action: "cancel", ticket: id}))
            } catch (e) { /* A lost cancel never confirms a write. */ }
        }

        function invalidatePreview() {
            if (!ticket)
                return
            discardTicket()
            previewStale = true
            error = ""
        }

        function setTitle(next) {
            const cleaned = typeof next === "string" ? next.replace(/[\r\n]+/g, " ") : ""
            if (cleaned === titleText)
                return
            titleText = cleaned
            error = ""
            invalidatePreview()
        }

        function toggleIncludeQuestion() {
            if (pending || savedDoc || !questionText)
                return
            includeQuestion = !includeQuestion
            error = ""
            invalidatePreview()
        }

        function clearPreview() {
            expiry.stop()
            ticket = ""
            previewTitle = ""
            previewPages = 0
            previewBytes = 0
            previewFolder = ""
            previewText = ""
            previewStale = false
        }

        function hide() {
            detach()
            discardTicket()
            editing = false
            editingTitle = false
            savedDoc = null
            error = ""
            clearPreview()
        }

        function reset() {
            detach()
            discardTicket()
            editing = false
            editingTitle = false
            replyText = ""
            questionText = ""
            titleText = ""
            includeQuestion = false
            savedDoc = null
            error = ""
            ownerSession = ""
            clearPreview()
        }

        function open(reply, question) {
            if (!active || !session || !checkOwner())
                return
            const r = typeof reply === "string" ? reply.trim() : ""
            if (!r)
                return
            detach()
            discardTicket()
            replyText = r
            questionText = typeof question === "string" ? question.trim() : ""
            titleText = ""
            editingTitle = false
            includeQuestion = false
            savedDoc = null
            error = ""
            clearPreview()
            ownerSession = session
            editing = true
        }

        function requestPreview() {
            if (!active || !session || pending || savedDoc || !replyText || !titleValid || !checkOwner())
                return
            editingTitle = false
            error = ""
            ticket = ""
            expiry.stop()
            previewStale = false
            const body = {
                session: session,
                action: "preview",
                reply: replyText,
                includeQuestion: includeQuestion && !!questionText
            }
            const trimmed = titleText.trim()
            if (trimmed)
                body.title = trimmed
            if (includeQuestion && questionText)
                body.question = questionText
            if (sourceDocId)
                body.sourceDocId = sourceDocId
            post("preview", body)
        }

        function requestConfirm() {
            if (!active || !session || pending || !hasValidPreview || !titleValid || !checkOwner())
                return
            editingTitle = false
            error = ""
            const t = ticket
            ticket = ""
            expiry.stop()
            post("confirm", {session: session, action: "confirm", ticket: t})
        }

        function cancelAndClose() {
            if (action === "confirm")
                return
            if (savedDoc) {
                hide()
                return
            }
            if (pending)
                detach()
            if (validTicket(ticket) && active && session && ownerSession === session && checkOwner()) {
                const t = ticket
                ticket = ""
                expiry.stop()
                editingTitle = false
                error = ""
                post("cancel", {session: session, action: "cancel", ticket: t})
                return
            }
            hide()
        }

        function hardwareKey(event) {
            if (event.key === Qt.Key_Escape && !event.isAutoRepeat) {
                if (editingTitle)
                    editingTitle = false
                else
                    cancelAndClose()
                return
            }
            if (event.modifiers & (Qt.ControlModifier | Qt.MetaModifier))
                return
            if (editingTitle && titleKeyboard.item && !pending && !savedDoc) {
                if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter) {
                    editingTitle = false
                    return
                }
                titleKeyboard.item.hardwareKey(event)
            }
        }

        function post(op, body) {
            if (!active || !session || pending || !checkOwner())
                return
            ownerSession = session
            action = op
            const xhr = makeRequest()
            request = xhr
            deadline.interval = op === "cancel" ? 3000 : 12000
            deadline.restart()
            xhr.onreadystatechange = function() {
                if (xhr === request && xhr.readyState === XMLHttpRequest.DONE)
                    finish(op, xhr.status, xhr.responseText)
            }
            try {
                xhr.open("POST", "http://127.0.0.1:47831/v1/export-pdf")
                xhr.setRequestHeader("Content-Type", "application/json")
                xhr.setRequestHeader("X-InkBot-Export", "1")
                xhr.send(JSON.stringify(body))
            } catch (e) {
                finish(op, 0, "")
            }
        }

        function finish(op, status, text) {
            const expectedSession = ownerSession
            detach()
            if (op === "cancel") {
                if (status === 409 && active && expectedSession === session) {
                    reset()
                    staleSession()
                    return
                }
                hide()
                return
            }
            if (!active || expectedSession !== session || !checkOwner())
                return
            if (status === 409) {
                reset()
                staleSession()
                return
            }
            let result = null
            if (status === 200) {
                try { result = JSON.parse(text) } catch (e) { /* invalid response */ }
            }
            if (op === "preview") {
                if (status === 200 && result && validTicket(result.ticket)
                        && typeof result.title === "string" && result.title.trim().length > 0 && result.title.length <= 256
                        && Number.isInteger(result.pages) && result.pages >= 1 && result.pages <= 32
                        && Number.isInteger(result.byteSize) && result.byteSize >= 1 && result.byteSize <= 16777216
                        && typeof result.folderLabel === "string" && result.folderLabel.length <= 256
                        && typeof result.previewText === "string" && result.previewText.length <= 65536) {
                    ticket = result.ticket
                    previewTitle = plain(result.title, 160)
                    previewPages = result.pages
                    previewBytes = result.byteSize
                    previewFolder = plain(result.folderLabel, 120) || "My files"
                    previewText = plainMultiline(result.previewText, 65536)
                    previewStale = false
                    error = ""
                    previewScroll.contentY = 0
                    expiry.restart()
                    return
                }
                clearPreview()
                error = status === 413 ? "Reply is too large to save as PDF (max 32 pages)." :
                        status === 423 ? "Finish or cancel the active update before saving." :
                        status === 403 ? "PDF export is unavailable for this bridge." :
                        status === 400 ? "Check the title and reply, then try Preview again." :
                        "Could not build PDF preview. Check the local bridge."
                return
            }
            if (op === "confirm") {
                if (status === 200 && result && validUuid(result.docId)
                        && typeof result.title === "string" && result.title.trim().length > 0 && result.title.length <= 256
                        && Number.isInteger(result.pages) && result.pages >= 1 && result.pages <= 32
                        && Number.isInteger(result.byteSize) && result.byteSize >= 1 && result.byteSize <= 16777216
                        && typeof result.folderLabel === "string" && result.folderLabel.length <= 256) {
                    const cleanTitle = plain(result.title, 160)
                    const cleanFolder = plain(result.folderLabel, 120) || "My files"
                    clearPreview()
                    savedDoc = {
                        docId: result.docId,
                        title: cleanTitle,
                        pages: result.pages,
                        byteSize: result.byteSize,
                        folderLabel: cleanFolder
                    }
                    error = ""
                    exported(cleanTitle, result.pages, cleanFolder)
                    return
                }
                clearPreview()
                error = status === 410 ? "Preview expired or destination changed. Tap Preview again." :
                        status === 423 ? "Finish or cancel the active update before saving." :
                        status === 403 ? "PDF export is unavailable for this bridge." :
                        "Could not save the new PDF. Check free space and tap Preview again."
            }
        }

        onActiveChanged: if (!active) reset()
        onSessionChanged: if (ownerSession && session !== ownerSession) reset()
        Component.onDestruction: { detach(); discardTicket() }
        Timer {
            id: deadline
            interval: 12000
            onTriggered: if (pdf.pending) pdf.finish(pdf.action, 0, "")
        }
        Timer {
            id: expiry
            objectName: "exportExpiry"
            interval: 115000
            onTriggered: {
                if (pdf.ticket) {
                    pdf.discardTicket()
                    pdf.previewStale = true
                    pdf.error = "Preview expired. Tap Preview again."
                }
            }
        }

        Row {
            id: exportHeader
            width: parent.width
            spacing: pdf.gap
            Text {
                objectName: "exportTitle"
                width: parent.width - exportCancelBtn.width - pdf.gap
                height: pdf.buttonHeight
                verticalAlignment: Text.AlignVCenter
                text: pdf.savedDoc ? "Saved as PDF" : pdf.editingTitle ? "Edit PDF title" : "Save reply as PDF"
                textFormat: Text.PlainText
                elide: Text.ElideRight
                font.pixelSize: Math.round(pdf.em * 1.22)
                font.weight: Font.DemiBold
            }
            KeyButton {
                id: exportCancelBtn
                objectName: "exportCancel"
                width: Math.round(pdf.em * 5.2)
                height: pdf.buttonHeight
                text: pdf.savedDoc ? "Done" : "Cancel"
                enabled: pdf.action !== "confirm"
                pressScope: () => pdf.pressScope()
                onClicked: pdf.cancelAndClose()
            }
        }

        // Title editor mode: full-width or right-side TextKeyboard loaded strictly on demand.
        Item {
            visible: pdf.editingTitle && !pdf.savedDoc
            anchors.top: exportHeader.bottom
            anchors.topMargin: pdf.gap
            anchors.bottom: parent.bottom
            width: parent.width

            Column {
                id: titleEditorTools
                width: pdf.wide ? parent.width - pdf.kbdWidth - pdf.gap : parent.width
                spacing: pdf.gap
                Text {
                    width: parent.width
                    text: !pdf.titleValid ? "Title must be a single line up to 120 characters." :
                          "Leave blank to derive a title automatically. (" + pdf.titleText.length + "/120)"
                    textFormat: Text.PlainText
                    wrapMode: Text.Wrap
                    font.pixelSize: Math.round(pdf.em * 0.88)
                    font.weight: pdf.titleValid ? Font.Normal : Font.DemiBold
                    color: pdf.titleValid ? "#333333" : "black"
                }
                Row {
                    width: parent.width
                    spacing: pdf.gap
                    KeyButton {
                        objectName: "exportClearTitle"
                        width: Math.floor((parent.width - pdf.gap) / 2)
                        height: pdf.buttonHeight
                        text: "Clear"
                        enabled: !!pdf.titleText && !pdf.pending
                        pressScope: () => pdf.pressScope()
                        onClicked: {
                            pdf.setTitle("")
                            if (titleKeyboard.item) titleKeyboard.item.reset()
                        }
                    }
                    KeyButton {
                        objectName: "exportTitleDone"
                        width: parent.width - Math.floor((parent.width - pdf.gap) / 2) - pdf.gap
                        height: pdf.buttonHeight
                        selected: true
                        text: "Done"
                        enabled: pdf.titleValid
                        pressScope: () => pdf.pressScope()
                        onClicked: pdf.editingTitle = false
                    }
                }
            }

            Loader {
                id: titleKeyboard
                objectName: "exportTitleKeyboard"
                active: pdf.editing && pdf.editingTitle && !pdf.savedDoc
                width: pdf.kbdWidth
                height: item ? Math.min(item.implicitHeight, pdf.wide ? parent.height : Math.max(0, parent.height - titleEditorTools.height - pdf.gap)) : 0
                anchors.right: parent.right
                anchors.bottom: parent.bottom
                onLoaded: {
                    item.text = pdf.titleText
                    item.hardwareKey({key: Qt.Key_End})
                }
                sourceComponent: TextKeyboard {
                    em: pdf.em
                    placeholder: "PDF title (optional)…"
                    pressScope: () => pdf.pressScope()
                    onTextChanged: {
                        if (text.includes("\n")) {
                            const stripped = text.replace(/[\r\n]+/g, "")
                            text = stripped
                            pdf.setTitle(stripped)
                            pdf.editingTitle = false
                            return
                        }
                        pdf.setTitle(text)
                    }
                }
            }
        }

        // Saved confirmation view.
        Item {
            objectName: "exportSuccessBox"
            visible: !!pdf.savedDoc
            anchors.top: exportHeader.bottom
            anchors.topMargin: pdf.gap
            anchors.bottom: parent.bottom
            width: parent.width

            Rectangle {
                anchors.top: parent.top
                anchors.bottom: exportDoneBtn.top
                anchors.bottomMargin: pdf.gap
                width: parent.width
                color: "white"
                border.width: Math.max(2, Math.round(pdf.em * 0.1))
                border.color: "black"
                radius: Math.round(pdf.em * 0.3)

                Flickable {
                    anchors.fill: parent
                    anchors.margins: Math.round(pdf.em * 0.8)
                    contentWidth: width
                    contentHeight: successCol.height
                    clip: true
                    boundsBehavior: Flickable.StopAtBounds
                    flickableDirection: Flickable.VerticalFlick
                    Column {
                        id: successCol
                        width: parent.width
                        spacing: pdf.gap
                        Text {
                            width: parent.width
                            text: "New PDF saved"
                            textFormat: Text.PlainText
                            font.pixelSize: Math.round(pdf.em * 1.15)
                            font.weight: Font.DemiBold
                        }
                        Text {
                            objectName: "exportSuccessDetail"
                            width: parent.width
                            text: pdf.savedDoc ? (pdf.savedDoc.title + "\n"
                                  + pdf.savedDoc.pages + (pdf.savedDoc.pages === 1 ? " page" : " pages")
                                  + " · " + pdf.formatBytes(pdf.savedDoc.byteSize)
                                  + " · " + pdf.savedDoc.folderLabel) : ""
                            textFormat: Text.PlainText
                            wrapMode: Text.Wrap
                            font.pixelSize: pdf.em
                        }
                        Text {
                            width: parent.width
                            text: "Your current notebook was not modified. Open the new PDF from your reMarkable library."
                            textFormat: Text.PlainText
                            wrapMode: Text.Wrap
                            font.pixelSize: Math.round(pdf.em * 0.88)
                            color: "#333333"
                        }
                    }
                }
            }
            KeyButton {
                id: exportDoneBtn
                objectName: "exportDone"
                anchors.bottom: parent.bottom
                width: parent.width
                height: pdf.buttonHeight
                selected: true
                text: "Done"
                pressScope: () => pdf.pressScope()
                onClicked: pdf.hide()
            }
        }

        // Main preview & save workflow (splits side-by-side on wide bottom docks).
        Item {
            visible: !pdf.editingTitle && !pdf.savedDoc
            anchors.top: exportHeader.bottom
            anchors.topMargin: pdf.gap
            anchors.bottom: parent.bottom
            width: parent.width

            Column {
                id: exportControlsCol
                width: pdf.sideWidth
                spacing: pdf.gap
                Text {
                    objectName: "exportDisclosure"
                    width: parent.width
                    text: "Saves a new PDF document; never modifies your current notebook."
                    textFormat: Text.PlainText
                    wrapMode: Text.Wrap
                    font.pixelSize: Math.round(pdf.em * 0.86)
                    color: "#333333"
                }
                Row {
                    width: parent.width
                    spacing: pdf.gap
                    KeyButton {
                        objectName: "exportTitleDisplay"
                        width: parent.width - editTitleBtn.width - pdf.gap
                        height: pdf.buttonHeight
                        customLabel: true
                        enabled: !pdf.pending
                        pressScope: () => pdf.pressScope()
                        onClicked: pdf.editingTitle = true
                        Text {
                            anchors.fill: parent
                            anchors.leftMargin: Math.round(pdf.em * 0.45)
                            anchors.rightMargin: Math.round(pdf.em * 0.45)
                            verticalAlignment: Text.AlignVCenter
                            text: pdf.titleText.trim() ? pdf.plain(pdf.titleText, 120) :
                                  pdf.previewTitle ? pdf.previewTitle + " (auto)" : "Title: Auto from reply"
                            textFormat: Text.PlainText
                            elide: Text.ElideRight
                            font.pixelSize: Math.round(pdf.em * 0.94)
                            color: parent.pressed ? "white" : (pdf.titleText.trim() ? "black" : "#444444")
                        }
                    }
                    KeyButton {
                        id: editTitleBtn
                        objectName: "exportEditTitle"
                        width: Math.round(pdf.em * 5.6)
                        height: pdf.buttonHeight
                        text: "Edit title"
                        enabled: !pdf.pending
                        pressScope: () => pdf.pressScope()
                        onClicked: pdf.editingTitle = true
                    }
                }
                KeyButton {
                    objectName: "exportIncludeQuestion"
                    width: parent.width
                    height: pdf.buttonHeight
                    selected: pdf.includeQuestion
                    enabled: !pdf.pending && !!pdf.questionText
                    text: !pdf.questionText ? "Include question: Off (none)" :
                          pdf.includeQuestion ? "Include question: On" : "Include question: Off"
                    pressScope: () => pdf.pressScope()
                    onClicked: pdf.toggleIncludeQuestion()
                }
                Text {
                    objectName: "exportStatus"
                    visible: !!text
                    width: parent.width
                    text: pdf.pending ? (pdf.action === "preview" ? "Building PDF preview…" :
                                         pdf.action === "confirm" ? "Saving new PDF…" : "Canceling…") :
                          pdf.error ? pdf.error :
                          !pdf.titleValid ? "Title must be a single line up to 120 characters." :
                          pdf.previewStale ? "Settings changed. Tap Preview again before saving." : ""
                    textFormat: Text.PlainText
                    wrapMode: Text.Wrap
                    font.pixelSize: Math.round(pdf.em * 0.88)
                    font.weight: Font.DemiBold
                }
            }

            Rectangle {
                id: previewBox
                objectName: "exportPreviewBox"
                x: pdf.wide ? pdf.sideWidth + pdf.gap : 0
                y: pdf.wide ? 0 : exportControlsCol.height + pdf.gap
                width: pdf.wide ? parent.width - pdf.sideWidth - pdf.gap : parent.width
                height: Math.max(0, (pdf.wide ? parent.height : exportFooter.y - pdf.gap) - y)
                color: "white"
                border.width: Math.max(1, Math.round(pdf.em * 0.08))
                border.color: pdf.hasValidPreview ? "black" : "#888888"
                radius: Math.round(pdf.em * 0.28)

                Text {
                    id: previewMeta
                    objectName: "exportPreviewMeta"
                    anchors.top: parent.top
                    anchors.left: parent.left
                    anchors.right: parent.right
                    anchors.margins: Math.round(pdf.em * 0.55)
                    visible: pdf.previewPages > 0
                    text: pdf.previewPages > 0 ?
                          (pdf.previewTitle + " · " + pdf.previewPages + (pdf.previewPages === 1 ? " page" : " pages")
                           + " · " + pdf.formatBytes(pdf.previewBytes) + " · " + pdf.previewFolder
                           + (pdf.previewStale ? " (out of date)" : "")) : ""
                    textFormat: Text.PlainText
                    wrapMode: Text.Wrap
                    font.pixelSize: Math.round(pdf.em * 0.86)
                    font.weight: Font.DemiBold
                }
                Rectangle {
                    id: previewRule
                    visible: previewMeta.visible
                    anchors.top: previewMeta.bottom
                    anchors.topMargin: Math.round(pdf.em * 0.35)
                    anchors.left: parent.left
                    anchors.right: parent.right
                    height: 1
                    color: "#aaaaaa"
                }
                Flickable {
                    id: previewScroll
                    objectName: "exportPreviewScroll"
                    visible: pdf.previewPages > 0
                    anchors.top: previewRule.bottom
                    anchors.bottom: parent.bottom
                    anchors.left: parent.left
                    anchors.right: parent.right
                    anchors.margins: Math.round(pdf.em * 0.55)
                    contentWidth: width
                    contentHeight: previewBody.height
                    clip: true
                    boundsBehavior: Flickable.StopAtBounds
                    flickableDirection: Flickable.VerticalFlick
                    Text {
                        id: previewBody
                        objectName: "exportPreviewText"
                        width: previewScroll.width
                        text: pdf.previewText
                        textFormat: Text.PlainText
                        wrapMode: Text.Wrap
                        font.pixelSize: Math.round(pdf.em * 0.9)
                    }
                }
                Rectangle {
                    anchors.right: parent.right
                    anchors.rightMargin: Math.max(2, Math.round(pdf.em * 0.14))
                    width: Math.max(2, Math.round(pdf.em * 0.14))
                    height: Math.max(pdf.em, previewScroll.visibleArea.heightRatio * previewScroll.height)
                    y: previewScroll.y + previewScroll.visibleArea.yPosition * previewScroll.height
                    visible: previewScroll.visible && previewScroll.contentHeight > previewScroll.height
                    color: "#444444"
                }
                Text {
                    objectName: "exportPreviewHint"
                    visible: pdf.previewPages === 0
                    anchors.centerIn: parent
                    width: parent.width - 2 * pdf.gap
                    horizontalAlignment: Text.AlignHCenter
                    text: "Tap Preview to check page count, size, folder, and text before saving. Nothing is written until you tap Save new PDF."
                    textFormat: Text.PlainText
                    wrapMode: Text.Wrap
                    font.pixelSize: Math.round(pdf.em * 0.9)
                    color: "#444444"
                }
            }

            Row {
                id: exportFooter
                width: pdf.wide ? pdf.sideWidth : parent.width
                anchors.bottom: parent.bottom
                spacing: pdf.gap
                KeyButton {
                    objectName: "exportPreview"
                    width: Math.floor((parent.width - pdf.gap) / 2)
                    height: pdf.buttonHeight
                    selected: !pdf.hasValidPreview
                    text: "Preview"
                    enabled: pdf.active && !pdf.pending && !pdf.savedDoc && pdf.titleValid && !!pdf.replyText
                    pressScope: () => pdf.pressScope()
                    onClicked: pdf.requestPreview()
                }
                KeyButton {
                    objectName: "exportConfirm"
                    width: parent.width - Math.floor((parent.width - pdf.gap) / 2) - pdf.gap
                    height: pdf.buttonHeight
                    selected: pdf.hasValidPreview
                    text: "Save new PDF"
                    enabled: pdf.active && !pdf.pending && pdf.hasValidPreview && pdf.titleValid
                    pressScope: () => pdf.pressScope()
                    onClicked: pdf.requestConfirm()
                }
            }
        }
    }
}
