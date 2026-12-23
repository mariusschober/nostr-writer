import Foundation

/// Waits for work that may get stuck, but only so long. The work itself isn't
/// undone when the time is over.
@MainActor
enum Deadline {
    struct Passed: Error {}

    private final class Request {
        var worker: Task<Void, Never>?, timer: Task<Void, Never>?
        private var continuation: CheckedContinuation<Void, Error>?
        init(_ continuation: CheckedContinuation<Void, Error>) { self.continuation = continuation }

        func finish(_ result: Result<Void, Error>) {
            guard let continuation else { return }
            self.continuation = nil
            worker?.cancel(); timer?.cancel(); worker = nil; timer = nil
            continuation.resume(with: result)
        }
    }

    static func run(seconds: Double = 5, _ operation: @escaping @MainActor () async throws -> Void) async throws {
        try await withCheckedThrowingContinuation { continuation in
            let request = Request(continuation)
            request.worker = Task {
                do { try await operation(); request.finish(.success(())) } catch { request.finish(.failure(error)) }
            }
            request.timer = Task {
                do { try await Task.sleep(for: .seconds(seconds)) } catch { return }
                request.finish(.failure(Passed()))
            }
        }
    }
}
