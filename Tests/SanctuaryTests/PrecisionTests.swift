import Foundation
import Testing

@testable import SanctuaryCore

/// a name that cannot be resolved must never take the effects of a same-named function elsewhere, and
/// resolving it more exactly must never hide an effect that is there. Every false-positive case has a mutation
/// next to it in which the effect is real and must still be reported.

private func syntactic(_ source: String) -> Report {
    Analyzer.analyze([SourceInput(path: "Precision.swift", text: source)])
}

private func inferred(_ r: Report, _ name: String) -> [String] {
    r.functions.first { $0.name.hasPrefix(name + "(") }?.inferred ?? ["<missing>"]
}

/// An implicit member expression (`.string(x)`) names a static member or an enum case of the contextual type.
@Suite struct ImplicitMemberTests {
    private static let source = """
        enum JSON { case string(String), int(Int) }
        struct Row { func string(_ key: String) -> String { FileManager.default.currentDirectoryPath } }
        func build(_ s: String) -> JSON { .string(s) }
        func real(_ r: Row) -> String { r.string("x") }
        """

    @Test func anEnumCaseIsNotAnInstanceMethodOfTheSameName() {
        let r = syntactic(Self.source)
        #expect(inferred(r, "build") == [])
        #expect(inferred(r, "real") == ["fs"], "mutation: the instance method is really called")
    }

    @Test func aStaticMethodIsStillACandidate() {
        let r = syntactic(
            """
            struct Maker {
                static func make(_ s: String) -> Maker { _ = Date(); return Maker() }
                func make(_ s: String) -> Maker { print(s); return self }
            }
            func f() -> Maker { .make("x") }
            """)
        #expect(inferred(r, "f") == ["clock"], "the static method, not the instance one (log)")
    }

    @Test func aNameWithNoStaticMemberAndNoCaseStaysUnknown() {
        let r = syntactic(
            """
            struct Row { func string(_ key: String) -> String { key } }
            func f() -> Int { .parse(1) }
            """)
        #expect(inferred(r, "f").contains("unknown"))
    }

    @Test func indexModeResolvesTheCaseByTheCompilersSymbol() throws {
        guard IndexHarness.available else { return }
        let r = try IndexHarness.analyze(Self.source)
        #expect(inferred(r, "build") == [])
        #expect(inferred(r, "real") == ["fs"])
    }
}

/// `decode(T.self)` runs `T.init(from:)`, not every `init(from:)` of the package.
@Suite struct DecodeMetatypeTests {
    private static let source = """
        struct Stamped: Decodable {
            let at: Date
            init(from decoder: Decoder) throws { at = Date() }
        }
        struct Quiet: Decodable {
            let n: Int
            init(from decoder: Decoder) throws { n = 1 }
        }
        struct Holder: Decodable { let inner: Stamped }
        struct Item: Decodable {
            init(from decoder: Decoder) throws {}
        }
        func viaUUID(_ d: Decoder) throws -> UUID { try d.singleValueContainer().decode(UUID.self) }
        func viaQuiet(_ d: Decoder) throws -> Quiet { try d.singleValueContainer().decode(Quiet.self) }
        func viaStamped(_ d: Decoder) throws -> Stamped { try d.singleValueContainer().decode(Stamped.self) }
        func viaHolder(_ d: Decoder) throws -> Holder { try d.singleValueContainer().decode(Holder.self) }
        func viaGeneric<T: Decodable>(_ d: Decoder, _ t: T.Type) throws -> T { try d.singleValueContainer().decode(t) }
        func viaTypeParameter<Item: Decodable>(_ d: Decoder) throws -> Item {
            try d.singleValueContainer().decode(Item.self)
        }
        enum K: String, CodingKey { case a }
        """

