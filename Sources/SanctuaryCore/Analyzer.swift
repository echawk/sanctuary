import Foundation
import SwiftParser
import SwiftParserDiagnostics
import SwiftSyntax

public struct SourceInput: Sendable {
    public var path: String
    public var text: String
    /// The dependency package this file belongs to; nil for the project's own files. Dependency functions are
    /// call-graph nodes with inferred effects, but are never checked or reported.
    public var package: String?
    public init(path: String, text: String, package: String? = nil) {
        self.path = path
        self.text = text
        self.package = package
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
    /// The dependency package the function comes from; nil for the project's own functions.
    public var package: String?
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
    /// An `assume` entry that no lookup of the run used: most likely a spelling that matches nothing.
    public var unused: Bool = false

    enum CodingKeys: String, CodingKey {
        case kind, effects, reason
        case unused
        case symbolOrFunction = "symbol_or_function"
        case locOrConfig = "loc_or_config"
    }
}

public struct TrustReport: Sendable, Codable {
    public var catalogEntries: [Config.CatalogEntry]
    public var userEffects: [String: [String]]
    public var unknownCallees: [String: Int]
    /// Unknown callee sites inside dependency functions, apart because only the project's annotated functions
    /// are checked.
    public var dependencyUnknownCallees: [String: Int] = [:]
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
    /// Files parsed at once. Trees are dropped after their collector has run, so this bounds memory.
    private static let parseChunk = 96
    private static let parallelParseMinimum = 48

    /// Parses `inputs` on all cores, in input order.
    private static func parseAll(_ inputs: [SourceInput]) -> [SourceFileSyntax] {
        // Small runs (the unit tests, which already run in parallel) parse in place.
        if inputs.count < parallelParseMinimum { return inputs.map { SourceParser.parse($0.text) } }
        let slots = Locked([SourceFileSyntax?](repeating: nil, count: inputs.count))
        DispatchQueue.concurrentPerform(iterations: inputs.count) { i in
            let tree = SourceParser.parse(inputs[i].text)
            slots.withLock { $0[i] = tree }
        }
        return slots.withLock { $0.compactMap { $0 } }
    }

    public static func analyze(
        _ inputs: [SourceInput], config: Config = Config(), index: IndexHandle? = nil,
        expansions: MacroExpansions = MacroExpansions()
    ) -> Report {
        analyzeFull(inputs, config: config, index: index, expansions: expansions).report
    }

    /// The report, and the declarations `sanctuary annotate` works on (see `AnnotationSite`).
    public static func analyzeWithSites(
        _ inputs: [SourceInput], config: Config = Config(), index: IndexHandle? = nil
    ) -> (report: Report, sites: [AnnotationSite]) {
        let full = analyzeFull(inputs, config: config, index: index)
        return (full.report, full.sites)
    }

    /// `analyzeWithSites`, and the solved graph for `sanctuary why`.
    public static func analyzeFull(
        _ inputs: [SourceInput], config: Config = Config(), index: IndexHandle? = nil,
        expansions: MacroExpansions = MacroExpansions()
    ) -> (report: Report, sites: [AnnotationSite], provenance: Provenance) {
        var facts = ProgramFacts()
        var expanded: [String: ExpandedSource] = [:]
        var parseErrors: [Diagnostic] = []
        for chunk in stride(from: 0, to: inputs.count, by: parseChunk) {
            let batch = Array(inputs[chunk..<min(chunk + parseChunk, inputs.count)])
            let trees = parseAll(batch)
            for (input, written) in zip(batch, trees) {
                if input.package == nil { parseErrors += parseDiagnostics(written, path: input.path) }
                let source = ExpandedSource(
                    path: input.path, text: input.text, tree: written, expansions: expansions)
                expanded[input.path] = source
                let tree = source?.tree ?? written
                let pure = input.package == nil && config.defaultPure.contains { globMatches($0, input.path) }
                let first = facts.funcs.count
                let c = Collector(
                    path: input.path, tree: tree, facts: facts, defaultPure: pure,
                    dependency: input.package != nil)
                // The collector owns the only reference, so its appends do not copy the whole fact table.
                facts = ProgramFacts()
                c.walk(tree)
                facts = c.facts
                if let pkg = input.package { for f in facts.funcs[first...] { f.package = pkg } }
            }
        }
        let sources = expanded.values.sorted { $0.path < $1.path }
        let reading = MacroReading(sources, roles: facts.macroRoles, index: index?.data)
        facts.apply(reading)
        let solver = Solver(facts: facts, config: config, index: reading.index, sources: expanded)
        var report = solver.run()
        report.parseErrors = parseErrors
        return (report, solver.annotationSites().compactMap(solver.inFile), Provenance(solver))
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
