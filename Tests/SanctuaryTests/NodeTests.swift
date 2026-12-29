import SanctuaryCore
import Testing

/// Computed properties, subscripts, operators, initialisers, property initialisers and `deinit` are
/// call-graph nodes: an effect inside them reaches every function that reads, writes or constructs them.
private func analyze(_ source: String) -> Report {
    Analyzer.analyze([SourceInput(path: "Nodes.swift", text: source)])
}

private func node(_ r: Report, _ name: String) -> FunctionReport? {
    r.functions.first { $0.name == name }
}

private func effects(_ r: Report, _ name: String) -> [String] {
    node(r, name)?.violations.map(\.effect) ?? ["<missing \(name)>"]
}

@Suite struct NodeTests {
    @Test func getterShorthandIsANode() throws {
        let r = analyze(
            """
            struct Clock { var stamp: Date { Date() } }
            @Pure func read(_ c: Clock) -> Date { c.stamp }
            @Pure func local(_ stamp: Date) -> Date { stamp }
            """)
        #expect(node(r, "Clock.stamp { get }")?.inferred == ["clock"])
        #expect(effects(r, "read(_:)") == ["clock"])
        let chain = try #require(node(r, "read(_:)")?.violations.first?.chain)
        #expect(chain == ["read(_:)", "Clock.stamp { get }", "Date()"])
        #expect(effects(r, "local(_:)") == [])
    }

    @Test func explicitGetterAndSetterAreSeparateNodes() {
        let r = analyze(
            """
            struct Box {
                var stored = 0
                var value: Int {
                    get { stored }
                    set { print(newValue); stored = newValue }
                }
            }
            @Pure func read(_ b: Box) -> Int { b.value }
            @Pure func write(_ b: inout Box) { b.value = 3 }
            @Pure func compound(_ b: inout Box) { b.value += 1 }
            """)
        #expect(node(r, "Box.value { get }")?.inferred == [])
        #expect(node(r, "Box.value { set }")?.inferred == ["log"])
        #expect(effects(r, "read(_:)") == [])
        #expect(effects(r, "write(_:)") == ["log"])
        #expect(effects(r, "compound(_:)") == ["log"], "a compound assignment reads and writes")
    }

    @Test func observersRunOnWrites() {
        let r = analyze(
            """
            final class Counter {
                var n = 0 {
                    willSet { print(newValue) }
                    didSet { _ = Date() }
                }
                init() { n = 1 }
            }
            @Pure func poke(_ c: Counter) { c.n = 2 }
            @Pure func peek(_ c: Counter) -> Int { c.n }
            """)
        #expect(node(r, "Counter.n { willSet }")?.inferred == ["log"])
        #expect(node(r, "Counter.n { didSet }")?.inferred == ["clock"])
        #expect(Set(effects(r, "poke(_:)")) == ["log", "clock", "sharedState"])
        #expect(effects(r, "peek(_:)") == ["sharedState"])
        #expect(node(r, "Counter.init()")?.inferred == [], "an initialiser does not run its own observers")
    }

    @Test func subscriptsAreNodes() {
        let r = analyze(
            """
            struct Table {
                subscript(i: Int) -> Int {
                    get { print(i); return i }
                    set { _ = Date() }
                }
                subscript(label name: String) -> Int { 0 }
            }
            @Pure func get(_ t: Table) -> Int { t[1] }
            @Pure func set(_ t: inout Table) { t[1] = 2 }
            @Pure func labelled(_ t: Table) -> Int { t[label: "a"] }
            """)
        #expect(node(r, "Table.subscript(_:) { get }")?.inferred == ["log"])
        #expect(node(r, "Table.subscript(_:) { set }")?.inferred == ["clock"])
        #expect(effects(r, "get(_:)") == ["log"])
        #expect(effects(r, "set(_:)") == ["clock"])
        #expect(effects(r, "labelled(_:)") == [], "labels pick the overload")
    }

