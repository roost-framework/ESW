# Writing an interactive view

Describe state transitions in Swift and render them with an ESW live template.

## Overview

### Add the runtime

Add `.product(name: "ESWLive", package: "esw")` to your application target using
the local development ESW dependency. `import ESWLive` also makes `ESW` available.
The current package requires Swift 6.3+ and macOS 14+.

### Define the view

```swift
import ESWLive

struct Counter: Interactive {
    func mount(_ context: LiveContext) async throws -> Int { 0 }

    func handleEvent(_ event: LiveEvent, state: Int) async throws -> Int {
        guard event.name == "increment" else { throw LiveError.invalidEvent }
        return state + 1
    }

    // swiftformat:disable:next unusedArguments
    func render(_ count: Int) -> ESWLiveRender {
        #live("""
        <section>
          <output id="count">{count}</output>
          <button type="button" esw-click="increment">Add one</button>
        </section>
        """)
    }
}
```

For a parameter used only inside a template, `#live("<p>{count}</p>", using: count)`
also keeps the Swift reference visible to SwiftFormat. This works even for an
unlabelled parameter such as `_ count: Int`.

The view and its associated state must be `Sendable`. Prefer value types for
state; return a new value from each event handler. Mount and handlers can await
I/O. Rendering is synchronous. Authorize domain operations in the handler before
performing external effects.

The formatter guard prevents SwiftFormat from removing a binding referenced only
inside the template string.

### Reuse a fragment between events

Conform to ``CachedInteractive`` when part of a view takes significant work to render.
Implement `render(_:cache:)` and pass the values that determine the fragment's output
to ``LiveRenderCache/fragment(_:input:_:)`. For example, a dashboard can keep its
ranked scores when an event changes only the selected tab.

```swift
// In a CachedInteractive dashboard whose State holds scores and selectedTab.
func render(_ state: State, cache: inout LiveRenderCache) -> ESWLiveRender {
    let ranking = cache.fragment("ranking", input: state.scores) { scores in
        let ranked = scores.sorted(by: >)
        return #live("<ol><li :for={score in ranked}>{score}</li></ol>")
    }
    return #live("<section><h2>{state.selectedTab}</h2>{ranking}</section>")
}
```

The session calls the closure the first time and whenever its input changes. The
disconnected and connected mounts each start fresh. Omitting a fragment for one
render drops its entry, so a hidden section evaluates again when it returns.
Each live instance owns its entries. A direct `render(_:)` outside a session
produces a fresh snapshot.

Give each computation a stable ID that is unique within one render. In a list,
include the row's stable identifier. A duplicate causes the session to throw
``DuplicateLiveFragmentID`` and retain its last committed render and cache.
Inputs must be `Equatable` and `Sendable`. Capture a value snapshot of everything
the closure reads, including locale, permissions or a data revision if they affect the
result. A mutable reference compared by identity cannot detect in-place changes.
The cost of comparing the input is paid on every call. Ordinary template expressions
outside these fragments continue to run on each render.

### Exercise it without an HTTP server

```swift
func exerciseCounter() async throws {
    let session = try await LiveSession(view: Counter())
    let connected = try await session.connect()
    let event = LiveEvent(
        id: "increment-1",
        name: "increment",
        baseRevision: connected.revision
    )

    let update = try await session.handle(event)
    let retried = try await session.handle(event)
    precondition(update == retried)

    let html = await session.html
    print(html)
    await session.close()
}
```

The identical retry returns its remembered outcome rather than incrementing
again. The example deliberately supplies a base revision so a delayed retry is
also rejected after its remembered outcome has been evicted.

### Read form values

Fields arrive as `[String: [String]]`. Use ``LiveEvent/value(_:)`` for a single
value and `event.values["tag"]` for repeated values:

```swift
let submittedName = event.value("name") ?? ""
let selectedTags = event.values["tag"] ?? []
```

These are browser inputs, separate from ``LiveContext/session``. Validate and
normalize them in the handler. Bracketed field names are not decoded into nested
objects, and the bundled client rejects file uploads.

### Connect it to an application

For a one-file application, the separate
[Roost Playground](https://github.com/roost-framework/roost-playground) supplies the server
and browser shell using the renamed Roost framework. It requires the same local
development dependencies as this runtime.

For your own integration, use <doc:BrowserIntegration> to implement the HTTP
boundary around ``LiveHost``. The repository's historical `ESWLivePeregrine`
adapter is reference code for that boundary; it still names the old Peregrine
product and is not interchangeable with a Roost-only checkout.
