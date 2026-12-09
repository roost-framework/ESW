import ESW
import Testing

/// A parent render with literal HTML around one nested render.
private func parent(_ inner: ESWLiveRender) -> ESWLiveRender {
    var buffer = ESWLiveBuffer()
    buffer.append("<main>")
    buffer.appendUnsafe(inner)
    buffer.append("</main>")
    return buffer.finalize()
}

/// A render shaped like a component body: `<h2>{title}</h2><p>{text}</p>`.
private func card(_ title: String, _ text: String, tag: String = "h2") -> ESWLiveRender {
    var buffer = ESWLiveBuffer()
    buffer.append("<\(tag)>")
    buffer.appendEscaped(title)
    buffer.append("</\(tag)><p>")
    buffer.appendEscaped(text)
    buffer.append("</p>")
    return buffer.finalize()
}

@Suite("Live components")
struct LiveComponentTests {
    @Test func nestedRenderOccupiesOneSlot() {
        let render = parent(card("Title", "Text"))
        #expect(render.statics == ["<main>", "</main>"])
        #expect(render.dynamics == [""])
        #expect(render.keyed["0"]?.order == ["0"])
        #expect(render.html == "<main><h2>Title</h2><p>Text</p></main>")
    }

    @Test func innerChangeSendsOnlyThatValue() {
        let patch = parent(card("Title", "Text")).diff(to: parent(card("Title", "<new>")))
        #expect(patch.statics == nil)
        #expect(patch.dynamics.isEmpty)
        #expect(patch.keyed?["0"]?.order == nil)
        let row = patch.keyed?["0"]?.entries["0"]
        #expect(patch.keyed?["0"]?.entries.count == 1)
        #expect(row?.statics == nil)
        #expect(row?.dynamics == ["1": "&lt;new&gt;"])
        #expect(row?.keyed == nil)
    }

    @Test func differentInnerStaticsResendOnlyTheComponent() {
        let patch = parent(card("Title", "Text")).diff(to: parent(card("Title", "Text", tag: "h3")))
        #expect(patch.statics == nil)
        #expect(patch.dynamics.isEmpty)
        #expect(patch.keyed?["0"]?.entries["0"]?.statics == ["<h3>", "</h3><p>", "</p>"])
    }

    @Test func emptyRenderKeepsTheShape() {
        let empty = parent(.empty), filled = parent(card("Title", "Text"))
        #expect(empty.html == "<main></main>")
        #expect(empty.statics == filled.statics)
        #expect(empty.diff(to: filled).statics == nil)
        #expect(filled.diff(to: empty).statics == nil)
        let unchanged = empty.diff(to: parent(.empty))
        #expect(unchanged.statics == nil && unchanged.dynamics.isEmpty && unchanged.keyed == nil)
    }

    @Test func escapedOutputOfARenderNestsItToo() {
        var buffer = ESWLiveBuffer()
        buffer.appendEscaped(card("Title", "Text"))
        #expect(buffer.finalize() == {
            var expected = ESWLiveBuffer()
            expected.appendUnsafe(card("Title", "Text"))
            return expected.finalize()
        }())
    }

    @Test func stringBufferAppendsHTMLOnce() {
        var raw = ESWBuffer(), escaped = ESWBuffer()
        raw.appendUnsafe(card("<a & b>", "Text"))
        escaped.appendEscaped(card("<a & b>", "Text"))
        #expect(raw.finalize() == "<h2>&lt;a &amp; b&gt;</h2><p>Text</p>")
        #expect(escaped.finalize() == raw.finalize())
    }

    @Test func slotBuildsStringOrRender() {
        let string: String = ESW.slot { $0.append("x") }
        let render: ESWLiveRender = ESW.slot { $0.append("x") }
        let loose: Any = ESW.slot { $0.append("x") }
        let optional: String? = ESW.slot { $0.append("x") }
        #expect(string == "x")
        #expect(render.html == "x")
        #expect(loose is String)
        #expect(optional == "x")
    }

    @Test func positionalRowsPassThroughOnTheStringBuffer() {
        var buffer = ESWBuffer()
        buffer.appendKeyed { rows in
            for letter in ["a", "b"] { rows.append { $0.append(letter) } }
        }
        #expect(buffer.finalize() == "ab")
    }
}
