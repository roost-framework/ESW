import ESWLive
import Testing

private actor Gate {
    private var opened = false
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private(set) var calls = 0

    func wait() async {
        calls += 1
        if !opened { await withCheckedContinuation { waiters.append($0) } }
    }

    func open() {
        opened = true
        for waiter in waiters { waiter.resume() }
        waiters.removeAll()
    }
}

private enum TestError: Error { case unavailable }

private struct Report: Interactive {
    struct State: Sendable {
        var metric: AsyncResult<Int> = .loading
        var edits = 0
    }

    let started = Gate()
    let release = Gate()
    let cancelled = Gate()
    let editing = Gate()
    let finishEdit = Gate()
    let returning = Gate()
    var rejectDeferredRender = false
    @TaskLocal static var requestID: Int?

    func mount(_ context: LiveContext) async throws -> State {
        assignAsync(\.metric) {
            await started.open()
            return await withTaskCancellationHandler {
                await release.wait()
                await returning.open()
                #expect(Self.requestID == nil)
                return 42
            } onCancel: { Task { await cancelled.open() } }
        }
        return State()
    }

    func handleEvent(_ event: LiveEvent, state: State) async throws -> State {
        var next = state
        switch event.name {
        case "refresh": assignAsync(\.metric) { 99 }
        case "fail": assignAsync(\.metric) { throw TestError.unavailable }
        case "reject":
            assignAsync(\.metric) { 100 }
            throw TestError.unavailable
        case "editSlowly":
            await editing.open()
            await finishEdit.wait()
            next.edits += 1
        case "manual": next.metric = .success(5)
        default: next.edits += 1
        }
        return next
    }

    func title(_ state: State) -> String? {
        switch state.metric {
        case .loading: "loading"
        case .success(let value): String(value)
        case .failure: "failed"
        }
    }

    func render(_ state: State) -> ESWLiveRender {
        let label = title(state) ?? ""
        return #live("<p>{label} / {state.edits}</p>")
    }

    func withAsyncRenderContext(
        _ state: State, render: () throws -> ESWLiveRender
    ) throws -> ESWLiveRender {
        if rejectDeferredRender { throw TestError.unavailable }
        return try render()
    }
}

@Suite("Asynchronous assignments", .timeLimit(.minutes(1)))
struct AsyncAssignTests {
    @Test func loadsOnceAndPatchesTheCurrentState() async throws {
        let report = Report()
        let session = try await LiveSession(view: report)
        #expect(await session.html == "<p>loading / 0</p>")
        #expect(await report.release.calls == 0)
        let stream = try await Report.$requestID.withValue(17) { try await session.subscribe() }
        var frames = stream.makeAsyncIterator()
        #expect(await frames.next()?.revision == 1)
        await report.started.wait()
        let edit = LiveEvent(name: "edit", baseRevision: 1)
        let ack = try await session.handle(edit)
        #expect(await frames.next() == ack)
        await report.release.open()
        let update = try #require(await frames.next())
        #expect(update.baseRevision == 2)
        #expect(update.revision == 3)
        #expect(update.title == "42")
        #expect(update.eventID == nil)
        #expect(await session.html == "<p>42 / 1</p>")
        #expect(try await session.handle(edit) == ack)
        var resumed = try await session.subscribe().makeAsyncIterator()
        #expect(await resumed.next()?.revision == 3)
        #expect(await report.release.calls == 1)
        await session.close()
    }

    @Test func aFullEventQueueDoesNotLoseACompletedLoad() async throws {
        let report = Report()
        let session = try await LiveSession(view: report, queueLimit: 1)
        var frames = try await session.subscribe().makeAsyncIterator()
        _ = await frames.next()
        let edit = Task { try await session.handle(.init(name: "editSlowly")) }
        await report.editing.wait()
        await report.release.open()
        await report.returning.wait()
        await #expect(throws: LiveError.busy) { try await session.handle(.init(name: "extra")) }
        #expect(await session.html == "<p>loading / 0</p>")
        await report.finishEdit.open()
        let ack = try await edit.value
        #expect(ack.revision == 2)
        #expect(await frames.next() == ack)
        #expect(await frames.next()?.revision == 3)
        #expect(await session.html == "<p>42 / 1</p>")
        await session.close()
    }

