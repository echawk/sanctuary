import Foundation
import Testing

@testable import SanctuaryCore

/// Effects inferred from the sources of a dependency package: the fixture is an `App` package with a local
/// path dependency `FixtureDep`, which has a Swift target over a C target.
@Suite(.enabled(if: DependencyBuild.available)) struct DependencyTests {
    static let build = Result { try DependencyBuild.make() }

    private func report(
        _ selection: DependencySelection = .all, config: Config = Config()
    ) throws -> Report {
        try Self.build.get().analyze(selection, config: config)
    }

    private func function(_ r: Report, _ name: String) -> FunctionReport? {
        r.functions.first { $0.package == nil && $0.name.hasPrefix(name + "(") }
    }

    private func inferred(_ r: Report, _ name: String) -> [String] {
        function(r, name)?.inferred ?? ["<missing>"]
    }

    private func violated(_ r: Report, _ name: String) -> [String] {
        (function(r, name)?.violations.map(\.effect) ?? ["<missing>"]).sorted()
    }

    @Test func effectsFlowThroughTheDependency() throws {
        let r = try report()
        #expect(violated(r, "pureUsesPlain") == [])
        #expect(violated(r, "pureReadsClock") == ["clock"])
        #expect(violated(r, "pureViaMiddle") == ["clock"])
        #expect(violated(r, "pureLogs") == ["log"])
        #expect(violated(r, "pureRolls") == ["random"])
        #expect(violated(r, "pureReadsEnvironment") == ["env"])
        #expect(inferred(r, "unannotatedCallsClock") == ["clock"])
        let chain = function(r, "pureViaMiddle")?.violations.first?.chain ?? []
        #expect(chain.contains { $0.hasPrefix("viaMiddle") } && chain.contains { $0.hasPrefix("readsClock") })
    }

    @Test func aCalleeInAFileTheBuildSkippedIsFoundByName() throws {
        let r = try report()
        #expect(violated(r, "pureUsesPlatformValue") == [])
        #expect(
            violated(r, "pureUsesPlatformClocked") == ["clock"],
            "mutation: the other-platform callee reads the clock")
    }

    @Test func withoutDependenciesTheCalleeIsUnknown() throws {
        let r = try report(.none)
        #expect(inferred(r, "pureReadsClock") == ["unknown"])
        #expect(r.functions.allSatisfy { $0.package == nil })
        #expect(r.index?.dependencyFunctions == 0)
    }

    @Test func annotatedDependencyFunctionsAreHonouredAsContracts() throws {
        let r = try report()
        // `fetchRow` is `@Effects(.db)` although its body reads the clock: callers see exactly `.db`.
        #expect(violated(r, "dbCallsAnnotated") == [])
        #expect(violated(r, "pureCallsAnnotated") == ["db"])
        #expect(violated(r, "pureCallsDeclaredPure") == [])
        let fetchRow = r.functions.first { $0.package == "FixtureDep" && $0.name.hasPrefix("fetchRow(") }
        #expect(fetchRow?.declared == ["db"])
        #expect(fetchRow?.violations.isEmpty == true)
    }

    @Test func aCCallInTheDependencyIsUnknownAndNamesTheSymbol() throws {
        let r = try report()
        #expect(violated(r, "pureCallsC") == ["unknown"])
        let message = function(r, "pureCallsC")?.violations.first?.message ?? ""
        #expect(message.contains("CFixture.fixture_add(_:_:)"))
        #expect(r.trust.dependencyUnknownCallees["CFixture.fixture_add(_:_:)"] == 1)
        #expect(r.trust.unknownCallees.isEmpty)
    }

    @Test func assumeOnACSymbolMakesItKnown() throws {
        let pure = Config(
            assume: [.init(symbol: "CFixture.fixture_add", effects: [], reason: "adds two numbers")])
        let r = try report(config: pure)
        #expect(violated(r, "pureCallsC") == [])
        #expect(violated(r, "pureCallsCTick") == ["unknown"])
        let wild = Config(
            assume: [.init(symbol: "CFixture.fixture_*", effects: [], reason: "values only")])
        let w = try report(config: wild)
        #expect(violated(w, "pureCallsC") == [] && violated(w, "pureCallsCTick") == [])
        let byUSR = Config(
            assume: [.init(symbol: "c:@F@fixture_tick", effects: ["io"], reason: "reads a counter")])
        let u = try report(config: byUSR)
        #expect(violated(u, "pureCallsCTick") == ["io"])
        #expect(violated(u, "pureCallsC") == ["unknown"])
        // The assumption is named in the diagnostic.
        let note = u.diagnostics.flatMap(\.notes).first { $0.message.contains("c:@F@fixture_tick") }
        #expect(note?.message.contains("reads a counter") == true)
    }

    @Test func libcCallsInTheDependencyHaveCatalogEntries() throws {
        let r = try report()
        #expect(inferred(r, "pureOpensSocket") == ["net"])
        #expect(inferred(r, "pureReadsFd") == ["io"])
    }

    @Test func dependencyFunctionsAreNeverReportedAsViolations() throws {
        let strict = Config(defaultPure: ["**/FixtureDep/**"], strictEffects: .complete)
        let r = try report(config: strict)
        let deps = r.functions.filter { $0.package != nil }
        #expect(deps.count > 10)
        #expect(deps.allSatisfy { $0.violations.isEmpty })
        #expect(
            deps.allSatisfy {
                $0.declared == nil || $0.name.hasPrefix("fetchRow") || $0.name.hasPrefix("declaredPure")
            })
        #expect(r.diagnostics.allSatisfy { !$0.loc.file.contains("/FixtureDep/") })
        #expect(r.index?.functionsIndexed == r.functions.filter { $0.package == nil }.count)
    }

    @Test func protocolsOfTheDependencyAreClosedWorldWhenAllAreAnalysed() throws {
        let all = try report(.all)
        #expect(violated(all, "pureTotalArea") == [])
        // With one package named, other modules may conform: the requirement is open again.
        let some = try report(.packages(["FixtureDep"]))
        #expect(violated(some, "pureTotalArea") == ["unknown"])
    }

    @Test func aMissingPackageNameIsAnError() throws {
        #expect(throws: IndexStoreError.self) { try report(.packages(["NoSuchPackage"])) }
    }

    @Test func theWorkspaceStateNamesThePackages() throws {
        let b = try Self.build.get()
        let packages = try DependencySources.packages(buildRoot: b.buildRoot)
        #expect(packages.map(\.name) == ["FixtureDep"])
        #expect(packages.first?.kind == "path")
        // Compared standardized: Foundation drops a leading /private (a checkout under /private/tmp).
        #expect(
            DependencySources.buildRoot(forStore: b.store)
                .map { URL(fileURLWithPath: $0).standardizedFileURL.path }
                == URL(fileURLWithPath: b.buildRoot).standardizedFileURL.path)
    }
}

