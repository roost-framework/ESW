# Browser and HTTP integration

Connect a live host to the bundled browser client through authenticated routes.

## Overview

### Adapter responsibilities

An adapter owns a stable ``LiveHost`` and connects it to the web framework:

1. Authenticate and authorize the initial request, obtain a trusted owner token,
   and call `host.mount(owner:context:)`.
2. Render the returned HTML inside a root with a stable `id`, `data-esw-live`,
   `data-esw-id`, `data-esw-stream`, `data-esw-event`, and `data-esw-csrf` attributes.
   Escape all attribute values. Initially set `data-esw-state="connecting"`.
3. Serve all modules supplied by ``LiveAssets/javascript(named:)`` as JavaScript,
   keeping `esw-live.js` and its relative `live-render.js` / `idiomorph.js` imports together. Include
   `esw-live.js` with `<script type="module" ...>`.
4. Reauthorize stream and event requests, check ownership, and protect event POSTs
   against CSRF. Validate JSON content type, body size, and a nonnegative base revision.
5. Forward `host.subscribe` updates as SSE messages named `update`, with JSON data.
   Return the same codable `LiveUpdate` as the POST event response.
6. Close streams and shut down the host when the server stops. Invalidate the
   owner's instances on logout or permission revocation.

Keep stream/event URLs on the same origin as the page. Send full snapshots on
reconnect. Apply bounded forwarding queues and await network writes; the session's
buffer limit alone does not bound every queue in an HTTP adapter. A missing or
expired stream should return HTTP 204 so EventSource stops retrying.

`host.mount(owner:context:)` throws `LiveError.capacity` when the host is full.
Answer that page request with HTTP 503 rather than letting it surface as an
unhandled error.

The idle timeout starts when the adapter ends the subscription, not when the
browser leaves. An adapter that notices a closed connection only through a failed
heartbeat write ends the subscription a few heartbeat intervals later, and a
connection that drops without closing (a sleeping laptop, a lost network) is not
noticed until the transport gives up. If host capacity matters, end the
subscription when the framework reports that the peer closed, or shorten the
heartbeat.

The development adapter uses a 64 KiB POST-body limit and 15-second SSE comment
heartbeats. These are adapter choices, separate from the Swift event-value limit.
Avoid exposing server exception details in browser error responses.

### Declarative bindings

| Binding | Behavior |
| --- | --- |
| `esw-click="increment"` | Sends a click event; modified clicks keep browser behavior. |
| `esw-value-id="123"` | Adds `values["id"] == ["123"]` to that click. |
| `esw-submit="save"` on a form | Sends successful fields and the submitter without navigation. |
| `esw-change="validate"` on a form or control | Sends input/change events, debounced by 150 ms by default. |
| `esw-debounce="300"` | Changes that delay; clamped to 0–5,000 ms. |
| `esw-ignore` | Preserves an existing element's attributes and children during morphing. Its parent can still remove it. |
| `esw-patch` on a link | Changes the URL without loading a page and sends it to ``Interactive/handleParams(_:state:)``. `esw-patch="replace"` replaces the history entry instead of adding one. |
| `esw-navigate` on a link | Opens another live page without a full load; it works anywhere on the page, such as in the layout's menu. `esw-navigate="replace"` replaces the history entry. |
| `esw-confirm="Delete this monitor?"` | Asks this question before an `esw-click`, `esw-submit`, `esw-patch` or `esw-navigate` does anything; on a submit button, it applies to that button. |
| `esw-click-away="close"` | Sends an event when a click lands outside the element while it is visible, such as to close a menu. |
| `esw-keydown="search"`, `esw-keyup` | Sends the key, in `values["key"]`, when it is pressed or released in the element or one of its controls, with the control's value in `values["value"]`. |
| `esw-window-keydown`, `esw-window-keyup` | The same for a key pressed anywhere on the page, such as a shortcut. |
| `esw-key="Escape"` | Limits a key binding to one key, ignoring case. |
| `esw-focus="name"`, `esw-blur="name"` | Sends an event when the element or one of its controls gains or loses focus, with the control's value. |
| `esw-throttle="500"` | Sends the first click, click-away, key, focus or blur event at once, then drops the element's next ones for that many milliseconds; clamped to 0–5,000 ms. |
| `esw-disable-with="Saving…"` | On a submit button, or on an `esw-click` button: disables it and shows this text until the event completes. |
| `esw-hook="Chart"` | Runs the JavaScript hook registered under that name when the element appears, changes, and leaves. |

