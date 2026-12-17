import Foundation
import Testing

@testable import SanctuaryCore

/// The text-conversion convention: text conversions are pure by convention, and each project
/// conformance to a text requirement is checked against that bound.
private func analyze(_ text: String, config: Config = Config()) -> Report {
    Analyzer.analyze([SourceInput(path: "Sources/A.swift", text: text)], config: config)
}

private func fn(_ r: Report, _ base: String) -> FunctionReport? {
    r.functions.first { $0.name.split(separator: "(").first.map(String.init) == base }
}

private let off = (try? Config.parse(yaml: "pure_text_conversions: false")) ?? Config()

/// A `@Pure` function over `any Error` that formats the error in each of the three ways.
private let errorFormatting = """
    @Pure func viaDescribing(_ e: any Error) -> String { String(describing: e) }
    @Pure func viaInterpolation(_ e: any Error) -> String { "\\(e)" }
    @Pure func viaLocalized(_ e: any Error) -> String { e.localizedDescription }
    """

@Suite struct TextConversionTests {
    @Test func errorFormattingIsCleanUnderTheConvention() {
        let r = analyze(errorFormatting)
        for name in ["viaDescribing", "viaInterpolation", "viaLocalized"] {
            #expect(fn(r, name)?.violations.isEmpty == true, "\(name)")
        }
        #expect(r.diagnostics.isEmpty, "\(r.diagnostics.map(\.message))")
    }

    @Test func turnedOffRestoresTheFanOutAndNoConformanceCheck() throws {
        // Off: the conformer's effect reaches the interpolation again (the old callback fan-out), and the
        // conformance is not checked against a bound.
        let source = """
            struct Stamp: CustomStringConvertible {
                var description: String { "\\(Date())" }
            }
            @Pure func show(_ s: Stamp) -> String { "\\(s)" }
            """
        let r = analyze(source, config: off)
        #expect(fn(r, "show")?.violations.map(\.effect) == ["clock"])
        #expect(!r.diagnostics.contains { $0.message.contains("via convention") })
        #expect(r.trust.assumptions.allSatisfy { $0.kind != "convention" })
    }

    @Test func effectfulDescriptionIsBlamedAtTheConformance() {
        let source = """
            struct Stamp: CustomStringConvertible {
                var description: String { "\\(Date())" }
            }
            @Pure func show(_ s: Stamp) -> String { "\\(s)" }
            """
        let r = analyze(source)
        let description = r.functions.first { $0.name.hasPrefix("Stamp.description") }
        #expect(description?.violations.map(\.effect) == ["clock"])
        #expect(
            r.diagnostics.contains {
                $0.group == .undeclaredEffect && $0.message.contains("'Stamp.description ")
                    && $0.notes.contains { $0.message.contains("convention") }
            })
        // The interpolation is not blamed separately: the error sits at the conformance.
        #expect(fn(r, "show")?.violations.isEmpty == true)
        #expect(r.diagnostics.filter { $0.group == .undeclaredEffect }.count == 1)
    }

    @Test func conventionIsListedAsAssumption() {
        let r = analyze(errorFormatting)
        let entries = r.trust.assumptions.filter { $0.kind == "convention" }
        #expect(entries.map(\.symbolOrFunction) == [TextConversions.assumptionName])
        #expect(entries.first?.reason.contains("CustomStringConvertible.description") == true)
        #expect(
            analyze(errorFormatting, config: off).trust.assumptions.allSatisfy { $0.kind != "convention" })
    }

    @Test func indexModeIsCleanForErrorFormatting() throws {
        guard IndexHarness.available else { return }
        let report = try IndexHarness.analyze(errorFormatting)
        for name in ["viaDescribing", "viaInterpolation", "viaLocalized"] {
            #expect(fn(report, name)?.violations.isEmpty == true, "\(name)")
        }
    }

    @Test func mutationEffectfulDescriptionIsCaught() {
        // The corpus mutation: a `.clock` read inserted into a conformer's `description` must reach the
        // conformance, in both spellings of the text conversion.
        let source = """
            struct Mutant: CustomDebugStringConvertible {
                var debugDescription: String { let _ = Date(); return "m" }
            }
            @Pure func log(_ m: Mutant) -> String { String(reflecting: m) }
            """
        let r = analyze(source)
        let description = r.functions.first { $0.name.hasPrefix("Mutant.debugDescription") }
        #expect(description?.violations.map(\.effect) == ["clock"])
        #expect(fn(r, "log")?.violations.isEmpty == true)
    }
}

@Suite struct SortedImportInsertionTests {
    private func annotated(_ text: String) -> String {
        let (_, sites) = Analyzer.analyzeWithSites(
            [SourceInput(path: "Sample.swift", text: text)], config: Config(requireAnnotations: ["**"]))
        return Annotator.plan([SourceInput(path: "Sample.swift", text: text)], sites: sites, only: [])
            .rewritten["Sample.swift"] ?? text
    }

    @Test func sortedImportsGetSanctuaryAtItsSortedPosition() {
        let text = """
            import SQLKit
            import SQLiteKit
            import Synchronization

            func stamp() -> Double { Date().timeIntervalSince1970 }

            """
        let out = annotated(text)
        #expect(
            out.hasPrefix("import SQLKit\nimport SQLiteKit\nimport Sanctuary\nimport Synchronization\n"),
            "\(out)")
    }

    @Test func sortedImportsBeforeTheFirstSortedAfterSanctuary() {
        let text = """
            import Foundation
            import SQLKit

            func stamp() -> Double { Date().timeIntervalSince1970 }

            """
        let out = annotated(text)
        #expect(out.hasPrefix("import Foundation\nimport SQLKit\nimport Sanctuary\n"), "\(out)")
    }

    @Test func unsortedImportsKeepTheOldPlacement() {
        let text = """
            import Synchronization
            import SQLKit

            func stamp() -> Double { Date().timeIntervalSince1970 }

            """
        let out = annotated(text)
        #expect(out.hasPrefix("import Synchronization\nimport SQLKit\nimport Sanctuary\n"), "\(out)")
    }
}
