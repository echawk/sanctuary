import Foundation
import SanctuaryCore
import SwiftParser
import SwiftSyntax
import Testing

/// Mutation check for code that runs without a visible call: framework callbacks, property wrapper accessors,
/// builders, `callAsFunction`. A declaration marked `// mutate: a, b` in `Fixtures/CoverageCorpus.swift` gets
/// an effect inserted at every position of its body, and every named driver must report that effect. A driver is a
/// function name, or `Type.description`: the text-conversion convention makes a conformance the place its effect is
/// reported (`TextConversions.swift`), so the conformer is named, not the interpolating code.
/// Annotated functions of the same file are mutated in their own bodies by `MutationTests`.
private let corpusURL = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
    .appendingPathComponent("Fixtures/CoverageCorpus.swift")

private struct Marked {
    var target: Target
    var drivers: [String]
}

private struct CallbackJob {
    var label: String
    var drivers: [String]
    var mutant: Mutant
    var text: String
}

private func markedTargets(_ source: String, _ tree: SourceFileSyntax) -> [Marked] {
    let finder = TargetFinder(tree: tree)
    finder.walk(tree)
    let lines = source.split(separator: "\n", omittingEmptySubsequences: false)
    var out: [Marked] = []
    for t in finder.targets {
        let text = String(lines[t.line - 1])
        guard let r = text.range(of: "// mutate:") else { continue }
        let names = text[r.upperBound...].split(separator: ",")
        out.append(Marked(target: t, drivers: names.map { $0.trimmingCharacters(in: .whitespaces) }))
    }
    return out
}

private func callbackJobs(_ marked: [Marked], _ tree: SourceFileSyntax, _ mode: AnalysisMode) -> [CallbackJob]
{
    var jobs: [CallbackJob] = []
    for m in marked {
        for (listID, count) in m.target.lists {
            for position in 0...count {
                for mutant in effectMutants + pureMutants {
                    let text = Inserter(listID: listID, position: position, snippet: mutant.snippet)
                        .rewrite(tree).description
                    jobs.append(
                        CallbackJob(
                            label: "line \(m.target.line) @\(position) [\(mutant.name)]",
                            drivers: m.drivers, mutant: mutant, text: text))
                }
            }
        }
    }
    // Every index mutant costs a swiftc run: sample every third, as `MutationTests` does.
    if mode == .index, ProcessInfo.processInfo.environment["SANCTUARY_MUTATION"] != "full" {
        jobs = jobs.enumerated().filter { $0.offset % 3 == 0 }.map(\.element)
    }
    return jobs
}

private func violationCount(_ r: Report) -> Int { r.functions.reduce(0) { $0 + $1.violations.count } }

private func judge(_ job: CallbackJob, _ report: Report, base: Int) -> [String] {
    guard let e = job.mutant.effect else {
        return violationCount(report) == base ? [] : ["\(job.label): pure code added violations"]
    }
    return job.drivers.compactMap { d in
        let f = report.functions.first { $0.name.hasPrefix(d + "(") || $0.name.hasPrefix(d + " ") }
        let got = Set(f?.violations.map(\.effect) ?? [])
        return got.contains(e) ? nil : "\(job.label): \(d) missed .\(e), got \(got.sorted())"
    }
}

@Suite struct CallbackMutationTests {
    private func run(_ mode: AnalysisMode) throws {
        let source = try String(contentsOf: corpusURL, encoding: .utf8)
        let tree = Parser.parse(source: source)
        let marked = markedTargets(source, tree)
        #expect(marked.count >= 15, "markers not found")
        guard let original = mode.analyze([source])[0] else {
            Issue.record("the corpus does not compile")
            return
        }
        let jobs = callbackJobs(marked, tree, mode)
        var misses: [String] = []
        for (job, report) in zip(jobs, mode.analyze(jobs.map(\.text))) {
            guard let report else {
                misses.append("\(job.label): mutant does not compile")
                continue
            }
            misses += judge(job, report, base: violationCount(original))
        }
        print(
            "callback mutation[\(mode.rawValue)]: \(jobs.count) mutants over \(marked.count) callbacks, "
                + "\(misses.count) misses")
        #expect(misses.isEmpty, "\(misses.joined(separator: "\n"))")
    }

    @Test func effectsInsideCallbacksReachTheirDriversSyntactically() throws { try run(.syntactic) }

    @Test(.enabled(if: IndexHarness.available))
    func effectsInsideCallbacksReachTheirDriversWithTypeFacts() throws { try run(.index) }

    /// A default argument runs in the caller's context at every call that omits it.
    @Test func defaultArgumentsAreMutated() throws {
        for mode in [AnalysisMode.syntactic, .index] where mode == .syntactic || IndexHarness.available {
            let text = """
                import Foundation
                func take(_ x: Int = (Date() == Date() ? 1 : 1)) -> Int { x }
                struct Box { init(_ x: Int = (Date() == Date() ? 1 : 1)) {} }
                @Pure func callsTake() -> Int { take() }
                @Pure func callsBox() -> Box { Box() }
                @Pure func passesIt() -> Int { take(2) }
                """
            guard let r = mode.analyze([text])[0] else {
                Issue.record("does not compile")
                continue
            }
            func effects(_ n: String) -> Set<String> {
                Set(r.functions.first { $0.name == n }?.violations.map(\.effect) ?? [])
            }
            #expect(effects("callsTake()") == ["clock"], "\(mode)")
            #expect(effects("callsBox()") == ["clock"], "\(mode)")
            // Charged to the callee, so a call that passes the argument carries it too (known imprecision).
            #expect(effects("passesIt()") == ["clock"], "\(mode)")
        }
    }
}
