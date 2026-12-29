import Foundation
import SanctuaryCore
import SwiftParser
import SwiftSyntax
import Testing

/// Soundness check for the checker: take every function that passes, insert effectful code at every
/// statement position of its body, and assert the checker reports it. Pure code must never add errors.
///
/// Mutants are built with SwiftSyntax rewriting, not string splicing, and the mutated tree is analysed
/// in memory. Any miss is a checker bug.
struct Mutant {
    let name: String
    let snippet: String
    /// nil for pure mutants.
    let effect: String?
}

let effectMutants: [Mutant] = [
    Mutant(name: "clock", snippet: "_ = Date()", effect: "clock"),
    Mutant(name: "log", snippet: "print(0)", effect: "log"),
    Mutant(name: "global", snippet: "mutantGlobal += 1", effect: "mutableGlobal"),
    Mutant(name: "closure", snippet: "_ = [0].map { _ in Date() }", effect: "clock"),
    Mutant(name: "getter", snippet: "var probe: Int { _ = Date(); return 0 }", effect: "clock"),
]
let pureMutants: [Mutant] = [
    Mutant(name: "pure", snippet: "let _ = 1 + 1", effect: nil),
    Mutant(name: "pure-call", snippet: "let _ = [1, 2].map { $0 + 1 }.count", effect: nil),
]

typealias StatementList = (id: SyntaxIdentifier, count: Int)

/// A function body, as the lists of statements the mutator may insert into.
struct Target {
    var line: Int
    var column: Int
    var lists: [StatementList]
}

/// Finds every declaration that owns a body and the statement lists reachable without entering a nested
/// declaration.
final class TargetFinder: SyntaxVisitor {
    let converter: SourceLocationConverter
    var targets: [Target] = []

    init(tree: SourceFileSyntax) {
        converter = SourceLocationConverter(fileName: "Mutation.swift", tree: tree)
        super.init(viewMode: .sourceAccurate)
    }

    private func add(_ name: some SyntaxProtocol, body: CodeBlockItemListSyntax?) {
        guard let body else { return }
        let l = converter.location(for: name.positionAfterSkippingLeadingTrivia)
        let collector = ListCollector(viewMode: .sourceAccurate)
        collector.walk(body)
        let own: [StatementList] = [(id: body.id, count: body.count)]
        targets.append(Target(line: l.line, column: l.column, lists: own + collector.lists.dropFirst()))
    }

    override func visit(_ n: FunctionDeclSyntax) -> SyntaxVisitorContinueKind {
        add(n.name, body: n.body?.statements)
        return .visitChildren
    }
    override func visit(_ n: InitializerDeclSyntax) -> SyntaxVisitorContinueKind {
        add(n.initKeyword, body: n.body?.statements)
        return .visitChildren
    }
    override func visit(_ n: DeinitializerDeclSyntax) -> SyntaxVisitorContinueKind {
        add(n.deinitKeyword, body: n.body?.statements)
        return .visitChildren
    }
    override func visit(_ n: AccessorDeclSyntax) -> SyntaxVisitorContinueKind {
        add(n.accessorSpecifier, body: n.body?.statements)
        return .visitChildren
    }
    override func visit(_ n: PatternBindingSyntax) -> SyntaxVisitorContinueKind {
        if case .getter(let list)? = n.accessorBlock?.accessors,
            let p = n.pattern.as(IdentifierPatternSyntax.self)
        {
            add(p, body: list)
        }
        return .visitChildren
    }
    override func visit(_ n: SubscriptDeclSyntax) -> SyntaxVisitorContinueKind {
        if case .getter(let list)? = n.accessorBlock?.accessors { add(n.subscriptKeyword, body: list) }
        return .visitChildren
    }
}

/// Nested statement lists of a body: blocks and closures, but not nested declarations, whose bodies are
/// separate call-graph nodes that only run when called. The first list is the body itself.
final class ListCollector: SyntaxVisitor {
    var lists: [StatementList] = []

