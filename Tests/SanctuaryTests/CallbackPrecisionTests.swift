import Foundation
import Testing

@testable import SanctuaryCore

/// a framework call that cannot run a source `==`, `<`, `hash(into:)` or `next()` must not be given every
/// one of them, and a call that can must still reach them. Each false-positive case has a mutation next to it
/// in which the effect is real and must still be reported.

private func inferred(_ r: Report, _ name: String) -> [String] {
    r.functions.first { $0.name.hasPrefix(name + "(") }?.inferred ?? ["<missing>"]
}

private let holder = """
    struct Holder: Hashable {
        var id: Int
        static func == (a: Holder, b: Holder) -> Bool {
            _ = FileManager.default.currentDirectoryPath
            return a.id == b.id
        }
        func hash(into h: inout Hasher) { h.combine(id) }
    }
    """

@Suite struct ConcreteComparisonTests {
    private static let source =
        holder + """

            func ints(_ a: Int, _ b: Int) -> Bool { a == b }
            func strings(_ a: String, _ b: String) -> Bool { a < b }
            func metatypes<T>(_ t: T.Type) -> Bool { t == Int.self }
            func arrayIndex(_ xs: [Int]) -> Int { xs[0] }
            func holders(_ a: Holder, _ b: Holder) -> Bool { a == b }
            func generic<T: Equatable>(_ a: T, _ b: T) -> Bool { a == b }
            func arrays(_ a: [Holder], _ b: [Holder]) -> Bool { a == b }
            func lookup(_ m: [Holder: Int], _ k: Holder) -> Int? { m[k] }
            """

    @Test func scalarsMetatypesAndArrayIndexingRunNoSourceEquality() throws {
        guard IndexHarness.available else { return }
        let r = try IndexHarness.analyze(Self.source)
        #expect(inferred(r, "ints") == [])
        #expect(inferred(r, "strings") == [])
        #expect(inferred(r, "metatypes") == [])
        #expect(inferred(r, "arrayIndex") == [])
    }

    @Test func aSourceEqualityStillReachesEveryComparisonThatCanRunIt() throws {
        guard IndexHarness.available else { return }
        let r = try IndexHarness.analyze(Self.source)
        #expect(inferred(r, "holders") == ["fs"], "mutation: the concrete witness")
        #expect(inferred(r, "generic") == ["fs"], "mutation: a generic Equatable.== may be any conformer")
        #expect(inferred(r, "arrays") == ["fs"], "mutation: Array.== compares its elements")
        #expect(
            inferred(r, "lookup") == ["fs"], "mutation: a Dictionary key lookup hashes and compares the key")
    }
}

@Suite struct StaticScalarMemberTests {
    private static let source = """
        struct Ticks: Sequence, IteratorProtocol {
            mutating func next() -> Int? { _ = Date(); return nil }
        }
        func limit() -> Int { Int.max }
        func real(_ t: Ticks) -> Int? { t.max() }
        """

    @Test func aStaticMemberOfAScalarIteratesNothing() {
        let r = Analyzer.analyze([SourceInput(path: "Scalar.swift", text: Self.source)])
        #expect(inferred(r, "limit") == [])
        #expect(inferred(r, "real") == ["clock"], "mutation: max() on a source sequence runs its next()")
    }
}

@Suite struct MetatypeComparisonTests {
    @Test func theNameOfAMetatypeComparisonIsRecognised() {
        let tuple = QualifiedName(
            components: ["Swift", "=="], signature: "(_:_:)", detail: "Swift.== infix<A, B>((A, B), (A, B))")
        let types = QualifiedName(
            components: ["Swift", "=="], signature: "(_:_:)",
            detail:
                "Swift.== infix(any Any<Self: ~Swift.Copyable>.Type?, any Any<Self: ~Swift.Copyable>.Type?)"
        )
        #expect(!tuple.comparesMetatypes, "mutation: tuples compare their elements")
        #expect(types.comparesMetatypes)
    }
}
