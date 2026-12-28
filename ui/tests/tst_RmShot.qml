import QtQuick 2.15
import QtTest 1.3
import ".."

// No real bridge or plugin. Override only the platform boundaries in this fixture.
Item {
    width: 1404
    height: 1872
    Item { id: scene; anchors.fill: parent }
    Item {
        id: pane
        x: 618; width: 786; height: 1872
    }
    QtObject {
        id: controller
        property bool active: false
        property bool visible: true
        property bool allowQtGrab: false
        property bool bottomDocked: false
        property var pending: null
        property string captureError: "failed"
        function stillCurrent(job) {
            if (pending !== job)
                return false
            if (test.current)
                return true
            finish(job, null, "changed")
            return false
        }
        function finish(job, fields, error) {
            if (!job || job !== pending) return
            pending = null
            shot.discard(job)
            test.failure = error
        }
        function review(job, url) {
            if (job === pending)
                test.previews.push(url)
        }
    }
    QtObject {
        id: mockBroker
        function sendSimpleSignal(name, message) {
            test.signalsSent.push([name, message])
            return test.queueResult
        }
    }
    RmShot {
        id: shot
        page: controller
        function foreground() { return test.front }
        function loadBroker() { return mockBroker }
        function request(action, body, callback) {
            test.actions.push([action, body])
            if (action === "health") callback({ok: true, rmShot: test.enabledPlugin})
            if (action === "reserve") {
                if (test.defer) test.reply = callback
                else callback(test.slot)
            }
            if (action === "claim") callback({pageImage: test.image})
            if (action === "discard") callback({ok: true})
        }
    }
    // Exercise the real review/confirm code independently of the broker. A
    // synthetic snapshot can be invalidated between preview and confirmation.
    PageContext {
        id: review
        function snapshot() {
            return {context: {title: "Notebook"}, capture: test.current, bounds: test.bounds}
        }
    }
    TestCase {
        id: test
        name: "RmShot"
        when: windowShown
        readonly property string token: "a".repeat(64)
        readonly property string path: "/run/inkbot-view-" + "b".repeat(32) + "/" + "c".repeat(32) + ".png"
        readonly property var bounds: ({left: 0, top: 0, right: 618, bottom: 1872})
        property var slot
        property string image
        property var actions
        property var signalsSent
        property var previews
        property string failure
        property bool current: true
        property bool defer: false
        property bool front: true
        property bool enabledPlugin: true
        property var reply
        property string queueResult

        function init() {
            actions = []
            signalsSent = []
            previews = []
            slot = {token: token, path: path}
            image = "data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="
            current = true
            defer = false
            front = true
            enabledPlugin = true
            queueResult = "success"
            failure = ""
            controller.active = true
            compare(shot.available, true)
            compare(actions, [["health", null]])
            controller.pending = {bounds: bounds}
        }
        function cleanup() {
            review.cancel()
            controller.active = false
            controller.bottomDocked = false
            controller.pending = null
            pane.x = 618
            scene.rotation = 0
        }
        function test_confirmation_data() {
            return ["send", "cancel", "stale"].map(name => ({tag: name}))
        }
        function test_confirmation(row) {
            const job = review.snapshot()
            let calls = 0
            let sent = null
            job.callback = function(fields, error) {
                ++calls
                sent = fields
                failure = error
            }
            review.pending = job
            review.review(job, image)
            compare(calls, 0)
            compare(review.viewPreview, image)
            if (row.tag === "cancel") review.cancelView()
            if (row.tag === "stale") current = false
            review.confirmView()
            review.confirmView()
            compare(calls, 1)
            compare(review.viewPreview, "")
            compare(review.pending, null)
            if (row.tag === "send") {
                compare(sent, {context: {title: "Notebook"}, pageImage: image})
                compare(failure, "")
            } else {
                compare(sent, null)
                verify(failure.length > 0)
            }
        }
        function test_geometry() {
            compare(shot.bounds(scene, pane, bounds), bounds)
            pane.x++
            compare(shot.bounds(scene, pane, bounds), null)
            pane.x--
            scene.rotation = 180
            compare(shot.bounds(scene, pane, bounds), null)
            scene.rotation = 0
            front = false
            compare(shot.available, false)
            compare(shot.bounds(scene, pane, bounds), null)
            enabledPlugin = false
            front = true
            compare(shot.available, false)
            compare(signalsSent.length, 0)
        }
        function test_bottomNeverCalibrated() {
            // Dock state can change before the panel moves. Even the exact
            // old portrait bounds and a previously verified broker must fail.
            compare(shot.bounds(scene, pane, bounds), bounds)
            controller.bottomDocked = true
            verify(!shot.candidate && !shot.verified && !shot.available)
            compare(shot.bounds(scene, pane, bounds), null)
            controller.active = false
            controller.active = true
            shot.begin(controller.pending)
            compare(actions, [["health", null]], "No probe or reservation while opening at the bottom")
            compare(signalsSent.length, 0)
            controller.bottomDocked = false
            compare(actions, [["health", null], ["health", null]])
            compare(shot.bounds(scene, pane, bounds), bounds)
        }
        function test_matchOnce() {
            shot.begin(controller.pending)
            compare(signalsSent, [["takeScreenshot", path + ",0,0,0,0,618,1872"]])
            shot.received("screenshotComplete", path + "-other")
            compare(previews.length, 0)
            compare(actions, [["health", null], ["reserve", bounds]])
            shot.received("screenshotComplete", path)
            shot.received("screenshotComplete", path)
            compare(actions, [["health", null], ["reserve", bounds], ["claim", {token: token}]])
            compare(previews, [image])
            compare(controller.pending.token, "")
            compare(failure, "")
        }
        function test_rejectSlot_data() {
            return ["comma", "outside", "token"].map(name => ({tag: name}))
        }
        function test_rejectSlot(row) {
            if (row.tag === "comma") slot.path += ",1"
            if (row.tag === "outside") slot.path = "/run/../test.png"
            if (row.tag === "token") slot.token = "invalid"
            shot.begin(controller.pending)
            compare(signalsSent.length, 0)
            compare(failure, "failed")
            compare(actions.length, row.tag === "token" ? 2 : 3)
        }
        function test_dockDuringReservation() {
            defer = true
            shot.begin(controller.pending)
            controller.bottomDocked = true
            reply(slot)
            compare(signalsSent.length, 0)
            compare(actions, [["health", null], ["reserve", bounds], ["discard", {token: token}]])
        }
        function test_lateReservation() {
            defer = true
            shot.begin(controller.pending)
            controller.pending = null
            reply(slot)
            compare(signalsSent.length, 0)
            compare(actions[2], ["discard", {token: token}])
        }
        function test_failed_data() {
            return ["queue", "broadcast", "changed", "invalid"].map(name => ({tag: name}))
        }
        function test_failed(row) {
            if (row.tag === "queue") queueResult = "failed"
            if (row.tag === "invalid") image = "file:///never-read.png"
            shot.begin(controller.pending)
            if (row.tag === "changed") current = false
            if (row.tag === "broadcast") shot.received("screenshotFailed", "")
            shot.received("screenshotComplete", path)
            compare(previews.length, 0)
            compare(actions[actions.length - 1], ["discard", {token: token}])
            compare(failure, row.tag === "changed" ? "changed" : "failed")
        }
    }
}