    override func visit(_ n: CodeBlockItemListSyntax) -> SyntaxVisitorContinueKind {
        lists.append((n.id, n.count))
        return .visitChildren
    }
    override func visit(_ n: FunctionDeclSyntax) -> SyntaxVisitorContinueKind { .skipChildren }
    override func visit(_ n: InitializerDeclSyntax) -> SyntaxVisitorContinueKind { .skipChildren }
    override func visit(_ n: AccessorDeclSyntax) -> SyntaxVisitorContinueKind { .skipChildren }
    override func visit(_ n: ClassDeclSyntax) -> SyntaxVisitorContinueKind { .skipChildren }
    override func visit(_ n: StructDeclSyntax) -> SyntaxVisitorContinueKind { .skipChildren }
}

/// Inserts one statement into one statement list.
final class Inserter: SyntaxRewriter {
    let listID: SyntaxIdentifier
    let position: Int
    let statement: CodeBlockItemSyntax

    init(listID: SyntaxIdentifier, position: Int, snippet: String) {
        self.listID = listID
        self.position = position
        guard let parsed = Parser.parse(source: snippet).statements.first else {
            fatalError("mutant snippet does not parse: \(snippet)")
        }
        statement = parsed.with(\.leadingTrivia, .newline).with(\.trailingTrivia, .newline)
        super.init()
    }

    override func visit(_ node: CodeBlockItemListSyntax) -> CodeBlockItemListSyntax {
        guard node.id == listID else { return super.visit(node) }
        var items = Array(node)
        items.insert(statement, at: position)
        return CodeBlockItemListSyntax(items)
    }
}

private let fixtureDir = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
    .appendingPathComponent("Fixtures")
private let corpusURL = fixtureDir.appendingPathComponent("MutationCorpus.swift")
/// Annotated functions of the coverage corpus: wrapper, builder, `defer`, observer and iteration code.
private let coverageCorpusURL = fixtureDir.appendingPathComponent("CoverageCorpus.swift")

struct MutationOutcome {
    var total = 0
    var perKind: [String: Int] = [:]
    var misses: [String] = []
}

func analyzeSyntactic(_ text: String) -> Report {
    Analyzer.analyze([SourceInput(path: "Mutation.swift", text: text)])
}

/// Index of the report entry among those with the same name, so a mutant maps back to its original.
private func occurrence(_ report: Report, of f: FunctionReport) -> Int {
    var n = 0
    for g in report.functions {
        if g.loc == f.loc { return n }
        if g.name == f.name { n += 1 }
    }
    return n
}

private func find(_ report: Report, name: String, occurrence n: Int) -> FunctionReport? {
    report.functions.filter { $0.name == name }.dropFirst(n).first
}

/// What one mutant of `f` should do, compared with what the checker said.
private func judge(
    _ m: Mutant, report: Report, original: Report, function f: FunctionReport, label: String
) -> [String] {
    var problems: [String] = []
    if !report.parseErrors.isEmpty { problems.append("\(label): mutant does not parse") }
    guard let g = find(report, name: f.name, occurrence: occurrence(original, of: f)) else {
        return problems + ["\(label): function vanished"]
    }
    let effects = Set(g.violations.map(\.effect))
    if let e = m.effect, !EffectModel().allows(Set(f.declared ?? []), e) {
        if !effects.contains(e) { problems.append("\(label): missed .\(e), got \(effects.sorted())") }
    } else if !effects.isEmpty {
        problems.append("\(label): false positive \(effects.sorted())")
    }
    if m.effect == nil, report.diagnostics.count != original.diagnostics.count {
        problems.append("\(label): pure code added errors")
    }
    return problems
}

/// How a mutated source is turned into a report.
enum AnalysisMode: String {
    case syntactic, index

    /// Analyses `texts` (in parallel for the index mode, whose compile step dominates).
    /// A source that fails to compile yields nil.
    func analyze(_ texts: [String]) -> [Report?] {
        switch self {
        case .syntactic: return texts.map { analyzeSyntactic($0) }
        case .index:
            let box = ResultBox(count: texts.count)
            DispatchQueue.concurrentPerform(iterations: texts.count) { i in
                do {
                    box.set(i, try IndexHarness.analyze(texts[i]))
                } catch let e as NSError where e.domain == "IndexHarness" {
                    box.set(i, nil)  // swiftc rejected the mutant
                } catch {
                    box.fail("\(error)")  // the index could not be read: not a mutant that failed to compile
                }
            }
            for e in box.failures { Issue.record("index harness: \(e)") }
            return box.results
        }
    }
}