    @Test func anExplicitValueCancelsTheOutstandingLoad() async throws {
        let report = Report()
        let session = try await LiveSession(view: report)
        _ = try await session.connect()
        await report.started.wait()
        _ = try await session.handle(.init(name: "manual"))
        await report.cancelled.wait()
        await report.release.open()
        #expect(try await session.connect().title == "5")
        await session.close()
    }

    @Test func latestAssignmentWinsEvenIfTheOldLoaderIgnoresCancellation() async throws {
        let report = Report()
        let session = try await LiveSession(view: report)
        var frames = try await session.subscribe().makeAsyncIterator()
        _ = await frames.next()
        await report.started.wait()
        let event = LiveEvent(name: "refresh")
        let refresh = try await session.handle(event)
        #expect(await frames.next() == refresh)
        await report.cancelled.wait()
        #expect(await frames.next()?.title == "99")
        #expect(try await session.handle(event) == refresh)
        #expect(await session.title == "99")
        await report.release.open()
        let failed = try await session.handle(.init(name: "fail"))
        #expect(failed.title == "loading")
        #expect(await frames.next() == failed)
        #expect(await frames.next()?.title == "failed")
        #expect(await session.html == "<p>failed / 0</p>")
        await session.close()
    }

    @Test func rejectedHandlerDoesNotReplaceAnInFlightLoad() async throws {
        let report = Report()
        let session = try await LiveSession(view: report)
        var frames = try await session.subscribe().makeAsyncIterator()
        _ = await frames.next()
        await report.started.wait()
        await #expect(throws: TestError.unavailable) {
            try await session.handle(.init(name: "reject"))
        }
        #expect(await frames.next()?.revision == 2)
        await report.release.open()
        #expect(await frames.next()?.title == "42")
        await session.close()
    }

    @Test func paramsCanReplaceMountWorkBeforeItStarts() async throws {
        struct Search: Interactive {
            struct State: Sendable {
                var query: AsyncResult<String> = .loading
                var count: AsyncResult<Int> = .loading
            }

            func mount(_ context: LiveContext) async throws -> State {
                assignAsync(\.query) {
                    Issue.record("The URL should replace the default query before launching it")
                    return "default"
                }
                assignAsync(\.count) { 7 }
                return State()
            }

            func handleParams(_ location: LiveLocation, state: State) async throws -> State {
                assignAsync(\.query) { location.value("q") ?? "" }
                return state
            }

            func handleEvent(_ event: LiveEvent, state: State) async throws -> State { state }
            func render(_ state: State) -> ESWLiveRender {
                let name = state.query.value ?? "-"
                let count = state.count.value ?? 0
                return #live("<p>{name} / {count}</p>")
            }
        }

        let context = LiveContext(location: LiveLocation(url: "/?q=swift"))
        let small = try await LiveSession(view: Search(), context: context, queueLimit: 1)
        await #expect(throws: LiveError.busy) { try await small.connect() }
        #expect(await small.html == "<p>- / 0</p>")
        await small.close()

        let session = try await LiveSession(view: Search(), context: context)
        var frames = try await session.subscribe().makeAsyncIterator()
        // The two completions can precede subscription. Its snapshot then includes them.
        while let frame = await frames.next(), frame.revision < 3 {}
        #expect(await session.html == "<p>swift / 7</p>")
        await session.close()
    }

    @Test func invalidDeferredRenderRetiresTheSession() async throws {
        let report = Report(rejectDeferredRender: true)
        let session = try await LiveSession(view: report)
        var frames = try await session.subscribe().makeAsyncIterator()
        _ = await frames.next()
        await report.release.open()
        #expect(await frames.next() == nil)
        await #expect(throws: LiveError.closed) { try await session.connect() }
    }

    @Test func aSuspendedLoadDoesNotKeepTheSessionAlive() async throws {
        let report = Report()
        weak var reference: LiveSession<Report>?
        do {
            let session = try await LiveSession(view: report)
            reference = session
            _ = try await session.connect()
            await report.started.wait()
            withExtendedLifetime(session) {}
        }
        #expect(reference == nil)
        await report.cancelled.wait()
        await report.release.open()
    }

    @Test func closingCancelsTheLoadAndFinishesTheStream() async throws {
        let report = Report()
        let session = try await LiveSession(view: report)
        var frames = try await session.subscribe().makeAsyncIterator()
        _ = await frames.next()
        await report.started.wait()
        await session.close()
        await report.cancelled.wait()
        await report.release.open()
        #expect(await frames.next() == nil)
    }
}
