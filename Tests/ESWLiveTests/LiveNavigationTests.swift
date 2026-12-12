import ESWLive
import Foundation
import Testing

/// A paged list whose page comes from the URL.
private struct Pager: Interactive {
    struct State: Sendable {
        var path = ""
        var page = 0
        var tags: [String] = []
        var events = 0
    }

    func mount(_ context: LiveContext) async throws -> State { State() }

    func handleParams(_ location: LiveLocation, state: State) async throws -> State {
        // Page 0 is written page 1 in the URL, as a view that canonicalizes its URL would.
        if location.value("page") == "0" { try LiveNavigation.patch(to: "/items?page=1", replace: true) }
        var next = state
        next.path = location.path
        next.page = Int(location.value("page") ?? "1") ?? 1
        next.tags = location.query["tag"] ?? []
        return next
    }

    func handleEvent(_ event: LiveEvent, state: State) async throws -> State {
        var next = state
        next.events += 1
        switch event.name {
        case "next": try LiveNavigation.patch(to: "/items?page=\(state.page + 1)")
        case "first": try LiveNavigation.patch(to: "/items?page=1", replace: true)
        case "leave": try LiveNavigation.redirect(to: "/done")
        case "escape": try LiveNavigation.redirect(to: "https://evil.example/")
        case "open": try LiveNavigation.navigate(to: "/monitors/7?tab=checks")
        case "stray": try LiveNavigation.navigate(to: "//evil.example/")
        default: break
        }
        return next
    }

    func render(_ state: State) -> ESWLiveRender {
        #live("<p>{state.path} {state.page} {state.tags.joined(separator: \",\")} {state.events}</p>")
    }
}

private func params(_ url: String) -> LiveEvent { LiveEvent(name: "esw:params", values: ["url": [url]]) }

@Suite("Live navigation")
struct LiveNavigationTests {
    @Test func parsesALocalURL() throws {
        let location = try #require(LiveLocation(url: "/items/7?page=2&tag=a&tag=b%20c&q=x+y#top"))
        #expect(location.path == "/items/7")
        #expect(location.query == ["page": ["2"], "tag": ["a", "b c"], "q": ["x y"]])
        #expect(location.value("tag") == "a")
        #expect(location.url == "/items/7?page=2&tag=a&tag=b%20c&q=x+y")
    }

    @Test(arguments: ["https://evil.example/", "//evil.example/x", "items", "", "/a\\b", "javascript:alert(1)"])
    func refusesAURLOutsideTheSite(_ url: String) {
        #expect(LiveLocation(url: url) == nil)
    }

    @Test func handleParamsRunsAfterBothMountsWhenTheContextHasALocation() async throws {
        let context = LiveContext(location: LiveLocation(url: "/items?page=3&tag=new"))
        let session = try await LiveSession(view: Pager(), context: context)
        #expect(await session.html == "<p>/items 3 new 0</p>")
        _ = try await session.connect()
        #expect(await session.html == "<p>/items 3 new 0</p>")
        let bare = try await LiveSession(view: Pager())
        #expect(await bare.html == "<p> 0  0</p>")
    }

    @Test func aParamsEventCallsHandleParamsInsteadOfHandleEvent() async throws {
        let session = try await LiveSession(view: Pager())
        _ = try await session.connect()
        let update = try await session.handle(params("/items?page=5&tag=a&tag=b"))
        #expect(update.navigation == nil)
        #expect(await session.html == "<p>/items 5 a,b 0</p>")
        await #expect(throws: LiveError.invalidEvent) { try await session.handle(params("https://evil.example/")) }
        await #expect(throws: LiveError.invalidEvent) {
            try await session.handle(LiveEvent(name: "esw:params", values: [:]))
        }
        #expect(await session.html == "<p>/items 5 a,b 0</p>")
    }

    @Test func aParamsEventIsNotRefusedAsStale() async throws {
        let session = try await LiveSession(view: Pager())
        let connected = try await session.connect()
        // A server event commits after the browser read its revision.
        _ = try await session.handle(LiveEvent(name: "other"))
        let event = LiveEvent(name: LiveLocation.paramsEvent, values: ["url": ["/items?page=4"]], baseRevision: connected.revision)
        _ = try await session.handle(event)
        #expect(await session.html == "<p>/items 4  1</p>")
    }

    @Test func handleParamsCanRewriteTheURLAndRunsAgainForIt() async throws {
        let session = try await LiveSession(view: Pager())
        _ = try await session.connect()
        let update = try await session.handle(params("/items?page=0"))
        #expect(update.navigation == LiveNavigation(kind: .replace, url: "/items?page=1"))
        #expect(await session.html == "<p>/items 1  0</p>")
    }

    @Test func aHandlerPatchesTheURLAndRunsHandleParams() async throws {
        let session = try await LiveSession(view: Pager(), context: LiveContext(location: LiveLocation(url: "/items")))
        _ = try await session.connect()
        let next = try await session.handle(LiveEvent(name: "next"))
        #expect(next.navigation == LiveNavigation(kind: .patch, url: "/items?page=2"))
        #expect(await session.html == "<p>/items 2  1</p>")
        let first = try await session.handle(LiveEvent(name: "first"))
        #expect(first.navigation == LiveNavigation(kind: .replace, url: "/items?page=1"))
        #expect(await session.html == "<p>/items 1  2</p>")
        let plain = try await session.handle(LiveEvent(name: "other"))
        #expect(plain.navigation == nil)
    }

    @Test func aHandlerRedirectsOnlyWithinTheSite() async throws {
        let session = try await LiveSession(view: Pager())
        _ = try await session.connect()
        let leave = try await session.handle(LiveEvent(name: "leave"))
        #expect(leave.navigation == LiveNavigation(kind: .redirect, url: "/done"))
        await #expect(throws: LiveError.invalidEvent) { try await session.handle(LiveEvent(name: "escape")) }
        #expect(await session.html == "<p> 0  1</p>")
    }

    @Test func aHandlerNavigatesToAnotherViewWithoutRunningHandleParams() async throws {
        let session = try await LiveSession(view: Pager(), context: LiveContext(location: LiveLocation(url: "/items?page=2")))
        _ = try await session.connect()
        let open = try await session.handle(LiveEvent(name: "open"))
        #expect(open.navigation == LiveNavigation(kind: .navigate, url: "/monitors/7?tab=checks"))
        // The URL belongs to another view, which mounts in the browser's next page.
        #expect(await session.html == "<p>/items 2  1</p>")
        await #expect(throws: LiveError.invalidEvent) { try await session.handle(LiveEvent(name: "stray")) }
    }

    @Test func anUpdateEncodesItsNavigationOnlyWhenThereIsOne() async throws {
        let session = try await LiveSession(view: Pager())
        _ = try await session.connect()
        func json(_ update: LiveUpdate) throws -> [String: Any] {
            try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(update)) as? [String: Any])
        }
        let next = try json(try await session.handle(LiveEvent(name: "next")))
        #expect(next["navigation"] as? [String: String] == ["kind": "patch", "url": "/items?page=1"])
        let plain = try json(try await session.handle(LiveEvent(name: "other")))
        #expect(plain["navigation"] == nil)
    }
}
