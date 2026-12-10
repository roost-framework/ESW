import SwiftParser
import SwiftSyntax

/// Argument labels of the `static` and `class` functions declared in a target's Swift sources.
///
/// With these, a component call lists its arguments in declaration order, so attribute and
/// slot order in a template does not matter. A call is reordered only when its callee
/// (`Button.render` for `<.button>`, `UI.table` for `<UI.table>`) names exactly one label
/// list, no nested declaration ends with the same path, and every supplied label appears
/// once in that list. Any other call keeps template order and Swift reports the mismatch.
public struct ComponentSignatures: Sendable, Codable {
    /// Qualified function path, such as `UI.table`, to each distinct label list declared for it.
    private var labels: [String: Set<[String]>] = [:]

    /// Collects signatures from Swift source text. Sources with syntax errors contribute
    /// whatever declarations still parse; Swift reports the errors when it compiles them.
    public init(sources: [String] = []) {
        for source in sources {
            let visitor = StaticFunctions(viewMode: .sourceAccurate)
            visitor.walk(Parser.parse(source: source))
            for (path, list) in visitor.found { labels[path, default: []].insert(list) }
        }
    }

    /// Combines signatures collected one source at a time, so a caller can keep the
    /// result for each unchanged source instead of parsing it again.
    public init(merging signatures: [ComponentSignatures]) {
        for signature in signatures {
            labels.merge(signature.labels) { $0.union($1) }
        }
    }

    /// The declaration-order permutation of `supplied`, or nil to keep template order.
    func order(callee: String, labels supplied: [String]) -> [Int]? {
        guard let lists = labels[callee], lists.count == 1, let declared = lists.first,
              !labels.keys.contains(where: { $0.hasSuffix("." + callee) }) else { return nil }
        var positions: [Int] = []
        for label in supplied {
            guard label != "_", declared.filter({ $0 == label }).count == 1, let index = declared.firstIndex(of: label),
                  !positions.contains(index) else { return nil }
            positions.append(index)
        }
        return supplied.indices.sorted { positions[$0] < positions[$1] }
    }
}

private final class StaticFunctions: SyntaxVisitor {
    var found: [(String, [String])] = []

    override func visit(_ node: FunctionDeclSyntax) -> SyntaxVisitorContinueKind {
        if node.modifiers.contains(where: { ["static", "class"].contains($0.name.text) }), let type = Self.typePath(node) {
            let labels = node.signature.parameterClause.parameters.map { $0.firstName.text.filter { $0 != "`" } }
            found.append((type + "." + node.name.text.filter { $0 != "`" }, labels))
        }
        return .skipChildren
    }

    /// The enclosing type's qualified name. Protocol requirements and local types are skipped.
    private static func typePath(_ node: some SyntaxProtocol) -> String? {
        var names: [String] = []
        var parent = node.parent
        while let current = parent {
            if let type = current.asProtocol(NamedDeclSyntax.self), current.is(StructDeclSyntax.self) || current.is(EnumDeclSyntax.self)
                || current.is(ClassDeclSyntax.self) || current.is(ActorDeclSyntax.self) {
                names.insert(type.name.text.filter { $0 != "`" }, at: 0)
            } else if let extended = current.as(ExtensionDeclSyntax.self) {
                names.insert(extended.extendedType.trimmedDescription.filter { $0 != "`" }, at: 0)
            } else if current.is(ProtocolDeclSyntax.self) || current.is(CodeBlockSyntax.self)
                || current.is(ClosureExprSyntax.self) || current.is(AccessorBlockSyntax.self) {
                return nil
            }
            parent = current.parent
        }
        return names.isEmpty ? nil : names.joined(separator: ".")
    }
}
