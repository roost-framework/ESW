import Testing
@testable import ESWCompilerLib

@Suite("HTML compiler diagnostics")
struct HTMLCompilerTests {
    @Test func rawTextRetainsEExEvaluation() throws {
        let output = try compileExpression(source: "<script>let x = {literal}; <%= value %></script><!-- <%= note %> -->", syntax: .hesw)
        #expect(output.contains("appendEscaped(value)"))
        #expect(output.contains("appendEscaped(note)"))
    }

    @Test func noCurlyInterpolationIsInheritedAndRemoved() throws {
        let output = try compileExpression(source: "<div phx-no-curly-interpolation><p title={title}>{client}</p><%= value %></div>", syntax: .hesw)
        #expect(!output.contains("phx-no-curly-interpolation"))
        #expect(!output.contains("appendEscaped(client)"))
        #expect(output.contains("appendEscaped(value)"))
        #expect(output.contains("ESW.attribute("))
    }

    @Test func qualifiedComponentsCallSwiftFunctions() throws {
        let output = try compileExpression(source: #"<UI.card title="Title"><:header>Header</:header>Body</UI.card>"#, syntax: .hesw)
        #expect(output.contains("UI.card("))
    }

    @Test func deferredRepeatedSlotsCompile() throws {
        let source = #"<.table rows={rows}><:column label="Name" :let={row}>{row.name}</:column><:column :for={label in labels} :if={!label.isEmpty} label={label} :let={row}>{row.id}</:column></.table>"#
        let output = try compile(source: source, filename: "page.hesw", sourceFile: "page.hesw")
        #expect(output.contains("ESW.slots"))
    }

    @Test(arguments: [
        "<div><span></div>", "<p>", "</p>", "<div id='a' id='b'></div>",
        "<p title={}></p>", "<p title='oops></p>", "<p title=<%= name %>></p>",
        "<p :if='yes'></p>", "<div :unknown={true}></div>", "<!-- unterminated",
        "<p :key={id}></p>", "<p :for={item in items} :key='id'></p>",
        "<p :for={item in items} :key={}></p>", "<p :for={item in items} :key={item} :key={item}></p>",
        "<.card :key={id} />", "<.card :for={item in items} :key='id' />",
        "<.card><:header :for={item in items} :key={item}>Title</:header></.card>",
        "<.card><p></.card></p>", "<.card><:header><b></:header></b></.card>",
        "<p title='a'title='b'></p>",
        "<.card :let={row} />", "<.card><:header :let={row} /></.card>",
        "<.card><div><:header>Bad placement</:header></div></.card>",
        "<.card header='duplicate'><:header>Header</:header></.card>",
        "<.card content='duplicate'>Body</.card>",
        "<.card :let={row}><:header>No default content</:header></.card>",
        "<.card :let={row in rows}>Body</.card>",
        "<.card phx-no-curly-interpolation={true}>Body</.card>",
        "<.card><:header phx-no-curly-interpolation='true'>Body</:header></.card>",
    ])
    func rejectsMalformedHTML(_ source: String) {
        #expect(throws: (any Error).self) {
            try compile(source: source, filename: "page.hesw", sourceFile: "page.hesw")
        }
    }

    @Test func diagnosticIncludesOpeningAndClosingLocations() {
        do {
            _ = try compile(source: "<div>\n<span>\n</div>", filename: "page.hesw", sourceFile: "Views/page.hesw")
            Issue.record("Expected mismatched tag error")
        } catch let error as ESWHTMLDiagnostic {
            #expect(error.metadata.line == 3)
            #expect(error.metadata.column == 1)
            #expect(error.description.contains("Views/page.hesw:3:1: error:"))
            #expect(error.message.contains("line 2"))
            #expect(error.message.contains("</span>"))
        } catch { Issue.record("Unexpected error: \(error)") }
    }

    @Test func eswStillAllowsFragmentsAndLiteralBraces() throws {
        _ = try compile(source: "<div>{literal}", filename: "page.esw", sourceFile: "page.esw")
    }

    @Test func fullParameterTypesSurviveCodeGeneration() throws {
        let source = "<%!\nvar map: [String: Int] = [:]\nvar transform: (String) -> String = { $0 }\n%><%= transform(String(map.count)) %>"
        let generated = try compile(source: source, filename: "types.esw", sourceFile: "types.esw")
        #expect(generated.contains("map: [String: Int] = [:]"))
        #expect(generated.contains("transform: (String) -> String = { $0 }"))
    }

