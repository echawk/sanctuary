/// Closure and function values. A closure literal's body, and a reference to a function, is charged to the
/// function where it is written (the walk descends into closures; a reference is an edge). A call of such a
/// value therefore adds nothing: its effects are already counted at its origin, which is exactly "the effects
/// of whatever was passed". Values of unknown origin (a stored property, a local bound to a call result, a
/// parameter that is not declared with a function type) stay unknown callees.
extension Solver {
    /// Whether `site` calls a parameter declared with a function type, or a local bound to a closure
    /// literal or a function reference, of `f` or of a function that encloses it.
    func callsClosureValue(_ site: CallSite, in f: FuncInfo) -> Bool {
        guard site.kind == .bare, site.labels != nil else { return false }
        var cur: FuncInfo? = f
        while let c = cur {
            if c.closureParams.contains(site.name) || c.localClosures.contains(site.name) { return true }
            if let alias = c.aliasParams[site.name], facts.funcAliases.contains(alias) { return true }
            if let ref = c.localFuncRefs[site.name], referencesFunction(ref.name, ref.qualifier, labels: nil)
            {
                return true
            }
            if c.locals.contains(site.name) { return false }  // an unrelated local of that name shadows
            cur = c.parent
        }
        return false
    }

    /// Whether a function value named `name` is one the analysis can see: source function, initialiser
    /// or a cataloged API.
    func referencesFunction(_ name: String, _ qualifier: String?, labels: [String]?) -> Bool {
        if (byName[name] ?? []).contains(where: { $0.kind != .requirement || $0.declared != nil }) {
            return true
        }
        if name == "init", let q = qualifier, facts.typeNames.contains(q) { return true }
        if name.first?.isUppercase == true, facts.typeNames.contains(name) { return true }
        return Catalog.lookup(
            qualifier: qualifier, bare: qualifier == nil, name: name, labels: labels, extra: extra) != nil
    }

    /// The source functions a reference to `site.name` used as a value may run.
    func valueRefTargets(_ site: CallSite, in f: FuncInfo) -> [FuncInfo] {
        if site.kind == .bare, f.locals.contains(site.name) { return [] }
        if site.name == "init" {
            guard let t = site.qualifier else { return [] }
            let inits = (byName["init"] ?? []).filter { $0.typeName == t }
            return inits.isEmpty ? (implicit[t] ?? []) : inits
        }
        var cands = (byName[site.name] ?? []).filter { $0.kind == .function || $0.kind == .requirement }
        if let l = site.refLabels { cands = cands.filter { $0.labels == l } }
        if site.kind == .bare {
            let local = cands.filter { $0.typeName == nil || $0.typeName == f.typeName }
            if !local.isEmpty { cands = local }
        } else if let q = site.qualifier {
            let owner = (q == "self" || q == "Self") ? f.typeName : q
            if let owner, facts.typeNames.contains(owner) {
                let own = cands.filter { $0.typeName == owner }
                if !own.isEmpty { cands = own }
            }
        }
        return cands
    }
}
