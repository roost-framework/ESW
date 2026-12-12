import Foundation

/// A URL on the page's own site, as ``Interactive/handleParams(_:state:)`` receives it.
public struct LiveLocation: Equatable, Sendable {
    /// The path, such as `/monitors/7`, still percent-encoded.
    public let path: String
    /// Query parameters, decoded. Repeated names keep every value, in order.
    public let query: [String: [String]]
    /// The path and query, without the fragment.
    public let url: String

    /// Parses a path on this site, such as `/monitors?status=down`. Returns nil for
    /// anything else, including a full URL, `//host/path`, and a relative path.
    public init?(url: String) {
        guard url.hasPrefix("/"), !url.hasPrefix("//"), !url.contains("\\"),
              let components = URLComponents(string: url), components.scheme == nil, components.host == nil
        else { return nil }
        let raw = components.percentEncodedQuery ?? ""
        var query: [String: [String]] = [:]
        for pair in raw.split(separator: "&", omittingEmptySubsequences: true) {
            let parts = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            // Forms and Plug write a space as "+".
            func decode(_ text: Substring) -> String {
                String(text).replacingOccurrences(of: "+", with: " ").removingPercentEncoding ?? String(text)
            }
            query[decode(parts[0]), default: []].append(parts.count > 1 ? decode(parts[1]) : "")
        }
        self.path = components.percentEncodedPath
        self.query = query
        self.url = components.percentEncodedPath + (raw.isEmpty ? "" : "?" + raw)
    }

    /// The event the browser sends with the new URL in `values["url"]` after following an
    /// `esw-patch` link or going back or forward. It reaches ``Interactive/handleParams(_:state:)``,
    /// not ``Interactive/handleEvent(_:state:)``.
    public static let paramsEvent = "esw:params"

    /// The first value of a query parameter, or nil if the URL has none.
    public func value(_ key: String) -> String? { query[key]?.first }
}

/// A change of URL that a view asks the browser to make, delivered with ``LiveUpdate``.
///
/// Call ``patch(to:replace:)``, ``navigate(to:)`` or ``redirect(to:)`` from
/// ``Interactive/handleEvent(_:state:)``.
public struct LiveNavigation: Codable, Equatable, Sendable {
    /// How the browser changes the URL.
    public enum Kind: String, Codable, Sendable {
        /// Adds a history entry for the URL and keeps the page.
        case patch
        /// Replaces the current history entry with the URL and keeps the page.
        case replace
        /// Loads the URL as a new page.
        case redirect
        /// Fetches the URL and swaps in its page without a full load, keeping the browser's
        /// scripts and styles.
        case navigate
    }

    /// How the browser changes the URL.
    public let kind: Kind
    /// A path on this site, with its query.
    public let url: String

    /// Creates a navigation. Handlers call ``patch(to:replace:)``, ``navigate(to:)`` or
    /// ``redirect(to:)`` instead.
    public init(kind: Kind, url: String) {
        self.kind = kind
        self.url = url
    }

    /// Changes the page's URL without loading a new page, like Phoenix's `push_patch`.
    /// ESW then calls ``Interactive/handleParams(_:state:)`` with the new URL and the
    /// state the handler returns. From `handleParams` itself, a patch to another URL,
    /// such as its canonical form, runs `handleParams` once more.
    ///
    /// The last call in a handler wins. During a mount, and outside a handler, it has no effect.
    /// - Parameters:
    ///   - url: A path on this site, with its query, such as `/monitors?page=2`.
    ///   - replace: Replace the current history entry instead of adding one.
    /// - Throws: ``LiveError/invalidEvent`` unless `url` is a path on this site.
    public static func patch(to url: String, replace: Bool = false) throws {
        try request(replace ? .replace : .patch, url)
    }

    /// Loads another page once the event completes, like Phoenix's `redirect`.
    /// The state the handler returns is still kept.
    ///
    /// The last call in a handler wins. Outside a handler, it has no effect.
    /// - Parameter url: A path on this site, with its query.
    /// - Throws: ``LiveError/invalidEvent`` unless `url` is a path on this site, which
    ///   keeps a `return_to` parameter from sending the user to another site.
    public static func redirect(to url: String) throws {
        try request(.redirect, url)
    }

    /// Opens another page once the event completes, like Phoenix's `push_navigate`: the
    /// browser fetches the URL and swaps in its `<body>` without reloading scripts and
    /// styles, and the live views of that page mount and connect. The browser loads the
    /// page in full instead when it has no live view, its stylesheets or head scripts
    /// differ, or the request fails. ``Interactive/handleParams(_:state:)`` does not run
    /// for this URL, which belongs to the next page's view.
    ///
    /// The last call in a handler wins. Outside a handler, it has no effect.
    /// - Parameter url: A path on this site, with its query.
    /// - Throws: ``LiveError/invalidEvent`` unless `url` is a path on this site.
    public static func navigate(to url: String) throws {
        try request(.navigate, url)
    }

    private static func request(_ kind: Kind, _ url: String) throws {
        guard let location = LiveLocation(url: url) else { throw LiveError.invalidEvent }
        requested?.value = LiveNavigation(kind: kind, url: location.url)
    }

    /// Collects the navigation that a handler running in this task asks for. A task the
    /// handler starts inherits it, so access is locked.
    final class Request: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: LiveNavigation?
        var value: LiveNavigation? {
            get { lock.withLock { stored } }
            set { lock.withLock { stored = newValue } }
        }
    }

    @TaskLocal static var requested: Request?
}
