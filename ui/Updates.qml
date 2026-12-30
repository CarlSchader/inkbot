import QtQuick 2.15

// All release work belongs to the local bridge. This panel never gets page,
// conversation or account data, or follows links from the release notes.
Item {
    id: panel
    objectName: "updatePanel"
    required property int em
    required property var makeRequest
    required property bool active
    signal staleSession()
    signal recheck()
    property bool editing: false
    visible: editing

    property string version: ""
    property bool supported: false
    property bool demo: false
    property string session: ""
    property var info: null
    property var request: null
    property string action: ""
    property string failure: ""
    property bool saved: false
    property bool installing: false
    property bool recovery: false
    property bool resultOnly: false
    readonly property bool pending: request !== null
    readonly property string stateName: installing ? "installing" : failure ? "error" : info ? info.state : "idle"
    readonly property bool offered: stateName === "available"
    readonly property bool preparing: stateName === "downloading" || action === "download"
    readonly property bool ready: stateName === "ready"
    readonly property bool automatic: !!info && info.automatic === true && !demo
    readonly property bool notify: !!info && info.notify === true && automatic
    readonly property bool notice: ready || (offered && notify)
    readonly property bool settings: supported && !resultOnly && !preparing && !ready && !installing
    readonly property int gap: Math.round(em * 0.55)
    readonly property int buttonHeight: Math.round(em * 2.25)
    readonly property real half: (width - gap) / 2

    function validVersion(text) {
        return typeof text === "string" && /^(0|[1-9][0-9]{0,9})(\.(0|[1-9][0-9]{0,9})){2}$/.test(text)
                && text.split(".").every(part => Number(part) <= 4294967295)
    }

    function newer(latest) {
        if (!validVersion(latest))
            return false
        const a = latest.split("."), b = version.split(".")
        for (let i = 0; i < 3; i++) {
            if (a[i] !== b[i])
                return Number(a[i]) > Number(b[i])
        }
        return false
    }

    function plain(text, limit = 360) {
        return typeof text === "string" ? text.slice(0, limit)
            .replace(/[\x00-\x09\x0b-\x1f\x7f\u202a-\u202e\u2066-\u2069]/g, " ").trim() : ""
    }

    function detach() {
        deadline.stop()
        const xhr = request
        request = null
        action = ""
        if (xhr && xhr.readyState !== XMLHttpRequest.DONE)
            xhr.abort()
    }

    function reset() {
        detach()
        recoveryDelay.stop()
        editing = saved = installing = recovery = supported = resultOnly = false
        info = null
        session = version = failure = ""
    }

    // Only called after a non-submit health check has validated the provider
    // and session. A legacy bridge has no version/capability, not an error.
    function identify(health, opening, receipt = false) {
        if (installing) {
            if (health.updates === true && session === health.session && version === health.version)
                post("status")
            else
                unreachable()
            return
        }
        reset()
        if (!validVersion(health.version) || typeof health.updates !== "boolean")
            return
        resultOnly = editing = receipt
        version = health.version
        session = health.session
        supported = health.updates
        demo = health.demo
        if (supported)
            post(opening && !demo ? "open" : "status")
    }

    function back() {
        if (installing)
            return
        if (ready || preparing) {
            post("cancel")
            return
        }
        saved = editing = false
    }

    function waitForRestart() {
        info = null
        saved = recovery = false
        installing = editing = true
        recoveryDelay.restart()
    }

    function unreachable() {
        installing = supported = false
        info = null
        failure = "Could not confirm the restart. Check the InkBot bridge from your computer, then reopen InkBot."
    }

    function accept(result, operation) {
        const states = ["idle", "checking", "current", "available", "downloading", "ready", "installing", "error"]
        if (!result || result.current !== version || !states.includes(result.state)
                || typeof result.automatic !== "boolean" || typeof result.notify !== "boolean"
                || (["available", "downloading", "ready"].includes(result.state) && !newer(result.latest))
                || (result.state === "ready" && (typeof result.ticket !== "string" || !/^[0-9a-f]{32}$/.test(result.ticket))))
            return false
        if (resultOnly) {
            // After a bridge switch the previous conversation is locked. Keep
            // only the local outcome, never a ticket, offer or preference.
            failure = ""
            info = {state: "idle", lastResult: plain(result.lastResult)}
            return true
        }
        if (result.state === "installing") {
            waitForRestart()
            return true
        }
        // A check never approves installation; every new receipt starts with
        // the separate save-work confirmation unselected.
        saved = installing = false
        failure = ""
        info = result
        if (operation === "later" && result.state !== "error")
            editing = false
        return true
    }

    function finish(operation, status, text) {
        detach()
        if (status === 409) {
            reset()
            staleSession()
            return
        }
        let result = null
        try { result = JSON.parse(text) } catch (error) { /* no valid status */ }
        // The bridge may exit before its HTTP response arrives. Even an
        // acknowledged handoff is not proof of a successful installation.
        if (operation === "install" && (status === 200 || !status || status >= 500 || !result)) {
            waitForRestart()
            return
        }
        if (status === 200 && accept(result, operation))
            return
        if (operation === "status" && installing) {
            unreachable()
            return
        }
        saved = installing = false
        info = null
        failure = plain(result && result.error) || "Could not check update status. Close and reopen InkBot to try again."
    }

    function post(operation) {
        if (!active || !supported || !session || pending || ((installing || resultOnly) && operation !== "status"))
            return
        if (!editing && operation !== "open" && operation !== "status")
            return
        const body = {session: session, action: operation}
        if (operation === "download" || operation === "install") {
            if (operation === "download" ? !offered : !ready || !saved)
                return
            body.version = info.latest
            if (operation === "install") {
                body.ticket = info.ticket
                info = null
                saved = false
                installing = true
            }
        }
        const xhr = makeRequest()
        request = xhr
        action = operation
        deadline.restart()
        xhr.onreadystatechange = function() {
            if (xhr === request && xhr.readyState === XMLHttpRequest.DONE)
                finish(operation, xhr.status, xhr.responseText)
        }
        try {
            xhr.open("POST", "http://127.0.0.1:47831/v1/update")
            xhr.setRequestHeader("Content-Type", "application/json")
            xhr.send(JSON.stringify(body))
        } catch (error) {
            finish(operation, 0, "")
        }
    }

    function syncLayout() {
        top.forceLayout()
        description.forceLayout()
        footer.forceLayout()
    }

    onActiveChanged: if (!active) reset()
    Component.onDestruction: detach()
    Timer {
        id: deadline
        interval: panel.action === "install" ? 30000 : 5000
        onTriggered: if (panel.pending) panel.finish(panel.action, 0, "")
    }
    Timer {
        interval: 800
        repeat: true
        running: panel.active && (panel.stateName === "checking" || panel.stateName === "downloading")
        onTriggered: panel.post("status")
    }
    Timer {
        id: recoveryDelay
        interval: 30000
        onTriggered: panel.recovery = true
    }

    Column {
        id: top
        width: parent.width
        spacing: panel.gap
        Item {
            width: parent.width
            height: panel.buttonHeight
            Text {
                height: parent.height
                text: "Updates"
                verticalAlignment: Text.AlignVCenter
                font.pixelSize: Math.round(panel.em * 1.4)
                font.weight: Font.DemiBold
            }
            KeyButton {
                objectName: "updateBack"
                visible: !panel.installing && !panel.preparing && !panel.ready
                anchors.right: parent.right
                width: Math.round(panel.em * 4.5)
                height: parent.height
                text: "Back"
                onClicked: panel.back()
            }
        }
        Text {
            objectName: "updateVersion"
            width: parent.width
            text: "Installed: InkBot " + panel.version
            textFormat: Text.PlainText
            font.pixelSize: panel.em
            wrapMode: Text.Wrap
        }
        Row {
            visible: panel.settings
            spacing: panel.gap
            KeyButton {
                objectName: "updateAutomatic"
                width: panel.half
                height: panel.buttonHeight
                visible: !panel.demo
                enabled: !!panel.info && !panel.pending
                selected: panel.automatic
                text: !panel.info ? "Daily checks" : selected ? "Daily checks: On" : "Daily checks: Off"
                onClicked: panel.post(selected ? "disable" : "enable")
            }
            KeyButton {
                objectName: "updateCheck"
                width: panel.demo ? panel.width : panel.half
                height: panel.buttonHeight
                enabled: !panel.pending && panel.stateName !== "checking"
                text: "Check for updates"
                onClicked: panel.post("check")
            }
        }
        Text {
            visible: panel.settings
            width: parent.width
            text: panel.demo ? "The demo stays offline unless you ask to check GitHub or download an update." :
                  "Daily checks contact GitHub when you open InkBot, at most once every 24 hours. No automatic downloads."
            wrapMode: Text.WordWrap
            font.pixelSize: Math.round(panel.em * 0.87)
        }
        Rectangle {
            width: parent.width
            height: Math.max(1, Math.round(panel.em * 0.05))
            color: "#888888"
        }
    }

    Flickable {
        id: details
        objectName: "updateDetails"
        anchors.top: top.bottom
        anchors.bottom: footer.top
        anchors.topMargin: panel.gap
        anchors.bottomMargin: panel.gap
        width: parent.width
        clip: true
        contentHeight: description.height
        boundsBehavior: Flickable.StopAtBounds
        flickableDirection: Flickable.VerticalFlick
        Column {
            id: description
            width: details.width - panel.gap
            spacing: panel.gap
            Text {
                objectName: "updateStatus"
                width: parent.width
                wrapMode: Text.Wrap
                textFormat: Text.PlainText
                font.pixelSize: Math.round(panel.em * 1.14)
                font.weight: Font.DemiBold
                text: panel.installing ? "Restarting the notebook interface…" :
                      !panel.supported ? "In-app updates unavailable" :
                      panel.resultOnly ? "Update result" :
                      panel.preparing ? "Downloading and verifying…" :
                      panel.ready ? "InkBot " + panel.info.latest + " verified" :
                      panel.offered ? "InkBot " + panel.info.latest + " available" :
                      panel.stateName === "checking" ? "Checking GitHub…" :
                      panel.stateName === "current" ? "You’re up to date" :
                      panel.stateName === "error" ? "Update unavailable" : "Check when you’re ready"
            }
            Text {
                objectName: "updateMessage"
                width: parent.width
                visible: !!text
                wrapMode: Text.Wrap
                textFormat: Text.PlainText
                font.pixelSize: panel.em
                text: panel.installing ? "Please wait. Do not power off the tablet. If the interface doesn’t restart, use Check status when it appears." :
                      panel.failure ? panel.failure :
                      !panel.supported ? "In-app updates require a supported tablet set up with the official InkBot installer. For a managed installation, use your package manager." :
                      panel.resultOnly ? "The bridge changed. Start a new chat before sending another message." :
                      panel.ready ? "Save your work first. Installing restarts the notebook interface. Unsaved chats and drafts will be lost. Your provider settings stay on the tablet." :
                      panel.info && panel.info.message ? panel.plain(panel.info.message) :
                      panel.preparing ? "Checking the downloaded package against the release on GitHub." :
                      panel.stateName === "idle" ? "Use Check for updates to ask GitHub for the latest stable version of InkBot." : ""
            }
            Text {
                objectName: "updateLastResult"
                visible: !!text && !panel.ready
                width: parent.width
                wrapMode: Text.Wrap
                textFormat: Text.PlainText
                text: panel.info ? panel.plain(panel.info.lastResult) : ""
                font.pixelSize: Math.round(panel.em * 0.92)
                font.weight: Font.DemiBold
            }
            Text {
                objectName: "updateNotes"
                visible: !!text
                width: parent.width
                wrapMode: Text.Wrap
                textFormat: Text.PlainText
                text: panel.offered ? panel.plain(panel.info.notes, 2400) : ""
                font.pixelSize: panel.em
            }
        }
    }
    Rectangle {
        anchors.right: parent.right
        width: Math.max(2, Math.round(panel.em * 0.16))
        height: Math.max(panel.em, details.visibleArea.heightRatio * details.height)
        y: details.y + details.visibleArea.yPosition * details.height
        visible: details.contentHeight > details.height
        color: "#444444"
    }
    onStateNameChanged: {
        details.cancelFlick()
        details.contentY = 0
    }

    Column {
        id: footer
        anchors.bottom: parent.bottom
        width: parent.width
        spacing: panel.gap
        Text {
            visible: panel.offered && !panel.preparing
            width: parent.width
            wrapMode: Text.WordWrap
            font.pixelSize: Math.round(panel.em * 0.9)
            text: "Update now downloads and verifies the package" +
                  (panel.info && panel.info.bytes > 0 ? " (" + (panel.info.bytes / 1048576).toFixed(1) + " MiB)" : "") +
                  ". You’ll confirm before restarting."
        }
        Row {
            visible: panel.offered && !panel.preparing
            spacing: panel.gap
            KeyButton {
                objectName: "updateLater"
                width: panel.half
                height: panel.buttonHeight
                enabled: !panel.pending
                text: "Later"
                onClicked: panel.post("later")
            }
            KeyButton {
                objectName: "updateDownload"
                width: panel.half
                height: panel.buttonHeight
                enabled: !panel.pending
                selected: true
                text: "Update now"
                onClicked: panel.post("download")
            }
        }
        KeyButton {
            objectName: "updateSaved"
            visible: panel.ready
            width: parent.width
            height: panel.buttonHeight
            enabled: !panel.pending
            selected: panel.saved
            text: "I’ve saved my work"
            onClicked: panel.saved = !panel.saved
        }
        Row {
            visible: panel.ready || panel.preparing
            spacing: panel.gap
            KeyButton {
                objectName: "updateCancel"
                width: panel.ready ? panel.half : panel.width
                height: panel.buttonHeight
                enabled: !panel.pending
                text: "Cancel"
                onClicked: panel.post("cancel")
            }
            KeyButton {
                objectName: "updateInstall"
                visible: panel.ready
                width: panel.half
                height: panel.buttonHeight
                enabled: panel.saved && !panel.pending
                selected: true
                text: "Install & restart"
                onClicked: panel.post("install")
            }
        }
        KeyButton {
            objectName: "updateRecover"
            visible: (panel.installing && panel.recovery) || (panel.resultOnly && panel.supported)
            enabled: !panel.pending
            width: parent.width
            height: panel.buttonHeight
            text: "Check status"
            onClicked: {
                panel.recovery = false
                if (panel.resultOnly)
                    panel.post("status")
                else
                    panel.recheck()
            }
        }
    }
}
