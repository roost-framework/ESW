@_exported import ESW
import Foundation

/// An application defines the state, loads it, handles events, and renders it.
/// Authorization of domain operations belongs in `handleEvent`.
public protocol Interactive: Sendable {
    /// The value owned by one live session. Prefer value types for state transitions.
    associatedtype State: Sendable
    /// The application state that receives asynchronous assignments. Adapters
    /// wrapping a page can point to its state without replacing their own metadata.
    associatedtype AssignmentState: Sendable = State
    /// The writable path to the application state. Defaults to the entire state.
    static var assignmentState: WritableKeyPath<State, AssignmentState> & Sendable { get }
    /// Restore adapter-specific rendering inputs when no request is active.
    func withAsyncRenderContext(
        _ state: State, render: () throws -> ESWLiveRender
    ) throws -> ESWLiveRender

    /// Whether ``LiveHost/send(_:event:)`` retains outcomes for identical retries.
    /// Defaults to true. Only opt out if the server always sends fresh events once.
    /// Browser and direct session requests always retain their retry protection.
    static var cachesServerEventReplies: Bool { get }
    /// Loads state for the initial render and again for the first connection.
    /// Inspect ``LiveContext/isConnected`` to distinguish those two calls.
    func mount(_ context: LiveContext) async throws -> State
    /// Validates an event, performs authorized work, and returns the next state.
    /// Throwing preserves the previous state and render, but cannot undo external effects.
    func handleEvent(_ event: LiveEvent, state: State) async throws -> State
    /// Updates the state for the page's URL, like Phoenix's `handle_params`. ESW calls it
    /// after each mount when ``LiveContext/location`` is set, when the browser follows an
    /// `esw-patch` link or goes back or forward to such a URL, and after a handler calls
    /// ``LiveNavigation/patch(to:replace:)``. Validate the parameters here.
    /// Default: the state, unchanged.
    func handleParams(_ location: LiveLocation, state: State) async throws -> State
    /// Synchronously renders state, usually with the ESW `#live` macro.
    func render(_ state: State) -> ESWLiveRender
    /// The page's title for this state, like Phoenix's `page_title`. Every update
    /// carries it, and the browser sets `document.title` to it. Default: `nil`,
    /// which leaves the title as the page was served.
    func title(_ state: State) -> String?
}

extension Interactive where State == AssignmentState {
    public static var assignmentState: WritableKeyPath<State, State> & Sendable { \.self }
}

extension Interactive {
    public func withAsyncRenderContext(
        _ state: State, render: () throws -> ESWLiveRender
    ) throws -> ESWLiveRender {
        try render()
    }

    public static var cachesServerEventReplies: Bool { true }

    public func handleParams(_ location: LiveLocation, state: State) async throws -> State { state }

    public func title(_ state: State) -> String? { nil }
}

@available(*, deprecated, renamed: "Interactive")
public typealias LiveView = Interactive

/// Mount inputs supplied by an application's server adapter.
public struct LiveContext: Sendable {
    /// Route or query parameters selected by the adapter; validate them in the view.
    public var parameters: [String: String]
    /// Trusted server-supplied data, never merged with browser event values.
    public var session: [String: String]
    /// The URL of the page, which the adapter supplies to have
    /// ``Interactive/handleParams(_:state:)`` run after each mount.
    public var location: LiveLocation?
    /// False for the initial render, true for the first connected mount.
    public internal(set) var isConnected: Bool

    /// Creates inputs for an initial, disconnected mount.
    public init(parameters: [String: String] = [:], session: [String: String] = [:], location: LiveLocation? = nil) {
        self.parameters = parameters
        self.session = session
        self.location = location
        self.isConnected = false
    }
}

/// A named operation with repeated string values and optional revision checking.
///
/// Reuse the complete event when retrying a lost reply. An ID paired with a
/// different name, values, or base revision is rejected while its outcome is retained.
public struct LiveEvent: Codable, Equatable, Sendable {
    /// The request identity retained across retries.
    public let id: String
    /// The operation interpreted by the view's event handler.
    public let name: String
    /// Form or event fields. Repeated names remain arrays; bracketed names stay literal.
    public let values: [String: [String]]
    /// Names of the form's fields that the user has not changed yet, sent with `esw-change`
    /// events so that a view can keep errors off fields nobody has filled in. Empty for a
    /// submit, where every field counts as used, and for events that do not come from a form.
    public let unused: Set<String>
    /// The expected current revision, or nil for an unchecked server-side event.
    public let baseRevision: Int?

