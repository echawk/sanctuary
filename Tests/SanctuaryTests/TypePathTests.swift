import Foundation
import Testing

@testable import SanctuaryCore

private func inferred(_ r: Report, _ name: String) -> [String] {
    r.functions.first { $0.name.hasPrefix(name + "(") }?.inferred ?? ["<missing>"]
}

@Suite struct MetatypeCallTests {
    private static let source = """
        struct Box { var x: Int }
        func plain(_ b: Box) -> Bool { type(of: b) == Box.self }
        func qualified(_ b: Box) -> Bool { Swift.type(of: b) == Box.self }
        func inAssert(_ b: Box) { assert(Swift.type(of: b.x) == Int.self) }
        """

    @Test func typeOfIsPure() throws {
        guard IndexHarness.available else { return }
        let r = try IndexHarness.analyze(Self.source)
        #expect(inferred(r, "plain") == [])
        #expect(inferred(r, "qualified") == [])
        #expect(inferred(r, "inAssert") == [])
    }
}

@Suite struct SelfInitDelegationTests {
    private static let source = """
        struct Span {
            var a: Int
            var b: Int
            init(a: Int, b: Int) { self.a = a; self.b = b }
            init(_ v: Int) { self.init(a: v, b: v) }
            init(clocked v: Int) { self.init(a: v, b: v); _ = Date.now }
        }
        extension Span {
            init(twice v: Int) { self.init(v) }
        }
        func viaDelegate() -> Span { Span(twice: 1) }
        func viaClocked() -> Span { Span(clocked: 1) }
        """

    @Test func delegatingInitialisersResolveSyntactically() throws {
        let r = Analyzer.analyze([SourceInput(path: "Init.swift", text: Self.source)])
        #expect(inferred(r, "viaDelegate") == [])
        #expect(inferred(r, "viaClocked") == ["clock"], "mutation: the delegating init reads the clock")
    }
}

@Suite struct NestedTypeConstructionTests {
    private static let source = """
        struct Outer {
            struct Stamp {
                var v: Int
                init(_ v: Int) { self.v = v }
            }
            struct Clocked {
                init(_ v: Int) { _ = Date.now }
            }
        }
        func build() -> Outer.Stamp { Outer.Stamp(1) }
        func buildClocked() -> Outer.Clocked { Outer.Clocked(1) }
        """

    @Test func aQualifiedTypeNameCallRunsTheInitialiser() {
        let r = Analyzer.analyze([SourceInput(path: "Nested.swift", text: Self.source)])
        #expect(inferred(r, "build") == [])
        #expect(inferred(r, "buildClocked") == ["clock"], "mutation: the nested initialiser reads the clock")
    }
}

@Suite struct DeclaredTypeOfTests {
    @Test func aSourceFunctionNamedTypeIsStillCalled() throws {
        guard IndexHarness.available else { return }
        let r = try IndexHarness.analyze(
            """
            func type(of x: Int) -> Int { _ = FileManager.default.currentDirectoryPath; return x }
            func shadowed() -> Int { type(of: 1) }
            """)
        #expect(inferred(r, "shadowed") == ["fs"], "mutation: a declared type(of:) is not the builtin")
    }
}

@Suite struct FoundationStaticKeyTests {
    @Test func aFileAttributeKeyIsPure() throws {
        guard IndexHarness.available else { return }
        let r = try IndexHarness.analyze(
            """
            func stamp(_ a: [FileAttributeKey: Any]?) -> Date? { a?[.modificationDate] as? Date }
            """)
        #expect(inferred(r, "stamp") == [])
    }
}

@Suite struct NestedTypePathTests {
    private static func source(conforming: String) -> String {
        """
        enum Pure { struct Iterator: IteratorProtocol { mutating func next() -> Int? { nil } } }
        enum Other { struct Iterator\(conforming == "Other" ? ": IteratorProtocol" : "") {
            mutating func next() -> Int? { _ = Date.now; return nil }
        } }
        func walk<S: Sequence>(_ s: S) { for _ in s {} }
        """
    }

    @Test func aSameNamedTypeInAnotherParentIsNotAConformer() {
        let r = Analyzer.analyze([SourceInput(path: "Paths.swift", text: Self.source(conforming: "Pure"))])
        #expect(inferred(r, "walk") == [], "Other.Iterator does not conform, whatever Pure.Iterator does")
    }

    @Test func theConformingNestedTypeIsStillReached() {
        let r = Analyzer.analyze([SourceInput(path: "Paths.swift", text: Self.source(conforming: "Other"))])
        #expect(inferred(r, "walk") == ["clock"], "mutation: Other.Iterator conforms and reads the clock")
    }

    @Test func aConformanceDeclaredInAnExtensionIsReached() {
        let text = """
            enum Other { struct Iterator { mutating func next() -> Int? { _ = Date.now; return nil } } }
            extension Other.Iterator: IteratorProtocol {}
            enum Pure { struct Iterator {} }
            func walk<S: Sequence>(_ s: S) { for _ in s {} }
            """
        let r = Analyzer.analyze([SourceInput(path: "Ext.swift", text: text)])
        #expect(inferred(r, "walk") == ["clock"], "mutation: the extension adds the conformance")
    }
}

@Suite struct ConstantStaticPropertyTests {
    @Test func aSourceStaticPropertyNamedLikeAFoundationKeyIsStillRead() throws {
        guard IndexHarness.available else { return }
        let r = try IndexHarness.analyze(
            """
            struct Key { static var modificationDate: Date { Date.now } }
            func read() -> Date { Key.modificationDate }
            """)
        #expect(inferred(r, "read") == ["clock"], "mutation: a source property is not an imported constant")
    }
}
