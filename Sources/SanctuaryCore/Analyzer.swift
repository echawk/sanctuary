import Foundation
import SwiftParser
import SwiftParserDiagnostics
import SwiftSyntax

public struct SourceInput: Sendable {
    public var path: String
    public var text: String
    public init(path: String, text: String) { self.path = path; self.text = text }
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
}

public struct Report: Sendable, Codable {
    public var functions: [FunctionReport]
    public var trust: TrustReport
    public var diagnostics: [Diagnostic]
    public var parseErrors: [Diagnostic]
    public var violationCount: Int { functions.reduce(0) { $0 + $1.violations.count } }
}

private struct Witness {
    var site: CallSite
    /// Callee function whose effect we inherit; nil when the call itself is the source.
    var via: FuncInfo?
    var leaf: String
}

public enum Analyzer {
    public static func analyze(_ inputs: [SourceInput], config: Config = Config()) -> Report {
        var facts = ProgramFacts()
        var parseErrors: [Diagnostic] = []
        for input in inputs {
            let tree = Parser.parse(source: input.text)
            if tree.hasError {
                let conv = SourceLocationConverter(fileName: input.path, tree: tree)
                for d in ParseDiagnosticsGenerator.diagnostics(for: tree) where d.diagMessage.severity == .error {
                    let l = conv.location(for: d.position)
                    parseErrors.append(Diagnostic(
                        loc: SourceLoc(file: input.path, line: l.line, column: l.column),
                        severity: .error, message: "parse error: \(d.message)"))
                }
            }
            let pure = config.defaultPure.contains { globMatches($0, input.path) }
            let c = Collector(path: input.path, tree: tree, facts: facts, defaultPure: pure)
            c.walk(tree)
            facts = c.facts
        }
        var report = run(facts: facts, config: config)
        report.parseErrors = parseErrors
        return report
    }

