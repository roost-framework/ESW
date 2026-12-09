extension ESW {
    /// Renders a complete, quoted HTML attribute (including its leading space) from a value
    /// that has opted in to template output with ``ESWRenderable``, as `title={expr}` does.
    /// Trusted HTML is still escaped here: text safety does not imply attribute safety.
    ///
    /// `nil` omits the attribute; nested optionals are unwrapped. Booleans produce a bare
    /// name or nothing, except for `aria-*` and `data-*`, which receive quoted `true`/`false`
    /// strings. Other values render their escaped ``ESWRenderable/eswValue`` text.
    /// Invalid attribute names are omitted. URL schemes and event-handler
    /// attributes remain the caller's responsibility.
    public static func attribute<T: ESWRenderable>(_ name: String, _ value: T) -> String {
        guard validAttributeName(name), let unwrapped = unwrapped(value) else { return "" }
        if let flag = unwrapped as? Bool { return flagAttribute(name, flag) }
        return " \(name)=\"\(escaped(attributeText(value.eswValue)))\""
    }

    /// Renders a class list such as `class={["button", active ? "active" : nil]}`, whose
    /// entries may mix ``ESWRenderable`` types. Nil, boolean, and empty entries are ignored.
    /// Other attribute names keep the rendering of ``attribute(_:_:)-(String,Any?)``.
    public static func attribute(_ name: String, _ values: [(any ESWRenderable)?]) -> String {
        guard name == "class" else { return anyAttribute(name, values) }
        return attribute(name, values.compactMap { $0.flatMap { className($0) } }.joined(separator: " "))
    }

    /// Renders a typed class list held in a variable, such as `[String]` or `[String?]`.
    public static func attribute<T: ESWRenderable>(_ name: String, _ values: [T]) -> String {
        guard name == "class" else { return anyAttribute(name, values) }
        return attribute(name, values.compactMap { className($0) }.joined(separator: " "))
    }

    /// Renders any value as an attribute, printing unsupported types with `String(describing:)`.
    /// Same rules as the typed overloads; a `class` array may also nest arrays.
    @available(*, deprecated, message: "Attribute values must conform to ESWRenderable: render a property such as title={user.name}, or add `extension YourType: ESWRenderable {}`. This becomes an error in ESW 2.0.")
    public static func attribute(_ name: String, _ value: Any?) -> String {
        anyAttribute(name, value)
    }

    private static func anyAttribute(_ name: String, _ value: Any?) -> String {
        guard validAttributeName(name), let value = unwrapped(value) else { return "" }
        if let flag = value as? Bool { return flagAttribute(name, flag) }
        let text: String
        if name == "class", let values = value as? [Any?] {
            text = classNames(values).joined(separator: " ")
        } else {
            text = attributeText(value)
        }
        return " \(name)=\"\(escaped(text))\""
    }

    /// The text case of the general attribute renderer, without boxing the value. Same output.
    public static func attribute(_ name: String, _ value: String) -> String {
        guard validAttributeName(name) else { return "" }
        return " \(name)=\"\(escaped(value))\""
    }

    /// Attribute maps render in a stable order. Invalid names are omitted.
    ///
    /// Keys are sorted before applying the rules of ``attribute(_:_:)-(String,Any?)`` to each value.
    /// Map values are not type-checked: a map is assembled on purpose, and `[String: Any?]` is its type.
    public static func attributes(_ values: [String: Any?]) -> String {
        values.keys.sorted().map { anyAttribute($0, values[$0] ?? nil) }.joined()
    }

    private static func flagAttribute(_ name: String, _ flag: Bool) -> String {
        if name.hasPrefix("aria-") || name.hasPrefix("data-") {
            return " \(name)=\"\(flag ? "true" : "false")\""
        }
        return flag ? " \(name)" : ""
    }

    private static func className<T: ESWRenderable>(_ value: T) -> String? {
        guard let unwrapped = unwrapped(value), !(unwrapped is Bool) else { return nil }
        let text = attributeText(value.eswValue)
        return text.isEmpty ? nil : text
    }

    private static func attributeText(_ value: Any) -> String {
        if let html = value as? ESWValue {
            switch html {
            case .safe(let text), .unsafe(let text): return text
            }
        }
        return String(describing: value)
    }

    private static func classNames(_ values: [Any?]) -> [String] {
        values.flatMap { value -> [String] in
            guard let value = unwrapped(value), !(value is Bool) else { return [] }
            if let nested = value as? [Any?] { return classNames(nested) }
            let text = attributeText(value)
            return text.isEmpty ? [] : [text]
        }
    }

    private static func validAttributeName(_ name: String) -> Bool {
        guard let first = name.utf8.first,
              (65...90).contains(first) || (97...122).contains(first) || first == 95 else { return false }
        return name.utf8.allSatisfy {
            (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0)
                || $0 == 45 || $0 == 95 || $0 == 58 || $0 == 46
        }
    }
}
