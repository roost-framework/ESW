import ESW

/// An interactive view that reuses selected render fragments between events.
public protocol CachedInteractive<State>: Interactive {
    /// Renders the page, using `cache.fragment(_:input:_:)` for work with explicit inputs.
    func render(_ state: State, cache: inout LiveRenderCache) -> ESWLiveRender
}

extension CachedInteractive {
    /// Renders a complete page outside a session, starting with an empty cache.
    public func render(_ state: State) -> ESWLiveRender {
        var cache = LiveRenderCache()
        return render(state, cache: &cache)
    }
}

/// A live session rejected a render that used the same fragment ID twice.
public struct DuplicateLiveFragmentID: Error, Equatable, Sendable {
    /// The ID requested more than once.
    public let id: String
}

/// Render fragments owned by one live session. Each mount starts a fresh cache.
public struct LiveRenderCache: Sendable {
    private struct Entry<Input: Sendable>: Sendable {
        let input: Input
        let render: ESWLiveRender
    }

    private var previous: [String: any Sendable] = [:]
    private var current: [String: any Sendable] = [:]
    private var duplicate: String?

    /// Reuses the last render of this fragment when its input compares equal.
    ///
    /// Give each computation a stable ID unique within each render. Include every value affecting its output in
    /// the input, using value snapshots whose equality remains stable after rendering.
    /// A fragment omitted for one render loses its cached entry.
    public mutating func fragment<Input: Equatable & Sendable>(
        _ id: String, input: Input, _ body: (Input) -> ESWLiveRender
    ) -> ESWLiveRender {
        guard current[id] == nil else {
            duplicate = id
            return body(input)
        }
        if let entry = previous[id] as? Entry<Input>, entry.input == input {
            current[id] = entry
            return entry.render
        }
        let render = body(input)
        current[id] = Entry(input: input, render: render)
        return render
    }

    mutating func render<View: Interactive>(_ view: View, _ state: View.State) throws -> ESWLiveRender {
        guard let cached = view as? any CachedInteractive<View.State> else { return view.render(state) }
        let output = cached.render(state, cache: &self)
        defer {
            current = [:]
            duplicate = nil
        }
        if let duplicate { throw DuplicateLiveFragmentID(id: duplicate) }
        previous = current
        return output
    }
}
