import QtQuick 2.15

// Optional tablet path. The local helper can verify rm-shot and reserve a
// private destination, but cannot trigger a capture. Only this QML client can.
Item {
    id: shot
    required property var page
    property var broker: null
    property int generation: 0
    property bool verified: false
    // No bottom calibration. Don't even probe the helper or load the broker
    // while switching docks, regardless of any still-visible side geometry.
    readonly property bool candidate: page.active && page.bottomDocked === false
                                      && !page.allowQtGrab && page.visible && foreground()
    readonly property bool available: candidate && verified && !!broker

    // Only the calibrated, unrotated portrait layout. These are rendered
    // pixels, not the emulator's scaled touch coordinates or document units.
    function foreground() {
        const win = Window.window
        return win && win.visible && win.active && win.x === 0 && win.y === 0
                && Qt.application.state === Qt.ApplicationActive
                && Screen.devicePixelRatio === 1 && Screen.orientation === Qt.PrimaryOrientation
                && win.width === 1404 && win.height === 1872
                && Screen.width === 1404 && Screen.height === 1872
    }

    function aligned(item, x, width) {
        if (!item || !item.visible || item.opacity !== 1 || item.Window.window !== Window.window
                || item.width !== width || item.height !== 1872)
            return false
        for (const dx of [0, width]) {
            for (const dy of [0, 1872]) {
                const p = item.mapToItem(null, dx, dy)
                if (p.x !== x + dx || p.y !== dy)
                    return false
            }
        }
        return true
    }

    function bounds(view, panel, rect) {
        if (!available || !foreground() || !rect || !aligned(view, 0, 1404)
                || !aligned(panel, 618, 786) || !aligned(panel.parent, 0, 1404))
            return null
        const left = Math.ceil(rect.left)
        const top = Math.ceil(rect.top)
        const right = Math.floor(rect.right)
        const bottom = Math.floor(rect.bottom)
        if (left !== 0 || top !== 0 || right !== 618 || bottom !== 1872)
            return null
        return {left: left, top: top, right: right, bottom: bottom}
    }

    // Never import an optional XOVI module in the main component. This is a
    // fixed source string: no server, broker or document input is evaluated.
    function loadBroker() {
        const component = 'import net.asivery.XoviMessageBroker 2.0\n'
            + 'XoviMessageBroker {\n'
            + '  listeningFor: ["screenshotComplete", "screenshotFailed"]\n'
            + '  signal delivered(string kind, string value)\n'
            + '  function onSignalReceived(kind, value) { delivered(kind, value) }\n'
            + '}'
        try {
            const instance = Qt.createQmlObject(component, shot)
            instance.delivered.connect(received)
            return instance
        } catch (e) {
            return null
        }
    }

    onCandidateChanged: {
        const serial = ++generation
        verified = false
        if (!candidate)
            return
        request("health", null, function(reply) {
            if (serial !== generation || !candidate || !reply || reply.ok !== true || reply.rmShot !== true)
                return
            if (!broker)
                broker = loadBroker()
            verified = !!broker
        })
    }

    function request(action, body, callback) {
        const xhr = new XMLHttpRequest()
        xhr.onreadystatechange = function() {
            if (xhr.readyState !== XMLHttpRequest.DONE)
                return
            let response = null
            if (xhr.status === 200) {
                try { response = JSON.parse(xhr.responseText) } catch (e) { /* invalid reply */ }
            }
            callback(response)
        }
        try {
            if (action === "health") {
                xhr.open("GET", "http://127.0.0.1:47831/health")
                xhr.send()
            } else {
                xhr.open("POST", "http://127.0.0.1:47831/v1/view/" + action)
                xhr.setRequestHeader("Content-Type", "application/json")
                xhr.send(JSON.stringify(body))
            }
        } catch (e) {
            callback(null)
        }
    }

    function discard(job) {
        if (job.token) {
            request("discard", {token: job.token}, function() {})
            job.token = ""
        }
    }

    function begin(job) {
        if (!available) {
            page.finish(job, null, page.captureError)
            return
        }
        request("reserve", job.bounds, function(reply) {
            if (!reply || typeof reply.token !== "string" || !/^[0-9a-f]{64}$/.test(reply.token)) {
                page.finish(job, null, page.captureError)
                return
            }
            job.token = reply.token
            if (!page.stillCurrent(job)) {
                discard(job)
                return
            }
            // The broker sees only the random destination, never the separate
            // capability. Do not accept commas, traversal, or missing bounds:
            // rm-shot treats incomplete crop arguments as a full screenshot.
            if (available && typeof reply.path === "string"
                    && /^\/run\/inkbot-view-[0-9a-f]{32}\/[0-9a-f]{32}\.png$/.test(reply.path)) {
                const b = job.bounds
                job.path = reply.path
                const args = [job.path, 0, 0, b.left, b.top, b.right, b.bottom].join(",")
                try {
                    if (broker.sendSimpleSignal("takeScreenshot", args) === "success")
                        return
                } catch (e) { /* unavailable broker */ }
            }
            page.finish(job, null, page.captureError)
        })
    }

    function received(kind, value) {
        const job = page.pending
        if (!job || !job.path || !job.token)
            return
        if (kind === "screenshotFailed") {
            page.finish(job, null, page.captureError)
            return
        }
        if (kind !== "screenshotComplete" || value !== job.path || !page.stillCurrent(job))
            return
        job.path = ""
        request("claim", {token: job.token}, function(reply) {
            if (!page.stillCurrent(job))
                return
            const png = reply && reply.pageImage
            if (typeof png !== "string" || png.length > 5592430
                    || !png.startsWith("data:image/png;base64,iVBORw0KGgo")) {
                page.finish(job, null, page.captureError)
                return
            }
            job.token = ""
            page.review(job, png)
        })
    }
}
