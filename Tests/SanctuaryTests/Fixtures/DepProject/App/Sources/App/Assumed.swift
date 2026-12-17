import FixtureDep
import Foundation

@Pure func pureDepEffectful() -> Date { depEffectful() }

@Pure func pureGrows() -> Int { Allocator(reallocate: { $0 }).grow(1) }

@Pure func pureGlobalHook() -> Int { callsGlobalHook() }

@Pure func pureMakes() -> Int { Registry.make("x") }

@Pure func pureUsesRecord() -> Int { useRecord(DiskRecord()) }

@Pure func pureInactiveBytes() -> Int { firstBytesInactive([1, 2]) }

@Pure func pureActiveBytes() -> Int { firstBytesActive([1, 2]) }

/// A project conformance of the dependency's requirement: it reads the clock.
struct DiskRecord: Record {
    func loadRecord() -> Int { Int(Date().timeIntervalSince1970) }
}

/// A project conformance of the standard library's `Sequence.withContiguousStorageIfAvailable`: it reads the clock.
struct ClockSequence: Sequence {
    func makeIterator() -> IndexingIterator<[Int]> { [].makeIterator() }
    func withContiguousStorageIfAvailable<R>(_ body: (UnsafeBufferPointer<Int>) throws -> R) rethrows -> R? {
        _ = Date()
        return nil
    }
}

@Pure func pureSumsAny<S: Sequence>(_ s: S) -> Int { s.withContiguousStorageIfAvailable { _ in 1 } ?? 0 }
