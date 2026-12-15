import ESWLive
import Testing

private final class Payload: Error, Sendable {}

private struct Updates: Interactive {
    static let cachesServerEventReplies = false
    @TaskLocal static var failure: Payload?

    func mount(_ context: LiveContext) async throws -> Int { 0 }

    func handleEvent(_ event: LiveEvent, state: Int) async throws -> Int {
        if event.name == "cancel" { throw CancellationError() }
        if let failure = Self.failure { throw failure }
        return state + 1
    }

    func render(_ state: Int) -> ESWLiveRender { #live("<p>{state}</p>") }
}

@Suite struct LiveBroadcastMemoryTests {
    @Test func oneShotSendsStillCheckRevisionsAndNeverReplayAnID() async throws {
        let host = LiveHost(Updates())
        let page = try await host.mount(owner: "reader")
        _ = try await host.subscribe(page.id, owner: "reader")
        let event = LiveEvent(name: "refresh")
        let first = try await host.send(page.id, event: event)
        let second = try await host.send(page.id, event: event)
        #expect(second.revision == first.revision + 1)
        await #expect(throws: LiveError.stale) {
            try await host.send(page.id, event: .init(name: "refresh", baseRevision: first.revision))
        }
        await host.shutdown()
    }

    @Test func handlerCancellationOnAnOpenPageIsStillAnError() async throws {
        let host = LiveHost(Updates())
        let page = try await host.mount(owner: "reader")
        _ = try await host.subscribe(page.id, owner: "reader")
        await #expect(throws: CancellationError.self) {
            try await host.send(page.id, event: .init(name: "cancel"))
        }
        let next = try await host.send(page.id, event: .init(name: "refresh"))
        #expect(next.revision == 3)
        await host.shutdown()
    }

    @Test func broadcastDoesNotRetainHandlerErrors() async throws {
        let host = LiveHost(Updates())
        let page = try await host.mount(owner: "reader")
        let stream = try await host.subscribe(page.id, owner: "reader")
        var iterator = stream.makeAsyncIterator()
        _ = await iterator.next()
        weak var retained: Payload?
        try await Updates.$failure.withValue(Payload()) {
            retained = Updates.failure
            do {
                _ = try await host.send(page.id, event: .init(name: "refresh"))
                Issue.record("The handler should have failed")
            } catch is Payload {}
        }
        #expect(await iterator.next()?.revision == 2)
        #expect(retained == nil)
        await host.shutdown()
    }

    @Test func broadcastsDoNotEvictAClientReply() async throws {
        let host = LiveHost(Updates())
        let page = try await host.mount(owner: "reader")
        let stream = try await host.subscribe(page.id, owner: "reader")
        var iterator = stream.makeAsyncIterator()
        _ = await iterator.next()
        let edit = LiveEvent(id: "original", name: "edit", baseRevision: 1)
        let reply = try await host.handle(page.id, owner: "reader", event: edit)
        _ = await iterator.next()
        for _ in 0..<128 {
            _ = try await host.send(page.id, event: .init(name: "refresh"))
            _ = await iterator.next()
        }
        let retry = try await host.handle(page.id, owner: "reader", event: edit)
        #expect(retry == reply)
        await host.shutdown()
    }
}
