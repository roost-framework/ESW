import Testing
@testable import ESWCompilerLib

@Suite("One generated file per template")
struct TemplateFilesTests {
    let users = TemplateSource(name: "users/index.hesw", source: "<p>Users</p>", sourceFile: "Views/users/index.hesw")
    let posts = TemplateSource(name: "posts/index.esw", source: "Posts", sourceFile: "Views/posts/index.esw")

    @Test func eachTemplateGetsItsOwnFileAndStylesGetOne() throws {
        let files = try compileTemplateFiles([users, posts])
        #expect(files.map(\.sourceFile) == ["Views/posts/index.esw", "Views/users/index.hesw", nil])
        #expect(files[0].swift.contains("func renderPostsIndex("))
        #expect(!files[0].swift.contains("renderUsersIndex"))
        #expect(files[1].swift.contains("func renderUsersIndex("))
        #expect(files[2].swift.contains("public enum ESWStyles {"))
        #expect(!files[0].swift.contains("ESWStyles"))
    }

    @Test func editingOneTemplateChangesOnlyItsFile() throws {
        let edited = TemplateSource(name: users.name, source: "<p>Everyone</p>", sourceFile: users.sourceFile)
        let before = try compileTemplateFiles([users, posts])
        let after = try compileTemplateFiles([edited, posts])
        #expect(zip(before, after).map { $0.swift == $1.swift } == [true, false, true])
    }

    /// In one shared file every template could use what any template imported.
    @Test func everyFileImportsWhatAnyTemplateImports() throws {
        let dated = TemplateSource(name: "dated.esw", source: "<%!\nimport Foundation\nvar date: Date\n%><%= date %>", sourceFile: "dated.esw")
        let files = try compileTemplateFiles([dated, posts])
        #expect(files.map(\.sourceFile) == ["dated.esw", "Views/posts/index.esw", nil])
        #expect(files[0].swift.ranges(of: "import Foundation").count == 1)
        #expect(files[1].swift.ranges(of: "import Foundation").count == 1)
        #expect(!files[2].swift.contains("import Foundation"))
    }

    /// Only `.live.hesw` is live: `.live` before another extension changes nothing.
    @Test func aLiveNameWithTheTextExtensionWarns() throws {
        let files = try compileTemplateFiles([
            TemplateSource(name: "monitors/show.live.esw", source: "<p><%= monitor %></p>", sourceFile: "Views/monitors/show.live.esw"),
            TemplateSource(name: "monitors/index.live.hesw", source: "<%! var count: Int %><p>{count}</p>", sourceFile: "Views/monitors/index.live.hesw"),
        ])
        #expect(files[1].swift.contains("""
            #sourceLocation(file: "Views/monitors/show.live.esw", line: 1)
            #warning("'monitors/show.live.esw' is a text template, so it renders a String: only .live.hesw templates are live. Rename it to show.live.hesw.")
            #sourceLocation()
            """))
        #expect(!files[0].swift.contains("#warning"))
    }

    @Test func collisionsAreRejectedBeforeAnyFileIsReturned() {
        #expect(throws: ESWTemplateError.self) {
            try compileTemplateFiles([
                TemplateSource(name: "user_card.esw", source: "", sourceFile: "user_card.esw"),
                TemplateSource(name: "user-card.hesw", source: "", sourceFile: "user-card.hesw"),
            ])
        }
    }

    @Test func repeatedBasenamesGetDistinctFileIDsWithoutChangingTheInputPaths() throws {
        let inputs = ["users/form.esw", "posts/form.esw", "posts+form.esw", "show.esw"].map {
            TemplateSource(name: $0 == "posts+form.esw" ? "extra.esw" : $0, source: "<%= 42 %>", sourceFile: "Views/" + $0)
        }
        let locations = locatingTemplates(inputs, directory: "/links/")
        #expect(locations.map(\.locationFile) == ["/links/users+form.esw", "/links/+posts+form.esw", nil, nil])
        let files = try compileTemplateFiles(locations)
        for template in locations {
            let file = try #require(files.first { $0.sourceFile == template.sourceFile })
            #expect(file.swift.contains("#sourceLocation(file: \"\(template.locationFile ?? template.sourceFile)\", line: 1)"))
        }
        let combined = try compileTemplates(inputs)
        #expect(combined.contains("users+form.esw"))
        #expect(!combined.contains("#sourceLocation(file: \"Views/users/form.esw\""))
        #expect(try !compileTemplates(inputs, emitSourceLocations: false).contains("#sourceLocation"))
    }

    @Test func warningsUseTheSameDisambiguatedPathsAsExpressions() throws {
        let inputs = ["users", "posts"].map {
            TemplateSource(name: "\($0)/show.live.esw", source: "<%= name %>", sourceFile: "Views/\($0)/show.live.esw")
        }
        let files = try compileTemplateFiles(inputs)
        for file in files.dropLast() {
            #expect(file.swift.contains("#warning"))
            #expect(!file.swift.contains("#sourceLocation(file: \"Views/"))
            #expect(file.swift.contains("+show.live.esw\""))
        }
    }
}
