import Foundation
import SanctuaryCore
import Testing

private let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent(
    "Fixtures")

private func run(_ names: String..., config: Config = Config()) throws -> Report {
    let inputs = try names.map { n -> SourceInput in
        let url = fixtures.appendingPathComponent(n + ".swift")
        return SourceInput(path: "Fixtures/\(n).swift", text: try String(contentsOf: url, encoding: .utf8))
    }
    return Analyzer.analyze(inputs, config: config)
}

private func fn(_ r: Report, _ name: String) -> FunctionReport {
    guard let f = r.functions.first(where: { $0.name.hasPrefix(name + "(") }) else {
        fatalError("no function named \(name) in the report")
    }
    return f
}

@Suite struct EffectsCheckerTests {
    @Test func pureOK() throws {
        let r = try run("PureOK")
        #expect(r.violationCount == 0)
        #expect(r.parseErrors.isEmpty)
        #expect(fn(r, "add").declared == [])
        #expect(fn(r, "doubled").inferred == [])
    }

    @Test func pureCallingDateFails() throws {
        let r = try run("PureClock")
        #expect(fn(r, "stamp").violations.map(\.effect) == ["clock"])
        #expect(fn(r, "fixed").violations.isEmpty)
        let d = r.diagnostics[0].rendered
        #expect(d.hasPrefix("Fixtures/PureClock.swift:4:"))
        #expect(d.contains("error:") && d.contains("Date()") && d.contains(".clock"))
    }

    @Test func transitiveThroughUnannotatedHelper() throws {
        let r = try run("Transitive")
        let v = try #require(fn(r, "outer").violations.first)
        #expect(v.effect == "clock")
        #expect(v.chain == ["outer()", "middle()", "inner()", "Date()"])
        #expect(fn(r, "middle").inferred == ["clock"])
        #expect(fn(r, "middle").declared == nil)
    }

    @Test func effectsSubset() throws {
        let r = try run("EffectsSubset")
        #expect(fn(r, "consume").violations.isEmpty)
        #expect(fn(r, "tooMuch").violations.map(\.effect) == ["clock"])
    }

    @Test func impliesAndUmbrella() throws {
        let r = try run("Implies")
        #expect(fn(r, "narrowToWide").violations.isEmpty, "net covers weather")
        #expect(fn(r, "wideToNarrow").violations.map(\.effect) == ["net"], "weather does not cover net")
        #expect(fn(r, "umbrellaOK").violations.isEmpty, "io covers fs and log")
        #expect(fn(r, "umbrellaNarrow").violations.map(\.effect) == ["log"])
    }

    @Test func userEffectFromConfig() throws {
        let cfg = try Config.parse(
            yaml: """
                effects:
                  - name: weather
                    implies: [net]
                catalog:
                  - symbol: WeatherClient.forecast
                    effects: [weather]
                    reason: wraps a weather REST API
                """)
        let r = try run("ConfigEffect", config: cfg)
        #expect(fn(r, "viaPure").violations.map(\.effect) == ["weather"])
        #expect(fn(r, "viaWeather").violations.isEmpty)
        #expect(fn(r, "viaNet").violations.isEmpty, "net covers weather")
        #expect(r.trust.catalogEntries.count == 1)
        #expect(r.trust.userEffects["weather"] == ["net"])
    }

    @Test func catalogEntryNeedsReason() {
        #expect(throws: Config.ConfigError.self) {
            _ = try Config.parse(yaml: "catalog:\n  - symbol: A.b\n    effects: []\n")
        }
    }

    @Test func unknownCalleeIsImpure() throws {
        let r = try run("Unknown")
        let v = try #require(fn(r, "callsUnknown").violations.first)
        #expect(v.effect == "unknown")
        #expect(v.message.contains("call to unknown function 'mystery(_:)'"))
        #expect(fn(r, "unknownNotCovered").violations.map(\.effect) == ["unknown"])
        #expect(r.trust.unknownCallees["mystery(_:)"] == 1)
    }

    @Test func mutableGlobals() throws {
        let r = try run("Globals")
        #expect(fn(r, "bump").violations.map(\.effect) == ["mutableGlobal"])
        #expect(fn(r, "fill").violations.map(\.effect) == ["mutableGlobal"])
        #expect(fn(r, "readLimit").violations.isEmpty, "let is immutable")
        #expect(fn(r, "shadowed").violations.isEmpty, "a parameter shadows the global")
        #expect(fn(r, "readComputed").violations.isEmpty, "computed and let statics are not mutable state")
        #expect(fn(r, "memberNamedLikeGlobal").violations.isEmpty, "a member name is not a global reference")
    }

    @Test func cyclesReachFixpoint() throws {
        let r = try run("Cycles")
        #expect(fn(r, "isEven").violations.isEmpty && fn(r, "isOdd").violations.isEmpty)
        #expect(fn(r, "ping").inferred == ["clock"])
        #expect(fn(r, "pong").inferred == ["clock"])
        #expect(fn(r, "entry").violations.map(\.effect) == ["clock"])
    }

    @Test func protocolRequirementsBoundConformances() throws {
        let r = try run("Protocols")
        #expect(fn(r, "useIt").violations.isEmpty)
        #expect(fn(r, "useNow").violations.map(\.effect) == ["clock"])
        // Clocky is internal and unannotated here: the union of Good.untracked and Bad.untracked (decision 16).
        #expect(fn(r, "useUntracked").violations.isEmpty)
        let bad = r.functions.filter { $0.name.hasPrefix("Bad.tick") }
        #expect(bad.first?.violations.map(\.effect) == ["clock"])
        #expect(r.functions.first { $0.name.hasPrefix("Good.now") }?.violations.isEmpty == true)
    }

    @Test func defaultPureByConfigAndIgnore() throws {
        let cfg = Config(defaultPure: ["Fixtures/Transitive.swift"])
        let r = try run("Transitive", config: cfg)
        #expect(fn(r, "inner").violations.map(\.effect) == ["clock"])
        #expect(fn(r, "inner").declaredBy == "config")
    }

    @Test func parseErrorsAreReported() {
        let r = Analyzer.analyze([SourceInput(path: "Bad.swift", text: "func (")])
        #expect(!r.parseErrors.isEmpty)
    }

    @Test func unknownEffectSpellingIsAnError() {
        let r = Analyzer.analyze([SourceInput(path: "S.swift", text: "@Effects(.dbb)\nfunc f() {}\n")])
        #expect(r.diagnostics.first?.message.contains("unknown effect '.dbb'") == true)
    }
}