    @Test func operatorsAreNodes() {
        let r = analyze(
            """
            struct V {
                var x: Int
                static func + (a: V, b: V) -> V { print(a.x); return V(x: a.x + b.x) }
                static prefix func - (a: V) -> V { V(x: -a.x) }
                static func == (a: V, b: V) -> Bool { _ = Date(); return a.x == b.x }
            }
            @Pure func add(_ a: V, _ b: V) -> V { a + b }
            @Pure func negate(_ a: V) -> V { -a }
            @Pure func same(_ a: V, _ b: V) -> Bool { a == b }
            @Pure func ints(_ a: Int, _ b: Int) -> Int { a * b - 1 }
            """)
        #expect(node(r, "V.+(_:_:)")?.declared == nil)
        #expect(effects(r, "add(_:_:)") == ["log"])
        #expect(effects(r, "negate(_:)") == [])
        #expect(effects(r, "same(_:_:)") == ["clock"])
        #expect(effects(r, "ints(_:_:)") == [], "stdlib operators are pure")
    }

    @Test func initialisersAndPropertyInitialisersAreNodes() {
        let r = analyze(
            """
            struct Stamped { var at = Date() }
            struct Chatty { init() { print("hi") } }
            struct Plain { var a = 1 }
            @Pure func memberwise() -> Stamped { Stamped() }
            @Pure func explicit() -> Chatty { Chatty() }
            @Pure func plain() -> Plain { Plain() }
            """)
        #expect(node(r, "Stamped.at { init }")?.inferred == ["clock"])
        #expect(effects(r, "memberwise()") == ["clock"])
        #expect(effects(r, "explicit()") == ["log"])
        #expect(effects(r, "plain()") == [])
    }

    @Test func explicitInitRunsStoredPropertyInitialisers() {
        let r = analyze(
            """
            struct Stamped {
                var at = Date()
                init(x: Int) {}
            }
            @Pure func make() -> Stamped { Stamped(x: 1) }
            """)
        #expect(effects(r, "make()") == ["clock"])
        #expect(node(r, "Stamped.init(x:)")?.inferred == ["clock"])
    }

    @Test func staticAndGlobalStoredInitialisersRunOnRead() {
        let r = analyze(
            """
            enum Config { static let started = Date() }
            let boot = Date()
            @Pure func readStatic() -> Date { Config.started }
            @Pure func readGlobal() -> Date { boot }
            """)
        #expect(effects(r, "readStatic()") == ["clock"])
        #expect(effects(r, "readGlobal()") == ["clock"])
    }

    @Test func lazyPropertyRunsOnRead() {
        let r = analyze(
            """
            final class Cache {
                lazy var stamp = Date()
                func read() -> Date { stamp }
            }
            @Pure func make() -> Cache { Cache() }
            @Pure func read(_ c: Cache) -> Date { c.stamp }
            """)
        #expect(effects(r, "make()") == [])
        #expect(effects(r, "read(_:)") == ["clock", "sharedState"])
    }

    @Test func deinitIsANodeRunByConstruction() {
        let r = analyze(
            """
            final class Noisy { deinit { print("bye") } }
            @Pure func make() { _ = Noisy() }
            """)
        #expect(node(r, "Noisy.deinit")?.inferred == ["log"])
        #expect(effects(r, "make()") == ["log"])
    }

    @Test func annotationsOnNodes() {
        let r = analyze(
            """
            struct A {
                @Pure var bad: Date { Date() }
                @Effects(.clock) var ok: Date { Date() }
                var mixed: Int {
                    @Effects(.log) get { print(1); return 1 }
                    set { _ = Date() }
                }
                @Pure init() { print(0) }
                @Pure deinit { print(1) }
            }
            @Pure func useOk(_ a: A) -> Date { a.ok }
            """)
        #expect(effects(r, "A.bad { get }") == ["clock"])
        #expect(effects(r, "A.ok { get }") == [])
        #expect(effects(r, "A.mixed { get }") == [])
        #expect(effects(r, "A.init()") == ["log"])
        #expect(effects(r, "A.deinit") == ["log"])
        #expect(effects(r, "useOk(_:)") == ["clock"])
    }

    @Test func attributeArgumentsAreNotPropertyReads() {
        let r = analyze(
            """
            struct S { var net: Date { Date() } }
            @Effects(.net) func f() {}
            """)
        #expect(effects(r, "f()") == [])
        #expect(node(r, "f()")?.inferred == [])
    }
}
