import Foundation
import Testing

@testable import SanctuaryCore

/// Type-resolved analysis: every snippet is compiled with an index store, so these tests skip when the
/// toolchain library or `swiftc` is missing.
@Suite(.enabled(if: IndexHarness.available)) struct IndexModeTests {
    private func report(_ source: String, config: Config = Config()) throws -> Report {
        try IndexHarness.analyze(source, config: config)
    }

    private func effects(_ r: Report, _ name: String) -> [String] {
        r.functions.first { $0.name.hasPrefix(name + "(") || $0.name.contains("." + name + "(") }?.inferred
            ?? ["<missing>"]
    }

    private func violated(_ r: Report) -> Set<String> {
        Set(r.functions.flatMap { $0.violations.map(\.effect) })
    }

    @Test func overloadsAreToldApartByType() throws {
        let r = try report(
            """
            func f(_ x: Int) -> Int { x }
            func f(_ x: String) -> String { print(x); return x }
            @Pure func probeInt() -> Int { f(1) }
            @Pure func probeString() -> String { f("a") }
            """)
        #expect(effects(r, "probeInt") == [])
        #expect(effects(r, "probeString") == ["log"])
    }

    @Test func methodsOnInferredTypes() throws {
        let r = try report(
            """
            struct Quiet { func run() {} }
            struct Loud { func run() { print(1) } }
            @Pure func probe() { let q = Quiet(); q.run() }
            func other() { let l = Loud(); l.run() }
            """)
        #expect(effects(r, "probe") == [])
        #expect(effects(r, "other") == ["log"])
    }

    @Test func protocolRequirementsFanOutToConformances() throws {
        let r = try report(
            """
            protocol Worker { func work() }
            struct Idle: Worker { func work() {} }
            struct Noisy: Worker { func work() { _ = Date() } }
            func probe(_ w: Worker) { w.work() }
            """)
        #expect(effects(r, "probe") == ["clock"])
    }

    @Test func protocolExtensionDefaultsAreNodes() throws {
        let r = try report(
            """
            protocol Greeter { func greet() }
            extension Greeter { func greet() { print("hi") } }
            struct Plain: Greeter {}
            func probe(_ g: Plain) { g.greet() }
            func viaProtocol(_ g: Greeter) { g.greet() }
            """)
        #expect(effects(r, "probe") == ["log"])
        #expect(effects(r, "viaProtocol") == ["log"])
    }

    @Test func unannotatedRequirementWithoutImplementationsIsUnknownDispatch() throws {
        let r = try report(
            """
            protocol Lonely { func call() }
            func probe(_ l: Lonely) { l.call() }
            """)
        #expect(effects(r, "probe") == ["unknown"])
    }

    @Test func annotatedRequirementBoundsItsConformances() throws {
        let r = try report(
            """
            protocol Clocked { @Effects(.clock) func now() -> Int }
            struct Real: Clocked { func now() -> Int { Int(Date().timeIntervalSince1970) } }
            struct Bad: Clocked { func now() -> Int { print(1); return 0 } }
            @Effects(.clock) func probe(_ c: Clocked) -> Int { c.now() }
            """)
        #expect(effects(r, "probe") == ["clock"])
        #expect(violated(r) == ["log"], "only Bad.now exceeds the requirement")
    }

    @Test func classMethodCallsFanOutToOverrides() throws {
        let r = try report(
            """
            class Base { func step() {} }
            class Derived: Base { override func step() { _ = Date() } }
            func probe(_ b: Base) { b.step() }
            """)
        #expect(effects(r, "probe") == ["clock"])
    }

    @Test func extensionMethodsPropertiesAndSubscriptsAreResolved() throws {
        let r = try report(
            """
            struct Box { var items = [1, 2] }
            extension Box {
                var stamp: Int { Int(Date().timeIntervalSince1970) }
                subscript(i: Int) -> Int { print(i); return items[i] }
                func sum() -> Int { items.reduce(0, +) }
            }
            func viaProperty(_ b: Box) -> Int { b.stamp }
            func viaSubscript(_ b: Box) -> Int { b[0] }
            func viaMethod(_ b: Box) -> Int { b.sum() }
            """)
        #expect(effects(r, "viaProperty") == ["clock"])
        #expect(effects(r, "viaSubscript") == ["log"])
        #expect(effects(r, "viaMethod") == [])
    }

    @Test func sourceOperatorsAreNodes() throws {
        let r = try report(
            """
            struct V { var n: Int }
            func + (a: V, b: V) -> V { print(a); return V(n: a.n + b.n) }
            func probe(_ a: V, _ b: V) -> V { a + b }
            func ints(_ a: Int, _ b: Int) -> Int { a + b }
            """)
        #expect(effects(r, "probe") == ["log"])
        #expect(effects(r, "ints") == [])
    }

    @Test func observersRunOnWritesButNotInOwnInitialisers() throws {
        let r = try report(
            """
            final class Counter {
                var n = 0 { didSet { print(n) } }
                init() { n = 1 }
                func bump() { n += 1 }
            }
            func make() -> Counter { Counter() }
            """)
        #expect(effects(r, "bump") == ["log"])
        #expect(effects(r, "init") == [])
        #expect(effects(r, "make") == [])
    }

    @Test func mutableGlobalsAreResolvedByDeclaration() throws {
        let r = try report(
            """
            var counter = 0
            func shadow() -> Int { let counter = 1; return counter }
            func touch() { counter += 1 }
            """)
        #expect(effects(r, "shadow") == [])
        #expect(effects(r, "touch") == ["mutableGlobal"])
    }

    @Test func storedFunctionValuesAreUnknown() throws {
        let r = try report(
            """
            struct Hook { var run: () -> Void }
            func probe(_ h: Hook, _ f: () -> Void) { h.run(); f() }
            """)
        // `h.run()` is a stored closure: unknown. `f()` calls a parameter of function type: the closure passed in
        // is charged where it is written, so the call adds nothing.
        #expect(effects(r, "probe") == ["unknown"])
        #expect(r.trust.unknownCallees.values.reduce(0, +) == 1)
    }

    @Test func projectCatalogMatchesQualifiedNames() throws {
        let source = "@Pure func probe(_ fm: FileManager) -> String { fm.currentDirectoryPath }"
        let plain = try report(source)
        #expect(violated(plain) == ["fs"])
        let config = Config(catalog: [
            .init(symbol: "Foundation.FileManager.currentDirectoryPath", effects: [], reason: "test")
        ])
        #expect(violated(try report(source, config: config)).isEmpty)
        let usr = Config(catalog: [
            .init(symbol: "c:objc(cs)NSFileManager(py)currentDirectoryPath", effects: [], reason: "test")
        ])
        #expect(violated(try report(source, config: usr)).isEmpty)
    }

    @Test func unknownFrameworkCallsAreNamedByQualifiedName() throws {
        let r = try report("func probe() -> String { NSHomeDirectory() }")
        #expect(effects(r, "probe") == ["unknown"])
        #expect(r.trust.unknownCallees.keys.contains { $0.hasSuffix("NSHomeDirectory()") })
    }

    @Test func filesMissingFromTheIndexFallBackToSyntacticAnalysis() throws {
        let dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent(".build/sanctuary-index-tests/fallback")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { Cleanup.remove(dir) }
        let indexed = dir.appendingPathComponent("A.swift")
        try "func a() {}\n".write(to: indexed, atomically: true, encoding: .utf8)
        _ = try IndexHarness.run([
            "swiftc", "-typecheck", "-module-name", "A", "-index-store-path", dir.path + "/store",
            indexed.path,
        ])
        let handle = try IndexHandle.load(
            storePath: dir.path + "/store", files: [indexed.path], scratch: dir.path + "/scratch")
        let r = Analyzer.analyze(
            [
                SourceInput(path: indexed.path, text: "func a() {}\n"),
                SourceInput(path: dir.path + "/B.swift", text: "func b() { _ = Date() }\n"),
            ], index: handle)
        #expect(r.index?.functionsIndexed == 1)
        #expect(r.index?.functionsSyntactic == 1)
        #expect(effects(r, "b") == ["clock"])
    }

    @Test func theBuildStoreIsFoundUnderDotBuild() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent(".build/sanctuary-index-tests/locate")
        let fm = FileManager.default
        try fm.createDirectory(
            at: root.appendingPathComponent(".build/out/v5"), withIntermediateDirectories: true)
        defer { Cleanup.remove(root) }
        // Compared standardized: Foundation drops a leading /private (a checkout under /private/tmp).
        #expect(
            try IndexBuild.locateStore(package: root.path)
                == root.appendingPathComponent(".build/out").standardizedFileURL.path)
        #expect(throws: IndexStoreError.self) { try IndexBuild.locateStore(package: root.path + "/missing") }
    }
}

