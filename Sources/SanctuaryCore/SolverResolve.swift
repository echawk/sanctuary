/// Name-based resolution of call sites and property accesses to call-graph nodes. No type facts exist
/// yet, so every candidate with a matching name and labels is a target (a union, never a guess).
extension Solver {
    /// What a call resolves to. `origin` says why `.unknown` is among the effects when the callee is not
    /// unknown (protocol dispatch).
    struct Resolution {
        var targets: [FuncInfo]
        var effects: [EffectName]
        var unknown: Bool
        var origin: String?

        init(_ targets: [FuncInfo], _ effects: [EffectName], _ unknown: Bool, _ origin: String?) {
            self.targets = targets
            self.effects = effects
            self.unknown = unknown
            self.origin = origin
        }
    }

    /// Source targets, intrinsic effects from the catalog, whether the callee is unknown, and the origin of
    /// any `.unknown` that is not an unknown callee.
    func resolve(_ site: CallSite, in f: FuncInfo) -> Resolution {
        if site.alwaysPure { return Resolution([], [], false, nil) }
        if let k = site.callback { return Resolution(callbackTargets(k, from: f), [], false, nil) }
        if site.labels != nil, callsClosureValue(site, in: f) { return Resolution([], [], false, nil) }
        if site.sourceOnly {
            let cands = (byName[site.name] ?? []).filter {
                $0.kind == .function && $0.accepts(site.labels ?? [])
            }
            return Resolution(cands, [], false, nil)
        }
        if site.kind == .op {
            // Operators are pure unless the source declares one; unknown ones are never `.unknown`.
            let cands = (byName[site.name] ?? []).filter {
                $0.kind == .function && $0.accepts(site.labels ?? [])
            }
            return Resolution(cands + callbackTargets(named: site.name, labels: nil, from: f), [], false, nil)
        }
        let isTypeCall = site.kind == .bare && site.name.first?.isUppercase == true
        var (targets, matched) = candidates(site, in: f, isTypeCall: isTypeCall)

        // Calls through protocol requirements: see ProtocolDispatch.swift.
        let dispatched = dispatchThroughRequirements(targets, at: site.loc, nameBased: true)
        targets = dispatched.targets
        targets += callbackTargets(
            named: site.name, labels: site.labels, from: f, decodes: site.decodes, qualifier: site.qualifier)
        var effects = dispatched.effects
        let hit = catalogHit(site, isTypeCall: isTypeCall)
        if let hit, !(site.kind == .bare && matched && !isTypeCall) { effects.append(contentsOf: hit) }
        let known = matched || hit != nil || !effects.isEmpty
        if known || site.isReference { return Resolution(targets, effects, false, dispatched.origin) }
        // `x(...)` on a value that has a `callAsFunction` runs it; the value may as well be a closure, so the call
        // stays unknown too.
        targets += (byName["callAsFunction"] ?? []).filter {
            $0.kind == .function && $0.accepts(site.labels ?? [])
        }
        effects.append("unknown")
        return Resolution(targets, effects, true, nil)
    }

    private func catalogHit(_ site: CallSite, isTypeCall: Bool) -> [EffectName]? {
        if isTypeCall {
            return Catalog.lookup(
                qualifier: site.name, bare: false, name: "init", labels: site.labels, extra: extra,
                hit: noteAssumption)
        }
        return Catalog.lookup(
            qualifier: site.qualifier, bare: site.kind == .bare, name: site.name,
            labels: site.labels ?? site.refLabels,
            extra: extra, hit: noteAssumption)
    }

