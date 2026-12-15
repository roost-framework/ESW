# Lifecycle, events, and ownership

Understand when a view mounts, how retries work, and when its state disappears.

## Overview

### Two mount phases

1. Creating a ``LiveSession`` calls `mount` with `isConnected == false` and renders
   initial HTML for the HTTP response.
2. The first `connect()` or `subscribe()` calls `mount` again with
   `isConnected == true`. That state replaces the initial state and advances the revision.
3. Further connections reuse connected state and receive a complete snapshot.

When ``LiveContext/location`` is set, ``Interactive/handleParams(_:state:)`` runs
after each of the two mounts, with the state the mount returns.

Mount must tolerate both calls. Avoid unconditional, non-idempotent external work
in mount. `LiveContext.parameters` and `.session` are chosen by the server adapter;
route/query data still needs application validation, and session data must come
from a trusted source.

### Load a field independently

Use ``AsyncResult`` for a secondary read, such as a score that can arrive
after the rest of the page. A view can call `assignAsync` from its mount,
parameter handler, or event handler.

```swift
struct Scoreboard: Interactive {
    struct State: Sendable { var score: AsyncResult<Int> = .loading }
    let readScore: @Sendable () async throws -> Int

    func mount(_ context: LiveContext) async throws -> State {
        assignAsync(\.score, readScore)
        return State()
    }

    func handleEvent(_ event: LiveEvent, state: State) async throws -> State {
        guard event.name == "refresh" else { throw LiveError.invalidEvent }
        assignAsync(\.score, readScore)
        return state
    }

    func render(_ state: State) -> ESWLiveRender {
        let label: String
        switch state.score {
        case .loading: label = "Loading…"
        case .success(let score): label = String(score)
        case .failure: label = "Score unavailable"
        }
        return #live("<p>{label}</p><button esw-click=\"refresh\">Refresh</button>")
    }
}
```

The first HTTP render uses the initial placeholder. Only a successful connected
mount or handler starts work, after the loading state renders successfully.
Requesting a field twice in one transition starts only the last load. A replay
of a cached event never starts it again. Other events continue to run.

When a load returns, the session updates that field on the latest state and
publishes a revision without a browser event ID. A completion during an event
waits until that event finishes. A failed load changes the field to `.failure`.
An invalid deferred render, such as duplicate fragment IDs, closes the session.

A new assignment to the same field or a handler returning a concrete value for
it cancels the previous task. Cancellation is cooperative. Late results from
replaced tasks are ignored. Reconnecting to an existing session reuses pending
loads. Closing or expiring it cancels them.

Pass only the identifiers and services the read needs. The task runs outside the
request's task-local scope. Recheck access for private data and refresh or clear
the field when its owner or query changes. Keep writes in an authorized event
handler. The session retains completed values, so project large queries down to
the data needed for rendering.

### Serialized event handling

The session queues the entire async operation, including suspension, render,
state commit, and publication. A successful handler advances the revision even
when its HTML does not change. Throwing retains the previous state and HTML,
advances the revision, and publishes an empty patch without a successful event ID.

Payload, lifecycle, queue-capacity, and stale-revision errors rejected before
handler admission do not consume a revision. ``LiveError`` describes runtime
rejections; application handlers can throw their own errors too.

Request cancellation does not cancel an accepted mutation. Session closure cancels
its jobs cooperatively and prevents further state commits. Neither mechanism can
roll back database writes, network requests, or other external effects; those
operations need the application's transaction and idempotency policy.

### Retrying and resynchronizing

Each instance remembers up to 128 retryable event outcomes, including failures.
An identical event ID and payload returns the original outcome. Reusing the ID
with different content produces ``LiveError/reusedEventID``.

Browser events must supply the current `baseRevision` through the HTTP adapter.
After an outcome leaves the retry cache, that old revision prevents re-execution.
The low-level Swift API permits nil revisions for trusted server events; it cannot
provide that eviction protection when no revision is supplied.

Updates carry a revision, optional base revision, patch, and optional successful
event ID. A nil base revision denotes a complete snapshot. The bundled browser
client can receive the same update through POST and SSE and applies it once.
Reconnection resynchronizes with a full snapshot, not replay from `Last-Event-ID`.

A session supports one current subscription: opening a new one finishes the
previous stream. Slow consumers are disconnected if their bounded buffer fills.

### Own instances with a host

``LiveHost`` binds each random instance ID to a nonempty owner token. The adapter
must obtain that token from a trusted server-side session, never from an arbitrary
browser field. IDs identify instances; they are not authorization credentials.

Use `mount(owner:context:)`, `subscribe(_:owner:)`, and `handle(_:owner:event:)`
at browser-facing boundaries. Call `invalidate(owner:)` before clearing a login
session or after permissions are revoked. It closes existing streams and prevents
already-suspended mounts from registering for that owner.

`send(_:event:)` bypasses owner checks for trusted server events. Never expose
it as an unauthenticated route. It uses the same session handler and needs a
connected instance. If closing the page cancels delivery, the sender receives
``LiveError/closed``.

By default, the host remembers replies to server events too. An adapter that
creates a fresh event for each broadcast and never retries it can set
``Interactive/cachesServerEventReplies`` to `false`. Each send then executes once
per call, even if the caller repeats an ID. These deliveries still validate
payloads, check revisions and publish updates, but retain neither patches nor
errors in the retry cache. Browser requests keep their full retry history.

`remove(_:owner:)` removes one owned instance. `shutdown()` permanently closes the
host. An invalidated owner may mount again after the application's authorization
has succeeded; a shut-down host cannot accept new mounts.

### Resource limits

| Resource | Default |
| --- | --- |
| Host instances, including pending mounts | 1,000; configurable on `LiveHost`. |
| Instances per owner, including pending mounts | 16; configurable on `LiveHost`. At the limit, the owner's oldest instance without a subscriber is closed; if all are connected, the mount throws `LiveError.capacity`. |
| Instance lifetime | One hour from completed mount; configurable and not extended by activity. |
| Idle timeout | 30 seconds without a subscriber, whether never connected or after the stream ended; configurable on `LiveHost`. A subscription within it keeps the instance. |
| Pending session operations, including the running one | 32; configurable on `LiveSession`. |
| Concurrently assigned fields | 32 by default, bounded separately by the same `queueLimit`. |
| Buffered stream updates | 16; configurable on `LiveSession`. |
| Remembered retryable event outcomes | 128. |
| Event ID and name | 128 UTF-8 bytes each; nonempty. |
| Distinct field names / values per field | 128 each. |
| Unused field names | 128. |
| Field-key length | 256 UTF-8 bytes. |
| Aggregate field keys, values, and unused names | 65,536 UTF-8 bytes. |

An instance whose page never connects, or whose stream ends without a reconnect,
closes after the idle timeout, so abandoned page loads do not hold host capacity
for the full lifetime. The timeout counts from when the adapter ends the
subscription, which can be later than when the browser left (see <doc:BrowserIntegration>).
All state, streams, and retry history are process-local. Expiry closes the
instance; a browser reload creates a new one. The bundled client reloads the page
by itself when an instance has expired, unless a control holds unsent edits, the
page is hidden, it already reloaded for this reason within 10 seconds, or the
application cancels the `esw:reload` event (see <doc:BrowserIntegration>). There is no cross-node registry,
restart persistence, nested stateful live components, or managed lifecycle for
tasks created by application code.