/// Selection and configuration, which need no build.
@Suite struct DependencySelectionTests {
    @Test func theFlagAndTheConfigKeyAgree() throws {
        #expect(DependencySelection(flag: "all") == .all)
        #expect(DependencySelection(flag: "none") == .none)
        #expect(
            DependencySelection(flag: "swift-nio, hummingbird") == .packages(["swift-nio", "hummingbird"]))
        #expect(try Config.parse(yaml: "dependencies: all").dependencies == .all)
        #expect(try Config.parse(yaml: "dependencies: none").dependencies == .none)
        #expect(try Config.parse(yaml: "dependencies: [swift-nio]").dependencies == .packages(["swift-nio"]))
        #expect(try Config.parse(yaml: "dependencies: swift-nio").dependencies == .packages(["swift-nio"]))
        #expect(try Config.parse(yaml: "ignore: []").dependencies == .none)
    }

    @Test func packageNamesMatchWithoutCase() {
        let s = DependencySelection.packages(["Swift-NIO"])
        #expect(s.includes("swift-nio") && !s.includes("hummingbird"))
        #expect(DependencySelection.all.includes("x") && !DependencySelection.none.includes("x"))
    }

    @Test func theSelectionRoundTripsThroughJSON() throws {
        for s in [DependencySelection.all, .none, .packages(["a", "b"])] {
            let data = try JSONEncoder().encode(Config(dependencies: s))
            #expect(try JSONDecoder().decode(Config.self, from: data).dependencies == s)
        }
    }

    @Test func aMissingWorkspaceStateIsAnError() {
        #expect(throws: IndexStoreError.self) { try DependencySources.packages(buildRoot: "/nonexistent") }
        #expect(DependencySources.buildRoot(forStore: "/nonexistent/store") == nil)
    }
}

/// The core catalog covers the toolchain, libc and nothing else (decision 18).
@Suite struct CoreCatalogScopeTests {
    @Test func thirdPartyLibrariesAreNotInTheCoreCatalog() {
        let symbols = Catalog.builtinListing().map(\.symbol)
        for name in [
            "Postgres", "SQLKit", "SQLite", "SQLDatabase", "HTTPClient", "Bootstrap", "Hummingbird",
            "Crypto.",
        ] {
            #expect(!symbols.contains { $0.contains(name) }, "\(name)")
        }
        #expect(!symbols.contains("Logger.*") && symbols.contains("os.Logger.*"))
    }

    @Test func libcEntriesCarryAReasonAndTheEffectsOfTheirSyscalls() {
        #expect(Catalog.libcDocumented.count > 250)
        #expect(
            Catalog.libcDocumented.allSatisfy {
                ($0.reason ?? "").hasPrefix("libc: ") || $0.symbol.hasPrefix("__C.")
            })
        let byName = Dictionary(uniqueKeysWithValues: Catalog.libcDocumented.map { ($0.symbol, $0.effects) })
        for name in ["socket", "connect", "getaddrinfo", "recvmsg"] {
            #expect(byName[name] == ["net"], "\(name)")
        }
        for name in ["read", "write", "close", "epoll_wait", "kevent"] {
            #expect(byName[name] == ["io"], "\(name)")
        }
        for name in ["clock_gettime", "mach_absolute_time"] { #expect(byName[name] == ["clock"], "\(name)") }
        for name in ["arc4random", "getentropy"] { #expect(byName[name] == ["random"], "\(name)") }
        #expect(byName["open"] == ["fs"] && byName["pthread_mutex_lock"] == [])
    }

    @Test func cDataIsPureAndFunctionsAreNot() {
        let q = QualifiedName(components: ["AF_INET"], signature: "")
        #expect(Catalog.isCValue(usr: "c:@macro@AF_INET", qualified: q))
        #expect(Catalog.isCValue(usr: "c:@S@sockaddr_in@FI@sin_port", qualified: q))
        #expect(Catalog.isCValue(usr: "c:@Ea@EPERM@EPERM", qualified: q))
        #expect(!Catalog.isCValue(usr: "c:@F@fixture_add", qualified: q))
        #expect(
            Catalog.isCValue(
                usr: "s:So4statVABycfc",
                qualified: .init(components: ["__C", "stat", "init"], signature: "()")))
    }
}
