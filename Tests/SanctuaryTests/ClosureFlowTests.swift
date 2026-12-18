import Foundation
import Testing

@testable import SanctuaryCore

/// Closures passed through ordinary functions (roadmap item 1). A closure parameter is an effect variable: the
/// closure written at a call is charged where it is written, and a parameter that flows on, into a stored closure
/// or a closure literal's own parameter, takes the effects of every argument that reaches it. A flow that cannot
/// be seen stays `.unknown`. Each shape has a fixture where the effect is real and must be caught.
@Suite(.enabled(if: IndexHarness.available)) struct ClosureFlowTests {
    private func inferred(_ source: String, _ name: String) throws -> [String] {
        let r = try IndexHarness.analyze(source)
        return r.functions.first { $0.name.hasPrefix(name + "(") || $0.name.contains("." + name + "(") }?
            .inferred
            ?? ["<missing>"]
    }

    private func both(_ body: (String) -> String, _ name: String, loud: [String]) throws {
        #expect(try inferred(body("{}"), name) == [])
        #expect(try inferred(body("{ print(1) }"), name) == loud)
    }

    // MARK: forwarding hops

    @Test func oneTwoAndThreeHops() throws {
        try both(
            {
                """
                func run(_ op: () -> Void) { op() }
                func hop1(_ op: () -> Void) { run(op) }
                func probe() { hop1(\($0)) }
                """
            }, "probe", loud: ["log"])
        try both(
            {
                """
                func run(_ op: () -> Void) { op() }
                func hop1(_ op: () -> Void) { run(op) }
                func hop2(_ op: () -> Void) { hop1(op) }
                func probe() { hop2(\($0)) }
                """
            }, "probe", loud: ["log"])
        try both(
            {
                """
                func run(_ op: () -> Void) { op() }
                func hop1(_ op: () -> Void) { run(op) }
                func hop2(_ op: () -> Void) { hop1(op) }
                func hop3(_ op: () -> Void) { hop2(op) }
                func probe() { hop3(\($0)) }
                """
            }, "probe", loud: ["log"])
    }

    @Test func shapesAroundTheCall() throws {
        try both(
            {
                """
                func run(_ op: () -> Void) { defer { op() } }
                func probe() { run(\($0)) }
                """
            }, "probe", loud: ["log"])
        try both(
            {
                """
                func run(_ op: @escaping @Sendable () -> Void) { Task { op() } }
                func probe() { run(\($0)) }
                """
            }, "probe", loud: ["log"])
        try both(
            {
                """
                func run(_ op: () -> Void) { [1].forEach { _ in op() } }
                func probe() { run(\($0)) }
                """
            }, "probe", loud: ["log"])
    }

    // MARK: storing

    /// The index records no reference to a parameter assigned to a property inside a method, so the flow is not
    /// seen: the call is `.unknown`, never pure. The same assignment in a struct initialiser is resolved (see
    /// `StoredClosureTests`).
    @Test func storedByAMethodIsNeverHidden() throws {
        let loud = """
            final class Box {
                private var handler: () -> Void = {}
                func set(_ f: @escaping () -> Void) { handler = f }
                func fire() { handler() }
            }
            func arm(_ b: Box) { b.set { print(1) } }
            func probe(_ b: Box) { b.fire() }
            """
        let r = try inferred(loud, "probe")
        #expect(r.contains("log") || r.contains("unknown"))
    }

    @Test func storedClosureCallingAParameter() throws {
        try both(
            {
                """
                struct Hook {
                    private let run: () -> Void
                    init(_ op: @escaping () -> Void) { self.run = { op() } }
                    func fire() { run() }
                }
                func make() -> Hook { Hook(\($0)) }
                func probe(_ h: Hook) { h.fire() }
                """
            }, "probe", loud: ["log"])
    }

    // MARK: recursion

    @Test func recursionAndMutualRecursion() throws {
        try both(
            {
                """
                func walk(_ n: Int, _ op: () -> Void) { if n > 0 { walk(n - 1, op) } else { op() } }
                func probe() { walk(3, \($0)) }
                """
            }, "probe", loud: ["log"])
        try both(
            {
                """
                func ping(_ n: Int, _ op: () -> Void) { if n > 0 { pong(n - 1, op) } else { op() } }
                func pong(_ n: Int, _ op: () -> Void) { ping(n, op) }
                func probe() { ping(3, \($0)) }
                """
            }, "probe", loud: ["log"])
    }

    // MARK: the connection-pool shape

    @Test func closureLiteralParameterTakesWhatTheForwarderPassesIn() throws {
        let src: (String) -> String = {
            """
            struct Pool {
                private func giveBack(_ id: Int) { \($0) }
                func forward(_ operation: (Int, (Int) -> Void) -> Void) {
                    operation(1, giveBack)
                }
                func lease() {
                    forward { id, returnConnection in returnConnection(id) }
                }
            }
            func probe(_ p: Pool) { p.lease() }
            """
        }
        #expect(try inferred(src("_ = 1"), "probe") == [])
        #expect(try inferred(src("print(id)"), "probe") == ["log"])
    }

    @Test func closureLiteralParameterFedByAClosureLiteral() throws {
        let src = """
            func forward(_ operation: (Int, (Int) -> Void) -> Void) {
                operation(1, { _ in })
            }
            func probe() {
                forward { id, giveBack in giveBack(id) }
            }
            """
        #expect(try inferred(src, "probe") == [])
        let loud = src.replacingOccurrences(of: "{ _ in }", with: "{ _ in print(1) }")
        #expect(try inferred(loud, "probe") == ["log"])
    }

    @Test func closureLiteralParameterThroughAForwardingFunction() throws {
        let src: (String) -> String = {
            """
            func giveBack(_ id: Int) { \($0) }
            func relay(_ operation: (Int, (Int) -> Void) -> Void) { operation(1, giveBack) }
            func forward(_ operation: (Int, (Int) -> Void) -> Void) { relay(operation) }
            func probe() { forward { id, back in back(id) } }
            """
        }
        #expect(try inferred(src("_ = 1"), "probe") == [])
        #expect(try inferred(src("print(id)"), "probe") == ["log"])
    }

    // MARK: fail closed

    @Test func aClosureThatIsStoredOrForwardedToAnUnanalysedFunctionStaysUnknown() throws {
        let stored = """
            var saved: [(Int, (Int) -> Void) -> Void] = []
            func forward(_ operation: @escaping (Int, (Int) -> Void) -> Void) {
                saved.append(operation)
                operation(1, { _ in })
            }
            func probe() { forward { id, back in back(id) } }
            """
        #expect(try inferred(stored, "probe").contains("unknown"))
        let external = """
            func forward(_ operation: @escaping (Int, (Int) -> Void) -> Void) {
                _ = Optional(operation)
            }
            func probe() { forward { id, back in back(id) } }
            """
        #expect(try inferred(external, "probe").contains("unknown"))
    }

    @Test func aPublicForwarderHasUnseenCallers() throws {
        let src = """
            public struct Hook {
                private let run: () -> Void
                public init(_ op: @escaping () -> Void) { self.run = { op() } }
                func fire() { run() }
            }
            func make() -> Hook { Hook({}) }
            func probe(_ h: Hook) { h.fire() }
            """
        #expect(try inferred(src, "probe").contains("unknown"))
    }

    @Test func aParameterShadowedByALocalIsNotFollowed() throws {
        let src = """
            func forward(_ operation: (Int, (Int) -> Void) -> Void) {
                let back: (Int) -> Void = { _ in print(1) }
                operation(1, back)
            }
            func probe() { forward { id, back in back(id) } }
            """
        let r = try inferred(src, "probe")
        #expect(r.contains("log") || r.contains("unknown"))
    }
}
