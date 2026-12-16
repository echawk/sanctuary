import Foundation
import SanctuaryCore
import Testing

private func analyze(_ source: String) -> Report {
    Analyzer.analyze([SourceInput(path: "B.swift", text: source)])
}

private let legacy = """
    @Pure func old() -> Date { Date() }
    @Pure func quiet() -> Int { 1 }
    """

@Suite struct BaselineTests {
    @Test func recordedViolationsAreSuppressed() {
        let report = analyze(legacy)
        let baseline = Baseline(report: report)
        #expect(baseline.entries == [.init(function: "old()", effect: "clock", count: 1)])
        let cmp = baseline.compare(report)
        #expect(cmp.new.isEmpty && cmp.suppressed == 1 && cmp.stale.isEmpty)
    }

    @Test func keysSurviveLineMoves() {
        let baseline = Baseline(report: analyze(legacy))
        let moved = analyze("// header\n\n\n" + legacy)
        let cmp = baseline.compare(moved)
        #expect(cmp.new.isEmpty && cmp.suppressed == 1)
    }

    @Test func newViolationsFail() {
        let baseline = Baseline(report: analyze(legacy))
        let cmp = baseline.compare(analyze(legacy + "\n@Pure func fresh() { print(1) }\n"))
        #expect(cmp.new.map(\.effect) == ["log"])
        #expect(cmp.suppressed == 1)
    }

    @Test func aSecondViolationInABaselinedFunctionFails() {
        let baseline = Baseline(report: analyze(legacy))
        let worse = legacy.replacingOccurrences(of: "{ Date() }", with: "{ print(1); return Date() }")
        let cmp = baseline.compare(analyze(worse))
        #expect(cmp.new.map(\.effect) == ["log"])
    }

    @Test func fixedViolationsBecomeStale() {
        let baseline = Baseline(report: analyze(legacy))
        let cmp = baseline.compare(analyze("@Pure func old() -> Int { 1 }\n"))
        #expect(cmp.new.isEmpty && cmp.suppressed == 0)
        #expect(cmp.stale == [.init(function: "old()", effect: "clock", count: 1)])
    }

    @Test func jsonRoundTripAndVersionCheck() throws {
        let baseline = Baseline(report: analyze(legacy))
        let data = try baseline.json()
        #expect(try Baseline(json: data) == baseline)
        let future = (String(bytes: data, encoding: .utf8) ?? "").replacingOccurrences(
            of: "\"version\" : 1", with: "\"version\" : 99")
        #expect(throws: Config.ConfigError.self) { _ = try Baseline(json: Data(future.utf8)) }
    }
}
