import Foundation
import Testing

@testable import SanctuaryCore

/// `sanctuary why`: the chain from a function to the origin of each effect it has.
@Suite(.enabled(if: DependencyBuild.available)) struct WhyTests {
    private func provenance(_ config: Config = Config()) throws -> Provenance {
        try DependencyTests.build.get().analyzeFull(.all, config: config).provenance
    }

    private func lines(
        _ p: Provenance, _ name: String, effect: String? = nil, showContained: Bool = false
    ) throws -> [String] {
        let f = try #require(p.why(function: name).first, "no function \(name)")
        return f.lines(effect: effect, showContained: showContained)
    }

    @Test func aChainEndsAtACatalogEntry() throws {
        let out = try lines(try provenance(), "pureViaMiddle", effect: "clock")
        #expect(out.first?.contains("pureViaMiddle") == true && out.first?.hasSuffix("has .clock") == true)
        let hops = out.dropFirst()
        #expect(hops.count == 3, "pureViaMiddle -> viaMiddle -> readsClock -> Date")
        #expect(hops.allSatisfy { $0.contains(".swift:") }, "every hop has file:line")
        #expect(hops.first?.contains("calls viaMiddle()") == true)
        #expect(hops.last?.contains("catalog entry") == true && hops.last?.contains(".clock") == true)
    }

    @Test func aChainEndsAtAnAssumeEntry() throws {
        let config = Config(
            assume: [.init(symbol: "c:@F@fixture_tick", effects: ["io"], reason: "reads a counter")])
        let out = try lines(try provenance(config), "pureCallsCTick", effect: "io")
        let last = try #require(out.last)
        #expect(last.contains("assume: 'c:@F@fixture_tick'") && last.contains("reads a counter"))
    }

    @Test func aChainEndsAtTheFirstUnknownCallee() throws {
        let out = try lines(try provenance(), "pureCallsC", effect: "unknown")
        let last = try #require(out.last)
        #expect(last.contains("unknown callee") && last.contains("CFixture.fixture_add"))
    }

    @Test func aChainEndsAtAnAnnotation() throws {
        // `fetchRow` is `@Effects(.db)`; its body reads the clock, which is not what callers see.
        let out = try lines(try provenance(), "pureCallsAnnotated", effect: "db")
        #expect(out.last?.contains("is annotated @Effects(.db)") == true)
        #expect(out.last?.contains("origin is the annotation") == true)
    }

    @Test func effectLimitsTheOutput() throws {
        let p = try provenance()
        let all = try lines(p, "pureCallsAnnotated")
        let one = try lines(p, "pureCallsAnnotated", effect: "db")
        #expect(all.filter { $0.contains(" has .") }.count >= 1)
        #expect(one.filter { $0.contains(" has .") }.count == 1)
        #expect(!one.contains { $0.contains("has .clock") })
    }

    @Test func aFunctionWithoutTheEffectSaysSo() throws {
        let p = try provenance()
        let out = try lines(p, "pureViaMiddle", effect: "db")
        #expect(out.count == 1 && out[0].contains("does not have .db"))
        let pure = try lines(p, "pureUsesPlain")
        #expect(pure.count == 1 && pure[0].contains("has no effects (pure)"))
    }

    @Test func aFunctionIsFoundByNameOrByLocation() throws {
        let p = try provenance()
        let byName = try #require(p.why(function: "pureReadsClock").first)
        let byLine = try #require(
            p.why(function: "\(byName.loc.file):\(byName.loc.line)").first)
        #expect(byLine.name == byName.name)
        let short = "App/Sources/App/App.swift:\(byName.loc.line)"
        #expect(p.why(function: short).first?.name == byName.name)
        #expect(p.why(function: "noSuchFunction").isEmpty)
    }

    @Test func theAnswerIsDeterministic() throws {
        let a = try lines(try provenance(), "pureViaMiddle")
        let b = try lines(try provenance(), "pureViaMiddle")
        #expect(a == b)
    }

    @Test func theSummaryCountsFunctionsPerOrigin() throws {
        let p = try provenance()
        let s = p.originSummary(effect: "clock")
        #expect(s.bySymbol.reduce(0) { $0 + $1.functions } >= 4)
        #expect(s.bySymbol.allSatisfy { $0.functions > 0 })
        #expect(
            s.bySymbol.map(\.functions) == s.bySymbol.map(\.functions).sorted(by: >),
            "sorted by count, largest first")
    }
}
