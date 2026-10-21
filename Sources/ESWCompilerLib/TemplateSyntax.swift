// ESWNaming now owns `TemplateSyntax`; this file keeps the diagnostic that needs the compiler's `Metadata`.
@_exported import ESWNaming

/// A located HTML-structure, expression, or directive diagnostic.
public struct ESWHTMLDiagnostic: Error, Equatable, Sendable, CustomStringConvertible {
    /// The original template location.
    public let metadata: Metadata
    /// The explanation without the formatted location prefix.
    public let message: String

    /// A compiler-style `file:line:column: error: message` diagnostic.
    public var description: String {
        "\(metadata.file):\(metadata.line):\(metadata.column): error: \(message)"
    }
}
