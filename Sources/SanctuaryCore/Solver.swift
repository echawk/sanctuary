struct Witness {
    var site: CallSite
    /// Callee function whose effect we inherit; nil when the call itself is the source.
    var via: FuncInfo?
    var leaf: String
    /// The call is to an unknown callee that was assumed `.unknown`.
    var unknown = false
    /// Where `.unknown` comes from when it is not an unknown callee: protocol dispatch, an unmodelled construct.
    var origin: String?
    /// A property or global read or write, not a call: its violation is worded as an access.
    var access = false
    /// The index USR of the callee, when the effect comes from an external symbol (an `assume:` entry may name it).
    var usr: String?
    /// The `assume:` key that gave this effect, when one did.
    var assumed: String?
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
    let stateVarsByName: [String: [StateVar]]
    /// The `deinit`s of the sources by type.
    let finalisers: [String: [FuncInfo]]
    var diagnostics: [Diagnostic] = []
    /// Call sites already warned about for an unannotated requirement of a public protocol.
    var dispatchWarnings: Set<String> = []
    /// Source implementations that framework code calls back, per trigger (see FrameworkCallbacks).
    var callbackCache: [CallbackKind: [String?: [FuncInfo]]] = [:]
    var conformanceCache: [String: Set<String>] = [:]
    var subtypeCache: [String: Set<String>] = [:]
    var conformKeysByLast: [Substring: [String]]?
    /// Unknown callee sites in the project's own functions, and (separately) in dependency functions.
    var unknownCounts: [String: Int] = [:]
    var dependencyUnknownCounts: [String: Int] = [:]
    var intrinsic: [Int: [(EffectName, Witness)]] = [:]
    var edges: [Int: [(CallSite, [FuncInfo])]] = [:]
    var eff: [Int: Set<EffectName>] = [:]
    var wit: [Int: [EffectName: Witness]] = [:]
    /// Index-store facts; nil for the purely syntactic analysis.
    var indexData: IndexData?
    var indexState = IndexState()
    var nameScopes: [String?: NameScope] = [:]
    var currentPackage: String?
    /// `assume:` keys that answered a lookup (see AssumeSymbols.swift).
    var usedAssumptions: Set<String> = []
    /// Function id -> the `assume:` key that stands for it, and the bounds a node of the project must keep because
    /// it implements a requirement an `assume:` entry bounds.
    var assumedNodes: [Int: String] = [:]
    var assumedBounds: [Int: [(label: String, set: Set<EffectName>)]] = [:]
    /// Internal name of `unsafe` that originates in a dependency package when `contain_unsafe` is on. It travels
    /// within its package only; callers in other packages see nothing (decision 20). Never reported.
    static let containedUnsafe = "unsafe/contained"
    /// What contained `unsafe` becomes once it crosses its package boundary: it keeps travelling, so that
    /// `sanctuary why` can show the hidden origin, but it is never part of an inferred set.
    static let hiddenUnsafe = "unsafe/hidden"
    /// The files whose text was expanded (ExpandedSource.swift): positions are in that text until they are reported.
    let sources: [String: ExpandedSource]
    lazy var namedStorage = findNamedStorage()
    /// (caller id, callee id) of edges that a framework callback produced, for `sanctuary why`.
    var callbackPairs: Set<Int> = []

    init(
        facts: ProgramFacts, config: Config, index: IndexData? = nil, sources: [String: ExpandedSource] = [:]
    ) {
        self.sources = sources
        self.facts = facts
        finalisers = Dictionary(
            grouping: facts.funcs.filter { $0.kind == .deinitializer }, by: { $0.typeName ?? "" })
        stateVarsByName = Dictionary(grouping: facts.stateVars, by: \.name)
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
        if let ix = indexData { collectIndexed(ix) } else { applyAssumptions(nil) }
        addBuilderEdges()
        for f in facts.funcs where f.hasBody && !isIndexed(f) {
            enter(f)
            collect(f)
        }
        load(nil)
        solve()
        return inFile(report())
    }

    /// Whether the index resolved `f` (its file is in the store and its definition was found).
    func isIndexed(_ f: FuncInfo) -> Bool {
        indexState.files.contains(f.loc.file)
            && (indexState.matched.contains(f.id) || f.parent != nil)
    }

    /// Name-based lookups are per package: a function is only matched by name against the declarations of its own
    /// package (the project is one), so common names such as `==`, `next` or `init` do not join unrelated packages.
    struct NameScope {
        var byName: [String: [FuncInfo]] = [:]
        var props: [String: [FuncInfo]] = [:]
        var implicit: [String: [FuncInfo]] = [:]
    }

    func index() {
        var scopes: [String?: NameScope] = [:]
        for f in facts.funcs {
            let pkg = f.package
            if f.kind.isAccessor {
                scopes[pkg, default: NameScope()].props[f.name, default: []].append(f)
            } else if f.kind == .deinitializer {
                scopes[pkg, default: NameScope()].implicit[f.typeName ?? "", default: []].append(f)
            } else {
                scopes[pkg, default: NameScope()].byName[f.name, default: []].append(f)
            }
            // The memberwise initialiser sets the stored properties and runs the `init` accessors.
            if (f.kind == .propertyInit && !f.runsOnRead) || (f.kind == .setter && f.accessorName == "init") {
                scopes[pkg, default: NameScope()].implicit[f.typeName ?? "", default: []].append(f)
            }
        }
        nameScopes = scopes
        nameScopes[nil, default: NameScope()] = nameScopes[nil] ?? NameScope()
        for pkg in Array(nameScopes.keys) {
            load(pkg)
            addWrapperInitialisers()
            nameScopes[pkg] = NameScope(byName: byName, props: props, implicit: implicit)
        }
        load(nil)
    }

    /// Makes `package`'s name tables the ones the lookups use.
    func load(_ package: String?) {
        let s = nameScopes[package] ?? NameScope()
        byName = s.byName
        props = s.props
        implicit = s.implicit
        currentPackage = package
    }

    /// Switches the name tables to those of `f`'s package, when they are not already.
    func enter(_ f: FuncInfo) {
        if f.package != currentPackage { load(f.package) }
    }

    private func checkAnnotations() {
        for f in facts.funcs where !f.isDependency {
            for (l, m) in f.annotationErrors {
                diagnostics.append(.init(loc: l, severity: .error, message: m, group: .invalidAnnotation))
            }
            for e in f.declared ?? [] where !model.isKnown(e) {
                let hint = "declare it with Effect(\"\(e)\") or in .sanctuary.yml"
                let msg = "unknown effect '.\(e)' on '\(f.qualifiedName)'"
                diagnostics.append(
                    .init(
                        loc: f.loc, severity: .error, message: msg, group: .invalidEffectName,
                        notes: [.init(loc: f.loc, message: hint)]))
            }
        }
    }

    // MARK: graph

    func addEdge(_ f: FuncInfo, _ site: CallSite, _ targets: [FuncInfo]) {
        if targets.isEmpty { return }
        let builders = targets.flatMap { builderMethods(forCallTo: $0) }
        edges[f.id, default: []].append((site, targets + builders))
        mirrorEdge(f, site, targets + builders)
    }

    func addIntrinsic(_ f: FuncInfo, _ effect: EffectName, _ w: Witness) {
        intrinsic[f.id, default: []].append((effect, w))
        mirrorIntrinsic(f, effect, w)
    }

    func countUnknown(_ display: String, in f: FuncInfo) {
        if f.isDependency {
            dependencyUnknownCounts[display, default: 0] += 1
        } else {
            unknownCounts[display, default: 0] += 1
        }
    }

    func collect(_ f: FuncInfo) {
        for site in f.calls { collectCall(site, in: f) }
        for ref in f.propRefs { collectProperty(ref, in: f) }
        addConstructionEdge(f)
        collectGlobals(f)
        collectNamedState(f)
        collectNamedOrder(f)
        collectUnknownReferences(f)
        collectNamedFunctionValues(f)
        collectSyntaxOnly(f)
    }

    /// What only the syntax shows, whichever mode resolves the calls.
    func collectSyntaxOnly(_ f: FuncInfo) {
        collectUnmodelled(f)
        collectUnknownAttributes(f)
        addCastFunctions(f)
        collectSyntacticState(f)
        collectUnorderedValues(f)
        addLocalWrappers(f)
        addReleasedValues(f)
        if f.isDistributed {
            let site = CallSite(
                loc: f.loc, kind: .bare, qualifier: nil, name: f.name, labels: nil,
                display: "distributed call")
            addIntrinsic(f, "net", Witness(site: site, via: nil, leaf: "distributed call"))
        }
    }

    /// Resolves one call site by name and records its edges and effects.
    func collectCall(_ site: CallSite, in f: FuncInfo) {
        if let at = site.nameLoc, let targets = messageTargets(at: LocKey(at), in: f) {
            addEdge(f, site, targets)
            return
        }
        let resolved = resolve(site, in: f)
        let unknown = resolved.unknown
        if unknown { countUnknown(site.display, in: f) }
        for e in resolved.effects where !isContained(e, of: site, in: f) {
            addIntrinsic(
                f, e,
                Witness(
                    site: site, via: nil, leaf: site.display, unknown: unknown && e == "unknown",
                    origin: unknown ? nil : resolved.origin))
        }
        addEdge(f, site, resolved.targets)
    }

    func collectProperty(_ ref: PropRef, in f: FuncInfo) {
        let site = CallSite(
            loc: ref.loc, kind: .member, qualifier: ref.qualifier, name: ref.name, labels: nil,
            display: ref.display)
        var targets = resolveProperty(ref, in: f)
        let base = ref.name.hasPrefix("$") ? String(ref.name.dropFirst()) : ref.name
        let named = facts.wrappedProps.filter { $0.name == base && wrapperOwnerMatches($0, ref, in: f) }
        addUnknownWrapper(unknownWrapperAttributes(named), name: ref.name, at: ref.loc, in: f)
        let dispatched = dispatchThroughRequirements(targets, at: ref.loc, nameBased: true)
        for e in dispatched.effects {
            addIntrinsic(f, e, Witness(site: site, via: nil, leaf: ref.display, origin: dispatched.origin))
        }
        targets = dispatched.targets
        if ref.name == "subscript" { targets += callbackTargets(.hashing, from: f) }
        addPointerUse(ref, in: f)
        addEdge(f, site, targets)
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
                addIntrinsic(
                    f, "mutableGlobal",
                    Witness(site: s, via: nil, leaf: "mutable global '\(name)'", access: true))
            }
        }
        for (q, name, l) in f.memberRefs {
            let owner = q == "Self" ? (f.typeName ?? q) : q
            if facts.staticVars[owner]?.contains(name) == true {
                let s = CallSite(
                    loc: l, kind: .member, qualifier: q, name: name, labels: nil, display: "\(q).\(name)")
                addIntrinsic(
                    f, "mutableGlobal",
                    Witness(site: s, via: nil, leaf: "mutable static '\(q).\(name)'", access: true))
            }
        }
    }

    // MARK: fixpoint

    /// Jacobi rounds, so the first witness found is a shortest path.
    private func solve() {
        let all = facts.funcs + indexState.closureNodes
        for f in all {
            for (name, w) in intrinsic[f.id] ?? [] {
                let e = containsUnsafe(of: f) && name == "unsafe" ? Solver.containedUnsafe : name
                record(e, w, for: f)
            }
        }
        var changed = true
        while changed {
            changed = false
            let snapshot = eff
            for f in all { changed = propagate(into: f, from: snapshot) || changed }
        }
    }

    /// Adds an effect to `f` with its first (shortest) witness; false when `f` has it already.
    @discardableResult
    private func record(_ e: EffectName, _ w: Witness, for f: FuncInfo) -> Bool {
        guard eff[f.id, default: []].insert(e).inserted else { return false }
        wit[f.id, default: [:]][e] = w
        if e == Solver.ownState, wit[f.id]?[Solver.sharedState] == nil {
            wit[f.id, default: [:]][Solver.sharedState] = w
        }
        return true
    }

    /// The effect `e` of the callee `g` as the caller `f` has it; nil when it ends at the call.
    private func passed(_ e: EffectName, from g: FuncInfo, to f: FuncInfo, at site: CallSite) -> EffectName? {
        if e == Solver.ownState { return ownStateSeen(by: f, at: site) }
        let crosses = e == Solver.containedUnsafe && (g.package == nil || g.package != f.package)
        return crosses ? Solver.hiddenUnsafe : e
    }

    private func propagate(into f: FuncInfo, from snapshot: [Int: Set<EffectName>]) -> Bool {
        var changed = false
        for (site, targets) in edges[f.id] ?? [] {
            for g in targets {
                let seen = g.declared ?? snapshot[g.id] ?? []
                for e in seen.sorted() {
                    guard let name = passed(e, from: g, to: f, at: site) else { continue }
                    let w = Witness(site: site, via: g, leaf: g.qualifiedName)
                    changed = record(name, w, for: f) || changed
                }
            }
        }
        return changed
    }

    // MARK: report

    func chain(_ f: FuncInfo, _ e: EffectName) -> [String] {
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
    func requirements(for f: FuncInfo) -> [FuncInfo] {
        guard let t = f.typePath, !f.kind.isRequirement else { return [] }
        let isProperty = [.getter, .setter, .observer].contains(f.kind)
        guard isProperty || f.kind == .function || f.kind == .initializer else { return [] }
        let protos = directConformances(of: t)
        return ((isProperty ? props[f.name] : byName[f.name]) ?? []).filter {
            $0.kind.isRequirement && $0.declared != nil && protos.contains($0.typeName ?? "")
                && $0.labels == f.labels
        }
    }

    func violations(of f: FuncInfo, inferred: [EffectName]) -> [(Violation, Diagnostic)] {
        // An unchecked body is an assumption the user owns (`unchecked:`): its body is not judged.
        if f.unchecked != nil || f.isDependency { return [] }
        var bounds: [(label: String, set: Set<EffectName>)] = []
        if let d = f.declared { bounds.append((f.pureByConfig ? "pure by config" : "declared", d)) }
        bounds += requirements(for: f).map { r in
            (label: "required by \(r.typeName ?? "?").\(r.name)", set: r.declared ?? [])
        }
        bounds += assumedBounds[f.id] ?? []
        if isTextConversion(f) { bounds.append((TextConversions.assumptionName, [])) }
        var out: [(Violation, Diagnostic)] = []
        for (label, set) in bounds {
            for e in inferred where !model.allows(set, e) {
                guard let w = wit[f.id]?[e] else { continue }
                out.append(violation(f, e, w, label: label, set: set))
            }
        }
        return out
    }

    /// The violation, and its diagnostic (wording and notes per diagnostic group).
    private func violation(
        _ f: FuncInfo, _ e: EffectName, _ w: Witness, label: String, set: Set<EffectName>
    ) -> (Violation, Diagnostic) {
        let ch = chain(f, e)
        let base = set.isEmpty ? "@Pure" : annotationText(set)
        let own = label == "pure by config" ? "@Pure (default_pure)" : base
        let via = label == "declared" || label == "pure by config" ? "" : " (via \(label))"
        let declared = own + via
        // chain[1] is the first callee; a callee that is itself annotated carries a marker to strip.
        let first = ch.count > 1 ? ch[1] : ch[0]
        let marker = " (declared)"
        let callee = first.hasSuffix(marker) ? String(first.dropLast(marker.count)) : first
        let path = Diagnostic.Note(loc: w.site.loc, message: "effect path: " + ch.joined(separator: " -> "))
        let msg: String
        let group: DiagnosticGroup
        var notes = [path]
        if e == "unknown" {
            let origin = unknownOrigin(f, e)
            if origin.callee {
                group = .unknownCallee
                let what = "call to unknown function '\(origin.leaf)' is assumed to perform '.unknown'"
                msg = "\(what), but '\(f.qualifiedName)' is declared \(declared)"
                let hint = "add '\(origin.leaf)' to the catalog in .sanctuary.yml if it has no effects"
                notes.append(.init(loc: w.site.loc, message: hint))
            } else {
                group = .unknownEffect
                let reach = "reaches '.unknown' through '\(origin.leaf)' (\(origin.origin))"
                msg = "'\(f.qualifiedName)' is declared \(declared) but \(reach)"
            }
        } else if w.access, w.via == nil {
            group = .undeclaredEffect
            msg =
                "access to '\(w.site.display)' performs effect '.\(e)', "
                + "but '\(f.qualifiedName)' is declared \(declared)"
        } else {
            group = .undeclaredEffect
            let what = "call to '\(callee)' performs effect '.\(e)'"
            msg = "\(what), but '\(f.qualifiedName)' is declared \(declared)"
        }
        notes += TextConversions.notes(for: label, at: f.loc) + assumptionNotes(f, e)
        let v = Violation(effect: e, loc: w.site.loc, chain: ch, message: msg)
        return (v, Diagnostic(loc: w.site.loc, severity: .error, message: msg, group: group, notes: notes))
    }

    /// Where `.unknown` of `f` comes from: whether the root is an unknown callee, its leaf, and the origin text.
    /// Walks `via` links the way `chain` does, and stops at a declared callee, whose declaration is the origin.
    func unknownOrigin(_ f: FuncInfo, _ e: EffectName) -> (callee: Bool, leaf: String, origin: String) {
        var cur = f
        var seen: Set<Int> = [f.id]
        while let w = wit[cur.id]?[e] {
            guard let g = w.via else {
                return (w.unknown, w.leaf, w.origin ?? "unmodelled construct")
            }
            if g.declared != nil { return (false, g.qualifiedName, "declared with .unknown") }
            if !seen.insert(g.id).inserted { break }
            cur = g
        }
        return (false, f.qualifiedName, "unmodelled construct")
    }

    func annotationText(_ set: Set<EffectName>) -> String {
        "@Effects(" + set.sorted().map { "." + $0 }.joined(separator: ", ") + ")"
    }
}
