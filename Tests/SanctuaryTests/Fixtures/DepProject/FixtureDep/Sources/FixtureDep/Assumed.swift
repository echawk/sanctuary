import Foundation

// Symbols an `assume:` entry can be keyed by: a dependency function, stored closures (a property, a global,
// a static), a protocol requirement of the dependency and one inside a `#if` branch the build does not compile.

public func depEffectful() -> Date { Date() }

public struct Allocator {
    // A public `var` can be set from anywhere, so a call of it stays unknown (a `let` set by one visible
    // initialiser is inferred, see StoredClosureTests).
    public var reallocate: (Int) -> Int
    public init(reallocate: @escaping (Int) -> Int) { self.reallocate = reallocate }
    public func grow(_ n: Int) -> Int { reallocate(n) }
}

nonisolated(unsafe) public var globalHook: (Int) -> Int = { $0 + 1 }

public func callsGlobalHook() -> Int { globalHook(1) }

public enum Registry {
    nonisolated(unsafe) public static var factory: (String) -> Int = { _ in 1 }
    public static func make(_ label: String) -> Int { factory(label) }
}

public protocol Record { func loadRecord() -> Int }

public func useRecord(_ r: any Record) -> Int { r.loadRecord() }

public func firstBytesInactive<B: Collection>(_ b: B) -> Int where B.Element == UInt8 {
    #if canImport(NoSuchModuleForFixture)
        return b.withContiguousStorageIfAvailable { _ in 1 } ?? 0
    #else
        return b.count
    #endif
}

public func firstBytesActive<B: Sequence>(_ b: B) -> Int where B.Element == UInt8 {
    b.withContiguousStorageIfAvailable { _ in 1 } ?? 0
}