    @Test(arguments: ["<. />", "<.1invalid />", "<.card value={} />", "<.card x='a' x='b' />", "<.card x='a'y='b' />"])
    func rejectsMalformedComponents(_ source: String) {
        #expect(throws: ESWTokenizerError.self) {
            try compile(source: source, filename: "page.esw", sourceFile: "page.esw")
        }
    }

    @Test func componentCloseThrowsPublicDiagnosticType() {
        #expect(throws: ESWComponentError.unmatchedComponentClose(file: "page.esw", line: 1, column: 14)) {
            try compile(source: "<.a><.b></.b></.wrong>", filename: "page.esw", sourceFile: "page.esw")
        }
    }

    @Test func bracesAndTagDelimitersInSwiftComments() throws {
        let source = #"<.badge label={ /* } /* nested */ */ "}" } /><%= /* %> */ "%>" %>"#
        _ = try compile(source: source, filename: "page.esw", sourceFile: "page.esw")
    }

    @Test func escapedPathInSourceLocation() throws {
        let generated = try compile(source: "<%= name %>", filename: "page.esw", sourceFile: "a\"b\\c.esw")
        #expect(generated.contains(#"file: "a\"b\\c.esw""#))
    }
}

@Suite("HTML directives in live templates")
struct LiveDirectiveCompilerTests {
    static let source = #"<p :if={show}>{n}</p><li :for={item in items} :if={!item.isEmpty}>{item}</li><.card :for={item in items} title={item} /><.table><:col :for={c in cols}>{c}</:col></.table>"#

    @Test func stringModeKeepsPlainControlFlow() throws {
        let output = try compileExpression(source: Self.source, syntax: .hesw)
        #expect(!output.contains("appendKeyed"))
        #expect(output.contains("    if show {\n    _buf.append(#\"<p>\"#)"))
        #expect(output.contains("    for item in items {\n    if !item.isEmpty {\n    _buf.append(#\"<li>\"#)"))
        #expect(output.contains("    for item in items {\n    _buf.appendUnsafe(Card.render(title: item))\n    }"))
    }

    @Test func liveModeGivesEachDirectiveOneNestedSlot() throws {
        let output = try compileExpression(source: Self.source, syntax: .hesw, live: true)
        #expect(output.contains("_buf.appendKeyed { __esw_rows in\n    if show {\n    __esw_rows.append { _buf in"))
        #expect(output.contains("_buf.appendKeyed { __esw_rows in\n    for item in items {\n    if !item.isEmpty {\n    __esw_rows.append { _buf in"))
        #expect(output.contains("_buf.appendKeyed { __esw_rows in\n    for item in items {\n    __esw_rows.append { _buf in\n    _buf.appendUnsafe(Card.render(title: item))"))
        // Slot entries build arrays inside a string slot closure; they stay plain.
        #expect(output.contains("    for c in cols {\n            ESWSlot("))
    }

    @Test func liveFilesUseNestedSlots() throws {
        let output = try compile(source: "<%! var show: Bool %><p :if={show}>On</p>", filename: "page.live.hesw", sourceFile: "page.live.hesw")
        #expect(output.contains("__esw_rows.append { _buf in"))
    }
}

@Suite("Immediate slot code generation")
struct ImmediateSlotTests {
    /// The generated expression with each line trimmed and joined by one space.
    private func expression(_ source: String, live: Bool = false) throws -> String {
        try compileExpression(source: source, syntax: .hesw, live: live)
            .split(separator: "\n").map { $0.drop(while: \.isWhitespace) }.joined(separator: " ")
    }

    @Test func immediateSlotsUseESWSlot() throws {
        let output = try expression(#"<.card title="t"><:footer>F</:footer>Body</.card>"#)
        #expect(output.contains(##"footer: ESW.slot { _buf in _buf.append(#"F"#) },"##))
        #expect(output.contains(##"content: ESW.slot { _buf in _buf.append(#"Body"#) } ))"##))
        // Only the template's own buffer and its closing call remain.
        #expect(output.ranges(of: "ESWBuffer()").count == 1)
        #expect(output.ranges(of: "}()").count == 1)
    }

    @Test func liveSlotBodiesUseStableSlots() throws {
        let source = "<.card><p :if={show}>{n}</p></.card>"
        let live = try expression(source, live: true)
        #expect(live.contains("content: ESW.slot { _buf in _buf.appendKeyed { __esw_rows in if show { __esw_rows.append { _buf in"))
        let string = try expression(source)
        #expect(string.contains("content: ESW.slot { _buf in if show {"))
        #expect(!string.contains("appendKeyed"))
    }

    @Test func deferredSlotsKeepStringBuffers() throws {
        let source = #"<.form :let={f}><input name={f.name} /></.form><UI.table><:col label="A" :let={row}>{row}</:col></UI.table>"#
        let output = try expression(source, live: true)
        #expect(output.contains("content: { __esw_slot_value in let f = __esw_slot_value var _buf = ESWBuffer()"))
        #expect(output.contains(##"ESWSlot(attributes: .init(label: #"A"#)) { __esw_slot_value in let row = __esw_slot_value var _buf = ESWBuffer()"##))
        #expect(!output.contains("ESW.slot {"))
    }

    @Test func emptySlotBodyCompilesToAnEmptyClosure() throws {
        let output = try expression("<.card><:footer><%# note %></:footer></.card>")
        #expect(output.contains("footer: ESW.slot { _buf in } ))"))
    }
}
