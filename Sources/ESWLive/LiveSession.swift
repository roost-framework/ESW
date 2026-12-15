import ESW
import Foundation

/// One server-owned view. An explicit queue covers the entire async mutation,
/// because actor isolation alone permits other events to run during `await`.
public actor LiveSession<View: Interactive> {
    private let view: View
    private let context: LiveContext
    private var state: View.State
    private var renderCache = LiveRenderCache()
    private var rendered: ESWLiveRender
    private var revision = 0
    private var connected = false
    private var closed = false
    private var tail: Task<LiveUpdate, any Error>?
    private var tailID: UUID?
    private var jobs: [UUID: Task<LiveUpdate, any Error>] = [:]
    private var replies: [(LiveEvent, Result<LiveUpdate, any Error>)] = []
    private var subscribers: [UUID: AsyncStream<LiveUpdate>.Continuation] = [:]
    private let queueLimit: Int
    private let streamLimit: Int
    // Idle expiry, enabled by ``LiveHost``: subscriptions in progress and the timer.
    private var attaching = 0
    private var idleGrace: Duration?
    private var idleTimer: (token: UUID, task: Task<Void, Never>)?
    private var onIdleExpiry: (@Sendable () -> Void)?

    /// Mounts and renders a disconnected instance.
    /// - Parameters:
    ///   - view: The application's state, event, and rendering implementation.
    ///   - context: Server-supplied mount inputs.
    ///   - queueLimit: Maximum accepted operations, including the running one; must be positive.
    ///   - streamLimit: Maximum buffered updates for a subscriber; must be positive.
    /// - Throws: An error from the view's initial mount or duplicate fragment IDs in its render.
    public init(view: View, context: LiveContext = .init(), queueLimit: Int = 32, streamLimit: Int = 16) async throws {
        precondition(queueLimit > 0 && streamLimit > 0)
        self.view = view
        self.context = context
        self.queueLimit = queueLimit
        self.streamLimit = streamLimit
        var initial = try await view.mount(context)
        if let location = context.location { initial = try await view.handleParams(location, state: initial) }
        self.state = initial
        // The connected mount may load different data, even when its state compares equal.
        var disconnectedCache = LiveRenderCache()
        self.rendered = try disconnectedCache.render(view, initial)
    }

    /// The complete HTML of the latest committed state.
    public var html: String { rendered.html }
    /// The structured render of the latest committed state.
    public var snapshot: ESWLiveRender { rendered }
    /// The view's ``Interactive/title(_:)`` for the latest committed state.
    public var title: String? { view.title(state) }
    /// The number of open subscribers. A new subscription replaces the previous one.
    public var subscriberCount: Int { subscribers.count }

    /// Mounts connected state once and returns a complete snapshot.
    /// Further calls reuse the connected state without remounting it.
    public func connect() async throws -> LiveUpdate { try await enqueue(.connect) }

    /// Queues an event, then commits and publishes its resulting render.
    ///
    /// Call ``connect()`` or ``subscribe()`` before sending events. Up to 128 admitted
    /// outcomes, including handler failures, are remembered for identical retries.
    /// A supplied base revision must match unless a cached outcome is returned.
    /// Handler failures retain state but consume a revision and publish an empty patch.
    /// Cancellation of the calling task does not cancel an accepted mutation.
    ///
    /// - Throws: Payload, lifecycle, capacity, or revision errors, or the handler's error.
    public func handle(_ event: LiveEvent) async throws -> LiveUpdate {
        try event.validate()
        return try await enqueue(.event(event, cacheReply: true))
    }

    func handleServerEvent(_ event: LiveEvent) async throws -> LiveUpdate {
        try event.validate()
        do {
            return try await enqueue(.event(event, cacheReply: View.cachesServerEventReplies))
        } catch is CancellationError where closed {
            // Closing the page cancels queued deliveries. Keep cancellations from
            // an open page's handler visible to the sender.
            throw LiveError.closed
        }
    }

    /// Reconnection always starts with a full snapshot. Slow consumers are
    /// disconnected when their bounded queue fills, then reconnect to resync.
    public func subscribe() async throws -> AsyncStream<LiveUpdate> {
        attaching += 1
        scheduleIdleExpiry()
        defer { attaching -= 1; scheduleIdleExpiry() }
        _ = try await connect()
        guard !closed else { throw LiveError.closed }
        // A live instance belongs to one page; replace any obsolete connection.
        for continuation in subscribers.values { continuation.finish() }
        subscribers.removeAll()
        let id = UUID()
        let (stream, continuation) = AsyncStream<LiveUpdate>.makeStream(bufferingPolicy: .bufferingOldest(streamLimit))
        subscribers[id] = continuation
        continuation.yield(currentUpdate())
        continuation.onTermination = { [weak self] _ in Task { await self?.unsubscribe(id) } }
        return stream
    }

    /// Permanently closes the session, finishes streams, and cancels queued work.
    /// Cancellation is cooperative and cannot roll back external side effects.
    public func close() {
        closed = true
        scheduleIdleExpiry()
        for job in jobs.values { job.cancel() }
        for continuation in subscribers.values { continuation.finish() }
        subscribers.removeAll()
        replies.removeAll()
    }

    private enum Operation: Sendable { case connect, event(LiveEvent, cacheReply: Bool) }

    private func enqueue(_ operation: Operation) async throws -> LiveUpdate {
        guard !closed else { throw LiveError.closed }
        guard jobs.count < queueLimit else { throw LiveError.busy }
        let previous = tail
        let id = UUID()
        let job = Task { [self] in
            if let previous { _ = try? await previous.value }
            try Task.checkCancellation()
            return try await perform(operation)
        }
        jobs[id] = job
        tail = job
        tailID = id
        defer {
            jobs.removeValue(forKey: id)
            if tailID == id { tail = nil; tailID = nil }
        }
        // Request cancellation does not cancel an accepted mutation. A retry
        // retains the event ID and receives the original acknowledgement.
        return try await job.value
    }

    private func perform(_ operation: Operation) async throws -> LiveUpdate {
        guard !closed else { throw LiveError.closed }
        switch operation {
        case .connect:
            if !connected {
                var context = context
                context.isConnected = true
                var initial = try await view.mount(context)
                if let location = context.location { initial = try await view.handleParams(location, state: initial) }
                try Task.checkCancellation()
                guard !closed else { throw LiveError.closed }
                rendered = try renderCache.render(view, initial)
                state = initial
                revision += 1
                connected = true
            }
            return currentUpdate()
        case .event(let event, let cacheReply):
            guard connected else { throw LiveError.notConnected }
            if cacheReply, let (original, reply) = replies.first(where: { $0.0.id == event.id }) {
                guard original == event else { throw LiveError.reusedEventID }
                return try reply.get()
            }
            // After the bounded acknowledgement cache evicts an old request,
            // its old revision prevents a delayed retry from executing again.
            // A URL sets the state the same way whenever it arrives, so a server event that
            // committed since the browser read its revision does not refuse it.
            if let base = event.baseRevision, base != revision, event.name != LiveLocation.paramsEvent { throw LiveError.stale }
            let next: View.State
            let nextRender: ESWLiveRender
            let navigation = LiveNavigation.Request()
            do {
                next = try await LiveNavigation.$requested.withValue(navigation) { try await apply(event) }
                try Task.checkCancellation()
                guard !closed else { throw LiveError.closed }
                nextRender = try renderCache.render(view, next)
            } catch {
                try Task.checkCancellation()
                guard !closed else { throw LiveError.closed }
                // An admitted failure also consumes its revision. Otherwise a
                // lost error reply could rerun effects after cache eviction.
                let update = LiveUpdate(revision: revision + 1, baseRevision: revision,
                                        render: rendered.diff(to: rendered), eventID: nil)
                revision += 1
                if cacheReply { remember(event, result: .failure(error)) }
                publish(update)
                throw error
            }
            let update = LiveUpdate(revision: revision + 1, baseRevision: revision,
                                    render: rendered.diff(to: nextRender), eventID: event.id,
                                    navigation: navigation.value, title: view.title(next))
            state = next
            rendered = nextRender
            revision += 1
            if cacheReply { remember(event, result: .success(update)) }
            publish(update)
            return update
        }
    }

    /// Runs the view's handler for an event. A patch to another URL that the handler
    /// asks for runs `handleParams` once more with that URL, as the browser's own patches do.
    private func apply(_ event: LiveEvent) async throws -> View.State {
        let next: View.State
        var current: String?
        if event.name == LiveLocation.paramsEvent {
            guard let url = event.value("url"), let location = LiveLocation(url: url) else { throw LiveError.invalidEvent }
            next = try await view.handleParams(location, state: state)
            current = location.url
        } else {
            next = try await view.handleEvent(event, state: state)
        }
        guard let navigation = LiveNavigation.requested?.value, navigation.kind == .patch || navigation.kind == .replace, navigation.url != current,
              let location = LiveLocation(url: navigation.url) else { return next }
        return try await view.handleParams(location, state: next)
    }

    private func remember(_ event: LiveEvent, result: Result<LiveUpdate, any Error>) {
        replies.append((event, result))
        if replies.count > 128 { replies.removeFirst() }
    }

    private func currentUpdate() -> LiveUpdate {
        LiveUpdate(revision: revision, baseRevision: nil, render: rendered.snapshot, eventID: nil, title: view.title(state))
    }

    private func publish(_ update: LiveUpdate) {
        var ended: [UUID] = []
        for (id, continuation) in subscribers {
            switch continuation.yield(update) {
            case .enqueued: break
            case .dropped, .terminated: continuation.finish(); ended.append(id)
            @unknown default: continuation.finish(); ended.append(id)
            }
        }
        for id in ended { subscribers.removeValue(forKey: id) }
        if !ended.isEmpty { scheduleIdleExpiry() }
    }

    private func unsubscribe(_ id: UUID) {
        subscribers.removeValue(forKey: id)
        scheduleIdleExpiry()
    }

    /// Closes the session after `grace` without a subscriber, then calls `onExpire`.
    /// Any subscription, including one still connecting, cancels the timer.
    func expireWhenIdle(after grace: Duration, _ onExpire: @escaping @Sendable () -> Void) {
        idleGrace = grace
        onIdleExpiry = onExpire
        scheduleIdleExpiry()
    }

    /// Closes the session unless a subscriber is open or connecting.
    /// - Returns: Whether the session is closed.
    func closeIfIdle() -> Bool {
        if !closed, subscribers.isEmpty, attaching == 0 { close() }
        return closed
    }

    private func scheduleIdleExpiry() {
        guard let idleGrace, !closed, subscribers.isEmpty, attaching == 0 else {
            idleTimer?.task.cancel()
            idleTimer = nil
            return
        }
        guard idleTimer == nil else { return }
        let token = UUID()
        idleTimer = (token, Task.detached { [weak self] in
            do { try await Task.sleep(for: idleGrace) } catch { return }
            await self?.idleTimerFired(token)
        })
    }

    private func idleTimerFired(_ token: UUID) {
        // A timer cancelled after its sleep ended must not close a newer idle period.
        guard idleTimer?.token == token else { return }
        idleTimer = nil
        if closeIfIdle() { onIdleExpiry?() }
    }
}
