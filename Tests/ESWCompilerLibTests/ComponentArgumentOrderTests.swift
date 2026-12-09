import Testing
@testable import ESWCompilerLib

private func generate(_ template: String, _ sources: String...) throws -> String {
    try compile(source: template, filename: "test.hesw", sourceFile: "test.hesw", emitSourceLocations: false,
                components: ComponentSignatures(sources: sources))
}

/// Strips formatting so multi-line slot calls can be compared as argument sequences.
private func compact(_ swift: String) -> String {
    swift.split(separator: "\n").map { $0.drop(while: \.isWhitespace) }.joined(separator: " ")
}

@Suite("Component argument order")
struct ComponentArgumentOrderTests {
    let button = "struct Button { static func render(label: String, disabled: Bool = false) -> String { \"\" } }"

    @Test func shuffledAttributesFollowDeclarationOrder() throws {
        let output = try generate(#"<.button disabled label="x" />"#, button)
        #expect(output.contains(##"Button.render(label: #"x"#, disabled: true)"##))
    }

    @Test func slotsAndContentFollowDeclarationOrder() throws {
        let card = """
        enum UI {}
        extension UI {
            static func card(content: String = "", title: String, header: String = "", footer: String = "") -> String { "" }
        }
        """
        let template = #"<UI.card title="t"><:footer>F</:footer><:header>H</:header>Body</UI.card>"#
        let output = compact(try generate(template, card))
        let positions = ["content: {", "title: #\"t\"#,", "header: {", "footer: {"].map { output.firstRange(of: $0)!.lowerBound }
        #expect(positions == positions.sorted())
        #expect(output.contains("return _buf.finalize() }(), title:"))
        #expect(output.contains("footer: { var _buf = ESWBuffer() _buf.append(#\"F\"#) return _buf.finalize() }() ))"))
    }

    @Test func boundContentAndSlotArraysAreReordered() throws {
        let list = """
        struct Row { let name: String }
        struct List { static func render(content: (Row) -> String, item: [ESWSlot<ESWEmptySlotAttributes, Void>], rows: [Row]) -> String { "" } }
        """
        let template = "<.list rows={rows} :let={row}><:item :if={true}>i</:item>{row.name}</.list>"
        let output = compact(try generate(template, list))
        let positions = ["content: {", "item: ESW.slots {", "rows: rows"].map { output.firstRange(of: $0)!.lowerBound }
        #expect(positions == positions.sorted())
    }

    @Test func unknownOrAmbiguousCalleesKeepTemplateOrder() throws {
        let template = #"<.button disabled label="x" /><UI.card b="1" a="2" />"#
        let unchanged = try generate(template)
        #expect(unchanged.contains(##"Button.render(disabled: true, label: #"x"#)"##))
        let cases = [
            // Overloads with different labels.
            button + "\nextension Button { static func render(disabled: Bool, label: String, size: Int) -> String { \"\" } }",
            // A label the signature lacks.
            "struct Button { static func render(label: String) -> String { \"\" } }",
            // A nested Button can shadow the top-level one inside its outer type.
            button + "\nenum Outer { struct Button { static func render(label: String, disabled: Bool) -> String { \"\" } } }",
            // Repeated labels are ambiguous.
            "struct Button { static func render(label: String, disabled: Bool, label: Int) -> String { \"\" } }",
            // Different signatures in #if branches.
            "struct Button {\n#if DEBUG\nstatic func render(label: String, disabled: Bool) -> String { \"\" }\n#else\nstatic func render(label: String, disabled: Bool, x: Int = 0) -> String { \"\" }\n#endif\n}",
            // Instance methods, protocol requirements and local types are not components.
            "struct Button { func render(label: String, disabled: Bool) -> String { \"\" } }",
            "protocol Button { static func render(label: String, disabled: Bool) -> String }",
            "func f() { struct Button { static func render(label: String, disabled: Bool) -> String { \"\" } } }",
        ]
        for source in cases {
            #expect(try generate(template, source) == unchanged, "\(source)")
        }
    }

    @Test func extensionsGenericsNestedTypesAndConditionalCopies() throws {
        let sources = [
            "enum UI {}",
            "extension UI { static func table<Row>(rows: [Row], `class`: String = \"\", _ unused: Int = 0) -> String { \"\" } }",
            "enum Outer { struct Inner { static func make(b: Int, a: Int) -> String { \"\" } } }",
            "struct Button {\n#if DEBUG\nstatic func render(label: String, disabled: Bool) -> String { \"\" }\n#else\nstatic func render(label: String, disabled: Bool) -> String { \"\" }\n#endif\n}",
        ]
        let components = ComponentSignatures(sources: sources)
        func generate(_ template: String) throws -> String {
            try compile(source: template, filename: "t.hesw", sourceFile: "t.hesw", emitSourceLocations: false, components: components)
        }
        #expect(try generate(#"<UI.table class="c" rows={[1]} />"#).contains(##"UI.table(rows: [1], class: #"c"#)"##))
        #expect(try generate("<Outer.Inner.make a={1} b={2} />").contains("Outer.Inner.make(b: 2, a: 1)"))
        #expect(try generate(#"<.button disabled label="x" />"#).contains(##"Button.render(label: #"x"#, disabled: true)"##))
    }

    @Test func inlineExpressionsKeepTemplateOrder() throws {
        let output = try compileExpression(source: #"<.button disabled label="x" />"#, syntax: .hesw)
        #expect(output.contains(##"Button.render(disabled: true, label: #"x"#)"##))
    }
}
