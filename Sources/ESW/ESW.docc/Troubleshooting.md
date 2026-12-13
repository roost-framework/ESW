# Troubleshooting

Resolve common template, build, and editor problems.

## Overview

### A variable disappears after saving Swift

Some formatters consider a parameter unused when its only references occur inside
a template string. SwiftFormat's `unusedArguments` rule then rewrites `content:` as
`content _:` and `_ count:` as `_:`, and the build fails with "cannot find 'content' in
scope" inside the macro expansion. When the label survives, as in `content _:`, the
macro adds a warning that names it. If both names are gone, Swift syntax
alone cannot recover the original identifier. Supply the template's names
as Swift arguments so SwiftFormat can see them before it edits the declaration.

```swift
func render(_ count: Int) -> ESWLiveRender {
    #live("<p>{count}</p>", using: count)
}
```

`#esw`, `#hesw` and `#live` accept one or more identifiers after `using:`.
They exist only at compile time. Keep the references in the template as
usual. The macro rejects calls such as `using: load()`.

For older versions or whole files, guard the declaration in SwiftFormat.

```swift
// swiftformat:disable:next unusedArguments
func render(_ count: Int) -> ESWLiveRender {
    #live("<p>{count}</p>")
}
```

To guard a whole file, such as one that holds components, start it with
`// swiftformat:disable unusedArguments`.

For file templates, an `@ESWTemplate` view keeps its properties in ordinary Swift.

### A new template cannot find its variables

`ESWBuildPlugin` compiles every template in the target. A template that no
`@ESWTemplate` view names compiles as a function whose parameters only its `<%! %>`
header declares, so a template added before its view points to it fails with
"cannot find 'monitor' in scope". When such a template has no header, the build adds
a warning on the line of the first name it uses: name the template from its view with
`@ESWTemplate("show.live.hesw")`, or declare its inputs in a header such as
`<%! var monitor: Monitor %>`. A template that deliberately uses only global names can
start with an empty `<%! %>` header to silence the warning.

### A live template renders a String

Only `.live.hesw` templates are live. A template named `show.live.esw` is a text
template, so its `render()` returns `String`, and the error appears where a live view
returns it as `ESWLiveRender`. The build warns on the template's first line; rename it
to `show.live.hesw`.

### Editing a template does not rebuild it

Use `ESWBuildPlugin` for file templates. It declares templates and Swift view files as
SwiftPM inputs. The deprecated `#render` macro reads files during expansion but does
not tell SwiftPM to rebuild when only that file changes; replace it with a generated
renderer or an `@ESWTemplate` view. Also ensure the target has not excluded its
`Views/` directory.

### The compiler cannot see a type or property

Header-based file templates need explicit imports for external types. Typed
templates inherit imports from their associated Swift file, and their generated
extension cannot access `private` or `fileprivate` members in another file.
Inline macros use the imports and values visible at their call site. Header
defaults do not create values for a macro expansion.

### An attribute expression is rejected

In HTML mode write `value={name}`, not `value="<%= name %>"`. For a component,
argument labels must match the Swift renderer. Their order matters only when the
compiler cannot see a single matching signature, such as in inline macros; see
<doc:ComponentsAndSlots>.

### `render` resolves to my view's method

Inside a method named `render`, Swift can resolve `render(content)` to that method
instead of ESW's global trusted-HTML helper. Use `ESWValue.safe(content)` for output
from a trusted renderer or slot. This is the same trust decision and still does
not sanitize arbitrary HTML.

### Two templates generate the same symbol

The plugin derives names from logical paths. `user-card.hesw` and `user_card.hesw`
both become `renderUserCard`. Rename one file. Nested names such as
`users/index.hesw` and `posts/index.hesw` remain distinct. Two templates
cannot both generate the same struct's `render()` method.

### File macros cannot read a template

Relative lookup starts at the calling Swift file, checking `Views/<path>` and
`<path>` for up to six directory levels. Absolute paths are accepted. File reads
may need `--disable-sandbox`; inline macros do not. `#render` is deprecated: replace
it with the build plugin's generated renderer or an `@ESWTemplate` view, which make
filesystem inputs explicit.

### A signed resource bundle fails in a synced folder

If macOS reports `resource fork, Finder information, or similar detritus not
allowed`, choose a SwiftPM scratch directory outside the File Provider-managed
checkout. The playground and live-demo launchers already do this. You do not need
to disable code signing or move source files merely to choose another build path.

### Live behavior differs from Phoenix

Use `esw-click`, `esw-submit`, and `esw-change` with an ESW HTTP adapter. HESW's
HEEx-inspired syntax does not imply Phoenix's transport, JavaScript client,
stateful components, or navigation APIs. Live state is process-local;
reconnecting to a retained instance differs from restarting the application.

### A template or view still uses `heex` or `LiveView`

ESW renamed the HTML-aware syntax to HESW and the live view protocol to
`Interactive`. `.heex` files, `#heex`, `--heex`, `TemplateSyntax.heex`, and
`LiveView` still work as deprecated aliases and will be removed in ESW 2.0.
Rename `.heex` and `.live.heex` files to `.hesw` and `.live.hesw`.

The `#render` file macro is also deprecated and will be removed in ESW 2.0. Call the
build plugin's generated renderer, such as `renderUsers(users:)`, or an
`@ESWTemplate` view's `render()` instead.
