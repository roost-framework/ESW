import SwiftDiagnostics
import SwiftSyntax
import SwiftSyntaxMacros
import SwiftParser
import ESWCompilerLib

// MARK: - #esw, #hesw and #live

/// Implements `#esw("...")`, `#hesw("...")` and `#live("...")`.
///
/// Parses the template string literal at compile time and expands to the same
/// immediately-invoked closure as `#render`, without reading any file.
/// Useful for small, co-located templates that don't warrant a separate `.esw` file.
///
/// Swift string interpolations (`\(...)`) inside the literal are rejected —
/// use ESW output tags (`<%= ... %>`) instead.
public struct InlineESWMacro: ExpressionMacro {
    public static func expansion(
        of node: some FreestandingMacroExpansionSyntax,
        in context: some MacroExpansionContext
    ) throws -> ExprSyntax {
        let macroName = "#" + node.macroName.text
        let live = node.macroName.text == "live"
        let syntax: TemplateSyntax = ["hesw", "heex", "live"].contains(node.macroName.text) ? .hesw : .esw
        guard let firstArg = node.arguments.first else {
            throw ESWMacroError("\(macroName) requires a template string as its first argument")
        }

        guard let lit = firstArg.expression.as(StringLiteralExprSyntax.self) else {
            throw ESWMacroError("\(macroName): the template must be a string literal, not a variable")
        }

        // These names make template-only parameters visible to source formatters.
        // Never silently discard an expression that might have side effects.
        for argument in node.arguments.dropFirst() {
            guard argument.expression.is(DeclReferenceExprSyntax.self) else {
                throw ESWMacroError("using: expects a variable name, such as state")
            }
        }

        // Reject Swift string interpolations inside the template
        for segment in lit.segments {
            if segment.as(ExpressionSegmentSyntax.self) != nil {
                throw ESWMacroError(
                    "\(macroName): Swift string interpolation (\\(...)) is not allowed inside templates. " +
                    (syntax == .hesw ? "Use {expression} instead." : "Use ESW output tags (<%= ... %>) instead.")
                )
            }
        }
        guard let source = lit.representedLiteralValue else {
            throw ESWMacroError("Invalid template string literal")
        }
        let expansion: ExprSyntax = "\(raw: try compileExpression(source: source, syntax: syntax, live: live))"
        explainRenamedParameters(used: expansion, by: node, in: context)
        return expansion
    }

    /// A formatter can take a parameter that only the template uses for an unused one and name
    /// it `_`: SwiftFormat's `unusedArguments` rule turns `content:` into `content _:`. Swift then
    /// reports only "cannot find 'content' in scope" inside the expansion, so say what happened.
    private static func explainRenamedParameters(
        used expansion: ExprSyntax, by node: some FreestandingMacroExpansionSyntax, in context: some MacroExpansionContext
    ) {
        let labels = context.lexicalContext.compactMap { $0.as(FunctionDeclSyntax.self) }
            .flatMap(\.signature.parameterClause.parameters)
            .filter { $0.secondName?.tokenKind == .wildcard }.map(\.firstName.text)
        guard !labels.isEmpty else { return }
        // `post.content` names a member, not the parameter.
        let used = Set(expansion.tokens(viewMode: .sourceAccurate).compactMap { token in
            token.parent.flatMap { $0.as(DeclReferenceExprSyntax.self) }
                .flatMap { $0.keyPathInParent == \MemberAccessExprSyntax.declName ? nil : token.text }
        })
        for label in labels where used.contains(label) {
            context.diagnose(Diagnostic(node: node, message: RenamedParameter(label: label)))
        }
    }
}

private struct RenamedParameter: DiagnosticMessage {
    let label: String
    var message: String {
        "'\(label)' is only the argument label of a parameter named '_', so the template cannot use it; "
            + "a formatter such as SwiftFormat (unusedArguments) may have renamed the parameter"
    }
    var diagnosticID: MessageID { MessageID(domain: "ESWMacros", id: "renamedParameter") }
    var severity: DiagnosticSeverity { .warning }
}
