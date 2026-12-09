/// Conforming types can be rendered as a component inside `.esw` templates
/// using the `<.tag-name attr="..." />` syntax.
///
/// The tag name maps to the type name via kebab-to-PascalCase conversion:
/// `<.button>` → `Button`, `<.user-card>` → `UserCard`.
///
/// ```swift
/// struct Button: ESWComponent {
///     static func render(label: String, disabled: Bool = false) -> String {
///         "<button\(disabled ? " disabled" : "")>\(ESW.escape(label))</button>"
///     }
/// }
/// ```
///
/// In a template:
/// ```
/// <.button label="Click me" />
/// <.button label={item.name} disabled />
/// <.card title="Hello">
///   <:header>Welcome</:header>
///   <p>Body content</p>
/// </.card>
/// ```
///
/// ## Argument Order
///
/// Attributes are labelled arguments, named slots are arguments named after the slot,
/// and content outside named slots is `content`. In file templates compiled by the
/// build plugin, the generated call lists them in the order `render` declares them,
/// so template order does not matter:
///
/// ```swift
/// struct Card: ESWComponent {
///     static func render(
///         content: String = "",       // default slot, any position
///         title: String,              // attribute
///         header: String = "",        // named slot, optional
///         footer: String = ""
///     ) -> String { ... }
/// }
/// ```
///
/// The older order applies when the compiler cannot see a single matching signature:
/// inline `#esw`, `#hesw` and `#live` macros, components from another module, and
/// overloaded `render` functions. Declare attributes in template order, then named
/// slots alphabetically, then `content` last.
/// Marker protocol: Swift checks the concrete `static render(...)` call, including
/// required attributes, argument types, and slot parameters. It returns `String`, or
/// ``ESWLiveRender`` for a component whose values are diffed in live templates.
///
/// In HTML mode, `:let={value}` supplies default content as a closure. Named
/// slots with attributes, directives, bindings, or repeated entries become
/// arrays of ``ESWSlot``. A simple, single named slot remains a String, or is an
/// ``ESWLiveRender`` when the parameter has that type.
/// Qualified tags such as `<UI.card>` call `UI.card(...)` directly and do not
/// require a marker conformance.
public protocol ESWComponent {}
