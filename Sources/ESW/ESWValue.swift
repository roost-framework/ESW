import Foundation

/// A string with an explicit trust decision for insertion into an HTML body.
///
/// ``ESW/escape(_:)`` passes `.safe` values through and escapes `.unsafe` values.
/// Neither case makes a value safe for JavaScript, CSS, or URL contexts.
public enum ESWValue: Sendable {
    /// HTML that the caller has already escaped or intentionally trusts.
    case safe(String)
    /// Text that must be HTML-escaped before insertion.
    case unsafe(String)
}

/// A value that templates may write into HTML body output with `{expr}` or `<%= expr %>`,
/// and into an attribute with `name={expr}`.
///
/// Output is checked at compile time so that writing `{user}` instead of `{user.name}`
/// cannot print a whole struct into the page. Strings, characters, numbers, `Decimal`, `Bool`,
/// `UUID`, ``ESWValue``, and optionals of these conform; `nil` renders as nothing.
/// Collections deliberately do not conform: iterate with `:for` instead. Attributes apply
/// their own rules to the same values: `nil` omits the attribute and `Bool` toggles it.
///
/// Opt a type in with one line. A `CustomStringConvertible` type renders its
/// escaped `description`:
/// ```swift
/// extension Money: ESWRenderable {}
/// ```
/// Any other type chooses its text: `var eswValue: ESWValue { .unsafe(name) }`.
public protocol ESWRenderable {
    /// The text to insert; `.unsafe` text is HTML-escaped, `.safe` HTML is inserted unchanged.
    var eswValue: ESWValue { get }
}

extension ESWRenderable where Self: CustomStringConvertible {
    /// The escaped `description`.
    public var eswValue: ESWValue { .unsafe(description) }
}

extension ESWValue: ESWRenderable {
    /// The value itself, so `render(...)` and `renderSlot(...)` output passes through.
    public var eswValue: ESWValue { self }
}

extension Optional: ESWRenderable where Wrapped: ESWRenderable {
    /// The wrapped value's text, or nothing for `nil`.
    public var eswValue: ESWValue { self?.eswValue ?? .safe("") }
}

extension String: ESWRenderable {}
extension Substring: ESWRenderable {}
extension Character: ESWRenderable {}
extension UUID: ESWRenderable {}
extension Decimal: ESWRenderable {}
// Descriptions of these types never contain HTML delimiters, so they skip the escape scan.
extension Bool: ESWRenderable { public var eswValue: ESWValue { .safe(description) } }
extension Int: ESWRenderable { public var eswValue: ESWValue { .safe(description) } }
extension Int8: ESWRenderable { public var eswValue: ESWValue { .safe(description) } }
extension Int16: ESWRenderable { public var eswValue: ESWValue { .safe(description) } }
extension Int32: ESWRenderable { public var eswValue: ESWValue { .safe(description) } }
extension Int64: ESWRenderable { public var eswValue: ESWValue { .safe(description) } }
extension UInt: ESWRenderable { public var eswValue: ESWValue { .safe(description) } }
extension UInt8: ESWRenderable { public var eswValue: ESWValue { .safe(description) } }
extension UInt16: ESWRenderable { public var eswValue: ESWValue { .safe(description) } }
extension UInt32: ESWRenderable { public var eswValue: ESWValue { .safe(description) } }
extension UInt64: ESWRenderable { public var eswValue: ESWValue { .safe(description) } }
extension Float: ESWRenderable { public var eswValue: ESWValue { .safe(description) } }
extension Double: ESWRenderable { public var eswValue: ESWValue { .safe(description) } }
