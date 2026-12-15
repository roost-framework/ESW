import Foundation

/// A field loaded independently of the rest of a live page.
/// Keep only the data the page needs. A successful value stays in session state.
public enum AsyncResult<Value: Sendable>: Sendable {
    /// The disconnected placeholder or a load in progress.
    case loading
    /// The most recent load succeeded.
    case success(Value)
    /// The load failed. Render a safe message instead of exposing the raw error.
    case failure(any Error)

    /// True for a placeholder or a pending load.
    public var isLoading: Bool {
        if case .loading = self { return true }
        return false
    }

    /// The loaded value, if the operation succeeded.
    public var value: Value? {
        if case .success(let value) = self { return value }
        return nil
    }
}

extension Interactive {
    /// Load one field after the connected mount or event commits.
    ///
    /// Call from a mount, parameter handler or event handler. During the initial
    /// disconnected render this does nothing, so initialize the field to `.loading`.
    /// A later load of the same field replaces the previous one. Capture just the
    /// identifiers and services the operation needs, never a request or transaction.
    public func assignAsync<Value: Sendable>(
        _ field: WritableKeyPath<State, AsyncResult<Value>> & Sendable,
        _ load: @escaping @Sendable () async throws -> Value
    ) {
        guard let pending = AssignmentScope.current as? PendingAssignments<State> else { return }
        pending.record(Assignment(
            key: field,
            prepare: { $0[keyPath: field] = .loading },
            isLoading: { $0[keyPath: field].isLoading },
            run: {
                let result: AsyncResult<Value>
                do { result = .success(try await load()) }
                catch { result = .failure(error) }
                return { $0[keyPath: field] = result }
            }
        ))
    }
}

struct Assignment<State: Sendable>: Sendable {
    typealias Apply = @Sendable (inout State) -> Void
    let key: PartialKeyPath<State> & Sendable
    let prepare: Apply
    let isLoading: @Sendable (State) -> Bool
    let run: @Sendable () async -> Apply
}

// A handler can use child tasks. Keep their requests local to this transition
// and seal the batch before rendering, even if an unstructured child outlives it.
enum AssignmentScope {
    @TaskLocal static var current: (any Sendable)?
}

final class PendingAssignments<State: Sendable>: @unchecked Sendable {
    // All reads and writes to the batch are under the lock.
    private let lock = NSLock()
    private var batch: [PartialKeyPath<State> & Sendable: Assignment<State>]? = [:]

    func record(_ assignment: Assignment<State>) {
        lock.withLock { batch?[assignment.key] = assignment }
    }

    func take() -> [PartialKeyPath<State> & Sendable: Assignment<State>] {
        lock.withLock {
            defer { batch = nil }
            return batch ?? [:]
        }
    }
}
