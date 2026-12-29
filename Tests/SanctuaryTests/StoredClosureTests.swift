import Foundation
import Testing

@testable import SanctuaryCore

/// Calls of a stored closure property are resolved when every value it can hold is visible (StoredClosures.swift),
/// and stay `.unknown` otherwise. Each rule has a fixture, and a mutation in which a real effect flows through the
/// new path and must still be caught.
@Suite(.enabled(if: IndexHarness.available)) struct StoredClosureTests {
    private func inferred(_ source: String, _ name: String) throws -> [String] {
        let r = try IndexHarness.analyze(source)
        return r.functions.first { $0.name.hasPrefix(name + "(") || $0.name.contains("." + name + "(") }?
            .inferred
            ?? ["<missing>"]
    }

    // MARK: resolved

    @Test func memberwiseLetTakesTheEffectsOfItsArguments() throws {
        let quiet = """
            struct Config { let clock: () -> Date }
            func make() -> Config { Config(clock: { Date(timeIntervalSince1970: 0) }) }
            func probe(_ c: Config) { _ = c.clock() }
            """
        #expect(try inferred(quiet, "probe") == [])
        let loud = """
            struct Config { let clock: () -> Date }
            func make() -> Config { Config(clock: { Date() }) }
            func probe(_ c: Config) { _ = c.clock() }
            """
        #expect(try inferred(loud, "probe") == ["clock"])
    }

    @Test func functionReferenceArgument() throws {
        let src = """
            struct Config { let clock: () -> Date }
            func make() -> Config { Config(clock: Date.init) }
            func probe(_ c: Config) { _ = c.clock() }
            """
        #expect(try inferred(src, "probe") == ["clock"])
    }

    @Test func initialiserParameterIsTheUnionOverEveryCaller() throws {
        let src = """
            struct Hook {
                private let run: () -> Void
                init(run: @escaping () -> Void) { self.run = run }
                func fire() { run() }
            }
            func quiet() -> Hook { Hook(run: {}) }
            func noisy() -> Hook { Hook { print("x") } }
            func probe(_ h: Hook) { h.fire() }
            """
        #expect(try inferred(src, "probe") == ["log"])
        let onlyQuiet = """
            struct Hook {
                private let run: () -> Void
                init(run: @escaping () -> Void) { self.run = run }
                func fire() { run() }
            }
            func quiet() -> Hook { Hook(run: {}) }
            func probe(_ h: Hook) { h.fire() }
            """
        #expect(try inferred(onlyQuiet, "probe") == [])
    }

    @Test func initialValueAndDefaultArgument() throws {
        let initial = """
            struct S {
                let f: () -> Void = { print(1) }
                func go() { f() }
            }
            func probe(_ s: S) { s.go() }
            """
        #expect(try inferred(initial, "probe") == ["log"])
        let defaulted = """
            struct S {
                private let f: () -> Void
                init(f: @escaping () -> Void = { print(1) }) { self.f = f }
                func go() { f() }
            }
            func make() -> S { S() }
            func probe(_ s: S) { s.go() }
            """
        #expect(try inferred(defaulted, "probe") == ["log"])
    }

    @Test func forwardedParameterAndDelegatingInitialiser() throws {
        let src = """
            struct S {
                private let f: () -> Void
                init(f: @escaping () -> Void) { self.f = f }
                init() { self.init(f: { print(1) }) }
                func go() { f() }
            }
            func probe(_ s: S) { s.go() }
            """
        #expect(try inferred(src, "probe") == ["log"])
    }

    @Test func privateVarAssignedInTheFile() throws {
        let src = """
            final class Box {
                private var handler: (() -> Void)?
                func arm() { handler = { print(1) } }
                func fire() { handler?() }
            }
            func probe(_ b: Box) { b.fire() }
            """
        #expect(try inferred(src, "probe") == ["log", "sharedState"])
        let never = """
            final class Box {
                private var handler: (() -> Void)?
                func fire() { handler?() }
            }
            func probe(_ b: Box) { b.fire() }
            """
        #expect(try inferred(never, "probe") == ["sharedState"])
    }

    // MARK: fail closed: the effect is real and must be caught, or the call stays unknown

    @Test func aWriteInOneInitialiserOnlyIsStillCaught() throws {
        let src = """
            struct S {
                private let f: () -> Void
                init() { self.f = {} }
                init(loud: Bool) { self.f = { print(1) } }
                func go() { f() }
            }
            func probe(_ s: S) { s.go() }
            """
        #expect(try inferred(src, "probe") == ["log"])
    }

    @Test func aPublicSettableClosureStaysUnknown() throws {
        let src = """
            struct S { var f: () -> Void = {} }
            func probe(_ s: S) { s.f() }
            """
        #expect(try inferred(src, "probe").contains("unknown"))
        let other = """
            public final class C { public var f: () -> Void = {} }
            func probe(_ c: C) { c.f() }
            """
        #expect(try inferred(other, "probe").contains("unknown"))
    }

    @Test func aPublicInitialiserStaysUnknown() throws {
        let src = """
            public struct Hook {
                private let run: () -> Void
                public init(run: @escaping () -> Void) { self.run = run }
                func fire() { run() }
            }
            func make() -> Hook { Hook(run: {}) }
            func probe(_ h: Hook) { h.fire() }
            """
        #expect(try inferred(src, "probe").contains("unknown"))
    }

    @Test func oneOpaqueArgumentMakesTheCallUnknown() throws {
        let src = """
            struct Hook {
                private let run: () -> Void
                init(run: @escaping () -> Void) { self.run = run }
                func fire() { run() }
            }
            func choose() -> () -> Void { { print(1) } }
            func quiet() -> Hook { Hook(run: {}) }
            func opaque() -> Hook { Hook(run: choose()) }
            func probe(_ h: Hook) { h.fire() }
            """
        #expect(try inferred(src, "probe").contains("unknown"))
    }

    @Test func anInitialiserUsedAsAValueStaysUnknown() throws {
        let src = """
            struct Hook {
                private let run: () -> Void
                init(run: @escaping () -> Void) { self.run = run }
                func fire() { run() }
            }
            func all() -> [Hook] { [{ print(1) }, {}].map(Hook.init) }
            func probe(_ h: Hook) { h.fire() }
            """
        #expect(try inferred(src, "probe").contains("unknown"))
    }

    @Test func aWriteOfAnotherFormStaysUnknown() throws {
        let src = """
            final class Box {
                private var handler: () -> Void = {}
                func copy(_ other: Box) { handler = other.handler }
                func fire() { handler() }
            }
            func probe(_ b: Box) { b.fire() }
            """
        #expect(try inferred(src, "probe").contains("unknown"))
        let viaInout = """
            func replace(_ a: inout () -> Void) { a = { print(1) } }
            final class Box {
                private var handler: () -> Void = {}
                func change() { replace(&handler) }
                func fire() { handler() }
            }
            func probe(_ b: Box) { b.fire() }
            """
        #expect(try inferred(viaInout, "probe").contains("unknown"))
    }

    @Test func aClosureThatCallsACapturedParameterTakesItsArguments() throws {
        let src = """
            struct Hook {
                private let run: () -> Void
                init(work: @escaping () -> Void) { self.run = { work() } }
                func fire() { run() }
            }
            func make() -> Hook { Hook(work: { print(1) }) }
            func probe(_ h: Hook) { h.fire() }
            """
        #expect(try inferred(src, "probe") == ["log"])
    }

    @Test func aClosureThatCallsALocalFunctionStaysUnknown() throws {
        let src = """
            struct Hook {
                let run: () -> Void
                init() {
                    func helper() { print(1) }
                    self.run = { helper() }
                }
            }
            func probe(_ h: Hook) { h.run() }
            """
        #expect(try inferred(src, "probe").contains("unknown"))
    }

    @Test func aMemberwiseInitialiserUsedAsAValueStaysUnknown() throws {
        let src = """
            struct Config { let clock: () -> Date }
            func all() -> [Config] { [{ Date() }].map(Config.init) }
            func probe(_ c: Config) { _ = c.clock() }
            """
        #expect(try inferred(src, "probe").contains("unknown"))
    }
}

