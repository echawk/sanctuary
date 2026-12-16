import Foundation
import SwiftParser
import SwiftParserDiagnostics
import SwiftSyntax

public struct SourceInput: Sendable {
    public var path: String
    public var text: String
    public init(path: String, text: String) {
        self.path = path
        self.text = text
    }
}

public struct Diagnostic: Sendable, Codable, Equatable {
    public enum Severity: String, Sendable, Codable { case error, warning }
    public var loc: SourceLoc
    public var severity: Severity
    public var message: String
    public var rendered: String { "\(loc.file):\(loc.line):\(loc.column): \(severity.rawValue): \(message)" }
}

public struct Violation: Sendable, Codable, Equatable {
    public var effect: String
    public var loc: SourceLoc
    public var chain: [String]
    public var message: String
}

public struct FunctionReport: Sendable, Codable {
    public var name: String
    public var loc: SourceLoc
    public var declared: [String]?
    public var declaredBy: String?
    public var inferred: [String]
    public var violations: [Violation]
}

public struct TrustReport: Sendable, Codable {
    public var catalogEntries: [Config.CatalogEntry]
    public var userEffects: [String: [String]]
    public var unknownCallees: [String: Int]
    /// Built-in qualified entries with their reasons (the shipped catalog beyond bare names).
    public var builtinEntries: [Config.CatalogEntry] = Catalog.documented
}

public struct Report: Sendable, Codable {
    public var functions: [FunctionReport]
    public var trust: TrustReport
    public var diagnostics: [Diagnostic]
    public var parseErrors: [Diagnostic]
    /// Present when the run used an index store.
    public var index: IndexSummary?
    public var violationCount: Int { functions.reduce(0) { $0 + $1.violations.count } }
}

public enum Analyzer {
    public static func analyze(
        _ inputs: [SourceInput], config: Config = Config(), index: IndexHandle? = nil
    ) -> Report {
        var facts = ProgramFacts()
        var parseErrors: [Diagnostic] = []
        for input in inputs {
            let tree = Parser.parse(source: input.text)
            parseErrors += parseDiagnostics(tree, path: input.path)
            let pure = config.defaultPure.contains { globMatches($0, input.path) }
            let c = Collector(path: input.path, tree: tree, facts: facts, defaultPure: pure)
            c.walk(tree)
            facts = c.facts
        }
        var report = Solver(facts: facts, config: config, index: index?.data).run()
        report.parseErrors = parseErrors
        return report
    }

    private static func parseDiagnostics(_ tree: SourceFileSyntax, path: String) -> [Diagnostic] {
        guard tree.hasError else { return [] }
        let conv = SourceLocationConverter(fileName: path, tree: tree)
        return ParseDiagnosticsGenerator.diagnostics(for: tree)
            .filter { $0.diagMessage.severity == .error }
            .map {
                let l = conv.location(for: $0.position)
                return Diagnostic(
                    loc: SourceLoc(file: path, line: l.line, column: l.column), severity: .error,
                    message: "parse error: \($0.message)")
            }
    }
}
