struct Witness {
    var site: CallSite
    /// Callee function whose effect we inherit; nil when the call itself is the source.
    var via: FuncInfo?
    var leaf: String
    /// The call is to an unknown callee that was assumed `.io`.
    var unknown = false
}

/// Builds the call graph from collected facts, infers effects to a fixpoint and checks declarations.
final class Solver {
    let facts: ProgramFacts
    let config: Config
    let model: EffectModel
    let userEffects: [EffectName: [EffectName]]
    let extra: [String: [EffectName]]
    var byName: [String: [FuncInfo]] = [:]
    /// Accessor and property-initialiser nodes by property (or `subscript`) name.
    var props: [String: [FuncInfo]] = [:]
    /// Per type: stored-property initialisers and `deinit`, which every construction runs.
    var implicit: [String: [FuncInfo]] = [:]
    var diagnostics: [Diagnostic] = []
    /// Call sites already warned about for an unannotated requirement of a public protocol.
    var dispatchWarnings: Set<String> = []
    var unknownCounts: [String: Int] = [:]
    var intrinsic: [Int: [(EffectName, Witness)]] = [:]
    var edges: [Int: [(CallSite, [FuncInfo])]] = [:]
    var eff: [Int: Set<EffectName>] = [:]
    var wit: [Int: [EffectName: Witness]] = [:]
    /// Index-store facts; nil for the purely syntactic analysis.
    var indexData: IndexData?
    var indexState = IndexState()

    init(facts: ProgramFacts, config: Config, index: IndexData? = nil) {
        self.facts = facts
        indexData = index
        self.config = config
        var all = facts.userEffects
        for e in config.effects { all[e.name] = e.implies ?? [] }
        userEffects = all
        model = EffectModel(userEffects: all)
        extra = config.catalogMap
    }

    func run() -> Report {
        index()
        checkAnnotations()
        if let ix = indexData { collectIndexed(ix) }
        for f in facts.funcs where f.hasBody && !indexState.files.contains(f.loc.file) { collect(f) }
        solve()
        return report()
    }

    func index() {
        for f in facts.funcs {
            if f.kind.isAccessor {
                props[f.name, default: []].append(f)
            } else if f.kind == .deinitializer {
                implicit[f.typeName ?? "", default: []].append(f)
            } else {
                byName[f.name, default: []].append(f)
            }
            if f.kind == .propertyInit, !f.runsOnRead { implicit[f.typeName ?? "", default: []].append(f) }
        }
    }

    private func checkAnnotations() {
        for f in facts.funcs {
            for (l, m) in f.annotationErrors {
                diagnostics.append(.init(loc: l, severity: .error, message: m))
            }
            for e in f.declared ?? [] where !model.isKnown(e) {
                let hint = "declare it with Effect(\"\(e)\") or in .sanctuary.yml"
                diagnostics.append(
                    .init(
                        loc: f.loc, severity: .error,
                        message: "unknown effect '.\(e)' on '\(f.qualifiedName)'; \(hint)"))
            }
        }
    }

    // MARK: graph

    func addEdge(_ f: FuncInfo, _ site: CallSite, _ targets: [FuncInfo]) {
        if !targets.isEmpty { edges[f.id, default: []].append((site, targets)) }
    }

    func addIntrinsic(_ f: FuncInfo, _ effect: EffectName, _ w: Witness) {
        intrinsic[f.id, default: []].append((effect, w))
    }

    private func collect(_ f: FuncInfo) {
        for site in f.calls {
            let (targets, effects, unknown) = resolve(site, in: f)
            if unknown { unknownCounts[site.display, default: 0] += 1 }
            for e in effects {
                addIntrinsic(
                    f, e, Witness(site: site, via: nil, leaf: site.display, unknown: unknown && e == "io"))
            }
            addEdge(f, site, targets)
        }
        for ref in f.propRefs {
            let site = CallSite(
                loc: ref.loc, kind: .member, qualifier: ref.qualifier, name: ref.name, labels: nil,
                display: ref.display)
            addEdge(f, site, resolveProperty(ref, in: f))
        }
        addConstructionEdge(f)
        collectGlobals(f)
    }

    /// An explicit initialiser runs its type's stored-property initialisers and `deinit`.
    func addConstructionEdge(_ f: FuncInfo) {
        guard f.kind == .initializer, let t = f.typeName else { return }
        let site = CallSite(
            loc: f.loc, kind: .bare, qualifier: nil, name: "init", labels: nil,
            display: "\(t) stored properties and deinit")
        addEdge(f, site, implicit[t] ?? [])
    }

    private func collectGlobals(_ f: FuncInfo) {
        let staticsHere = f.typeName.flatMap { facts.staticVars[$0] } ?? []
        for (name, l) in f.identRefs where !f.locals.contains(name) {
            if facts.globalVars.contains(name) || staticsHere.contains(name) {
                let s = CallSite(loc: l, kind: .bare, qualifier: nil, name: name, labels: nil, display: name)
                addIntrinsic(f, "mutableGlobal", Witness(site: s, via: nil, leaf: "mutable global '\(name)'"))
            }
        }
        for (q, name, l) in f.memberRefs {
            let owner = q == "Self" ? (f.typeName ?? q) : q
            if facts.staticVars[owner]?.contains(name) == true {
                let s = CallSite(
                    loc: l, kind: .member, qualifier: q, name: name, labels: nil, display: "\(q).\(name)")
                addIntrinsic(
                    f, "mutableGlobal", Witness(site: s, via: nil, leaf: "mutable static '\(q).\(name)'"))
            }
        }
    }