extension StoredClosureTests {
    @Test func genericLeaseShape() throws {
        let src = """
            struct Lease<C> {
                var connection: C
                @usableFromInline let _release: @Sendable (C) -> ()
                @inlinable init(connection: C, release: @escaping @Sendable (C) -> Void) {
                    self.connection = connection
                    self._release = release
                }
                @inlinable func release() { self._release(self.connection) }
            }
            final class Pool {
                func releaseConnection(_ c: Int) { print(c) }
                func run() {
                    let lease = Lease(connection: 1) { c in
                        self.releaseConnection(c)
                    }
                    lease.release()
                }
            }
            func probe(_ l: Lease<Int>) { l.release() }
            """
        #expect(try inferred(src, "probe") == ["log"])
    }
}

extension StoredClosureTests {
    @Test func aWrappedPropertyStaysUnknown() throws {
        let src = """
            @propertyWrapper struct Loud {
                private var stored: () -> Void
                var wrappedValue: () -> Void { get { print(1); return stored } set { stored = newValue } }
                init(wrappedValue: @escaping () -> Void) { stored = wrappedValue }
            }
            struct S {
                @Loud private var f: () -> Void = {}
                func go() { f() }
            }
            func probe(_ s: S) { s.go() }
            """
        let found = try inferred(src, "probe")
        #expect(found.contains("unknown") || found.contains("log"))
    }

    @Test func aClosureThatPassesOnACapturedParameterStaysUnknown() throws {
        let src = """
            func run(_ f: () -> Void) { f() }
            struct Hook {
                private let go: () -> Void
                init(work: @escaping () -> Void) { self.go = { run(work) } }
                func fire() { go() }
            }
            func make() -> Hook { Hook(work: { print(1) }) }
            func probe(_ h: Hook) { h.fire() }
            """
        #expect(try inferred(src, "probe").contains("unknown"))
    }
}

extension StoredClosureTests {
    @Test func aGlobalClosureConstantPassedAsAnArgument() throws {
        let src = """
            private let check: (Int) -> Bool = { _ in Date() > Date() }
            struct Rule { let check: (Int) -> Bool }
            func make() -> Rule { Rule(check: check) }
            func probe(_ r: Rule) { _ = r.check(1) }
            """
        #expect(try inferred(src, "probe") == ["clock"])
    }

    @Test func aGlobalVarArgumentStaysUnknown() throws {
        let src = """
            var check: (Int) -> Bool = { _ in true }
            struct Rule { let check: (Int) -> Bool }
            func make() -> Rule { Rule(check: check) }
            func probe(_ r: Rule) { _ = r.check(1) }
            """
        #expect(try inferred(src, "probe").contains("unknown"))
    }
}
