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

private let corpusURL = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
    .appendingPathComponent("Fixtures/MutationCorpus.swift")

struct MutationOutcome {
    var total = 0
    var perKind: [String: Int] = [:]
    var misses: [String] = []
}

private func analyze(_ text: String) -> Report {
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

func runMutations(on source: String, mutants: [Mutant]) -> MutationOutcome {
    let tree = Parser.parse(source: source)
    let original = analyze(source)
    let finder = TargetFinder(tree: tree)
    finder.walk(tree)
    var outcome = MutationOutcome()
    for target in finder.targets {
        guard
            let f = original.functions.first(where: {
                $0.loc.line == target.line && $0.loc.column == target.column
            }), f.declared != nil, f.violations.isEmpty
        else { continue }
        for (listID, count) in target.lists {
            for position in 0...count {
                for m in mutants {
                    let rewritten = Inserter(listID: listID, position: position, snippet: m.snippet)
                        .rewrite(tree)
                    let report = analyze(rewritten.description)
                    outcome.total += 1
                    outcome.perKind[m.name, default: 0] += 1
                    let label = "\(f.name) @\(position) [\(m.name)]"
                    outcome.misses += judge(m, report: report, original: original, function: f, label: label)
                }
            }
        }
    }
    return outcome
}

@Suite struct MutationTests {
    @Test func everyEffectfulMutantIsFlaggedAndPureOnesAreNot() throws {
        let source = try String(contentsOf: corpusURL, encoding: .utf8)
        let effectful = runMutations(on: source, mutants: effectMutants)
        let pure = runMutations(on: source, mutants: pureMutants)
        let kinds = effectful.perKind.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }
        print(
            "mutation: \(effectful.total) effectful mutants (\(kinds.joined(separator: " "))), "
                + "\(effectful.misses.count) misses; \(pure.total) pure mutants, "
                + "\(pure.misses.count) false positives")
        #expect(effectful.total > 100)
        #expect(effectful.misses.isEmpty, "\(effectful.misses.joined(separator: "\n"))")
        #expect(pure.misses.isEmpty, "\(pure.misses.joined(separator: "\n"))")
    }
}

/// Places where name matching is unsound, found with the mutation harness. Each case states the effect
/// the checker should report; `withKnownIssue` keeps the gap visible until type facts close it.
@Suite struct UnsoundnessProbes {
    private func violations(_ source: String) -> Set<String> {
        let r = analyze(source)
        return Set(r.functions.filter { $0.name.hasPrefix("probe") }.flatMap { $0.violations.map(\.effect) })
    }

    @Test func propertyReadOfUnknownDeclarationIsIgnored() {
        withKnownIssue("a property read of an API missing from the catalog is not an error") {
            #expect(
                violations("@Pure func probe(_ fm: FileManager) -> String { fm.currentDirectoryPath }") != [])
        }
    }

    @Test func sameNamedSourceMethodHidesAnUnknownReceiverMethod() {
        withKnownIssue("a pure source method named like a Foundation one hides the Foundation call") {
            let source = """
                struct Cache { func send(_ n: Int) {} }
                @Pure func probe(_ socket: FileHandle) { socket.send(1) }
                """
            #expect(violations(source) != [])
        }
    }

    @Test func functionValuesAreFlaggedAsUnknownNotAsTheirEffect() {
        // Sound but imprecise: the call of a stored function value is `.io`, never the effect it hides.
        #expect(violations("@Pure func probe() { let f = Date.init; _ = f() }") == ["io"])
    }
}
