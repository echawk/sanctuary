/// `assume:` entries for symbols whose source the analysis has. The entry's key is the same spelling the
/// catalog uses (`Catalog.lookupProject`): `Module.Type.member(sig)`, with leading components and the signature
/// optional, a USR, or `Prefix*`. Three kinds of symbol, each with its own meaning:
///
/// 1. A dependency Swift function, initialiser or requirement: the entry replaces inference. The node is given
///    the entry's effects as if it were annotated, so callers see exactly those, and its body is not judged.
/// 2. A stored closure property or variable that is called (`allocator.reallocate(...)`, `LoggingSystem.factory(...)`):
///    the entry is the effect of calling it, keyed by the property.
/// 3. A protocol requirement, project or dependency or the standard library's: the entry is the bound, as if the
///    requirement were annotated. A call through it has exactly the entry's effects, and project conformances are
///    checked against it (a violation names the entry).
///
/// Every key that answered a lookup is recorded in `usedAssumptions`, so `sanctuary assumptions` can warn about
/// entries that matched nothing.
extension Solver {
    func noteAssumption(_ key: String) { usedAssumptions.insert(key) }

    /// The entry for `key`, an `extra` key that answered a lookup, when it is an `assume:` entry.
    func assumeEntry(_ key: String) -> Config.AssumeEntry? {
        config.assume.first { $0.symbol == key }
    }

    /// The qualified name of a symbol: an external one from the occurrences, or a source one named here.
    func symbolName(_ usr: String) -> QualifiedName? {
        indexState.names[usr] ?? indexState.sourceNames[usr]
    }

    /// The `assume:` entry that stands for the symbol (its key and effects), recorded as used.
    func assumedExternal(_ q: QualifiedName, usr: String) -> (key: String, effects: [EffectName])? {
        var key: String?
        guard let effects = Catalog.lookupProject(q, extra: extra, usr: usr, hit: { key = $0 }),
            let k = key, assumeEntry(k) != nil
        else { return nil }
        noteAssumption(k)
        return (k, effects)
    }

    /// A call of a stored closure (a property, global or static): an `assume:` entry keyed by the property says
    /// what calling it does. True when one did, so the call is not an unknown callee.
    func assumeStoredClosureCall(_ site: CallSite, _ occs: [IndexOcc], owner: FuncInfo) -> Bool {
        guard
            let prop = occs.first(where: {
                $0.isStorageLike && !$0.isLocal && $0.kind != .parameter && $0.roles.contains(.read)
            }),
            let q = symbolName(prop.usr), let a = assumedExternal(q, usr: prop.usr)
        else { return false }
        for e in a.effects {
            addIntrinsic(
                owner, e, Witness(site: site, via: nil, leaf: site.display, usr: prop.usr, assumed: a.key))
        }
        return true
    }

    /// The declaration spelled from its syntax: `Type.name(label:)`, for nodes the index has no USR for.
    private func syntacticName(_ f: FuncInfo) -> QualifiedName {
        let sig = "(" + f.params.map { $0.label == "_" ? "_:" : "\($0.label):" }.joined() + ")"
        return QualifiedName(components: (f.typeName.map { [$0] } ?? []) + [f.name], signature: sig)
    }

    /// Names, with one demangler run, the source symbols an `assume:` entry may be keyed by: dependency
    /// functions and requirements, stored properties that the analysed code calls like functions, and the
    /// standard library's requirements that project types implement. Skipped without `assume:` entries.
    func nameSourceSymbols(_ ix: IndexData) {
        guard !config.assume.isEmpty else { return }
        var wanted: [String: String] = [:]
        for (usr, nodes) in indexState.usrNodes
        where nodes.contains(where: { $0.isDependency || $0.kind == .requirement }) {
            if let n = ix.names[usr] { wanted[usr] = n }
        }
        for (base, impls) in ix.overriders where ix.definitions[base] == nil && indexState.names[base] == nil
        {
            if let n = impls.sorted().compactMap({ ix.names[$0] }).first { wanted[base] = n }
        }
        for f in facts.funcs where f.hasBody && isIndexed(f) {
            for site in f.calls where site.labels != nil && site.kind != .op {
                guard let at = site.nameLoc else { continue }
                for o in ix.occurrences[LocKey(at)] ?? []
                where o.isStorageLike && !o.isLocal && o.roles.contains(.read) && o.name != "" {
                    wanted[o.usr] = o.name
                }
            }
        }
        wanted = wanted.filter { indexState.names[$0.key] == nil }
        indexState.sourceNames = QualifiedNames.resolve(wanted, scratch: ix.scratch, cModules: ix.cModules)
    }

    /// Kinds 1 and 3 for nodes: gives the matching functions and requirements their entry's effects as a bound,
    /// and registers the bound on project conformances of a requirement that the sources do not declare.
    func applyAssumptions(_ ix: IndexData?) {
        guard !config.assume.isEmpty else { return }
        var usrsOf: [Int: [String]] = [:]
        for (usr, nodes) in indexState.usrNodes { for n in nodes { usrsOf[n.id, default: []].append(usr) } }
        for f in facts.funcs where f.kind == .function || f.kind == .initializer || f.kind == .requirement {
            // A project function has its annotation, `unchecked:` or `default_pure`; only dependencies are assumed.
            guard f.isDependency || f.kind == .requirement else { continue }
            var names: [(QualifiedName, String)] = (usrsOf[f.id] ?? []).compactMap { u in
                indexState.sourceNames[u].map { ($0, u) }
            }
            names.append((syntacticName(f), ""))
            guard let a = names.lazy.compactMap({ self.assumedExternal($0.0, usr: $0.1) }).first else {
                continue
            }
            f.declared = Set(a.effects)
            assumedNodes[f.id] = a.key
            // The project's conformances of a dependency requirement are checked against the bound; its own
            // requirements' are found by name (`requirements(for:)`).
            guard f.kind == .requirement, f.isDependency, let ix else { continue }
            let impls = (usrsOf[f.id] ?? []).flatMap { ix.overriders[$0] ?? [] }
            addBounds(a, to: impls)
        }
        guard let ix else { return }
        for (base, impls) in ix.overriders where ix.definitions[base] == nil {
            guard let q = symbolName(base), let a = assumedExternal(q, usr: base) else { continue }
            addBounds(a, to: Array(impls))
        }
    }

    /// Registers the bound `a` on the project nodes of the implementing symbols `impls`.
    private func addBounds(_ a: (key: String, effects: [EffectName]), to impls: [String]) {
        for u in impls {
            for n in indexState.usrNodes[u] ?? [] where !n.isDependency {
                assumedBounds[n.id, default: []].append(("required by assumed '\(a.key)'", Set(a.effects)))
            }
        }
    }
}

extension Catalog {
    /// Only the project's own entries (`extra`: `assume:` and `catalog:`), under the same keys as `lookup`: the
    /// spellings a user can write for a symbol the sources define (dependency functions, stored closures).
    /// The built-in catalog and the pure-owner rule are not consulted.
    static func lookupProject(
        _ q: QualifiedName, extra: [String: [EffectName]], usr: String, hit: @escaping (String) -> Void
    ) -> [EffectName]? {
        if let v = extra[usr] {
            hit(usr)
            return v
        }
        guard !q.components.isEmpty, !extra.isEmpty else { return nil }
        let k = keys(for: q, extra: extra)
        for key in k.exact + k.wild {
            if let v = extra[key] {
                hit(key)
                return v
            }
        }
        return prefixAssumption(q.components.joined(separator: "."), extra: extra, hit: hit)
    }

}
