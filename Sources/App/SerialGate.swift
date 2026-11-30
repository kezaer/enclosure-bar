@MainActor
final class SerialGate {
    private(set) var isBusy = false
    private var waiters = [CheckedContinuation<Void, Never>]()
    var onIdle: () -> Void = {}

    func run<T>(_ work: () async throws -> T) async rethrows -> T {
        if isBusy {
            await withCheckedContinuation { waiters.append($0) }
        } else {
            isBusy = true
        }
        defer { next() }
        return try await work()
    }

    func claimIfIdle() -> Bool {
        guard !isBusy else { return false }
        isBusy = true
        return true
    }

    func release() { next() }

    private func next() {
        if waiters.isEmpty {
            isBusy = false
            onIdle()
        } else {
            waiters.removeFirst().resume()
        }
    }
}
