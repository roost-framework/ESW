import ESWLive
import Foundation
import Testing

private final class RenderCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0

    func record() { lock.withLock { count += 1 } }
    var value: Int { lock.withLock { count } }
}

private struct Dashboard: CachedInteractive {
    struct State: Sendable {
        var count = 0
        var name = "<Ada>"
        var visible = true
    }

    let counter: RenderCounter

    func mount(_ context: LiveContext) async throws -> State { State() }

    func handleEvent(_ event: LiveEvent, state: State) async throws -> State {
        var next = state
        switch event.name {
        case "increment": next.count += 1
        case "rename": next.name = "A&B"
        case "toggle": next.visible.toggle()
        default: throw LiveError.invalidEvent
        }
        return next
    }

    static func profile(_ name: String) -> ESWLiveRender { #live("<b>{name}</b>") }

    static func page(_ count: Int, profile: ESWLiveRender) -> ESWLiveRender {
        #live("<output>{count}</output>{profile}")
    }

    func render(_ state: State, cache: inout LiveRenderCache) -> ESWLiveRender {
        let profile = state.visible ? cache.fragment("profile", input: state.name) { name in
            counter.record()
            return Self.profile(name)
        } : .empty
        return Self.page(state.count, profile: profile)
    }
}

private struct ConflictingIDs: CachedInteractive {
    let counter: RenderCounter
    func mount(_ context: LiveContext) async throws -> String { "initial" }
    func handleEvent(_ event: LiveEvent, state: String) async throws -> String { event.name }

    func render(_ state: String, cache: inout LiveRenderCache) -> ESWLiveRender {
        let first = cache.fragment("label", input: state) { text in
            counter.record()
            return #live("<p>{text}</p>")
        }
        if state == "duplicate" {
            let second = cache.fragment("label", input: state) { _ in #live("<p>other</p>") }
            return #live("{first}{second}")
        }
        return first
    }
}

@Suite("Server-side live fragments")
struct LiveRenderCacheTests {
    @Test func duplicateIDsLeaveTheLastCommittedCacheIntact() async throws {
        let counter = RenderCounter()
        let session = try await LiveSession(view: ConflictingIDs(counter: counter))
        _ = try await session.connect()
        let before = await session.snapshot
        let collision = LiveEvent(name: "duplicate")
        for _ in 0..<2 {
            do {
                _ = try await session.handle(collision)
                Issue.record("Expected a duplicate fragment ID")
            } catch let error as DuplicateLiveFragmentID {
                #expect(error.id == "label")
            }
        }
        #expect(await session.snapshot == before)
        #expect(counter.value == 3)
        _ = try await session.handle(LiveEvent(name: "initial"))
        #expect(counter.value == 3)
        #expect(await session.html == "<p>initial</p>")
    }

    @Test func cachedAndFullRendersProduceIdenticalSnapshotsAndPatches() async throws {
        let counter = RenderCounter()
        let view = Dashboard(counter: counter)
        let session = try await LiveSession(view: view)
        var state = Dashboard.State()
        func fullRender(_ state: Dashboard.State) -> ESWLiveRender {
            Dashboard.page(state.count, profile: state.visible ? Dashboard.profile(state.name) : .empty)
        }
        var previous = fullRender(state)
        #expect(await session.html == "<output>0</output><b>&lt;Ada&gt;</b>")
        #expect(counter.value == 1)
        #expect(try await session.connect().render == previous.snapshot)
        #expect(counter.value == 2)

        for (name, evaluations) in [("increment", 2), ("rename", 3), ("toggle", 3), ("toggle", 4)] {
            let event = LiveEvent(name: name)
            state = try await view.handleEvent(event, state: state)
            let expected = fullRender(state)
            let update = try await session.handle(event)
            #expect(update.render == previous.diff(to: expected))
            #expect(await session.snapshot == expected)
            #expect(counter.value == evaluations)
            #expect(try await session.handle(event) == update)
            #expect(counter.value == evaluations)
            previous = expected
        }

        let other = try await LiveSession(view: view)
        _ = try await other.connect()
        #expect(counter.value == 6)
        #expect(await other.html == "<output>0</output><b>&lt;Ada&gt;</b>")
    }
}
