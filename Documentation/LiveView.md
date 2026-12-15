# Live rendering for Peregrine

> Integration status: the adapter in this guide still imports the earlier
> `Peregrine` module. It needs a compatible framework checkout; the renamed
> `Roost` product alone does not satisfy that dependency. For current library
> APIs, start with the [ESWLive documentation](../Sources/ESWLive/ESWLive.docc/ESWLive.md).
> [Roost Playground](https://github.com/roost-framework/roost-playground) provides the separate
> integration for the renamed framework. Validation results below are historical.

ESW can now render a page from Swift state, handle browser events, and update the DOM without navigation. This is an initial implementation using SSE updates and POST events. It runs in one server process and uses its own protocol.

## Run the example

The development adapter expects `esw`, `Peregrine`, and `Nexus` as sibling checkouts. From this repository:

```bash
./scripts/live_demo.sh
```

Open `http://localhost:8097`. `PEREGRINE_HOST` and `PEREGRINE_PORT` override the address. The [example](../Integrations/PeregrineLive/Examples/LiveDemo/main.swift) includes a counter, a form with server validation/normalization, and a reorderable list with local drafts. Its `/server-update/:id` route is a development probe protected by the browser session and CSRF pipeline.

The launcher keeps SwiftPM build products in `~/Library/Caches/esw-live/<checkout-id>` on macOS. This avoids the code-signing failure caused by `com.apple.FinderInfo` attributes on generated resource bundles in file-provider-managed folders such as `Documents`. The checkout itself stays in place, and normal code signing remains enabled. Apple documents the rejected metadata in [QA1940](https://developer.apple.com/library/archive/qa/qa1940/_index.html). Override the build directory with `ESW_LIVE_SCRATCH_PATH` if needed; choose a local, unsynced directory. The browser harness uses the same launcher to locate the executable.

Use `./scripts/live_demo.sh build` to build without starting the server, `test` for adapter tests, and `bin-path` to print the executable directory. Additional SwiftPM options can follow the action, for example `./scripts/live_demo.sh run --skip-build`.

The adapter package has local dependencies intentionally. Publishing it requires coordinating package identities and versions with Peregrine/Nexus. SwiftPM currently warns about the local dependencies overriding Peregrine's remote identities and the upstream SwiftSyntax URL difference; these are not release validation results.

## A typed live view

```swift
import ESWLive

struct Counter: Interactive {
    func mount(_ context: LiveContext) async throws -> Int { 0 }

    func handleEvent(_ event: LiveEvent, state: Int) async throws -> Int {
        guard event.name == "increment" else { throw LiveError.invalidEvent }
        return state + 1
    }

    func render(_ count: Int) -> ESWLiveRender {
        #live("<button esw-click=\"increment\">Count: {count}</button>")
    }
}
```

`State` is any `Sendable` type; value types make state transitions straightforward. Mount and handlers can await I/O; template evaluation itself is synchronous. A handler returns the next state. Throwing leaves the previous state and HTML intact. Authorize domain operations inside handlers, and use transactions/idempotency where external effects require them.

`LiveContext.parameters` and `.session` are explicitly supplied by trusted server code. They are not merged with browser event values. `isConnected` is false for the initial HTTP render and true for the first stream mount. Mount must tolerate both calls. Reconnecting to an existing instance reuses its connected state and sends a fresh snapshot; a reload creates a new instance.

For file templates, the existing build plugin recognizes `Views/counter.live.hesw` and generates `renderCounterLive(...) -> ESWLiveRender`. Parameters, imports, HTML checking, escaping, components, and typed slots work as in ordinary HESW files. `#live` is the inline equivalent. Normal `.hesw`/`.esw` functions still return `String`; `#render` remains a String macro.

## Add it to a Peregrine app

Add the local integration package and its `ESWLivePeregrine` product to the application's `Package.swift`. Keep a stable adapter instance and a server-side session store:

```swift
import ESWLivePeregrine

@main
struct App: PeregrineApp {
    static let live = PeregrineLive(Counter())
    private let store = MemorySessionStore()
    var sessionStore: SessionStore? { store }
    var plugs: [Plug] { browserPlugs() }

    var routes: [Route] {
        GET("/") { conn in
            try await Self.live.render(conn, layout: { html in
                "<!doctype html><html lang=\"en\"><body>\(html)</body></html>"
            })
        }
        Self.live.routes
    }
}
```

The adapter serves `/_live/assets/:name`, `/_live/:id/stream`, and `/_live/:id/event`. Multiple view types need separate adapter paths. `render` emits the live root and an external module script; browser assets are bundled locally, including [Idiomorph 0.8.0 and its license](../Sources/ESWLive/Resources/ThirdParty.md).

Every instance belongs to a random owner token in the creating server session. A second session cannot connect or send events to it. The adapter checks POST CSRF itself even if the surrounding app omits `browserPlugs`. Keep the normal browser pipeline enabled for the rest of the app.

Use the `authorize` initializer closure to check access at HTTP mount and on each stream/event request; throw `LiveError.unauthorized` to deny access. Already-open streams do not rerun middleware for each update. Call `await live.invalidate(conn)` **before clearing the session** on logout or permission revocation. This closes existing streams and rejects mounts that were suspended when invalidation happened. Domain authorization still belongs in the event handler.

`live.host.send(id, event: LiveEvent(name: "refresh"))` delivers a trusted server event through the same queue and renderer. It bypasses browser ownership checks and must only be called from trusted application code. By default, sending the same event again returns its cached result. For broadcasts with a fresh ID on every send, the view can declare `static var cachesServerEventReplies: Bool { false }`. The host then processes each send independently and reserves the retry cache for client events. Closing a page during delivery reports `LiveError.closed` to the sender.

`host.shutdown()` permanently closes a host. Per-owner invalidation permits a later freshly authorized mount.

## Deferred reads

In an `Interactive` view, initialize a field such as `var score: AsyncResult<Int> = .loading`.
Call `assignAsync(\.score) { try await scores.read(id) }` inside a mount or handler.
The connected session runs the read after committing the loading state, and
publishes a patch on success or failure. Each field keeps only its newest load.
The session cancels pending work on close and keeps it across a stream reconnect.

Use this for independent reads. The result remains part of the state, so return
a compact value. See [the complete example and lifetime rules](../Sources/ESWLive/ESWLive.docc/LifecycleAndEvents.md#load-a-field-independently).

## Browser bindings

| Binding | Behavior |
| --- | --- |
| `esw-click="increment"` | Sends a click event; modified clicks retain browser behavior. |
| `esw-value-id="123"` | Adds `values["id"] == ["123"]` to the click payload. |
| `esw-submit="save"` on a form | Serializes successful fields and the submitter without navigation. |
| `esw-change="validate"` on a form/control | Sends input/change events, debounced by 150 ms by default, with the names of the fields the user has not changed yet. |
| `esw-debounce="300"` | Configures the change delay in milliseconds, bounded to 0–5000. |
| `esw-ignore` | Preserves an existing element's attributes and contents during morphing. Its parent can still remove it. |
| `esw-patch` on a link | Changes the URL without loading a page and sends it to `handleParams`; `esw-patch="replace"` replaces the history entry. |
| `esw-navigate` on a link | Opens another live page without a full load, from anywhere on the page; `esw-navigate="replace"` replaces the history entry. |
| `esw-confirm="Delete it?"` | Asks before an `esw-click`, `esw-submit`, `esw-patch` or `esw-navigate` does anything. |
| `esw-click-away="close"` | Sends an event when a click lands outside the visible element. |
| `esw-keydown="search"`, `esw-keyup` | Sends the key, in `values["key"]`, when it is pressed or released in the element or one of its controls, with the control's value in `values["value"]`. |
| `esw-window-keydown`, `esw-window-keyup` | The same for a key pressed anywhere on the page, such as a shortcut. |
| `esw-key="Escape"` | Limits a key binding to one key, ignoring case. |
| `esw-focus="name"`, `esw-blur="name"` | Sends an event when the element or one of its controls gains or loses focus, with the control's value. |
| `esw-throttle="500"` | Sends the first click, key, focus or blur event at once, then drops the element's next ones for that many milliseconds; clamped to 0–5,000 ms. |
| `esw-disable-with="Saving…"` | On a submit button, or on an `esw-click` button: disables it and shows this text until the event completes. |
| `esw-hook="Chart"` | Runs the JavaScript hook registered under that name when the element appears, changes, and leaves. |

Read `event.value("name")` for the first field value or `event.values["choice"]` for repeated fields. `event.isUsed("name")` is false while the user has not changed that field, so a view can hold back its validation error; a submit uses every field, and a field whose value the server replaces is unused again. Bracketed names remain strings; this layer does not decode nested form structures. File uploads are explicitly rejected. Change events do not currently include Phoenix's `_target` metadata.

Give forms, controls, and reorderable rows stable HTML IDs. The client preserves focus, selection, and dirty control values, including blurred controls. An acknowledgement releases only edits included in that event; newer edits remain protected. A native form reset, or `client.resetForm(form)`, restores the most recently rendered server values and cancels unsent debounced changes. It does not cancel events already sent or queued. Ignored regions are appropriate for independently managed widgets, not nested live views.

A hook file is a plain ES module, so it can import a JavaScript library from a pinned CDN URL or from a copy the application serves; no bundler is needed. `mounted()` creates the widget, `updated()` runs when a render changes the element and reads its `data-*` attributes again, and `destroyed()` releases the widget. Draw in a child marked `esw-ignore` so renders keep it:

```javascript
import { registerHooks } from "/_live/assets/esw-live.js";
import Chart from "https://cdn.jsdelivr.net/npm/chart.js@4.5.0/auto/+esm";

const points = el => JSON.parse(el.dataset.points);

registerHooks({
  Chart: {
    mounted() {
      const data = points(this.el);
      this.chart = new Chart(this.el.querySelector("canvas"), {
        type: "line",
        data: { labels: data.map(p => p.label), datasets: [{ data: data.map(p => p.value) }] },
      });
    },
    updated() {
      const data = points(this.el);
      this.chart.data.labels = data.map(p => p.label);
      this.chart.data.datasets[0].data = data.map(p => p.value);
      this.chart.update();
    },
    destroyed() { this.chart.destroy(); },
  },
});
```

```html
<div id="latency" esw-hook="Chart" data-points={pointsJSON}>
  <canvas esw-ignore></canvas>
</div>
```

`this.pushEvent("zoom", { level: "2" })` sends an event from a hook to the view. Every copy of the client shares one hook registry, so `registerHooks` can come from any URL that serves `esw-live.js`, or from `window.ESW.registerHooks`.

`esw-navigate` links and `LiveNavigation.navigate(to:)` move between live pages without a full load: the client fetches the page, closes the current views, swaps in the new `<body>`, title and inline head styles, and connects the new views; back and forward swap again. A page without a live view, with other stylesheets or head scripts, or that fails, loads in full. Scripts in the new `<body>` do not run. The window receives `esw:page-loading-start` and `esw:page-loading-stop` around a swap. Serving vendored files, or an import map for bare names such as `"chart.js"`, is the adapter's concern.

The live root exposes `data-esw-state`, `data-esw-revision`, and `aria-busy`. Subscribe directly to its `esw:status`, `esw:update`, `esw:error`, and cancelable `esw:reload` events for application UI. These custom events do not bubble. `esw:error` contains `detail.message`; no server exception details are sent to the browser. Controls are not automatically disabled. A no-op event still receives an acknowledgement and clears loading.

```javascript
import { connectLiveViews } from "/_live/assets/esw-live.js";
const client = connectLiveViews()[0];
client.push("refresh");
client.root.addEventListener("esw:error", event => {
  console.error(event.detail.message);
});
```

Page teardown disposes clients; a page restored from the browser's back/forward cache reconnects. Code removing a live root directly should call `client.dispose()` first.

An expired instance (a 204 stream response, or a 401, 403 or 404 event response) reports `expired` and is never silently remounted in place. By default the client then reloads the page, which mounts a fresh instance, unless:

- a control in any live root on the page holds an edit the server has not acknowledged; the page stays `expired` so the user or application can keep the input;
- the page was reloaded for this reason less than 10 seconds ago, which prevents reload loops. The time is kept in `sessionStorage`; when storage is unavailable the client never reloads;
- the document is hidden; the check runs again whenever the page becomes visible;
- a listener calls `preventDefault()` on the cancelable `esw:reload` event dispatched on each expired root (`detail.reason` is `"expired"`);
- the client was disposed, including during page teardown.

Several expired roots cause one reload. `esw:status` still fires with `expired` before any reload. To keep expired pages, as before:

```javascript
for (const client of connectLiveViews()) {
  client.root.addEventListener("esw:reload", event => event.preventDefault());
}
```

## Rendering, ordering, and recovery

`ESWLiveRender` separates literal spans from already-escaped dynamic values and keyed comprehensions. Its `html` property reconstructs them. Equal static arrays produce a patch containing only changed dynamic indices; different shapes send a complete snapshot. In live templates, each `:if` and unkeyed `:for` on an element or component occupies one stable slot holding a comprehension: unkeyed rows are identified by position, and an `:if` is zero or one row. Toggling a branch or adding and removing rows therefore sends a patch for that slot only, and a branch that stays rendered sends only its changed values. Removing a row from the middle of an unkeyed list makes the later rows resend their changed values; use `:key` when rows move. `<% %>` code inside such an element runs in a closure, so `break`, `continue` and `return` cannot leave it; this includes such elements inside a component's slot content. Free-form `<% if ... { %>` / `<% for ... { %>` blocks stay flat and change the shape; use `:if` / `:for` for stable shapes. String templates still compile the directives to plain `if` / `for`. A component that returns `String` is an opaque dynamic fragment. A component that returns `ESWLiveRender` occupies one nested slot, so its own values and the content of its slot parameters typed `ESWLiveRender` are diffed individually; deferred slots (`:let` content and `ESWSlot` entries) still render to `String`.

Use `:for={item in items} :key={item.id}` on an HTML element or function component for keyed wire-level list diffs. Each comprehension occupies one dynamic slot. Its `keyed` patch contains an optional replacement `order` and only changed `entries`; existing rows are recursively diffed, new rows receive snapshots, and omitted identities in a replacement order are deleted. Nested keyed lists are supported. A string update clears any previous keyed value at that slot. Keys must be stable, unique `Encodable` values; duplicate or unencodable keys fall back to a full HTML fragment. `:key` needs `:for` and is rejected on slots.

Calling a template evaluates its Swift expressions. A `CachedInteractive` view can reuse a fragment by passing its explicit inputs to `cache.fragment(_:input:_:)`, which skips the fragment closure when the inputs compare equal. The session keeps entries for the fragments used in its latest render. `:key` does not generate an HTML attribute; explicit stable `id` attributes preserve DOM nodes in Idiomorph. Serve the bundled browser assets and Swift runtime from the same version so the client understands keyed patches.

An explicit queue serializes each entire async handler, state commit, and publication. Actor isolation alone would permit interleaving across suspension points. Successful events produce a revision, base revision, event ID, and patch. SSE and POST carry the same result and may arrive in either order; the browser applies the render once.

The host caches the last 128 retryable outcomes, including handler failures. Retrying an ID with the identical payload returns its original result. Changing its payload is rejected. Browser events require a base revision. Every admitted handler outcome consumes a revision, including failures, so an evicted old request cannot execute again. A failed handler publishes an empty update without acknowledging dirty fields. Pre-admission errors (such as a stale revision or full queue) do not consume a revision.

The browser retains IDs after lost responses or truncated JSON bodies. It reconnects with a full snapshot and retries the same event. Cached acknowledgements reconcile normalized form values even if the snapshot arrived first. A gap, malformed update, or rejected event triggers a bounded reconnect delay. Explicit event failures are surfaced rather than silently reissued with new IDs. Accepted mutations continue after HTTP request cancellation; retries can retrieve their result.

SSE sends UTF-8 JSON events and 15-second comment heartbeats. Writers await socket writes. Slow consumers are disconnected when bounded queues fill and recover with a snapshot; this implementation does not promise replay using `Last-Event-ID`. Missing/expired instances return HTTP 204 to stop EventSource reconnection. The protocol is transport-independent at the session layer; a future WebSocket adapter can reuse it.

## Resource limits

| Resource | Default |
| --- | --- |
| Instances per host, including pending mounts | 1000; configurable |
| Instances per owner, including pending mounts | 16; configurable; a mount at the limit closes the owner's oldest instance without a subscriber, or is rejected if all are connected |
| Instance lifetime | One hour from mount; configurable, not extended by activity |
| Idle timeout without a subscriber | 30 seconds; configurable |
| Pending session operations | 32; configurable on `LiveSession` |
| Concurrently assigned fields | 32 per session, set by `queueLimit` |
| Session update queue / HTTP forwarding queue | 16 entries each |
| Browser event queue | 64 events |
| Remembered event outcomes | 128 per instance |
| POST body / aggregate event values | 64 KiB |
| Event ID / event name | 128 UTF-8 bytes each |
| Field names / values per field | 128 each; keys at most 256 UTF-8 bytes |

Every page render mounts an instance, so instances whose page never connects (crawlers, reloads, closed tabs) would otherwise hold capacity for the full lifetime. An instance with no subscriber, because it never connected or its stream ended, closes after the idle timeout. The timeout counts from when the server sees the stream end, not from when the browser left: with 15-second heartbeats and no notice of the peer closing, Roost Playground 1.0.4 expired a cleanly closed connection's instance between 56 and 83 seconds after the close, and a connection that drops without closing is not noticed until the transport gives up. A subscription within that period cancels the timer, so an ordinary reconnect keeps its state; the default leaves room for EventSource's few-second reconnect and the client's 5-second maximum resync delay. The per-owner bound stops one owner from filling the host; other owners are unaffected. The lifetime still applies to connected instances.

Expired or invalidated instances close streams and cancel pending work before it can commit further state. Swift cancellation is cooperative: application I/O and user-created background tasks still need their own cancellation/resource management. The runtime cannot roll back external side effects.

## Validation

Run from the repository root:

```bash
swift test
python3 scripts/check_integration.py --peregrine ../Peregrine
./scripts/live_demo.sh test
./scripts/live_demo.sh build
npm ci --prefix BrowserTests
npm test --prefix BrowserTests
npm run test:keyed --prefix BrowserTests
```

Verified on 2026-10-04: 253 core Swift tests and 2 adapter tests passed, along with the compiler integration script and the real-browser suite. The demo screenshot was visually reviewed.

The independent `test:keyed` suite compiles the Swift build-plugin fixture and applies its encoded patches in JavaScript and a real browser. It verifies insertion, reordering, row edits, deletion, empty lists, nested `:if` / unkeyed `:for` slots, fallback/recovery, malformed-patch rejection, and preservation of focused draft inputs and selection. It also runs the existing form/DOM client regressions. This suite does not require the legacy Peregrine adapter.

The browser harness uses installed Google Chrome on macOS, or Playwright Chromium otherwise (`cd BrowserTests && npx playwright install chromium`). It starts its own loopback server on a free port and shuts it down. The screenshot is written to `BrowserTests/artifacts/live-demo.png`.

Coverage includes compiled live templates and typed slots, escaping, dynamic/shape changes, concurrent suspended handlers, successful/failed retry deduplication, cache eviction, queue capacity, cancellation, owner isolation, CSRF, payload validation, invalidation during suspended mount, lifetime and idle expiry, per-owner eviction, and reconnect. Real browser checks cover SSR, clicks, forms, submitters, repeated fields, focus/selection, keyed rows, dirty text/checkbox/select/textarea values, reset, ignored DOM, offline recovery, lost/truncated acknowledgements, no-op/error completion, and revision gaps. In-process Peregrine tests check route/security behavior; writer-based SSE is validated over real HTTP in the browser harness.

## Boundaries

This does not implement Phoenix wire compatibility, cross-node session storage, uploads, nested stateful live components, async template expressions, user-task lifecycle hooks, or template dependency tracking. State and retry history do not survive process restart. Distributed deployment needs sticky routing or a shared live-session design. Hosted proxy behavior, Linux, and comparative performance have not been validated here.

See [the primary-source research](LiveViewResearch.md) for the lifecycle, protocol, and DOM decisions behind this implementation.