/// Thread-safe slots for the parallel analysis.
final class ResultBox: @unchecked Sendable {
    private let lock = NSLock()
    private(set) var results: [Report?]
    private(set) var failures: [String] = []
    init(count: Int) { results = Array(repeating: nil, count: count) }
    func fail(_ message: String) {
        lock.lock()
        failures.append(message)
        lock.unlock()
    }
    func set(_ i: Int, _ r: Report?) {
        lock.lock()
        results[i] = r
        lock.unlock()
    }
}

private struct Job {
    var mutant: Mutant
    var function: FunctionReport
    var label: String
    var text: String
}

private func makeJobs(_ tree: SourceFileSyntax, original: Report, mutants: [Mutant]) -> [Job] {
    let finder = TargetFinder(tree: tree)
    finder.walk(tree)
    var jobs: [Job] = []
    for target in finder.targets {
        guard
            let f = original.functions.first(where: {
                $0.loc.line == target.line && $0.loc.column == target.column
            }), f.declared != nil, f.violations.isEmpty
        else { continue }
        for (listID, count) in target.lists {
            for position in 0...count {
                for m in mutants {
                    let text = Inserter(listID: listID, position: position, snippet: m.snippet)
                        .rewrite(tree).description
                    jobs.append(
                        Job(mutant: m, function: f, label: "\(f.name) @\(position) [\(m.name)]", text: text))
                }
            }
        }
    }
    return jobs
}

/// The full mutant set runs when `SANCTUARY_FULL_MUTATION=1` (or the older `SANCTUARY_MUTATION=full`) is set; it is the
/// merge-time requirement. Otherwise every third mutant runs, in both modes.
let fullMutation: Bool = {
    let env = ProcessInfo.processInfo.environment
    return env["SANCTUARY_FULL_MUTATION"] == "1" || env["SANCTUARY_MUTATION"] == "full"
}()

func runMutations(on source: String, mutants: [Mutant], mode: AnalysisMode = .syntactic) -> MutationOutcome {
    guard let original = mode.analyze([source])[0] else {
        var outcome = MutationOutcome()
        outcome.misses.append("the unmutated corpus does not compile")
        return outcome
    }
    var jobs = makeJobs(Parser.parse(source: source), original: original, mutants: mutants)
    // Every mutant costs an analysis (a swiftc run in index mode), so the default gate checks every third
    // (kinds cycle with a period of 5 and 2, so all stay covered). SANCTUARY_FULL_MUTATION=1 runs all of them.
    if !fullMutation {
        jobs = jobs.enumerated().filter { $0.offset % 3 == 0 }.map(\.element)
    }
    var outcome = MutationOutcome()
    let reports = mode.analyze(jobs.map(\.text))
    for (job, report) in zip(jobs, reports) {
        outcome.total += 1
        outcome.perKind[job.mutant.name, default: 0] += 1
        guard let report else {
            outcome.misses.append("\(job.label): mutant does not compile")
            continue
        }
        outcome.misses += judge(
            job.mutant, report: report, original: original, function: job.function, label: job.label)
    }
    return outcome
}

@Suite struct MutationTests {
    private func run(_ mode: AnalysisMode) throws {
        for url in [corpusURL, coverageCorpusURL] { try run(mode, url) }
    }

