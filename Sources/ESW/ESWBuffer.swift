/// Accumulates HTML for a string-returning compiled template.
///
/// Generated code appends literal markup with ``append(_:)-(String)`` and dynamic text
/// with `appendEscaped(_:)`. Applications normally call a generated renderer.
public struct ESWBuffer: Sendable {
    private var content: String = ""

    /// Creates an empty buffer.
    public init() {}

    /// Appends literal markup without escaping it.
    public mutating func append(_ string: String) {
        content += string
    }

    /// Appends a value that has opted in to body output, escaping its ``ESWRenderable/eswValue``.
    public mutating func appendEscaped<T: ESWRenderable>(_ value: T) {
        switch value.eswValue {
        case .safe(let html): content += html
        case .unsafe(let text): ESW.appendEscaped(text, to: &content)
        }
    }

    /// Appends any value through ``ESW/escape(_:)``, printing unsupported types with `String(describing:)`.
    @available(*, deprecated, message: "Template output must conform to ESWRenderable: render a property such as {user.name}, or add `extension YourType: ESWRenderable {}`. This becomes an error in ESW 2.0.")
    @_disfavoredOverload
    public mutating func appendEscaped<T>(_ value: T) {
        content += ESW.escape(value)
    }

    /// Escapes text directly into the buffer. Same output as the generic overload.
    public mutating func appendEscaped(_ value: String) {
        ESW.appendEscaped(value, to: &content)
    }

    /// Escapes optional text directly into the buffer; `nil` appends nothing.
    public mutating func appendEscaped(_ value: String?) {
        if let value { ESW.appendEscaped(value, to: &content) }
    }

    /// Appends an integer, which never needs escaping.
    public mutating func appendEscaped(_ value: Int) {
        content += String(value)
    }

    /// Appends raw HTML; the caller owns its escaping and trust decision.
    public mutating func appendUnsafe(_ string: String) {
        content += string
    }

    /// Appends the HTML of a structured render, such as a live component's result.
    /// Disfavoured, so a call overloaded to return `String` or a render keeps using its `String` version.
    @_disfavoredOverload
    public mutating func appendUnsafe(_ render: ESWLiveRender) {
        content += render.html
    }

    /// Appends the HTML of a structured render written as `{render}`; its values are already escaped.
    public mutating func appendEscaped(_ render: ESWLiveRender) {
        content += render.html
    }

    /// Appends the HTML of an optional structured render; `nil` appends nothing.
    /// Disfavoured, like the deprecated fallback above, so a bare `nil` still means "no text".
    @_disfavoredOverload
    public mutating func appendEscaped(_ render: ESWLiveRender?) {
        if let render { content += render.html }
    }

    /// Renders a positional row of an unkeyed `:for` or an `:if` as ordinary HTML.
    public mutating func append(_ body: (inout ESWBuffer) -> Void) {
        body(&self)
    }

    /// Renders a keyed comprehension as ordinary HTML in a string template.
    public mutating func appendKeyed(_ body: (inout ESWBuffer) -> Void) {
        body(&self)
    }

    /// Keys are type-checked but do not alter string-rendered HTML.
    public mutating func append<Key: Encodable>(key: Key, _ body: (inout ESWBuffer) -> Void) {
        body(&self)
    }

    /// Returns the accumulated HTML without clearing the buffer.
    public func finalize() -> String {
        return content
    }
}
