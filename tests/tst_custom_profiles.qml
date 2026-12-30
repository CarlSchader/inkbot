// Run via TestCustomProfilesPanel. Verifies named custom profiles, bounded
// timeout & max_tokens, non-sending /models test probe, switching, and delete.
import QtQuick 2.15
import QtTest 1.3
import "../ui"

Item {
    width: 1404
    height: 1872
    ChatOverlay { id: chat }
    TestCase {
        name: "CustomProfilesPanel"
        when: windowShown

        function control(name) {
            let item
            tryVerify(() => {
                item = findChild(chat, name)
                return item && item.visible && item.enabled
            }, 5000, name)
            return item
        }

        function tap(name) {
            const item = control(name)
            waitForRendering(chat, 60)
            mouseClick(item)
        }

        function openConnections() {
            tap("providerButton")
            verify(chat.showModel && !chat.composing)
            tap("connectionsButton")
            verify(!chat.showModel && !chat.composing)
        }

        function test_customProfilesAndProbe() {
            const token = Qt.application.arguments.find(s => /^custom-[0-9a-f]{32}$/.test(s))
            if (!token) skip("Run via TestCustomProfilesPanel")
            const xhr = new XMLHttpRequest()
            xhr.open("GET", "http://127.0.0.1:47831/fixture")
            xhr.send()
            tryVerify(() => xhr.readyState === XMLHttpRequest.DONE, 5000)
            verify(xhr.status === 200 && JSON.parse(xhr.responseText).token === token, "Not the expected custom fixture")

            chat.opened = true
            tryCompare(chat, "customProfilesSupported", true, 5000)
            compare(chat.provider, "demo")
            const panel = findChild(chat, "providerPanel")

            // Create named custom profile "spark" with timeout=300 and max_tokens=4096.
            openConnections()
            tap("connection_custom")
            tryCompare(panel, "step", "customs", 5000)
            tap("customAdd")
            tryCompare(panel, "step", "name")
            for (const c of "spark") panel.press(c)
            tap("connectionNext")
            tryCompare(panel, "step", "address", 5000)
            for (const c of "http://127.0.0.1:11434/v1") panel.press(c)
            tap("connectionNext")
            tryCompare(panel, "step", "model")
            for (const c of "qwen3-32b") panel.press(c)
            tap("connectionNext")
            tryCompare(panel, "step", "options")
            tap("connectionHTTP")
            tap("connectionTimeout")
            for (const c of "300") panel.press(c)
            tap("connectionNext")
            compare(panel.timeoutSeconds, 300)
            tap("connectionMaxTokens")
            for (const c of "4096") panel.press(c)
            tap("connectionNext")
            compare(panel.maxTokens, 4096)
            tap("connectionNext")
            tryCompare(panel, "step", "key")
            for (const c of "ok-key") panel.press(c)
            compare(findChild(chat, "connectionField").text, "••••••")
            tap("connectionNext")
            tryCompare(panel, "step", "saved", 5000)

            // Review profile, run non-sending Test connection, and Confirm with the same ticket!
            tap("connectionNext")
            tryCompare(panel, "step", "review", 5000)
            const reviewText = findChild(chat, "connectionInfo").text
            verify(reviewText.includes("Timeout: 300s") && reviewText.includes("Max tokens: 4096"))
            tap("connectionTest")
            tryVerify(() => findChild(chat, "connectionTestStatus").visible, 5000)
            const probeText = findChild(chat, "connectionTestStatus").text
            verify(probeText.includes("OK") && probeText.includes("2 models") && probeText.includes("model found"), probeText)
            compare(probeText.indexOf("2 models"), probeText.lastIndexOf("2 models"), "Probe banner duplicated model count: " + probeText)
            tap("connectionNext")
            tryCompare(chat, "provider", "custom", 5000)
            tryCompare(chat, "bridgeState", "ready", 5000)
            compare(chat.customName, "spark")
            compare(chat.chatTimeoutMs, 315000)

            // Inspect & test the active custom:spark preset from Customs without triggering 409!
            openConnections()
            tap("connection_custom")
            tryCompare(panel, "step", "customs", 5000)
            tap("customPreset_spark")
            tryCompare(panel, "step", "review", 2000)
            verify(!findChild(chat, "connectionNext").visible && !findChild(chat, "connectionDelete").visible)
            tap("connectionTest")
            tryVerify(() => findChild(chat, "connectionTestStatus").visible, 5000)
            verify(findChild(chat, "connectionTestStatus").text.includes("OK"))
            tap("connectionBack")
            tryCompare(panel, "step", "customs", 2000)
            tap("connectionBack")
            tryCompare(panel, "step", "pick", 2000)

            // Switch back to demo, then delete inactive custom:spark.
            tap("connection_demo")
            tryCompare(panel, "step", "review", 5000)
            tap("connectionNext")
            tryCompare(chat, "provider", "demo", 5000)
            tryCompare(chat, "bridgeState", "ready", 5000)

            openConnections()
            tap("connection_custom")
            tryCompare(panel, "step", "customs", 5000)
            tap("customPreset_spark")
            tryCompare(panel, "step", "review", 5000)
            tap("connectionDelete")
            tap("connectionDeleteConfirm")
            tryCompare(panel, "step", "customs", 5000)
            compare(panel.customPresets.length, 0)
            tap("connectionBack")
            tap("connectionBack")
            chat.opened = false
        }
    }
}
