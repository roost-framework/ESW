# Escaping and assets

Keep HTML text, trusted markup, attributes, and asset paths explicit.

## Overview

### Escaped body output

`<%= value %>` and `{value}` escape the value with the rules of ``ESW/escape(_:)``.
The characters `&`, `<`, `>`, `"`, and `'` become HTML entities. Nested optionals
are unwrapped; a missing value renders as an empty string. Booleans render as
`true` or `false`.

The value must conform to ``ESWRenderable``, so writing `{user}` instead of
`{user.name}` cannot print a whole struct, password hash included, into the page.
Strings, `Substring`, `Character`, the standard integer and floating-point types,
`Decimal`, `Bool`, `UUID`, ``ESWValue``, and optionals of these conform. Collections do not;
render their elements with `:for`. In ESW 1.x other types, including values typed
`Any`, still compile through the old `String(describing:)` path with a deprecation
warning on the template line. ESW 2.0 makes this an error.

Opt an application type in with one line. A `CustomStringConvertible` type renders
its escaped `description`; any other type chooses its text:

```swift
extension Money: ESWRenderable {}
extension User: ESWRenderable { var eswValue: ESWValue { .unsafe(name) } }
```

Hand-written components that call ``ESW/escape(_:)`` directly are not checked, and
a custom `eswValue` does not change what ``ESW/escape(_:)`` returns.

```swift
import ESW

let name: String? = "<Ada & Grace>"
let html = #hesw("<p>{name}</p>")
// <p>&lt;Ada &amp; Grace&gt;</p>
```

### Trusted HTML

Use the `render(...)` function to embed output from another trusted renderer:

```swift
let child = #hesw("<strong>{name}</strong>")
let page = #hesw("<main>{render(child)}</main>")
```

The function returns ``ESWValue/safe(_:)``. It differs from the deprecated `#render(...)` macro,
which reads a template file. `<%== html %>` is another explicit raw-output escape
hatch. Neither operation sanitizes its input.

``ESWValue/unsafe(_:)`` means the string still needs escaping. Constructing one is
not necessary for ordinary strings, which already receive default escaping.

### Attribute boundaries

`ESW.attribute(_:_:)` escapes both safe and unsafe strings for a quoted attribute.
Trust for an HTML body never bypasses attribute escaping.

A dynamic attribute value, `title={value}`, must conform to ``ESWRenderable`` too,
and renders the same text as body output. Attributes keep their own rules: `nil`
omits the attribute, and `Bool` emits a bare attribute or nothing (`aria-*` and
`data-*` get `"true"` or `"false"`). A `class` list such as
`class={["button", active ? "active" : nil]}` may mix renderable types, `nil`, and
booleans; a typed array such as `[String]` works as well. As in body output, other
types compile with a deprecation warning on the template line, including hand-written
calls to ``ESW/attribute(_:_:)-(String,Any?)`` with an unsupported value. ESW 2.0 makes
this an error. Attribute maps, `{attributes}` with a `[String: Any?]`, are not checked:
they are assembled on purpose, and their values are mixed by nature. Dynamic HESW (HTML-aware ESW) attributes
and spreads use these helpers automatically.

HTML escaping does not establish a URL scheme policy, sanitize HTML, encode
JavaScript, or encode CSS. For example, `href={url}` quotes and escapes the value
but does not reject a `javascript:` scheme. Choose allowable URL values in your
application. Serialize script data for its actual JavaScript/HTML context rather
than inserting a user string into a script body.

### Fingerprinted assets

``AssetManifest`` looks up filenames produced by your asset pipeline:

```swift
let assets = AssetManifest(entries: ["app.css": "/assets/app-a1b2.css"])
let html = #hesw("<link rel=\"stylesheet\" href={assets.path(for: \"app.css\")} />")
```

A JSON file can supply the same `[String: String]` mapping:

```swift
let assets = try AssetManifest(jsonPath: "Public/manifest.json")
let path = assets.path(for: "app.css")
```

A missing key returns its original name. The manifest is immutable once loaded;
recreate it to pick up file changes. ESW does not fingerprint or serve assets, and
does not prepend a public directory or URL prefix to the mapped values.