```html
<form id="profile" esw-submit="save" esw-change="validate">
  <label for="name">Your name</label>
  <input id="name" name="name" value={name} />
  <button type="submit">Save</button>
</form>
```

While an event is in progress, the element that sent it carries a class named after
its binding, as Phoenix does: `esw-click-loading`, `esw-submit-loading` on the form,
`esw-change-loading`, `esw-keydown-loading`, and so on. A render that arrives in the
meantime keeps the class and the `esw-disable-with` text; the content it renders
appears when the event completes.

```css
.esw-submit-loading { opacity: 0.6; }
```

Use stable IDs for forms, controls, and reorderable rows. The client preserves
focus, selection, and dirty control values. Acknowledgements release edits included
in their event; newer edits stay protected. These bindings do not provide file
uploads, nested form decoding, or Phoenix `_target` metadata.

### Keep a dialog open during validation

Give each `<dialog>` a stable, unique ID and open it with `showModal()`.
Live updates preserve that modal and update its contents, including field
errors. Leave off `esw-ignore` so those updates reach the form. Use `close()`
or Escape to dismiss it. The server can also remove the dialog after a save.
Use a different ID when switching records so a replacement starts closed.

### Keep errors off fields nobody has filled in

Validating a whole form on every change would show "is required" under fields the
user has not reached yet. An `esw-change` event therefore lists those fields in
``LiveEvent/unused``, and ``LiveEvent/isUsed(_:)`` answers for one name, like
Phoenix's `used_input?`:

```swift
case "validate", "save":
    var errors = validate(event.values)          // ["url": "is required", …]
    errors = errors.filter { event.isUsed($0.key) }
    next.form = Form(values: event.values, errors: errors)
```

- A field is used once its user changes it. Submitting a form uses every field in
  it, so a submit lists none and shows every error.
- A field is unused again when the server replaces its value, as when the view
  empties the form after saving, and after a form reset.
- Hidden fields and buttons are never listed. A box that was never checked is.
- Events that do not come from a form list nothing.

### Keep state in the URL

Filters, pages, and tabs belong in the URL, so that a reload, a bookmark, or the
back button shows the same view. ``Interactive/handleParams(_:state:)`` reads them,
like Phoenix's `handle_params`:

```swift
func handleParams(_ location: LiveLocation, state: State) async throws -> State {
    var next = state
    next.status = Status(rawValue: location.value("status") ?? "") ?? .all
    next.monitors = try await monitors(status: next.status)
    return next
}

func render(_ state: State) -> ESWLiveRender {
    #live("""
    <a href="/monitors?status=down" esw-patch>Down</a>
    """)
}
```

ESW calls it in four cases:

- after each mount, when the adapter sets ``LiveContext/location`` to the page's URL;
- when the user follows an `esw-patch` link: the client changes the URL without
  loading a page and sends the new one;
- when the user goes back or forward to such a URL, in each live root of the page
  that has changed the URL;
- after a handler calls ``LiveNavigation/patch(to:replace:)``, with the state the
  handler returns.

The URL comes from the browser, so treat its parameters like form input. Fall back
to a default for a value you cannot use, rather than throwing: the address bar
already shows the new URL, and a handler that throws keeps the previous state.

A patch keeps the page and its live instance, so only use it between URLs that the
same view renders. A plain link loads its page as usual. To leave the view after an
event, such as a save, call ``LiveNavigation/navigate(to:)`` or
``LiveNavigation/redirect(to:)``. Each accepts only a path on the same site, so a
`return_to` parameter cannot send the user elsewhere.

### Move between live pages

An `esw-navigate` link, or ``LiveNavigation/navigate(to:)`` from a handler, opens
another page like Phoenix's live navigation: the client fetches the page, closes the
current page's live views, swaps in the new `<body>`, title and inline head styles,
and connects the new page's views. Scripts and stylesheets already loaded stay, so
hooks keep working and nothing flashes. Back and forward swap the pages again.

```html
<nav><a href="/monitors" esw-navigate>Monitors</a> <a href="/incidents" esw-navigate>Incidents</a></nav>
```

The client loads the page in full instead, as a plain link would, when the page has
no live view, links other stylesheets or head scripts, answers with an error, or
redirects to another site. Scripts inside the new `<body>` do not run, so load
scripts from the `<head>`. The window receives `esw:page-loading-start` and
`esw:page-loading-stop` events around a swap, for a progress bar.

### Set the page title

A view whose title depends on its state, such as the record it shows, returns it
from ``Interactive/title(_:)``, like Phoenix's `page_title`:

```swift
func title(_ state: State) -> String? { state.monitor.name }
```

