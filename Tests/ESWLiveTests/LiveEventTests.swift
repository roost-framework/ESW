import ESWLive
import Foundation
import Testing

private struct Echo: Interactive {
    func mount(_ context: LiveContext) async throws -> Int { 0 }
    func handleEvent(_ event: LiveEvent, state: Int) async throws -> Int { state + 1 }
    func render(_ state: Int) -> ESWLiveRender { #live("<p>{state}</p>") }
}

@Suite("Live events")
struct LiveEventTests {
    private func decode(_ json: String) throws -> LiveEvent {
        try JSONDecoder().decode(LiveEvent.self, from: Data(json.utf8))
    }

    @Test func reportsTheFieldsTheUserHasNotChanged() throws {
        let event = try decode(#"{"id":"1","name":"validate","values":{"name":["a"],"url":[""]},"unused":["url"],"baseRevision":2}"#)
        #expect(event.unused == ["url"])
        #expect(event.isUsed("name"))
        #expect(!event.isUsed("url"))
        #expect(try JSONDecoder().decode(LiveEvent.self, from: JSONEncoder().encode(event)) == event)
    }

    /// Submits, clicks, server-side events, and a browser still running an older client.
    @Test func anEventWithoutTheListCountsEveryFieldAsUsed() throws {
        let event = try decode(#"{"id":"1","name":"save","values":{"name":["a"]}}"#)
        #expect(event.unused.isEmpty)
        #expect(event.isUsed("name"))
        #expect(LiveEvent(name: "save").isUsed("name"))
    }

    @Test func aRetryThatChangesTheListIsADifferentEvent() {
        #expect(LiveEvent(id: "1", name: "validate", unused: ["url"]) != LiveEvent(id: "1", name: "validate"))
    }

    @Test func anOversizedListDoesNotReachTheHandler() async throws {
        let session = try await LiveSession(view: Echo())
        _ = try await session.connect()
        await #expect(throws: LiveError.invalidEvent) {
            try await session.handle(.init(name: "validate", unused: Set((0...128).map(String.init))))
        }
        await #expect(throws: LiveError.invalidEvent) {
            try await session.handle(.init(name: "validate", unused: [String(repeating: "x", count: 257)]))
        }
        #expect(await session.html == "<p>0</p>")
        _ = try await session.handle(.init(name: "validate", unused: ["url"]))
        #expect(await session.html == "<p>1</p>")
    }
}
