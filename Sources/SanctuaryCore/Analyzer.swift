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
    public enum Severity: String, Sendable, Codable { case error, warning, note }
    public struct Note: Sendable, Codable, Equatable {
        public var loc: SourceLoc
        public var message: String
    }
    public var loc: SourceLoc
    public var severity: Severity
    public var message: String
    public var group: DiagnosticGroup
    public var notes: [Note] = []
    /// Suggested annotation text, e.g. "@Effects(.clock, .db)" or "@Pure".
    public var fixIt: String?

    /// The main line, then one line per note. This is the only place that formats a diagnostic.
    public var rendered: String {
        let head = "\(loc.file):\(loc.line):\(loc.column): \(severity.rawValue): \(message)"
        var lines = ["\(head) [#\(group.rawValue)]"]
        for n in notes {
            lines.append("\(n.loc.file):\(n.loc.line):\(n.loc.column): note: \(n.message)")
        }
        return lines.joined(separator: "\n")
    }
}

public enum DiagnosticGroup: String, Sendable, Codable, CaseIterable {
    case undeclaredEffect = "UndeclaredEffect"
    case unknownCallee = "UnknownCallee"
    case unknownEffect = "UnknownEffect"
    case invalidEffectName = "InvalidEffectName"
    case invalidAnnotation = "InvalidAnnotation"
    case missingEffectAnnotation = "MissingEffectAnnotation"
    case unannotatedProtocolRequirement = "UnannotatedProtocolRequirement"
    case parseError = "ParseError"

    /// The severity a diagnostic of this group has unless a flag changes it.
    public var defaultSeverity: Diagnostic.Severity {
        switch self {
        case .missingEffectAnnotation, .unannotatedProtocolRequirement: return .warning
        default: return .error
        }
    }

    public var summary: String {
        switch self {
        case .undeclaredEffect: return "a call performs an effect the caller's annotation does not allow"
        case .unknownCallee: return "a call to an unresolved function is assumed to perform .unknown"
        case .unknownEffect:
            return
                "an annotated function reaches .unknown from a protocol dispatch, a closure or an unmodelled construct"
        case .invalidEffectName: return "an annotation names an effect that is not declared"
        case .invalidAnnotation: return "an @Pure or @Effects annotation is malformed"
        case .missingEffectAnnotation: return "a require_annotations declaration has no effect annotation"
        case .unannotatedProtocolRequirement:
            return "a call goes through a public protocol requirement that has no annotation"
        case .parseError: return "the source does not parse"
        }
    }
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

/// One trusted fact the verdict depends on: an `unchecked:` function, an `assume:` entry or a catalog entry.
public struct TrustAssumption: Sendable, Codable, Equatable {
    /// `unchecked`, `assume` or `catalog`.
    public var kind: String
    /// The function (for `unchecked`) or the symbol (for `assume` and `catalog`).
    public var symbolOrFunction: String
    public var effects: [String]
    public var reason: String
    /// `file:line` for an `unchecked` function, `config` for an entry of `.sanctuary.yml`.
    public var locOrConfig: String

    enum CodingKeys: String, CodingKey {
        case kind, effects, reason
        case symbolOrFunction = "symbol_or_function"
        case locOrConfig = "loc_or_config"
    }
}

public struct TrustReport: Sendable, Codable {
    public var catalogEntries: [Config.CatalogEntry]
    public var userEffects: [String: [String]]
    public var unknownCallees: [String: Int]
    /// Built-in qualified entries with their reasons (the shipped catalog beyond bare names).
    public var builtinEntries: [Config.CatalogEntry] = Catalog.documented
    /// Every assumption in the run: `unchecked` functions, `assume` and project `catalog` entries.
    public var assumptions: [TrustAssumption] = []
    /// The number of built-in catalog entries. They are trusted too, but are not listed one by one.
    public var builtinEntryCount: Int = 0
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
                    message: "parse error: \($0.message)", group: .parseError)
            }
    }
}
