import Foundation
import SanctuaryCore

/// Expectations written next to the code they describe: a trailing `// expect: clock, log` on the line of a
/// declaration says the inferred effects of every node declared there; `pure` means none. `expect[syntactic]`
/// and `expect[index]` apply to one mode only (an imprecision or a known difference).
struct Expectation {
    var line: Int
    var effects: [String]
    var mode: String?
}

enum CoverageHarness {
    static let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("Fixtures")

    static func text(_ name: String) throws -> String {
        try String(contentsOf: fixtures.appendingPathComponent(name + ".swift"), encoding: .utf8)
    }

    static func expectations(in source: String) -> [Expectation] {
        var out: [Expectation] = []
        for (i, line) in source.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
            guard let r = line.range(of: "// expect") else { continue }
            let comment = line[line.index(r.lowerBound, offsetBy: 3)...]
            for segment in comment.split(separator: ";") {
                let s = segment.trimmingCharacters(in: .whitespaces)
                guard s.hasPrefix("expect") else { continue }
                var rest = Substring(s.dropFirst("expect".count))
                var mode: String?
                if rest.hasPrefix("["), let close = rest.firstIndex(of: "]") {
                    mode = String(rest[rest.index(after: rest.startIndex)..<close])
                    rest = rest[rest.index(after: close)...]
                }
                guard rest.hasPrefix(":") else { continue }
                let names = rest.dropFirst().split(separator: ",").map {
                    $0.trimmingCharacters(in: .whitespaces)
                }
                let effects = names == ["pure"] ? [] : names.filter { !$0.isEmpty }.sorted()
                out.append(Expectation(line: i + 1, effects: effects, mode: mode))
            }
        }
        return out
    }

    /// The reports for `source` in each mode: syntactic always, index when the toolchain has the library. The fixture
    /// of newer features (`LanguageNext`) is only parsed, because an older compiler rejects it.
    static func reports(_ source: String, path: String = "Coverage.swift") throws -> [(
        mode: String, report: Report
    )] {
        var out = [(mode: "syntactic", report: Analyzer.analyze([SourceInput(path: path, text: source)]))]
        if IndexHarness.available, !path.contains("Next"), !path.contains("Macros") || MacroHarness.available
        {
            out.append((mode: "index", report: try indexed(source, path: path)))
        }
        return out
    }

    private static func indexed(_ source: String, path: String) throws -> Report {
        if path.contains("Macros") { return try MacroHarness.analyze(source).report }
        if path.contains("Messages") { return try MessageHarness.analyze(source) }
        return try IndexHarness.analyze(source)
    }

    /// Mismatches between the expectations in `source` and the reports; empty when all agree.
    static func check(_ name: String) throws -> [String] {
        let source = try text(name)
        let wants = expectations(in: source)
        var problems: [String] = []
        if wants.isEmpty { problems.append("\(name): no expectations") }
        for (mode, r) in try reports(source, path: name + ".swift") {
            if !r.parseErrors.isEmpty { problems.append("\(name) [\(mode)]: parse errors") }
            for w in wants where w.mode == nil || w.mode == mode {
                let nodes = r.functions.filter { $0.loc.line == w.line }
                if nodes.isEmpty {
                    problems.append("\(name):\(w.line) [\(mode)]: expectation matches no node")
                }
                for n in nodes where n.inferred != w.effects {
                    problems.append(
                        "\(name):\(w.line) [\(mode)] \(n.name): inferred \(n.inferred), expected \(w.effects)"
                    )
                }
            }
        }
        return problems
    }
}