    private static func run(facts: ProgramFacts, config: Config) -> Report {
        var userEffects = facts.userEffects
        for e in config.effects { userEffects[e.name] = e.implies ?? [] }
        let model = EffectModel(userEffects: userEffects)
        let extra = config.catalogMap
        let funcs = facts.funcs

        var byName: [String: [FuncInfo]] = [:]
        for f in funcs { byName[f.name, default: []].append(f) }
        var diagnostics: [Diagnostic] = []

        // Annotation spelling.
        for f in funcs {
            for (l, m) in f.annotationErrors { diagnostics.append(.init(loc: l, severity: .error, message: m)) }
            for e in f.declared ?? [] where !model.isKnown(e) {
                diagnostics.append(.init(
                    loc: f.loc, severity: .error,
                    message: "unknown effect '.\(e)' on '\(f.qualifiedName)'; declare it with Effect(\"\(e)\") or in .sanctuary.yml"))
            }
        }

        // Protocol requirements bound concrete methods of conforming types.
        func requirements(for f: FuncInfo) -> [FuncInfo] {
            guard f.kind != .requirement, let t = f.typeName, let protos = facts.conforms[t] else { return [] }
            return (byName[f.name] ?? []).filter {
                $0.kind == .requirement && $0.declared != nil && protos.contains($0.typeName ?? "") && $0.labels == f.labels
            }
        }

        // Call resolution.
        var unknownCounts: [String: Int] = [:]
        var intrinsic: [Int: [(EffectName, Witness)]] = [:]
        var edges: [Int: [(CallSite, [FuncInfo])]] = [:]
        for f in funcs where f.hasBody {
            for site in f.calls {
                let (targets, effects, unknown) = resolve(
                    site, in: f, byName: byName, facts: facts, extra: extra)
                if unknown { unknownCounts[site.display, default: 0] += 1 }
                for e in effects {
                    let leaf = site.display
                    intrinsic[f.id, default: []].append((e, Witness(site: site, via: nil, leaf: leaf)))
                }
                if !targets.isEmpty { edges[f.id, default: []].append((site, targets)) }
            }
            // Mutable globals.
            let staticsHere = f.typeName.flatMap { facts.staticVars[$0] } ?? []
            for (name, l) in f.identRefs where !f.locals.contains(name) {
                if facts.globalVars.contains(name) || staticsHere.contains(name) {
                    let s = CallSite(loc: l, kind: .bare, qualifier: nil, name: name, labels: nil, display: name)
                    intrinsic[f.id, default: []].append(("mutableGlobal", Witness(site: s, via: nil, leaf: "mutable global '\(name)'")))
                }
            }
            for (q, name, l) in f.memberRefs {
                let owner = q == "Self" ? (f.typeName ?? q) : q
                if facts.staticVars[owner]?.contains(name) == true {
                    let s = CallSite(loc: l, kind: .member, qualifier: q, name: name, labels: nil, display: "\(q).\(name)")
                    intrinsic[f.id, default: []].append(("mutableGlobal", Witness(site: s, via: nil, leaf: "mutable static '\(q).\(name)'")))
                }
            }
        }

        // Fixpoint (Jacobi rounds, so the first witness found is a shortest path).
        var eff: [Int: Set<EffectName>] = [:]
        var wit: [Int: [EffectName: Witness]] = [:]
        for f in funcs {
            for (e, w) in intrinsic[f.id] ?? [] where eff[f.id, default: []].insert(e).inserted {
                wit[f.id, default: [:]][e] = w
            }
        }
        func visible(_ g: FuncInfo, _ snapshot: [Int: Set<EffectName>]) -> Set<EffectName> {
            g.declared ?? snapshot[g.id] ?? []
        }
        var changed = true
        while changed {
            changed = false
            let snapshot = eff
            for f in funcs {
                for (site, targets) in edges[f.id] ?? [] {
                    for g in targets {
                        for e in visible(g, snapshot).sorted() where eff[f.id, default: []].insert(e).inserted {
                            wit[f.id, default: [:]][e] = Witness(site: site, via: g, leaf: g.qualifiedName)
                            changed = true
                        }
                    }
                }
            }
        }

        func chain(_ f: FuncInfo, _ e: EffectName) -> [String] {
            var out = [f.qualifiedName]
            var cur = f
            var seen: Set<Int> = [f.id]
            while let w = wit[cur.id]?[e] {
                guard let g = w.via else { out.append(w.leaf); break }
                out.append(g.qualifiedName)
                if g.declared != nil { out[out.count - 1] += " (declared)"; break }
                if !seen.insert(g.id).inserted { break }
                cur = g
            }
            return out
        }

        // Checks and report.
        var reports: [FunctionReport] = []
        for f in funcs {
            let inferred = (eff[f.id] ?? []).sorted()
            var bounds: [(label: String, set: Set<EffectName>)] = []
            if let d = f.declared { bounds.append((f.pureByConfig ? "pure by config" : "declared", d)) }
            for r in requirements(for: f) { bounds.append(("required by \(r.typeName ?? "?").\(r.name)", r.declared ?? [])) }
            var violations: [Violation] = []
            if f.hasBody {
                for (label, set) in bounds {
                    for e in inferred where !model.allows(set, e) {
                        guard let w = wit[f.id]?[e] else { continue }
                        let ch = chain(f, e)
                        let what = set.isEmpty ? "@Pure" : "@Effects(" + set.sorted().map { "." + $0 }.joined(separator: ", ") + ")"
                        let how = "performs .\(e)"
                        let unknown = e == "io" && w.via == nil && isUnknown(w.site, in: f, byName: byName, facts: facts, extra: extra)
                        let note = unknown ? " (unknown callee, assumed .io; add it to the catalog if it is pure)" : ""
                        let reason = label == "declared" || label == "pure by config" ? "" : " [\(label)]"
                        let msg = "'\(f.qualifiedName)' is \(what)\(reason) but \(how)\(note): " + ch.joined(separator: " -> ")
                        violations.append(Violation(effect: e, loc: w.site.loc, chain: ch, message: msg))
                    }
                }
            }
            for v in violations { diagnostics.append(.init(loc: v.loc, severity: .error, message: v.message)) }
            reports.append(FunctionReport(
                name: f.qualifiedName, loc: f.loc, declared: f.declared.map { $0.sorted() },
                declaredBy: f.declared == nil ? nil : (f.pureByConfig ? "config" : "annotation"),
                inferred: inferred, violations: violations))
        }
        diagnostics.sort { ($0.loc.file, $0.loc.line, $0.loc.column) < ($1.loc.file, $1.loc.line, $1.loc.column) }
        return Report(
            functions: reports,
            trust: TrustReport(catalogEntries: config.catalog, userEffects: userEffects, unknownCallees: unknownCounts),
            diagnostics: diagnostics, parseErrors: [])
    }