The adapter puts ``LiveMount/title`` in the first response's `<title>`. Every
update then carries the title of its state, and the client sets `document.title`
to it, so the tab follows a rename or a patch to another record. A view that
returns `nil`, the default, keeps the title the page was served with.

### JavaScript access

```javascript
import { connectLiveViews } from "/_live/assets/esw-live.js";

const client = connectLiveViews()[0];
client.push("refresh");
client.root.addEventListener("esw:error", event => {
  console.error(event.detail.message);
});
```

A hook connects an element to JavaScript, such as a chart library, like Phoenix's
`phx-hook`. Register hooks by name; those registered after the page connected also
mount on the elements already there:

```javascript
import { registerHooks } from "/_live/assets/esw-live.js";

registerHooks({
  Chart: {
    mounted() { this.chart = drawChart(this.el.querySelector("canvas"), this.el.dataset.points); },
    updated() { this.chart.update(this.el.dataset.points); },
    destroyed() { this.chart.destroy(); },
  },
});
```

```html
<div id="latency" esw-hook="Chart" data-points={points}>
  <canvas esw-ignore></canvas>
</div>
```

`this.el` is the element, and `this.pushEvent("zoom", { level: "2" })` sends an event
to the view. Every copy of the client shares one registry, so a hooks file can import
`registerHooks` from any URL that serves `esw-live.js`, or call
`window.ESW.registerHooks` without importing anything. `updated()` runs after a render that changes the element. A render
replaces the element's content, so put the DOM a hook draws in a child marked
`esw-ignore`. Give hooked elements a stable `id`. An error thrown by a hook is
reported as an `esw:error` event.

#### Use a JavaScript library in a hook

ESW needs no bundler: a hook file is a plain ES module, so it can import a library
from a CDN or from a copy your application serves. Pin the version. This hook draws
the element's points with Chart.js:

```javascript
import { registerHooks } from "/_live/assets/esw-live.js";
// Or a copy you serve, such as "/vendor/chart.js/auto.js".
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

The view renders the data as a JSON string in a `data-*` attribute; `updated()` runs
when that attribute changes and reads it again. The canvas is marked `esw-ignore`,
so a render keeps what the library drew, and `destroyed()` releases the chart when
the element leaves. How the application serves vendored files, or maps a bare
name such as `"chart.js"` with an import map, is up to its adapter.

The asset prefix above is an adapter convention; use the route installed by your
application. `connectLiveViews()` reuses existing clients for roots it has already
connected. Events queue until a connection is ready, with a 64-event browser limit.

If the browser goes offline or a POST has not returned a complete response
within 15 seconds, the client aborts the request. It keeps the queued event
and retries with the original ID and base revision after reconnecting.
The server may already have committed it. Deduplication is scoped to the
same live instance. Use durable idempotency keys for external side effects
that must survive a process restart.

The root exposes `data-esw-state`, `data-esw-revision`, and `aria-busy`, plus
`esw:status`, `esw:update`, `esw:error`, and cancelable `esw:reload` custom events. Listen on the root because
these events do not bubble. Controls are disabled only by `esw-disable-with`.

A native form reset or `client.resetForm(form)` restores the most recent server
values and cancels unsent debounced changes. It does not cancel queued or sent
events. Call `client.dispose()` before removing a root yourself. Normal page
teardown disposes clients, and back/forward-cache restoration reconnects them.

### Expired instances

An expired instance is never silently reset in place. The root reports `expired`
(after a 204 stream response or a 401, 403 or 404 event response), then the
client reloads the page by default, which mounts a fresh instance. It stays
`expired` instead when:

- any live root on the page has a control with an edit the server has not
  acknowledged, so unsent input is never discarded;
- the page was automatically reloaded for this reason less than 10 seconds ago,
  remembered in `sessionStorage`; without storage the client never reloads;
- the document is hidden; the check runs again when the page becomes visible;
- a listener calls `preventDefault()` on the cancelable `esw:reload` event
  dispatched on each expired root, with `detail.reason == "expired"`;
- the client was disposed, including during page teardown.

Several expired roots cause a single reload. Opt out per occurrence with:

```javascript
client.root.addEventListener("esw:reload", event => event.preventDefault());
```

### Existing applications

[Roost Playground](https://github.com/roost-framework/roost-playground) contains an adapter
for the renamed Roost framework. The `Integrations/PeregrineLive` package in this
repository still targets the earlier Peregrine module and needs a compatible
checkout. These integrations use ESW's protocol; the Phoenix JavaScript client
cannot connect to it.
