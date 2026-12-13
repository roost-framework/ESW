/// One template with a logical path relative to its template root.
public struct TemplateSource: Sendable {
    /// Logical path, such as `users/index.hesw`, used to derive generated names.
    public let name: String
    /// Complete template text.
    public let source: String
    /// Original path used for diagnostic locations.
    public let sourceFile: String
    package var locationFile: String?
    /// Companion view metadata, when generating an instance method.
    public let view: TemplateView?

    /// Describes a template that has already been loaded by the caller.
    public init(name: String, source: String, sourceFile: String, view: TemplateView? = nil) {
        self.name = name
        self.source = source
        self.sourceFile = sourceFile
        self.view = view
    }
}

// Swift derives #fileID from the last path component alone. Only disambiguate
// colliding names, keeping the real path for ESW parsing and file association.
// The build tool supplies a directory with links back to the original files.
package func locatingTemplates(_ templates: [TemplateSource], directory: String = "") -> [TemplateSource] {
    let leaves = templates.map { ($0.locationFile ?? $0.sourceFile).split(separator: "/").last ?? "" }
    let counts = Dictionary(leaves.map { (String($0), 1) }, uniquingKeysWith: +)
    var used = Set(counts.keys)
    return zip(templates, leaves).map { template, leaf in
        guard counts[String(leaf)] != 1 else { return template }
        var copy = template
        var name = template.name.replacing("=", with: "==").replacing("+", with: "=+").replacing("/", with: "+")
        while !used.insert(name).inserted { name = "+" + name }
        copy.locationFile = directory + name
        return copy
    }
}

/// One Swift file generated from a batch of templates.
public struct GeneratedFile: Sendable {
    /// The ``TemplateSource/sourceFile`` of the template this file renders, or nil for
    /// the file that declares `ESWStyles`.
    public let sourceFile: String?
    /// The file's complete Swift source.
    public let swift: String
}

/// A human-readable error for template naming, batching, or view validation.
public struct ESWTemplateError: Error, Sendable, CustomStringConvertible {
    /// The diagnostic text, including source location when available.
    public let description: String

    /// Creates a diagnostic from formatted text.
    public init(_ description: String) { self.description = description }
}

/// Compiles a target as one Swift file, checking names before generating output.
/// Keeping this here makes the CLI and build plugin use identical naming rules.
///
/// Templates are sorted by logical name. Colliding function names or typed-view
/// `render()` methods are rejected before output is returned. This function does
/// not read or write files; callers can atomically write its result after success.
/// - Parameters:
///   - templates: Loaded templates and optional typed-view metadata.
///   - emitSourceLocations: Whether to map generated code to original template paths.
///   - components: Component signatures from the target's Swift sources, used to list
///     component arguments in declaration order. Unknown components keep template order.
/// - Returns: One string containing the generated Swift declarations.
/// - Throws: A naming collision or a diagnostic from an individual template.
public func compileTemplates(_ templates: [TemplateSource], emitSourceLocations: Bool = true,
                             components: ComponentSignatures = .init()) throws -> String {
    let batch = try compileBatch(templates, emitSourceLocations: emitSourceLocations, components: components)
    return (batch.renderers.map(\.swift) + [batch.stylesheet]).joined(separator: "\n")
}

/// Compiles a target as one Swift file per template and one for `ESWStyles`, so that
/// editing a template changes one file and Swift compiles only that one again.
///
/// Names are checked as in ``compileTemplates(_:emitSourceLocations:components:)``, and
/// nothing is returned unless every template compiles. Files follow the templates'
/// logical-name order, with the `ESWStyles` file last. Each file also imports what the
/// other templates import: sharing one file let a template use another's imports, and
/// existing templates may depend on that.
/// - Throws: A naming collision or a diagnostic from an individual template.
public func compileTemplateFiles(_ templates: [TemplateSource], emitSourceLocations: Bool = true,
                                 components: ComponentSignatures = .init()) throws -> [GeneratedFile] {
    let batch = try compileBatch(templates, emitSourceLocations: emitSourceLocations, components: components)
    var shared: [String] = []
    for line in batch.renderers.flatMap(\.imports) where !shared.contains(line) { shared.append(line) }
    return batch.renderers.map { renderer in
        let others = shared.filter { !renderer.imports.contains($0) }
        let imports = others.isEmpty ? "" : "\n// Imported by other templates of this target.\n" + others.joined(separator: "\n") + "\n"
        return GeneratedFile(sourceFile: renderer.sourceFile, swift: renderer.swift + imports)
    } + [GeneratedFile(sourceFile: nil, swift: batch.stylesheet + "\n")]
}

private func compileBatch(_ templates: [TemplateSource], emitSourceLocations: Bool, components: ComponentSignatures) throws
    -> (renderers: [(sourceFile: String, swift: String, imports: [String])], stylesheet: String) {
    let sorted = templates.sorted { $0.name < $1.name }
    var names: [String: String] = [:]
    for template in sorted {
        let name = Naming.functionName(from: template.name)
        guard name != "render", name.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "_" }),
              !template.name.split(separator: "/").contains(where: { $0 == "." || $0 == ".." }) else {
            throw ESWTemplateError("\(template.sourceFile):1:1: error: invalid template name '\(template.name)'")
        }
        let symbol = template.view.map { "\($0.typeName.filter { $0 != "`" }).render()" } ?? name
        if let previous = names[symbol] {
            throw ESWTemplateError("\(template.sourceFile):1:1: error: templates '\(previous)' and '\(template.name)' both generate \(symbol). Rename one template or its view.")
        }
        names[symbol] = template.name
    }
    var styles: [String] = []
    let located = sorted.contains { $0.locationFile != nil } ? sorted : locatingTemplates(sorted)
    let renderers = try located.map { template in
        let (swift, css, imports) = try compileWithStyles(source: template.source, filename: template.name, sourceFile: template.sourceFile,
                                                          emitSourceLocations: emitSourceLocations, locationFile: template.locationFile,
                                                          view: template.view,
                                                          components: components)
        if !css.isEmpty {
            let name = template.name.replacing("*/", with: "* /")
            styles.append("/* \(name) */\n@scope ([data-esw=\"\(Naming.scopeID(for: template.name))\"]) to ([data-esw]) {\n\(css.joined(separator: "\n"))\n}")
        }
        return (template.sourceFile, swift, imports)
    }
    let stylesheet = """
    /// CSS from this target's `<style :scoped>` blocks, scoped with `@scope` to each template's elements.
    public enum ESWStyles {
        public static let css = \(CodeGenerator.rawStringLiteral(styles.joined(separator: "\n\n")))
    }
    """
    return (renderers, stylesheet)
}
