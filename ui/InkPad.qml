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
    readonly property int inkWidth: 1440
    readonly property int inkHeight: 720
    implicitHeight: width / 2
    clip: true

    function snapshot() {
        return {width: inkWidth, height: inkHeight, strokes: strokes}
    }

    function clear() {
        strokes = []
        pointCount = 0
        lineSteps = 0
        full = false
        paper.redraw()
    }

    function steps(a, b) {
        return Math.max(Math.abs(a[0] - b[0]), Math.abs(a[1] - b[1]))
    }

    function undo() {
        if (!strokes.length || writing)
            return
        const stroke = strokes.pop()
        for (let i = 1; i < stroke.length; i++)
            lineSteps -= steps(stroke[i - 1], stroke[i])
        pointCount -= stroke.length
        full = false
        paper.redraw()
    }

    function addPoint(position, start) {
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
        paper.requestPaint()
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

        function redraw() {
            lastStroke = 0
            lastPoint = 0
            requestPaint()
        }

        onAvailableChanged: redraw()
        onVisibleChanged: redraw()
        onWidthChanged: redraw()
        onHeightChanged: redraw()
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
        }
    }

    // xochitl delivers Marker positions as mouse events. Keep the grab
    // through release even if the pen crosses the edge of the pad.
    MouseArea {
        id: pen
        anchors.fill: parent
        enabled: !pad.preview
        preventStealing: true
        onPressed: function(mouse) { pad.addPoint(mouse, true) }
        onPositionChanged: function(mouse) { if (pressed) pad.addPoint(mouse, false) }
        onReleased: function(mouse) { pad.addPoint(mouse, false) }
    }
}