    private func check(_ r: Report) {
        #expect(inferred(r, "viaUUID") == [], "a toolchain type reaches no source init(from:)")
        #expect(inferred(r, "viaQuiet") == [], "only Quiet.init(from:)")
        // Mutations: the effect is real, or the name does not tell which type is decoded.
        #expect(inferred(r, "viaStamped") == ["clock"], "Stamped.init(from:) reads the clock")
        #expect(inferred(r, "viaHolder") == ["clock"], "the synthesised init decodes Stamped: keep the union")
        #expect(inferred(r, "viaGeneric") == ["clock"], "a metatype value may be any type")
        #expect(
            inferred(r, "viaTypeParameter") == ["clock"], "`Item` is a generic parameter here, not the struct"
        )
    }

    @Test func syntacticMode() { check(syntactic(Self.source)) }

    @Test func indexMode() throws {
        guard IndexHarness.available else { return }
        check(try IndexHarness.analyze(Self.source))
    }
}

/// An Objective-C class is spelled without its `NS` prefix in the qualified name, with it in the catalog.
@Suite struct ObjectiveCSpellingTests {
    @Test func theCatalogEntryOfNSNumberAppliesToTheObjectiveCSymbol() {
        let q = QualifiedName(components: ["Foundation", "Number", "stringValue"], signature: "")
        #expect(Catalog.lookup(qualified: q, extra: [:], usr: "c:objc(cs)NSNumber(py)stringValue") == [])
        #expect(Catalog.lookup(qualified: q, extra: [:], usr: "s:Foundation.Number.stringValue") == nil)
    }

    @Test func aClassWithNoCatalogEntryStaysUnknown() {
        let q = QualifiedName(components: ["Foundation", "Object", "init"], signature: "()")
        #expect(Catalog.lookup(qualified: q, extra: [:], usr: "c:objc(cs)NSObject(im)init") == nil)
    }
}

/// A store keeps the units of earlier builds; the ones older than the file's last edit describe lines that are gone.
@Suite(.enabled(if: IndexHarness.available)) struct StaleUnitTests {
    private let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().appendingPathComponent(".build/sanctuary-index-tests")

    private func compile(_ file: URL, store: URL, unit: String) throws {
        _ = try IndexHarness.run([
            "swiftc", "-typecheck", "-module-name", "A", "-index-store-path", store.path,
            "-Xfrontend", "-index-unit-output-path", "-Xfrontend", unit, file.path,
        ])
    }

    @Test func aUnitOlderThanTheEditIsLeftOutAndTheFileIsReadByName() throws {
        let dir = root.appendingPathComponent("stale-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { Cleanup.remove(dir) }
        let file = dir.appendingPathComponent("A.swift")
        let store = dir.appendingPathComponent("store")
        // Version 1 has the file-system call on line 1, where version 2 has `probe`.
        let v1 = "import Foundation; func old() { _ = FileManager.default.currentDirectoryPath }\n"
        try (v1 + "func probe() { print(1) }\n").write(to: file, atomically: true, encoding: .utf8)
        try compile(file, store: store, unit: "/debug-a/A.o")
        let v2 = "import Foundation; func probe() { print(1) }\n"
        try v2.write(to: file, atomically: true, encoding: .utf8)
        try compile(file, store: store, unit: "/debug-b/A.o")

        let handle = try IndexHandle.load(
            storePath: store.path, files: [file.path], scratch: dir.appendingPathComponent("scratch").path)
        let r = Analyzer.analyze([SourceInput(path: file.path, text: v2)], index: handle)
        #expect(r.index?.staleIndexUnits == 1)
        #expect(r.index?.staleIndexFiles == [file.path])
        #expect(inferred(r, "probe") == ["log"], "the stale unit's `old` call must not reach probe")
    }

    @Test func aFreshStoreIsReadAsItIs() throws {
        let dir = root.appendingPathComponent("fresh-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { Cleanup.remove(dir) }
        let file = dir.appendingPathComponent("A.swift")
        let text = "import Foundation\nfunc probe() { _ = Date() }\n"
        try text.write(to: file, atomically: true, encoding: .utf8)
        try compile(file, store: dir.appendingPathComponent("store"), unit: "/debug-a/A.o")
        let handle = try IndexHandle.load(
            storePath: dir.appendingPathComponent("store").path, files: [file.path],
            scratch: dir.appendingPathComponent("scratch").path)
        let r = Analyzer.analyze([SourceInput(path: file.path, text: text)], index: handle)
        #expect(r.index?.staleIndexUnits == 0)
        #expect(r.index?.functionsIndexed == 1)
        #expect(inferred(r, "probe") == ["clock"])
    }
}
