import Testing
@testable import ESWCompilerLib

/// A template that no `@ESWTemplate` view names compiles as a function whose parameters its
/// `<%! %>` header declares. Without one, the names it uses can only be globals.
@Suite("Templates that no view names")
struct UnnamedTemplateTests {
    private func file(_ source: String, name: String = "monitors/show.live.hesw") throws -> String {
        try compileTemplateFiles([TemplateSource(name: name, source: source, sourceFile: "Views/\(name)")])[0].swift
    }

    @Test func aTemplateUsingNamesItDoesNotDeclareGetsAWarning() throws {
        let swift = try file("<h1>Monitor</h1>\n<p>{monitor.name}</p>\n<p>{status} {monitor.url}</p>")
        #expect(swift.contains("""
            #sourceLocation(file: "Views/monitors/show.live.hesw", line: 2)
            #warning("'monitors/show.live.hesw' uses 'monitor' and 'status', but no @ESWTemplate view names it and it has no <%! %> header, so it compiles as a function without parameters. Name it from a view with @ESWTemplate, or declare its inputs in a header such as <%! var monitor: Monitor %>.")
            #sourceLocation()
            """))
    }

    @Test(arguments: [
        // Inputs declared in a header, even an empty one for a template that uses globals.
        "<%! var monitor: Monitor %><p>{monitor.name}</p>",
        "<%! %><p>{appName}</p>",
        // Names the template binds itself, types, members and global functions.
        "<li :for={check in Monitor.recent} :key={check.id}>{format(check.date)} {check.items.map { item in item.name }}</li>",
        "<li :for={(index, name) in ESWStyles.names.enumerated()}>{index}: {name}</li>",
        "<.card :let={card}>{card.title}</.card>",
        "<% let total = 3 %><p>{total} {$0}</p>",
        "<p :if={true}>{nil ?? \"none\"} {self}</p>",
        // Text that is not Swift is left to the compiler.
        "<p>{monitor.}</p>",
    ])
    func aTemplateWithoutUndeclaredNamesGetsNoWarning(source: String) throws {
        #expect(!(try file(source)).contains("#warning"))
    }

    @Test func aTemplateThatAViewNamesGetsNoWarning() throws {
        let view = try #require(try TemplateView.discover(source: """
            @ESWTemplate("show.live.hesw") struct MonitorShowView { let monitor: Monitor }
            """, sourceFile: "MonitorShowView.swift").first)
        let swift = try compileTemplateFiles([TemplateSource(name: "monitors/show.live.hesw", source: "<p>{monitor.name}</p>",
                                                             sourceFile: "Views/monitors/show.live.hesw", view: view)])[0].swift
        #expect(!swift.contains("#warning"))
    }
}
