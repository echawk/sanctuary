import Foundation
import Testing

@testable import SanctuaryCore

/// Calls of a stored closure property are resolved when every value it can hold is visible (StoredClosures.swift),
/// and stay `.unknown` otherwise. Each rule has a fixture, and a mutation in which a real effect flows through the
/// new path and must still be caught.
@Suite(.enabled(if: IndexHarness.available)) struct StoredClosureTests {
    private func inferred(_ source: String, _ name: String) throws -> [String] {
        let r = try IndexHarness.analyze(source)
        let named = r.functions.first { $0.name.hasPrefix(name + "(") || $0.name.contains("." + name + "(") }
        return named?.inferred ?? ["<missing>"]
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
            public struct S { public var f: () -> Void = {} }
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
                func change(_ make: () -> () -> Void) { handler = make() }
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

    @Test func aGlobalVarArgument() throws {
        let src = """
            var check: (Int) -> Bool = { _ in true }
            func change() { check = { _ in Date() > Date() } }
            struct Rule { let check: (Int) -> Bool }
            func make() -> Rule { Rule(check: check) }
            func probe(_ r: Rule) { _ = r.check(1) }
            """
        #expect(try inferred(src, "probe") == ["clock"])
    }

    @Test func aPublicGlobalVarArgumentStaysUnknown() throws {
        let src = """
            public var check: (Int) -> Bool = { _ in true }
            struct Rule { let check: (Int) -> Bool }
            func make() -> Rule { Rule(check: check) }
            func probe(_ r: Rule) { _ = r.check(1) }
            """
        #expect(try inferred(src, "probe").contains("unknown"))
    }
}

/// Functions taken out of storage and passed on (design decision 28). Each shape comes with a loud and a quiet
/// closure: the loud one must be caught, and the quiet one must not be reported.
extension StoredClosureTests {
    private static let run = "func run(_ f: () -> Void) { f() }\n"

    private func probe(_ source: String, _ closure: String) throws -> [String] {
        try inferred(Self.run + source.replacingOccurrences(of: "CLOSURE", with: closure), "probe")
    }

    private func check(_ source: String, state: [String] = [], line: Int = #line) throws {
        #expect(try probe(source, "{ print(1) }") == ["log"] + state, "line \(line)")
        #expect(try probe(source, "{ }") == state, "line \(line)")
    }

    @Test func passedToAFunction() throws {
        let made = "struct S { let f: () -> Void }\nfunc make() -> S { S(f: CLOSURE) }\n"
        try check(made + "func probe(_ s: S) { run(s.f) }")
        try check(made + "func probe(_ s: S) { let f = s.f; run(f) }")
        try check(made + "func probe(_ s: S) -> () -> Void { s.f }")
        try check(made + "func probe(_ s: S?) { run(s?.f ?? {}) }")
        try check(made + "func probe(_ s: S) { [s.f].forEach { $0() } }")
        try check(made + "func probe(_ s: S) { _ = [s].map(\\.f) }")
        try check(made + "extension S { func go() { run(f) } }\nfunc probe(_ s: S) { s.go() }")
    }

    @Test func trailingClosureOfAMemberwiseInitialiser() throws {
        try check(
            "struct S { var f: () -> Void }\nfunc make() -> S { S CLOSURE }\nfunc probe(_ s: S) { s.f() }")
    }

    @Test func copiedBetweenProperties() throws {
        try check(
            """
            struct A { let f: () -> Void }
            struct B { var g: () -> Void }
            func make() -> A { A(f: CLOSURE) }
            func copy(_ a: A) -> B { B(g: a.f) }
            func again(_ b: inout B, _ c: B) { b.g = c.g }
            func probe(_ b: B) { run(b.g) }
            """)
    }

    @Test func storedByAMethod() throws {
        try check(
            """
            final class Box {
                private var f: (() -> Void)?
                func set(_ g: @escaping () -> Void) { f = g }
                func relay(_ g: @escaping () -> Void) { set(g) }
                func fire() { if let f { run(f) } }
            }
            func arm(_ b: Box) { b.relay(CLOSURE) }
            func probe(_ b: Box) { b.fire() }
            """, state: ["sharedState"])
    }

    @Test func aMethodThatOthersCanCallStaysUnknown() throws {
        let src = """
            public final class Box {
                private var f: (() -> Void)?
                public func set(_ g: @escaping () -> Void) { f = g }
                func fire() { f?() }
            }
            func probe(_ b: Box) { b.fire() }
            """
        #expect(try inferred(src, "probe").contains("unknown"))
    }

    @Test func containers() throws {
        try check(
            """
            struct Bag {
                private var all: [() -> Void] = []
                mutating func add(_ f: @escaping () -> Void) { all.append(f) }
                func fire() { for f in all { f() } }
            }
            func arm() { var b = Bag(); b.add(CLOSURE) }
            func probe(_ b: Bag) { b.fire() }
            """)
        try check(
            """
            struct Bag {
                var named: [String: [() -> Void]] = ["a": [CLOSURE]]
                func fire() { named["a"]?.forEach { $0() } }
            }
            func probe(_ b: Bag) { b.fire() }
            """)
        let given = """
            struct Bag {
                var all: [() -> Void] = []
                mutating func add(_ more: [() -> Void]) { all.append(contentsOf: more) }
                func fire() { all.forEach { $0() } }
            }
            func probe(_ b: Bag) { b.fire() }
            """
        #expect(try inferred(given, "probe").contains("unknown"))
    }

    @Test func enumPayloads() throws {
        let made = "enum E { case a(() -> Void), b(Int, g: () -> Void) }\n"
        try check(
            made + """
                func make() -> [E] { [.a(CLOSURE), .b(1, g: {})] }
                func probe(_ e: E) { switch e { case .a(let f): f(); case .b(_, g: let g): run(g) } }
                """)
        try check(
            made + """
                func make() -> E { E.b(1, g: CLOSURE) }
                func wrap(_ e: E) -> E? { if case .b(let n, let g) = e { return .b(n + 1, g: g) }; return nil }
                func probe(_ e: E) { guard case let .b(_, g) = e else { return }; run(g) }
                """)
        let use = "func probe(_ e: E) { if case .a(let f) = e { f() } }"
        let mapped = made + "func make() -> [E] { [{ print(1) }].map(E.a) }\n" + use
        #expect(try inferred(mapped, "probe").contains("unknown"))
        let open = "public enum E { case a(() -> Void) }\nfunc make() -> E { .a({}) }\n" + use
        #expect(try inferred(open, "probe").contains("unknown"))
    }

    @Test func aClosureThatRunsLaterAndUsesALocal() throws {
        // `g` is not written in the closure that is kept, so the kept closure is not known.
        let src = """
            struct A { let f: () -> Void }
            struct B { let h: () -> Void }
            func make() -> A { A(f: { print(1) }) }
            func wrap(_ a: A) -> B { let g = a.f; return B(h: { g() }) }
            func wrapAll(_ xs: [A]) -> [B] { xs.map(\\.f).map { k in B(h: { k() }) } }
            func probe(_ b: B) { b.h() }
            """
        let found = try inferred(src, "probe")
        #expect(found.contains("log") || found.contains("unknown"))
    }

    @Test func aCastToAFunctionIsUnknown() throws {
        let src = """
            struct A { let f: Any }
            func make() -> A { A(f: { print(1) } as () -> Void) }
            func probe(_ a: A) { run(a.f as! () -> Void) }
            """
        #expect(try inferred(Self.run + src, "probe").contains("unknown"))
    }

    @Test func putInByALock() throws {
        let lock = """
            import Synchronization
            @available(macOS 15, *) final class Box: Sendable {
                private let slot = Mutex<(@Sendable () -> Void)?>(nil)
                func set(_ f: @escaping @Sendable () -> Void) { slot.withLock { $0 = f } }
                func fire() { let f = slot.withLock { $0 }; f?() }
            }
            @available(macOS 15, *) func arm(_ b: Box) { b.set CLOSURE }
            @available(macOS 15, *) func probe(_ b: Box) { b.fire() }
            """
        try check(lock, state: ["sharedState"])
        let handed =
            lock.replacingOccurrences(of: "$0 = f }", with: "fill(&$0, f) }")
            + "\nfunc fill(_ a: inout (@Sendable () -> Void)?, _ b: @escaping @Sendable () -> Void) { a = b }"
        #expect(try probe(handed, "{ print(1) }").contains("unknown"))
    }
}