    private static func isUnknown(
        _ site: CallSite, in f: FuncInfo, byName: [String: [FuncInfo]], facts: ProgramFacts, extra: [String: [EffectName]]
    ) -> Bool {
        resolve(site, in: f, byName: byName, facts: facts, extra: extra).unknown
    }

    /// Returns source targets, intrinsic effects from the catalog, and whether the callee is unknown.
    private static func resolve(
        _ site: CallSite, in f: FuncInfo, byName: [String: [FuncInfo]], facts: ProgramFacts,
        extra: [String: [EffectName]]
    ) -> (targets: [FuncInfo], effects: [EffectName], unknown: Bool) {
        if site.alwaysPure { return ([], [], false) }
        var targets: [FuncInfo] = []
        var effects: [EffectName] = []
        var matchedSource = false
        let isTypeCall = site.kind == .bare && site.name.first?.isUppercase == true

        if let labels = site.labels {
            if isTypeCall || site.name == "init" {
                let tname = isTypeCall ? site.name : (site.qualifier ?? "")
                let inits = (byName["init"] ?? []).filter { $0.typeName == tname && $0.accepts(labels) }
                targets = inits
                if facts.typeNames.contains(tname) { matchedSource = true }  // memberwise init when no explicit one matches
            } else {
                var cands = (byName[site.name] ?? []).filter { $0.kind != .initializer && $0.accepts(labels) }
                if site.kind == .bare {
                    let local = cands.filter { $0.typeName == nil || $0.typeName == f.typeName }
                    if !local.isEmpty { cands = local }
                } else if let q = site.qualifier, facts.typeNames.contains(q) {
                    let own = cands.filter { $0.typeName == q }
                    if !own.isEmpty { cands = own }
                }
                // A requirement stands for all of its conformances.
                if let req = cands.first(where: { $0.kind == .requirement }) {
                    let proto = req.typeName ?? ""
                    cands = cands.filter { $0.kind == .requirement || !(facts.conforms[$0.typeName ?? ""]?.contains(proto) ?? false) }
                }
                targets = cands
                matchedSource = !cands.isEmpty
                if facts.enumCases.contains(site.name) { matchedSource = true }
            }
        } else if site.kind == .member, !(byName[site.name] ?? []).isEmpty {
            // Plain reference to a name that is also a method: that is a function value, not a call.
            matchedSource = true
        }

        // Unannotated protocol requirements are unknown dispatch (.io).
        var out: [FuncInfo] = []
        for t in targets {
            if t.kind == .requirement, t.declared == nil { effects.append("io") } else { out.append(t) }
        }
        targets = out

        let catalogHit = isTypeCall
            ? Catalog.lookup(qualifier: site.name, bare: false, name: "init", labels: site.labels, extra: extra)
            : Catalog.lookup(qualifier: site.qualifier, bare: site.kind == .bare, name: site.name, labels: site.labels, extra: extra)
        if let hit = catalogHit, !(site.kind == .bare && matchedSource && !isTypeCall) {
            effects.append(contentsOf: hit)
        }
        let known = matchedSource || catalogHit != nil || !effects.isEmpty
        if !known {
            if site.isReference { return (targets, effects, false) }  // unknown plain property: not a call
            effects.append("io")
            return (targets, effects, true)
        }
        return (targets, effects, false)
    }
}