    private func candidates(
        _ site: CallSite, in f: FuncInfo, isTypeCall: Bool
    ) -> (targets: [FuncInfo], matched: Bool) {
        guard let labels = site.labels else {
            // Plain reference to a name that is also a method: that is a function value, not a call.
            if site.valueRef {
                let refs = valueRefTargets(site, in: f)
                if !refs.isEmpty { return (refs, true) }
            }
            let known = site.kind == .member && !(byName[site.name] ?? []).isEmpty
            return ([], known || (site.kind == .member && props[site.name] != nil))
        }
        if isTypeCall || site.name == "init" {
            // `self.init(...)` and `Self.init(...)` delegate to an initialiser of the enclosing type.
            var tname = isTypeCall ? site.name : (site.qualifier ?? "")
            if !isTypeCall, tname == "self" || tname == "Self", let own = f.typeName { tname = own }
            let inits = (byName["init"] ?? []).filter { $0.typeName == tname && $0.accepts(labels) }
            // Memberwise initialisation runs the stored-property initialisers and nothing else.
            let targets = inits.isEmpty ? (implicit[tname] ?? []) : inits
            return (targets, facts.typeNames.contains(tname))
        }
        // `Outer.Inner(...)` constructs a nested type: a member call named like a source type runs its initialiser.
        if site.kind == .member, site.name.first?.isUppercase == true, facts.typeNames.contains(site.name) {
            let inits = (byName["init"] ?? []).filter { $0.typeName == site.name && $0.accepts(labels) }
            let built = inits.isEmpty ? (implicit[site.name] ?? []) : inits
            return (built + methodCandidates(site, labels: labels, in: f), true)
        }
        let cands = methodCandidates(site, labels: labels, in: f)
        return (cands, !cands.isEmpty || facts.enumCases.contains(site.name))
    }

    private func methodCandidates(_ site: CallSite, labels: [String], in f: FuncInfo) -> [FuncInfo] {
        var cands = (byName[site.name] ?? []).filter { $0.kind != .initializer && $0.accepts(labels) }
        // `.name(...)` has no receiver: the contextual type's static members and enum cases are the candidates.
        if site.implicitMember { cands = cands.filter(\.isStatic) }
        if site.kind == .bare {
            let local = cands.filter { $0.typeName == nil || $0.typeName == f.typeName }
            if !local.isEmpty { cands = local }
        } else if let q = site.qualifier, facts.typeNames.contains(q) {
            let own = cands.filter { $0.typeName == q }
            if !own.isEmpty { cands = own }
        }
        // An annotated requirement bounds its conformances, so it stands for all of them. An unannotated
        // one is resolved from the conformances (or `.io`), so they stay candidates.
        if let req = cands.first(where: { $0.kind == .requirement && $0.declared != nil }) {
            let proto = req.typeName ?? ""
            cands = cands.filter {
                $0.kind == .requirement
                    || !($0.typePath.map { directConformances(of: $0).contains(proto) } ?? false)
            }
        }
        return cands
    }

    /// Accessor nodes a read or write of `ref` may run.
    func resolveProperty(_ ref: PropRef, in f: FuncInfo) -> [FuncInfo] {
        let wrapped = wrapperAccessors(for: ref, in: f)
        guard var cands = props[ref.name] else { return wrapped }
        if ref.bare, f.locals.contains(ref.name) { return [] }  // a local shadows the property
        cands = cands.filter { runs($0, for: ref.access) }
        if let labels = ref.labels { cands = cands.filter { $0.accepts(labels) } }
        cands = narrowed(cands, ref, in: f)
        // Swift runs no observers for writes to a property from its own type's initialiser.
        if f.kind == .initializer, ref.bare || ref.qualifier == "self" {
            cands = cands.filter { !($0.kind == .observer && $0.typeName == f.typeName) }
        }
        return cands + wrapped
    }

    func runs(_ node: FuncInfo, for access: Access) -> Bool {
        let onRead = node.kind == .getter || (node.kind == .propertyInit && node.runsOnRead)
        let onWrite = node.kind == .setter || node.kind == .observer
        switch access {
        case .read: return onRead
        case .write: return onWrite
        case .readWrite: return onRead || onWrite
        }
    }

    private func narrowed(_ cands: [FuncInfo], _ ref: PropRef, in f: FuncInfo) -> [FuncInfo] {
        if ref.bare { return cands.filter { $0.typeName == nil || $0.typeName == f.typeName } }
        guard let q = ref.qualifier else { return cands }
        if q == "self" || q == "Self" {
            return f.typeName.map { t in cands.filter { $0.typeName == t } } ?? cands
        }
        if facts.typeNames.contains(q) { return cands.filter { $0.typeName == q } }
        return cands
    }
}