@Suite struct QualifiedNameTests {
    @Test func clangUSRsBecomeOwnerAndMember() {
        let objc = QualifiedNamesProbe.clang(
            "c:objc(cs)NSFileManager(im)currentDirectoryPath", "currentDirectoryPath")
        #expect(objc == "Foundation.FileManager.currentDirectoryPath")
        #expect(QualifiedNamesProbe.clang("c:@F@getenv#*1C#", "getenv(_:)") == "getenv(_:)")
        #expect(QualifiedNamesProbe.clang("c:@S@stat", "stat") == "stat")
        #expect(QualifiedNamesProbe.clang("s:Si", "Int") == "<none>")
    }

    @Test func demangledNamesAreSplitIntoComponents() {
        let cases: [(String, String)] = [
            ("Foundation.Date.init() -> Foundation.Date", "Foundation.Date.init"),
            (
                "Foundation.Date.timeIntervalSince1970.getter : Swift.Double",
                "Foundation.Date.timeIntervalSince1970"
            ),
            ("(extension in Swift):Swift.Collection.map<A>((A) -> B) -> [B]", "Swift.Collection.map"),
            ("static Swift.Int.+ infix(Swift.Int, Swift.Int) -> Swift.Int", "Swift.Int.+"),
            ("Swift.print(_: Any...) -> ()", "Swift.print"),
            ("static Swift.Int.< infix(Swift.Int, Swift.Int) -> Swift.Bool", "Swift.Int.<"),
        ]
        for (demangled, want) in cases {
            #expect(QualifiedNamesProbe.components(demangled) == want, "\(demangled)")
        }
    }

