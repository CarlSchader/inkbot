// Invoked only by TestUpdatePanel. Talk to the real bridge code with an
// injected check/download recorder, never to a user's listening InkBot.
import QtQuick 2.15
import QtTest 1.3
import "../ui"

Item {
    width: 1404
    height: 1872
    ChatOverlay { id: chat }

    TestCase {
        name: "UpdatePanel"
        when: windowShown
        property var panel

        function fixture(path = "") {
            const xhr = new XMLHttpRequest()
            xhr.open("GET", "http://127.0.0.1:47831/fixture" + path)
            xhr.send()
            tryVerify(() => xhr.readyState === XMLHttpRequest.DONE, 4000, "No test fixture")
            compare(xhr.status, path ? 204 : 200)
            return path ? null : JSON.parse(xhr.responseText)
        }

        function control(name) {
            const item = findChild(chat, name)
            verify(item && item.visible, name + " not visible")
            return item
        }

        function tap(name) {
            // QML Columns reposition the action rows during the next polish.
            waitForRendering(chat, 150)
            const item = control(name)
            tryVerify(() => item.enabled, 1500, name + " not enabled")
            mouseClick(item)
        }

        function openUpdates() {
            compare(control("menuButton").text.includes("Update"), panel.notice)
            tap("menuButton")
            tryCompare(chat, "sheet", "menu")
            compare(control("updates").selected, panel.notice)
            tap("updates")
        }

        function expectState(state) {
            tryVerify(() => !panel.pending && panel.stateName === state, 5000, "Expected " + state)
        }

        function test_update() {
            const token = Qt.application.arguments.find(arg => /^fixture-[0-9a-f]{32}$/.test(arg))
            if (!token)
                skip("Run via TestUpdatePanel in the isolated Go integration suite")
            const setup = fixture()
            verify(setup.token === token, "The listening bridge is not the test fixture")
            panel = findChild(chat, "updatePanel")
            chat.opened = true
            tryVerify(() => !chat.checking && !!panel.version)
            if (setup.scenario === "managed") {
                openUpdates()
                verify(!panel.supported && !findChild(chat, "updateCheck").visible)
                verify(control("updateMessage").text.includes("package manager"))
                tap("updateBack")
                return
            }
            if (setup.scenario === "demo") {
                tryVerify(() => panel.info && !panel.pending)
                openUpdates()
                verify(!findChild(chat, "updateAutomatic").visible)
                compare(fixture().checks, 0, "Opening the demo must not check for releases")
                tap("updateCheck")
                expectState("error")
                verify(!control("updateMessage").text.includes("PRIVATE_FIXTURE_ERROR"))
                verify(!findChild(chat, "updateDownload").visible)
                return
            }
            compare(setup.scenario, "live")
            expectState("available")
            verify(panel.notice && !panel.editing)
            chat.draft = "Unsent draft"
            openUpdates()
            verify(!chat.canSend && panel.editing)
            verify(control("updateStatus").text.includes("9.8.7"))
            compare(control("updateNotes").textFormat, Text.PlainText)
            verify(control("updateNotes").text.includes("Synthetic release"))
            const previous = control("updateLastResult").text
            verify(previous.length > 0)
            tap("updateLater")
            tryVerify(() => !panel.editing && !panel.notice)
            compare(chat.draft, "Unsent draft")
            chat.opened = false
            chat.opened = true
            tryVerify(() => !chat.checking && panel.info && !panel.pending)
            verify(!panel.notice)
            openUpdates()
            compare(fixture().checks, 1, "The daily check must be cached")
            verify(control("updateAutomatic").selected)
            tap("updateAutomatic")
            tryVerify(() => !panel.pending && !panel.info.automatic)
            tap("updateCheck")
            expectState("available")
            compare(control("updateLastResult").text, previous)
            compare(fixture().checks, 2)
            compare(fixture().stages, 0, "Checking must not download")

            tap("updateDownload")
            expectState("downloading")
            fixture("/started") // cancellation reaches a blocked, in-flight worker
            tap("updateCancel")
            expectState("available")
            tap("updateDownload")
            expectState("ready")
            verify(!control("updateInstall").enabled)
            tap("updateSaved")
            verify(control("updateInstall").enabled)
            tap("updateCancel")
            expectState("available")
            compare(chat.draft, "Unsent draft")

            tap("updateDownload")
            expectState("ready")
            verify(!control("updateInstall").enabled, "A prior approval must not apply to a new receipt")
            tap("updateSaved")
            compare(fixture().installs, 0, "Saving work alone is not installation consent")
            tap("updateInstall")
            expectState("installing")
            verify(chat.busy && !chat.canSend && !findChild(chat, "updateInstall").visible)
            verify(panel.installing && control("updateStatus").text.length > 0)
        }
    }
}
