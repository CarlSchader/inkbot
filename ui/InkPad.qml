import QtQuick 2.15

// Use one coordinate system in both orientations and in transcript previews.
// The faint paper rules and hint are never part of the submitted strokes.
Item {
    id: pad
    objectName: preview ? "inkPreview" : "inkSurface"
    property var preview: null
    property var strokes: []
    property int pointCount: 0
    property int lineSteps: 0
    property bool full: false
    readonly property bool writing: pen.pressed
    // The tip stays visible through short lifts. Several strokes can share
    // one texture update without delaying input, Undo or a submitted snapshot.
    onWritingChanged: writing ? settle.stop() : settle.restart()
    Timer {
        id: settle
        interval: 80
        onTriggered: if (paper.visible && paper.archived < tip.serial) paper.requestPaint()
    }
    readonly property int inkWidth: 1440
    readonly property int inkHeight: 720
    implicitHeight: width / 2
    clip: true

    function snapshot() {
        return {width: inkWidth, height: inkHeight, strokes: strokes}
    }

    // Moving a draft out of the editor detaches the entire stroke array. No
    // in-progress edits can mutate a sent sketch, even across Stop / Retry.
    function saveDraft() {
        return {strokes: strokes, count: pointCount, steps: lineSteps, full: full}
    }

    function restoreDraft(saved) {
        strokes = saved ? saved.strokes : []
        pointCount = saved ? saved.count : 0
        lineSteps = saved ? saved.steps : 0
        full = !!saved && saved.full
        paper.redraw()
    }

    function restoreSnapshot(saved) {
        if (!saved || saved.width !== inkWidth || saved.height !== inkHeight
                || !Array.isArray(saved.strokes) || !saved.strokes.length || saved.strokes.length > 1024) {
            restoreDraft(null)
            return false
        }
        const copy = []
        let count = 0
        let totalSteps = 0
        for (let i = 0; i < saved.strokes.length; i++) {
            const line = saved.strokes[i]
            if (!Array.isArray(line) || !line.length || count + line.length > 16384) {
                restoreDraft(null)
                return false
            }
            const out = []
            for (let j = 0; j < line.length; j++) {
                const p = line[j]
                if (!Array.isArray(p) || p.length !== 2 || !Number.isInteger(p[0]) || !Number.isInteger(p[1])
                        || p[0] < 0 || p[0] > inkWidth || p[1] < 0 || p[1] > inkHeight) {
                    restoreDraft(null)
                    return false
                }
                if (j > 0) {
                    totalSteps += steps(line[j - 1], p)
                    if (totalSteps > 250000) {
                        restoreDraft(null)
                        return false
                    }
                }
                out.push([p[0], p[1]])
            }
            count += out.length
            copy.push(out)
        }
        restoreDraft({strokes: copy, count: count, steps: totalSteps,
                      full: count >= 16384 || copy.length >= 1024 || totalSteps >= 250000})
        return true
    }

    function clear() {
        restoreDraft(null)
    }

    function steps(a, b) {
        return Math.max(Math.abs(a[0] - b[0]), Math.abs(a[1] - b[1]))
    }

    function undo() {
        if (!strokes.length || writing)
            return
        const stroke = strokes.pop()
        let remaining = lineSteps
        for (let i = 1; i < stroke.length; i++)
            remaining -= steps(stroke[i - 1], stroke[i])
        lineSteps = remaining
        pointCount -= stroke.length
        full = false
        paper.redraw()
    }

    function addPoint(position, start, trace = false) {
        if (!enabled || preview || full || width <= 0 || height <= 0)
            return
        const next = [Math.round(Math.max(0, Math.min(1, position.x / width)) * inkWidth),
                      Math.round(Math.max(0, Math.min(1, position.y / height)) * inkHeight)]
        const stroke = start ? [] : strokes[strokes.length - 1]
        if (!stroke)
            return
        const distance = start ? 0 : steps(stroke[stroke.length - 1], next)
        if (!start && distance === 0)
            return
        if (pointCount >= 16384 || (start && strokes.length >= 1024)
                || lineSteps + distance > 250000) {
            full = true
            return
        }
        if (start)
            strokes.push(stroke)
        stroke.push(next)
        pointCount++
        lineSteps += distance
        if (trace) {
            // Publish the tip directly to the scene graph on the input event.
            // A deferred Canvas texture upload mustn't hold up this sample.
            tip.draw(start ? next : stroke[stroke.length - 2], next)
        } else {
            paper.requestPaint()
        }
    }

    Rectangle {
        anchors.fill: parent
        color: "white"
        border.width: Math.max(1, Math.round(width / 500))
        border.color: "#555555"
        radius: width / 80
    }
    Repeater {
        model: pad.preview ? 0 : 5
        Rectangle {
            required property int index
            x: pad.width * 0.025
            y: Math.round((index + 1) * pad.height / 6)
            width: pad.width * 0.95
            height: Math.max(1, Math.round(pad.width / 600))
            color: "#dddddd"
        }
    }
    Text {
        anchors.centerIn: parent
        visible: !pad.preview && !pad.pointCount
        font.pixelSize: Math.round(parent.width / 28)
        color: "#666666"
        text: "Write or sketch here"
    }

    Canvas {
        id: paper
        anchors.fill: parent
        property int lastStroke: 0
        property int lastPoint: 0
        property int archived: 0

        function redraw() {
            if (tip)
                tip.retire(tip.serial)
            lastStroke = 0
            lastPoint = 0
            if (visible && available && width > 0 && height > 0)
                requestPaint()
        }

        onAvailableChanged: if (available && visible) redraw()
        onVisibleChanged: if (visible) redraw()
        onWidthChanged: if (visible) redraw()
        onHeightChanged: if (visible) redraw()
        onPaint: {
            const ctx = getContext("2d")
            const lines = pad.preview ? pad.preview.strokes : pad.strokes
            if (!lastPoint) {
                ctx.reset()
                ctx.clearRect(0, 0, width, height)
            }
            ctx.setTransform(width / pad.inkWidth, 0, 0, height / pad.inkHeight, 0, 0)
            // Keep small transcript previews and isolated dots legible.
            ctx.lineWidth = Math.max(5, 2 * pad.inkWidth / width)
            ctx.lineJoin = "round"
            ctx.lineCap = "round"
            // Draw only the new segments during writing, not the whole page.
            for (let i = lastStroke; i < lines.length; i++) {
                const line = lines[i]
                const start = i === lastStroke ? Math.max(0, lastPoint - 1) : 0
                ctx.beginPath()
                if (line.length === 1) {
                    ctx.arc(line[0][0], line[0][1], ctx.lineWidth * 0.6, 0, Math.PI * 2)
                    ctx.fill()
                } else {
                    ctx.moveTo(line[start][0], line[start][1])
                    for (let j = start + 1; j < line.length; j++)
                        ctx.lineTo(line[j][0], line[j][1])
                    ctx.stroke()
                }
                lastStroke = i
                lastPoint = line.length
            }
            archived = tip.serial
        }
        onPainted: if (visible) tip.retire(archived)
    }

    // Updating a Canvas texture damages almost the entire pad on e-paper.
    // Publish only the new segment while moving and batch the Canvas archive
    // when idle or at half a ring, leaving space for in-flight samples.
    // Retire segments only when painted. No layer, per-point item allocation
    // or screen grab, even on a 16k-point stroke.
    Item {
        id: tip
        anchors.fill: parent
        property int serial: 0
        property int retired: 0

        function draw(a, b) {
            const line = segments.itemAt(serial % segments.count)
            if (!line)
                return
            const dx = (b[0] - a[0]) * width / pad.inkWidth
            const dy = (b[1] - a[1]) * height / pad.inkHeight
            line.width = Math.sqrt(dx * dx + dy * dy) + line.height
            line.x = a[0] * width / pad.inkWidth + (dx - line.width) / 2
            line.y = a[1] * height / pad.inkHeight + (dy - line.height) / 2
            line.rotation = Math.atan2(dy, dx) * 180 / Math.PI
            ++serial
            line.visible = true
            if (serial % (segments.count / 2) === 0)
                paper.requestPaint()
        }

        function retire(through) {
            // Each sample uses the next slot. Anything older than one ring
            // was already overwritten, not a slot we can hide on a late paint.
            const count = segments.count
            for (let i = Math.max(retired, serial - count); i < through; i++) {
                const line = segments.itemAt(i % count)
                if (line) line.visible = false
            }
            retired = Math.max(retired, through)
        }
        Repeater {
            id: segments
            model: pad.preview ? 0 : 96
            Rectangle {
                visible: false
                height: Math.max(2, pad.width * 5 / pad.inkWidth)
                radius: height / 2
                color: "black"
            }
        }
    }

    // A rotation can change the surface under a held Marker. Keep the
    // accepted samples and the grab, but don't join two coordinate spaces.
    function interrupt() {
        pen.tracing = false
    }

    // xochitl delivers Marker positions as mouse events. Keep the grab
    // through release even if the pen crosses the edge of the pad.
    MouseArea {
        id: pen
        anchors.fill: parent
        enabled: !pad.preview
        preventStealing: true
        property bool tracing: false
        // pressedChanged follows pressed, so explicitly trace the initial dot.
        onPressed: function(mouse) {
            tracing = true
            pad.addPoint(mouse, true, true)
        }
        onPositionChanged: function(mouse) { if (pressed && tracing) pad.addPoint(mouse, false, true) }
        onReleased: function(mouse) {
            if (tracing) pad.addPoint(mouse, false, true)
            tracing = false
        }
        onCanceled: tracing = false
    }
}
