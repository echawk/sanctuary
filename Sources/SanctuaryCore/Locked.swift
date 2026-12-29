#if canImport(os)
    import os
#else
    import Synchronization
#endif

/// A value that threads take turns on: the system's lock on Apple platforms, the standard library's elsewhere (whose
/// `Mutex` needs a newer macOS than this package).
final class Locked<State: Sendable>: Sendable {
    #if canImport(os)
        private let lock: OSAllocatedUnfairLock<State>

        init(_ state: State) { lock = OSAllocatedUnfairLock(initialState: state) }
    #else
        private let lock: Mutex<State>

        init(_ state: State) { lock = Mutex(state) }
    #endif

    func withLock<R: Sendable>(_ body: @Sendable (inout State) throws -> R) rethrows -> R {
        try lock.withLock { try body(&$0) }
    }
}