    private func run(_ mode: AnalysisMode, _ url: URL) throws {
        let source = try String(contentsOf: url, encoding: .utf8)
        let effectful = runMutations(on: source, mutants: effectMutants, mode: mode)
        let pure = runMutations(on: source, mutants: pureMutants, mode: mode)
        let kinds = effectful.perKind.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }
        let head = "mutation[\(mode.rawValue)] \(url.lastPathComponent)"
        print(
            "\(head): \(effectful.total) effectful mutants (\(kinds.joined(separator: " "))), "
                + "\(effectful.misses.count) misses; \(pure.total) pure mutants, "
                + "\(pure.misses.count) false positives")
        #expect(effectful.total > 50 || url == coverageCorpusURL)
        #expect(effectful.misses.isEmpty, "\(effectful.misses.joined(separator: "\n"))")
        #expect(pure.misses.isEmpty, "\(pure.misses.joined(separator: "\n"))")
    }

    @Test(.enabled(if: IndexHarness.available))
    func corpusIsCleanWithTypeFacts() throws {
        let source = try String(contentsOf: corpusURL, encoding: .utf8)
        let report = try IndexHarness.analyze(source)
        let bad = report.functions.filter { !$0.violations.isEmpty }
        #expect(bad.isEmpty, "\(bad.map { ($0.name, $0.violations.map(\.message)) })")
        #expect(report.index?.functionsSyntactic == 0)
    }

    @Test func everyEffectfulMutantIsFlaggedAndPureOnesAreNot() throws {
        try run(.syntactic)
    }

    @Test(.enabled(if: IndexHarness.available))
    func everyEffectfulMutantIsFlaggedAndPureOnesAreNotWithTypeFacts() throws {
        try run(.index)
    }
}

/// Places where name matching is unsound, found with the mutation harness. Each case states the effect
/// the checker should report. The syntactic path misses the last one (kept as a known issue, since it is the
/// fallback for files without an index); the index-store mode closes them all.
@Suite struct UnsoundnessProbes {
    private static let propertyRead =
        "@Pure func probe(_ fm: FileManager) -> String { fm.currentDirectoryPath }"
    private static let hiddenByName = """
        struct Cache { func write(_ d: Data) {} }
        @Pure func probe(_ handle: FileHandle) { handle.write(Data()) }
        """

    private func syntactic(_ source: String) -> Set<String> {
        Set(
            analyzeSyntactic(source).functions.filter { $0.name.hasPrefix("probe") }.flatMap {
                $0.violations.map(\.effect)
            })
    }

    private func violations(_ source: String, indexed: Bool) throws -> Set<String> {
        let r = indexed ? try IndexHarness.analyze(source) : analyzeSyntactic(source)
        return Set(r.functions.filter { $0.name.hasPrefix("probe") }.flatMap { $0.violations.map(\.effect) })
    }

    @Test(.enabled(if: IndexHarness.available))
    func propertyReadOfUnknownDeclarationIsFlaggedWithTypeFacts() throws {
        #expect(try violations(Self.propertyRead, indexed: true) == ["fs"])
    }

    @Test(.enabled(if: IndexHarness.available))
    func sameNamedSourceMethodNoLongerHidesTheFrameworkCall() throws {
        #expect(try violations(Self.hiddenByName, indexed: true) == ["fs"])
    }

    @Test func propertyReadOfUnknownDeclarationIsUnknownSyntactically() {
        #expect(syntactic(Self.propertyRead) == ["unknown"])
    }

    @Test func sameNamedSourceMethodDoesNotHideAFrameworkMethodSyntactically() {
        #expect(syntactic(Self.hiddenByName) == ["unknown"])
    }

    @Test func sameNamedSourceMethodHidesTheCallWhenNothingShowsTheReceiversType() {
        let source = """
            struct Cache { func write(_ d: Data) {} }
            @Pure func probe(_ handles: Handles) { handles.newest().write(Data()) }
            """
        withKnownIssue("without type facts a source method of the same name is taken to be the callee") {
            #expect(syntactic(source) != [])
        }
    }

    @Test func localFunctionValuesCarryTheEffectOfTheirOrigin() throws {
        #expect(syntactic("@Pure func probe() { let f = Date.init; _ = f() }") == ["clock"])
    }

    @Test func functionValuesOfUnknownOriginAreFlaggedAsUnknown() throws {
        // Sound but imprecise: a value read from a property is `.unknown`, never the effect it hides.
        let source = "struct H { var run: () -> Void }\n@Pure func probe(_ h: H) { let f = h.run; f() }"
        #expect(syntactic(source) == ["unknown"])
    }
}
