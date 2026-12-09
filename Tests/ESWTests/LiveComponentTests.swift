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

/// A live component: its own values and its immediate slot content are diffed individually.
private struct Panel: ESWComponent {
    static func render(title: String, footer: ESWLiveRender = .empty, content: ESWLiveRender = .empty) -> ESWLiveRender {
        #live("<article><h2>{title}</h2>{content}<footer>{footer}</footer></article>")
    }
}

/// A component that returns a string, as components did before live components existed.
private struct Badge: ESWComponent {
    static func render(label: String, content: String = "") -> String {
        "<span>\(ESW.escape(label))\(content)</span>"
    }
}

/// Overloaded on its return type, as a component could already be before live components.
private enum DualTag {
    static func render(name: String) -> String { "<b>\(ESW.escape(name))</b>" }
    static func render(name: String) -> ESWLiveRender { #live("<i>{name}</i>") }
}

/// An optional slot spelled with `nil`, the other natural default besides `.empty`.
private struct Note: ESWComponent {
    static func render(title: String, footer: ESWLiveRender? = nil) -> ESWLiveRender {
        #live("<article>{title}<footer>{footer}</footer></article>")
    }
}

private struct Item {
    let id: Int
    let name: String
}

private func panelPage(_ title: String, _ count: Int) -> ESWLiveRender {
    #live("<main><.panel title={title}><p>{count}</p></.panel></main>")
}

private func nestingPage(_ show: Bool, _ items: [Item]) -> ESWLiveRender {
    #live("""
    <.panel :if={show} title="Shown" />
    <ul><li :for={item in items} :key={item.id}><.panel title={item.name}><:footer>{item.id}</:footer><.panel title="inner">{item.name}</.panel></.panel></li></ul>
    """)
}

/// The same template as `nestingPage`, through the string renderer.
private func nestingPageHTML(_ show: Bool, _ items: [Item]) -> String {
    #hesw("""
    <.panel :if={show} title="Shown" />
    <ul><li :for={item in items} :key={item.id}><.panel title={item.name}><:footer>{item.id}</:footer><.panel title="inner">{item.name}</.panel></.panel></li></ul>
    """)
}

@Suite("Live components")
struct LiveComponentTests {
    @Test func componentValueChangeIsIncremental() {
        let patch = panelPage("A", 1).diff(to: panelPage("<B>", 1))
        #expect(patch.statics == nil && patch.dynamics.isEmpty)
        let component = patch.keyed?["0"]?.entries["0"]
        #expect(component?.statics == nil)
        #expect(component?.dynamics == ["0": "&lt;B&gt;"])
        #expect(component?.keyed == nil)
    }

    @Test func slotContentChangeIsIncremental() {
        let patch = panelPage("A", 1).diff(to: panelPage("A", 2))
        let component = patch.keyed?["0"]?.entries["0"]
        #expect(patch.statics == nil && patch.dynamics.isEmpty)
        #expect(component?.statics == nil)
        #expect(component?.dynamics.isEmpty == true)
        // Slot 1 of the component is its default content; slot 2, the unchanged footer, is absent.
        #expect(component?.keyed?.keys.sorted() == ["1"])
        let content = component?.keyed?["1"]?.entries["0"]
        #expect(content?.statics == nil)
        #expect(content?.dynamics == ["0": "2"])
    }

    @Test func aBranchInsideSlotContentTogglesIncrementally() {
        func page(_ show: Bool) -> ESWLiveRender { #live(#"<.panel title="T"><em :if={show}>on</em></.panel>"#) }
        let patch = page(false).diff(to: page(true))
        let content = patch.keyed?["0"]?.entries["0"]?.keyed?["1"]?.entries["0"]
        #expect(patch.statics == nil)
        #expect(content?.statics == nil)
        #expect(content?.keyed?["0"]?.order == ["0"])
        #expect(page(true).html == "<article><h2>T</h2><em>on</em><footer></footer></article>")
        #expect(page(false).html == "<article><h2>T</h2><footer></footer></article>")
    }

    @Test func liveComponentNestsEverywhere() {
        let a = Item(id: 1, name: "<a & b>"), b = Item(id: 2, name: "B")
        let states: [(Bool, [Item])] = [
            (false, [a]), (true, [a]), (true, [a, b]), (true, [Item(id: 1, name: "A2"), b]), (false, [b]), (false, []),
        ]
        let renders = states.map { nestingPage($0.0, $0.1) }
        for (previous, next) in zip(renders, renders.dropFirst()) {
            #expect(previous.diff(to: next).statics == nil)
        }
        for (render, state) in zip(renders, states) {
            #expect(render.html == nestingPageHTML(state.0, state.1))
        }
        #expect(renders[0].html.contains("<article><h2>&lt;a &amp; b&gt;</h2><article><h2>inner</h2>&lt;a &amp; b&gt;<footer></footer></article><footer>1</footer></article>"))
    }

    @Test func omittedSlotsRenderNothing() {
        #expect(Panel.render(title: "x").html == "<article><h2>x</h2><footer></footer></article>")
    }

    @Test func aComponentOverloadedOnItsReturnTypeKeepsItsStringVersion() {
        let name = "<x>"
        #expect(#hesw("<p><.dual-tag name={name} /></p>") == "<p><b>&lt;x&gt;</b></p>")
        let live = #live("<p><.dual-tag name={name} /></p>")
        #expect(live.dynamics == ["<b>&lt;x&gt;</b>"])
        #expect(live.keyed.isEmpty)
    }

    @Test func optionalRendersNestOrRenderNothing() {
        func live(_ footer: ESWLiveRender?) -> ESWLiveRender { #live("<p>{footer}</p>") }
        func string(_ footer: ESWLiveRender?) -> String { #hesw("<p>{footer}</p>") }
        #expect(live(nil).html == "<p></p>")
        #expect(string(nil) == "<p></p>")
        #expect(live(card("a", "b")).html == "<p><h2>a</h2><p>b</p></p>")
        #expect(string(card("a", "b")) == "<p><h2>a</h2><p>b</p></p>")
        let patch = live(nil).diff(to: live(card("a", "b")))
        #expect(patch.statics == nil && patch.dynamics.isEmpty && patch.keyed?["0"] != nil)
        #expect(#live(#"<.note title="t"><:footer>F</:footer></.note>"#).html == "<article>t<footer>F</footer></article>")
        #expect(#hesw(#"<.note title="t" />"#) == "<article>t<footer></footer></article>")
        // A bare nil still means "no text", as before.
        #expect(#hesw("<p>{nil}</p>") == "<p></p>")
    }

    @Test func stringComponentsStayOpaqueAndUnchanged() {
        func page(_ label: String) -> ESWLiveRender { #live("<p><.badge label={label}>!</.badge></p>") }
        let render = page("<x>")
        #expect(render.dynamics == ["<span>&lt;x&gt;!</span>"])
        #expect(render.keyed.isEmpty)
        #expect(page("a").diff(to: page("b")).dynamics == ["0": "<span>b!</span>"])
    }

    @Test func stringComponentSlotsAcceptLiveDirectives() {
        func page(_ show: Bool) -> ESWLiveRender {
            #live(#"<.badge label="l"><i :if={show}>y</i><b :for={n in [1, 2]}>{n}</b></.badge>"#)
        }
        #expect(page(true).html == "<span>l<i>y</i><b>1</b><b>2</b></span>")
        #expect(page(false).html == "<span>l<b>1</b><b>2</b></span>")
    }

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