    @Test func swiftUSRsAreDemangledByTheToolchain() {
        guard IndexStoreLocator.isAvailable else { return }
        #expect(
            QualifiedNamesProbe.swiftUSR("s:10Foundation4DateVACycfc", "init()") == "Foundation.Date.init()")
        #expect(QualifiedNamesProbe.swiftUSR("s:Si", "Int") == "Swift.Int")
    }

    @Test func catalogResolvesQualifiedNames() {
        func look(_ comps: [String], _ sig: String = "", extra: [String: [String]] = [:]) -> [String]? {
            QualifiedNamesProbe.lookup(comps, sig, extra: extra)
        }
        #expect(look(["Foundation", "Date", "init"], "()") == ["clock"])
        #expect(look(["Foundation", "FileManager", "removeItem"], "(at:)") == ["fs"])
        #expect(look(["Foundation", "ProcessInfo", "processInfo"]) == ["env"])
        #expect(look(["Swift", "Array", "append"], "(_:)") == [])
        #expect(look(["Swift", "Int", "random"], "(in:)") == ["random"])
        #expect(look(["Swift", "Sequence", "map"], "(_:)") == [])
        #expect(look(["Swift", "print"], "(_:)") == ["log"])
        #expect(look(["Mystery", "Type", "thing"]) == nil)
        #expect(look(["Mystery", "Type", "thing"], extra: ["Mystery.Type.*": ["db"]]) == ["db"])
    }

    @Test func locatorFailsClearlyWithoutTheLibrary() throws {
        let name = "SANCTUARY_INDEXSTORE_LIB"
        let previous = ProcessInfo.processInfo.environment[name]
        setenv(name, "/nonexistent/lib.dylib", 1)
        defer { if let previous { setenv(name, previous, 1) } else { unsetenv(name) } }
        // An unusable override is ignored in favour of the toolchain; the error names the library.
        if IndexStoreLocator.isAvailable {
            #expect((try? IndexStoreLocator.libraryPath()) != nil)
        } else {
            #expect(throws: IndexStoreError.self) { try IndexStoreLocator.libraryPath() }
        }
    }
}

/// Test-side shims over the internal naming and catalog API, reduced to strings.
enum QualifiedNamesProbe {
    static func clang(_ usr: String, _ name: String) -> String {
        QualifiedNames.clang(usr: usr, name: name)?.text ?? "<none>"
    }

    static func components(_ demangled: String) -> String {
        QualifiedNames.components(fromDemangled: demangled)?.joined(separator: ".") ?? "<nil>"
    }

    static func swiftUSR(_ usr: String, _ name: String) -> String {
        let scratch = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent(".build/sanctuary-index-tests/names").path
        do {
            try FileManager.default.createDirectory(atPath: scratch, withIntermediateDirectories: true)
        } catch {
            Issue.record("cannot create \(scratch): \(error)")
        }
        return QualifiedNames.resolve([usr: name], scratch: scratch)[usr]?.text ?? "<nil>"
    }

    static func lookup(_ comps: [String], _ sig: String, extra: [String: [String]]) -> [String]? {
        Catalog.lookup(qualified: QualifiedName(components: comps, signature: sig), extra: extra, usr: "")
    }
}