    // MARK: fixpoint

    /// Jacobi rounds, so the first witness found is a shortest path.
    private func solve() {
        for f in facts.funcs {
            for (e, w) in intrinsic[f.id] ?? [] where eff[f.id, default: []].insert(e).inserted {
                wit[f.id, default: [:]][e] = w
            }
        }
        var changed = true
        while changed {
            changed = false
            let snapshot = eff
            for f in facts.funcs { changed = propagate(into: f, from: snapshot) || changed }
        }
    }

    private func propagate(into f: FuncInfo, from snapshot: [Int: Set<EffectName>]) -> Bool {
        var changed = false
        for (site, targets) in edges[f.id] ?? [] {
            for g in targets {
                let seen = g.declared ?? snapshot[g.id] ?? []
                for e in seen.sorted() where eff[f.id, default: []].insert(e).inserted {
                    wit[f.id, default: [:]][e] = Witness(site: site, via: g, leaf: g.qualifiedName)
                    changed = true
                }
            }
        }
        return changed
    }

    // MARK: report

    private func chain(_ f: FuncInfo, _ e: EffectName) -> [String] {
        var out = [f.qualifiedName]
        var cur = f
        var seen: Set<Int> = [f.id]
        while let w = wit[cur.id]?[e] {
            guard let g = w.via else {
                out.append(w.leaf)
                break
            }
            out.append(g.qualifiedName)
            if g.declared != nil {
                out[out.count - 1] += " (declared)"
                break
            }
            if !seen.insert(g.id).inserted { break }
            cur = g
        }
        return out
    }

    /// Protocol requirements bound concrete methods of conforming types.
    private func requirements(for f: FuncInfo) -> [FuncInfo] {
        guard f.kind == .function || f.kind == .initializer, let t = f.typeName,
            let protos = facts.conforms[t]
        else { return [] }
        return (byName[f.name] ?? []).filter {
            $0.kind == .requirement && $0.declared != nil && protos.contains($0.typeName ?? "")
                && $0.labels == f.labels
        }
    }

    private func violations(of f: FuncInfo, inferred: [EffectName]) -> [Violation] {
        var bounds: [(label: String, set: Set<EffectName>)] = []
        if let d = f.declared { bounds.append((f.pureByConfig ? "pure by config" : "declared", d)) }
        for r in requirements(for: f) {
            bounds.append(("required by \(r.typeName ?? "?").\(r.name)", r.declared ?? []))
        }
        var out: [Violation] = []
        for (label, set) in bounds {
            for e in inferred where !model.allows(set, e) {
                guard let w = wit[f.id]?[e] else { continue }
                out.append(violation(f, e, w, label: label, set: set))
            }
        }
        return out
    }

    private func violation(
        _ f: FuncInfo, _ e: EffectName, _ w: Witness, label: String, set: Set<EffectName>
    ) -> Violation {
        let ch = chain(f, e)
        let what =
            set.isEmpty ? "@Pure" : "@Effects(" + set.sorted().map { "." + $0 }.joined(separator: ", ") + ")"
        let note = w.unknown ? " (unknown callee, assumed .io; add it to the catalog if it is pure)" : ""
        let reason = label == "declared" || label == "pure by config" ? "" : " [\(label)]"
        let msg =
            "'\(f.qualifiedName)' is \(what)\(reason) but performs .\(e)\(note): "
            + ch.joined(separator: " -> ")
        return Violation(effect: e, loc: w.site.loc, chain: ch, message: msg)
    }

    private func report() -> Report {
        var reports: [FunctionReport] = []
        for f in facts.funcs {
            let inferred = (eff[f.id] ?? []).sorted()
            let vs = f.hasBody ? violations(of: f, inferred: inferred) : []
            for v in vs { diagnostics.append(.init(loc: v.loc, severity: .error, message: v.message)) }
            reports.append(
                FunctionReport(
                    name: f.qualifiedName, loc: f.loc, declared: f.declared.map { $0.sorted() },
                    declaredBy: f.declared == nil ? nil : (f.pureByConfig ? "config" : "annotation"),
                    inferred: inferred, violations: vs))
        }
        diagnostics.sort {
            ($0.loc.file, $0.loc.line, $0.loc.column) < ($1.loc.file, $1.loc.line, $1.loc.column)
        }
        let trust = TrustReport(
            catalogEntries: config.catalog, userEffects: userEffects, unknownCallees: unknownCounts)
        var r = Report(functions: reports, trust: trust, diagnostics: diagnostics, parseErrors: [])
        if indexData != nil {
            r.index = IndexSummary(
                functionsIndexed: indexState.functionsIndexed,
                functionsSyntactic: facts.funcs.filter {
                    $0.hasBody && !indexState.files.contains($0.loc.file)
                }.count,
                occurrencesUnattributed: indexState.occurrencesUnattributed)
        }
        return r
    }
}
