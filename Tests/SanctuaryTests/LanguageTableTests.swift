import Foundation
import Testing

/// `docs/language.md` against the fixtures: every program it names exists and is expected to do what its column says,
/// every program is named, and the counts are right.
@Suite struct LanguageTableTests {
    private struct Row {
        var feature: String
        var passing: [String]
        var rejected: [String]
        var status: String
    }

    private static let document = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("docs/language.md")

    private static func names(in cell: String) -> [String] {
        cell.split(separator: "`").map(String.init).filter { $0.hasSuffix("OK") || $0.hasSuffix("Bad") }
    }

    private static func rows(_ text: String) -> [Row] {
        text.split(separator: "\n").compactMap { line in
            let cells = line.split(separator: "|").map { $0.trimmingCharacters(in: .whitespaces) }
            guard cells.count == 5, ["covered", "open"].contains(cells[4]) else { return nil }
            return Row(
                feature: cells[0], passing: names(in: cells[2]), rejected: names(in: cells[3]),
                status: cells[4])
        }
    }

    /// The effects expected of each program, with an index where the two modes differ.
    private static func programs() throws -> [String: [String]] {
        var out: [String: [String]] = [:]
        for fixture in CoverageTests.fixtures where fixture.hasPrefix("Language") {
            let source = try CoverageHarness.text(fixture)
            let lines = source.split(separator: "\n", omittingEmptySubsequences: false)
            for expected in CoverageHarness.expectations(in: source) where expected.mode != "syntactic" {
                let text = lines[expected.line - 1]
                for part in text.components(separatedBy: "func ").dropFirst() {
                    let name = String(part.prefix { $0.isLetter })
                    if name.hasSuffix("OK") || name.hasSuffix("Bad") { out[name] = expected.effects }
                }
            }
        }
        return out
    }

    @Test func everyRowNamesProgramsThatDoWhatItSays() throws {
        let rows = Self.rows(try String(contentsOf: Self.document, encoding: .utf8))
        let programs = try Self.programs()
        #expect(rows.count > 100)
        for row in rows {
            for name in row.passing { #expect(programs[name] == [], "\(row.feature): \(name)") }
            for name in row.rejected { #expect(programs[name]?.isEmpty == false, "\(row.feature): \(name)") }
            if row.status == "covered" {
                #expect(!(row.passing + row.rejected).isEmpty, "\(row.feature): no program")
            }
        }
    }

    @Test func everyProgramIsInTheTable() throws {
        let text = try String(contentsOf: Self.document, encoding: .utf8)
        let named = Set(text.split(separator: "`").map(String.init))
        let missing = Set(try Self.programs().keys).subtracting(named)
        #expect(missing.isEmpty, "\(missing.sorted())")
    }

    @Test func theCountsAreRight() throws {
        let text = try String(contentsOf: Self.document, encoding: .utf8)
        let rows = Self.rows(text)
        let covered = rows.filter { $0.status == "covered" }.count
        #expect(text.contains("**Covered: \(covered). Open: \(rows.count - covered).**"))
    }
}