    /// Creates an event. Session admission performs payload and revision validation.
    public init(id: String = UUID().uuidString, name: String, values: [String: [String]] = [:],
                unused: Set<String> = [], baseRevision: Int? = nil) {
        self.id = id
        self.name = name
        self.values = values
        self.unused = unused
        self.baseRevision = baseRevision
    }

    /// A browser that still runs an older client sends no `unused` list.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(id: try container.decode(String.self, forKey: .id),
                  name: try container.decode(String.self, forKey: .name),
                  values: try container.decode([String: [String]].self, forKey: .values),
                  unused: try container.decodeIfPresent(Set<String>.self, forKey: .unused) ?? [],
                  baseRevision: try container.decodeIfPresent(Int.self, forKey: .baseRevision))
    }

    /// Returns the first value for a field, or nil if it was not supplied.
    public func value(_ key: String) -> String? { values[key]?.first }

    /// Whether the user has changed this field or submitted its form, so that showing
    /// its validation error is useful.
    public func isUsed(_ key: String) -> Bool { !unused.contains(key) }

    func validate() throws {
        guard !id.isEmpty, id.utf8.count <= 128, !name.isEmpty, name.utf8.count <= 128,
              values.count <= 128, unused.count <= 128 else { throw LiveError.invalidEvent }
        var size = 0
        for key in unused {
            guard key.utf8.count <= 256 else { throw LiveError.invalidEvent }
            size += key.utf8.count
        }
        for (key, entries) in values {
            guard key.utf8.count <= 256, entries.count <= 128 else { throw LiveError.invalidEvent }
            size += key.utf8.count + entries.reduce(0) { $0 + $1.utf8.count }
            guard size <= 65_536 else { throw LiveError.invalidEvent }
        }
    }
}

/// Runtime rejection reasons, separate from errors thrown by an application handler.
public enum LiveError: String, Error, Sendable {
    /// The event is malformed, exceeds limits, or is unsupported by the view.
    case invalidEvent
    /// A remembered event ID was reused with a different payload.
    case reusedEventID
    /// The event's base revision does not match the current revision.
    case stale
    /// Event handling was requested before the connected mount.
    case notConnected
    /// The host or session is closed, or a pending mount was invalidated.
    case closed
    /// The requested live instance does not exist or has expired.
    case notFound
    /// The supplied owner or application authorization does not allow access.
    case unauthorized
    /// The session's operation queue is full.
    case busy
    /// The host's mounted and pending instance count has reached capacity.
    case capacity
}

/// A revisioned render patch delivered by a session or transport adapter.
public struct LiveUpdate: Codable, Equatable, Sendable {
    /// The state revision after this update.
    public let revision: Int
    /// The required preceding revision; nil denotes a complete snapshot.
    public let baseRevision: Int?
    /// Complete render data or changed dynamic strings.
    public let render: ESWLivePatch
    /// The acknowledged successful event, or nil for snapshots and failed-event updates.
    public let eventID: String?
    /// A URL change the view asked for while handling the event, or nil.
    public internal(set) var navigation: LiveNavigation? = nil
    /// The view's ``Interactive/title(_:)`` for the state after this update, or
    /// nil to leave the page's title unchanged.
    public internal(set) var title: String? = nil
}

/// The opaque instance ID and initial render returned by a host mount.
public struct LiveMount: Sendable {
    /// An instance identifier. Possession of the ID does not establish ownership.
    public let id: String
    /// The disconnected initial render, suitable for the first HTTP response.
    public let render: ESWLiveRender
    /// The view's ``Interactive/title(_:)`` for the initial state, for the first
    /// HTTP response's `<title>`, or nil.
    public internal(set) var title: String? = nil
}
