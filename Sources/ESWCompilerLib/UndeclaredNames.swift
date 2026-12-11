import SwiftParser
import SwiftSyntax

/// Finds the names a template uses without declaring them, for a template that no view
/// names: it compiles as a function whose parameters only a `<%! %>` header declares, so a
/// name such as `monitor` in `{monitor.name}` can only be a global, and is usually a mistake.
///
/// The check errs towards silence. Types, members, called functions, and names the template
/// binds itself (`:for`, `:let`, `<% let %>`, closure parameters) don't count, and neither
/// does an expression that doesn't parse, which the Swift compiler reports on its own.
enum UndeclaredNames {
    /// The undeclared names in order of first use, with the location of the first one.
    static func find(in tokens: [Token]) -> (names: [String], metadata: Metadata)? {
        var bound: Set<String> = []
        var uses: [(name: String, metadata: Metadata)] = []
        func use(_ expression: String?, _ metadata: Metadata) {
            guard let expression else { return }
            let found = Names(expression)
            bound.formUnion(found.bound)
            uses += found.used.map { ($0, metadata) }
        }
        func loop(_ loop: String?, _ metadata: Metadata) {
            guard let loop else { return }
            guard let split = loop.firstRange(of: #/\s+in\s+/#) else { return use(loop, metadata) }
            bound.formUnion(Names.identifiers(in: String(loop[..<split.lowerBound])))
            use(String(loop[split.upperBound...]), metadata)
        }
        func attributes(_ attributes: [ComponentAttribute], _ metadata: Metadata) {
            for attribute in attributes {
                guard case .expression(let expression) = attribute.value else { continue }
                switch attribute.key {
                case ":for": loop(expression, metadata)
                case ":let": bound.formUnion(Names.identifiers(in: expression))
                default: use(expression, metadata)
                }
            }
        }
        for token in tokens {
            switch token {
            case .output(let expression, let metadata), .rawOutput(let expression, let metadata),
                 .htmlAttribute(_, let expression, let metadata), .htmlAttributes(let expression, let metadata):
                use(expression, metadata)
            case .code(let code, let metadata):
                // A statement such as `for item in items {` doesn't parse on its own: every
                // name in it may be one it binds.
                let found = Names(code)
                if found.parsed { bound.formUnion(found.bound); uses += found.used.map { ($0, metadata) } }
                else { bound.formUnion(Names.identifiers(in: code)) }
            case .keyedOpen(let iteration, let key, let condition, let metadata):
                loop(iteration, metadata)
                use(key, metadata)
                use(condition, metadata)
            case .directiveOpen(let iteration, let condition, let metadata):
                loop(iteration, metadata)
                use(condition, metadata)
            case .componentTag(_, let list, _, let metadata), .slotOpen(_, let list, _, let metadata):
                attributes(list, metadata)
            default:
                continue
            }
        }
        var seen: Set<String> = []
        let undeclared = uses.filter { !bound.contains($0.name) && seen.insert($0.name).inserted }
        guard let first = undeclared.first else { return nil }
        return (undeclared.map(\.name), first.metadata)
    }

    /// The names one piece of Swift uses as values, and the names it binds.
    private final class Names: SyntaxVisitor {
        private(set) var used: [String] = []
        private(set) var bound: Set<String> = []
        let parsed: Bool

        init(_ source: String) {
            let tree = Parser.parse(source: source)
            parsed = !tree.hasError
            super.init(viewMode: .sourceAccurate)
            if parsed { walk(tree) }
        }

        static func identifiers(in source: String) -> Set<String> {
            Set(Parser.parse(source: source).tokens(viewMode: .sourceAccurate).compactMap {
                if case .identifier(let name) = $0.tokenKind { name } else { nil }
            })
        }

        override func visit(_ node: DeclReferenceExprSyntax) -> SyntaxVisitorContinueKind {
            guard case .identifier(let name) = node.baseName.tokenKind, name.first?.isLowercase == true,
                  node.parent?.as(MemberAccessExprSyntax.self)?.declName.id != node.id,
                  node.parent?.as(FunctionCallExprSyntax.self)?.calledExpression.id != node.id else { return .visitChildren }
            used.append(name)
            return .visitChildren
        }

        override func visit(_ node: IdentifierPatternSyntax) -> SyntaxVisitorContinueKind {
            bound.insert(node.identifier.text)
            return .visitChildren
        }

        override func visit(_ node: ClosureShorthandParameterSyntax) -> SyntaxVisitorContinueKind {
            bound.insert(node.name.text)
            return .visitChildren
        }

        override func visit(_ node: ClosureParameterSyntax) -> SyntaxVisitorContinueKind {
            bound.insert((node.secondName ?? node.firstName).text)
            return .visitChildren
        }
    }
}
