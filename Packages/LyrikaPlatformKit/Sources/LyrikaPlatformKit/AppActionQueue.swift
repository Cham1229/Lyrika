/// Sequences app commands even while earlier commands are suspended on platform APIs.
@MainActor
public final class AppActionQueue {
    private var tail: Task<Void, Never>?

    public init() {}

    public func enqueue<Value: Sendable>(
        _ action: @escaping @MainActor () async throws -> Value
    ) -> Task<Value, Error> {
        let previous = tail
        let task = Task {
            await previous?.value
            try Task.checkCancellation()
            return try await action()
        }
        tail = Task { _ = await task.result }
        return task
    }

    public func run<Value: Sendable>(_ action: @escaping @MainActor () async throws -> Value) async throws -> Value {
        try Task.checkCancellation()
        let task = enqueue(action)
        return try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
    }
}
