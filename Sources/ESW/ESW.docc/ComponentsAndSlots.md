# Components and slots

Compose HTML with Swift functions and pass typed, deferred content to reusable components.

## Overview

### A simple component

`<.button>` maps to `Button.render(...)`; a hyphenated `<.user-card>` maps to
`UserCard.render(...)`. The ``ESWComponent`` protocol documents this convention.
Swift checks the concrete renderer's argument labels and types.

```swift
import ESW

struct Button: ESWComponent {
    static func render(label: String, disabled: Bool = false) -> String {
        #hesw("<button disabled={disabled}>{label}</button>")
    }
}

let html = #hesw("<.button label=\"Save\" disabled />")
```

Quoted component attributes are Swift strings. Braced attributes are Swift
expressions, and bare attributes pass `true`. Qualified tags such as
`<UI.button label="Save" />` call `UI.button(...)` directly.

Give parameters defaults when callers may omit them.

A parameter that only the template uses looks unused to SwiftFormat, which renames it
to `_`. <doc:Troubleshooting> shows how to guard it.

### Argument order

In file templates compiled by `ESWBuildPlugin` or `ESWCompilerCLI` with
`--view-source`, the compiler reads the target's Swift sources and lists component
arguments in the order the signature declares them. Attributes, named slots and
`content` can appear in any order in the template, and the signature can declare
them in any order.

Reordering needs exactly one known signature that contains every supplied label.
Otherwise the call keeps the older order: **attributes in source order, named slots
alphabetically, then default `content` last**, and the signature must match it.
That is the case for inline `#esw`, `#hesw` and `#live` templates, which see only
their own text; components from another module; `render` overloads with different
labels, including different signatures in `#if` branches; and `<.button>` when a
nested type such as `Outer.Button` also declares `render`. Call a nested component
by its full path, such as `<Outer.Button.render>`.

Swift evaluates arguments in the order the call lists them, so attribute expressions
and string slots run in declaration order, not template order.

### String content and named slots

Content outside a named slot becomes `content:`. A single named slot with no
attributes, directives, or binding becomes a `String` argument, or an
``ESWLiveRender`` when the parameter has that type (see Live components below):

```swift
struct Card: ESWComponent {
    static func render(title: String, footer: String = "", content: String = "") -> String {
        #hesw("""
        <article>
          <h2>{title}</h2>
          <div>{ESWValue.safe(content)}</div>
          <footer>{ESWValue.safe(footer)}</footer>
        </article>
        """)
    }
}

let html = #hesw("""
<.card title="Profile">
  <p>Member since 2026.</p>
  <:footer>Updated today.</:footer>
</.card>
""")
```

The slot strings already contain escaped template output. `ESWValue.safe(content)`
marks that result as trusted HTML to avoid escaping its markup again. This explicit
form also avoids shadowing ESW's global `render(...)` helper inside a method named
`render`. A manually written
component is responsible for escaping any dynamic values it assembles itself.

Named slots must be direct children of the component in HTML mode. They are
arguments, not output elements; `<:footer>` itself does not appear in the HTML.

### Repeated and typed slots

Adding attributes, directives, `:let`, or repeated entries changes a named slot
into an ordered array of ``ESWSlot`` values. Each entry carries concrete attributes
and a body that the component can render with a typed input.

```swift
struct Person { let name: String }
struct ColumnAttributes { let label: String }

enum UI {
    static func table(people: [Person], column: [ESWSlot<ColumnAttributes, Person>]) -> String {
        let headings = column.map { "<th>" + ESW.escape($0.attributes.label) + "</th>" }.joined()
        let rows = people.map { person in
            "<tr>" + column.map { "<td>" + $0.render(person) + "</td>" }.joined() + "</tr>"
        }.joined()
        return "<table><thead><tr>" + headings + "</tr></thead><tbody>" + rows + "</tbody></table>"
    }
}

let people = [Person(name: "Ada")]
let showDetails = true
let html = #hesw("""
<UI.table people={people}>
  <:column label="Name" :let={person}><strong>{person.name}</strong></:column>
  <:column label="Details" :if={showDetails} :let={person}>{person.name}</:column>
</UI.table>
""")
```

Attributes are evaluated at the call site. The body runs only when the component
calls `entry.render(input)`; it can render once per row or never. Use
`renderSlot(entry, input)` or `renderSlot(entries, input)` inside template expressions
to embed the resulting trusted HTML. Those helpers are for HTML-producing slot
bodies, not for bypassing escaping on arbitrary untrusted strings.

For entries without attributes, use ``ESWEmptySlotAttributes``. For entries without
input, use `Void` and the input-free `renderSlot` overloads. An optional slot array
can default to `[]` in the component signature.

### Slot scopes

- `:for` creates entries in source order; its binding is available to attributes,
  `:if`, and the body.
- `:let={person}` introduces a binding only inside the deferred body. It cannot be
  used in that entry's attributes or condition.
- Tuple bindings such as `:let={(key, value)}` are supported.
- A self-closing slot cannot bind input with `:let` because it has no body.

Wrong attribute types and unknown input members are ordinary Swift compilation
errors. Template diagnostics report malformed slot structure before Swift compilation.

### Deferred default content

Putting `:let` on a component supplies a closure as its default `content` argument:

```swift
struct FormContext { let name: String; let value: String }

struct Form: ESWComponent {
    static func render(value: String, content: (FormContext) -> String) -> String {
        "<form>" + content(FormContext(name: "name", value: value)) + "</form>"
    }
}

let name = "Ada"
let html = #hesw("""
<.form value={name} :let={form}>
  <input name={form.name} value={form.value} />
</.form>
""")
```

The default content binding is not visible to named slots. Without `:let`, default
content keeps its `String` convention.

### Live components

In a `#live` or `.live.hesw` template, a component that returns `String` is one opaque
value: a change inside it resends its whole HTML. A component that returns
``ESWLiveRender`` is nested instead, and its values are patched individually.

```swift
struct Card: ESWComponent {
    static func render(title: String, footer: ESWLiveRender = .empty, content: ESWLiveRender = .empty) -> ESWLiveRender {
        #live("<article><h2>{title}</h2>{content}<footer>{footer}</footer></article>")
    }
}

func page(title: String, note: String, showNote: Bool) -> ESWLiveRender {
    #live("""
    <.card title={title}>
      <:footer>Updated</:footer>
      <p :if={showNote}>{note}</p>
    </.card>
    """)
}
```

Changing `title` sends that one value. A slot parameter of type ``ESWLiveRender``
receives its content as a structured render too, so changing `note` or toggling the
`:if` patches only that part. Give an optional slot the default ``ESWLiveRender/empty``,
or declare it `ESWLiveRender?`, where `nil` renders nothing. Embed a render with
`{content}`: it is not escaped a second time. This trusts the render's HTML, as
`render(...)` does: embed renders your templates produced, never one decoded from
outside data.

The parameter and return types decide for each component. Components that take and
return `String` keep working unchanged, and the two kinds can be mixed and nested.
Give a component one `render`: when overloads differ only in `String` versus
``ESWLiveRender``, the `String` one is used. A slot parameter of type `String` stays
one value, on a live component too. A
live component also works in `#hesw` and `.hesw` templates, where it produces the same
HTML after building the structured render first. Deferred slots, meaning `:let`
content and ``ESWSlot`` entries, still render to `String`.
