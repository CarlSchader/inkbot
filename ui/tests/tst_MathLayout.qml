// Geometry and actual offscreen rendering of short, passive assistant formulas.
import QtQuick 2.15
import QtTest 1.3
import ".."

Rectangle {
    id: surface
    width: 1100; height: 900
    color: "white"
    Transcript { id: thread; width: 720; height: 840; em: 24 }
    Item {
        id: frame
        width: surface.width * Screen.devicePixelRatio
        height: surface.height * Screen.devicePixelRatio
    }
    TestCase {
        name: "MathLayout"
        when: windowShown
        readonly property string matrix: "\\begin{bmatrix}1&2\\\\3&4\\end{bmatrix}"
        readonly property string derivation: "\\begin{aligned}f(x)&=a+b\\\\&=c\\end{aligned}"
        readonly property string choice: "\\begin{cases}-x & x<0\\\\x & \\text{otherwise}\\end{cases}"

        function init() {
            thread.messages = []
            thread.width = 720
            thread.em = 24
        }
        function token(layout, value) {
            const run = layout.runs.find(r => r.text.trim() === value)
            verify(!!run, "Missing " + value)
            return run
        }
        function display(source, width = 650) {
            const layout = thread.format("\\[" + source + "\\]", width)
            verify(!!layout, source)
            return layout
        }
        function test_answer() {
            const layout = display("\\boxed{x=\\sqrt[3]{\\frac{a}{b}}}")
            compare(layout.rules.filter(r => r.kind === "boxEdge").length, 4)
            compare(layout.rules.filter(r => r.kind === "radical").length, 4)
            const degree = token(layout, "3"), variable = token(layout, "x")
            verify(degree.y < variable.y && degree.size < variable.size && degree.x < token(layout, "a").x)
            verify(token(layout, "a").y < token(layout, "b").y)
        }
        function test_columns() {
            const m = display(matrix)
            compare(token(m, "1").x, token(m, "3").x)
            compare(token(m, "2").x, token(m, "4").x)
            compare(token(m, "1").y, token(m, "2").y)
            verify(token(m, "3").y > token(m, "1").y + thread.em)
            const eq = display(derivation).runs.filter(r => r.text.trim() === "=")
            compare(eq.length, 2)
            compare(eq[0].x, eq[1].x)
            verify(eq[1].y > eq[0].y)
            const c = display("f(x)=" + choice)
            verify(token(c, "otherwise").x > token(c, "−").x)
            verify(token(c, "otherwise").y > token(c, "0").y)
        }
        function test_supported_data() {
            const rows = []
            for (const env of ["matrix", "pmatrix", "bmatrix", "Bmatrix", "vmatrix", "Vmatrix", "smallmatrix"])
                rows.push({tag: env, source: matrix.replace(/bmatrix/g, env)})
            for (const env of ["align", "align*", "aligned", "split"])
                rows.push({tag: env, source: derivation.replace(/aligned/g, env)})
            for (const env of ["equation", "equation*", "gather", "gather*", "gathered"])
                rows.push({tag: env, source: "\\begin{" + env + "}x=y" + (env.startsWith("gather") ? "\\\\a=b" : "") + "\\end{" + env + "}"})
            return rows.concat([
                {tag: "indexed", source: "\\sqrt[n+1]{x_i^2}"},
                {tag: "array", source: "\\left\\{\\begin{array}{ll}x&x<0\\\\y&x\\ge0\\end{array}\\right."},
                {tag: "fence", source: "\\left\\langle \\frac{u}{v}, w\\right\\rangle"},
                {tag: "norm", source: "\\left\\Vert " + matrix + "\\right\\Vert"},
                {tag: "binomial", source: "\\binom{n}{k}"},
                {tag: "symbols", source: "\\operatorname{rank}(A)\\in\\mathbb{N}\\implies x\\ne0"},
                {tag: "accent", source: "\\hat{x}+\\vec{v}"},
                {tag: "nested", source: "\\boxed{" + matrix + "}"}
            ])
        }
        function test_supported(row) {
            const b = display(row.source)
            verify(b.runs.length > 0 && b.runs.length + b.rules.length <= 360)
            for (const r of b.runs) {
                verify(!/[\\{}&]/.test(r.text), r.text)
                verify(r.x >= 0 && r.x < 650 && r.y > 0 && r.y < b.height)
            }
            for (const r of b.rules) {
                const a = r.angle * Math.PI / 180
                verify(r.w > 0 && r.h > 0 && r.x >= -1 && r.y >= -1)
                verify(r.x + r.w * Math.cos(a) <= 651 && r.y + r.w * Math.sin(a) <= b.height + 1)
            }
        }
        function test_singleOperands() {
            for (const pair of [["\\frac12", "\\frac{1}{2}"], ["\\tfrac a{b}", "\\tfrac{a}{b}"],
                                ["\\sqrt[3]x", "\\sqrt[3]{x}"], ["\\vec u+\\hat v", "\\vec{u}+\\hat{v}"]]) {
                const expected = display(pair[1])
                compare(display(pair[0]), expected)
            }
        }
        function test_scriptsAndFunction() {
            thread.width = 320
            for (const px of [13, 18, 24]) {
                thread.em = px
                const body = "\\[f(x)=e^{x^2}+a_{i_j}\\]"
                thread.messages = [{role: "assistant", text: body}]
                const reply = findChild(thread, "assistantMessage")
                const runs = reply.children.filter(c => c.objectName === "replyRun")
                verify(runs.length > 6)
                const advance = thread.face("italic").advanceWidth("f") * runs[0].font.pixelSize / px
                verify(runs[1].x > runs[0].x + advance + 1, "Leave room for italic f")
                verify(runs.every(c => c.y >= -1 && c.y + c.contentHeight <= reply.height + 1))
                thread.messages = []
            }
        }
        function test_refuse_data() {
            const examples = ["\\boxed{}", "\\boxed{1", "\\sqrt[]{x}", "\\sqrt[2{x}", "\\sqrt[3]", "\\left(x", "x\\right)",
                "\\left\\wrong y\\right.", "\\begin{matrix}1&2\\\\3\\end{matrix}", "\\begin{matrix}x\\end{pmatrix}",
                "\\begin{equation}x&y\\end{equation}", "\\begin{cases}x&&y\\end{cases}", "\\begin{aligned}x&=y",
                "\\begin{array}{l|r}1&2\\end{array}", "\\begin{unknown}x\\end{unknown}", "\\text{\\input{x}}", "\\mathbb{notASymbol}",
                "\\operatorname{a_b}", "\\href{file:///never}{x}", "\\text{a$b}", "\\boxed{\\bad{x}}", "\\frac{a}{b}^2^3",
                "\\frac1", "\\frac1+2", "\\frac2\\beta", "\\sqrt%comment", "\\bar&x", "\\vec_1", "\\hat\\\\", "\\sqrt[3]\\displaystyle x",
                "\\begin{matrix}" + "1\\\\".repeat(8) + "2\\end{matrix}", "\\begin{matrix}1&2&3&4&5&6&7\\end{matrix}",
                "\\boxed{".repeat(10) + "x" + "}".repeat(10), "x".repeat(113), "\\text{" + "m".repeat(510) + "}"]
            return examples.map((source, i) => ({tag: "invalid-" + i, source}))
        }
        function test_refuse(row) {
            compare(thread.formula(row.source, 24, true), null)
            const raw = "\\[" + row.source + "\\]"
            const layout = thread.format("**Answer**\n" + raw + "\n\\[\\frac{a}{b}\\]", 600)
            verify(layout && layout.rules.some(r => r.kind === "fraction"))
            verify(layout.runs.map(r => r.text).join("").includes(raw), "Lost literal notation")
        }
        function test_pixels() {
            const original = "\\[\\boxed{" + matrix + "}\\]"
            thread.messages = [{role: "assistant", text: original}]
            const body = findChild(thread, "assistantMessage")
            tryVerify(() => !!findChild(body, "boxEdge") && !!findChild(body, "delimiter"), 400)
            for (const width of [720, 320, 480]) {
                thread.width = width
                wait(0)
                waitForRendering(thread, 60)
                const cap = grabImage(frame)
                for (const kind of ["boxEdge", "delimiter"]) {
                    const line = findChild(body, kind)
                    const p = line.mapToItem(surface, line.width / 2, line.height / 2)
                    const x = Math.round(p.x * cap.width / surface.width), y = Math.round(p.y * cap.height / surface.height)
                    let dark = false
                    for (let dx = -2; dx <= 2; ++dx)
                        for (let dy = -2; dy <= 2; ++dy)
                            if (cap.red(x + dx, y + dy) < 160) dark = true
                    verify(dark, "Not painted: " + kind)
                }
                compare(body.text, original)
                verify(body.children.filter(c => c.objectName === "replyRun").every(c => c.textFormat === Text.PlainText))
            }
        }
    }
}
