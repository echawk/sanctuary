import IndexStoreDB

/// What the index mode computed, kept on the solver.
struct IndexState {
    /// Source files that appear in the index store; their functions are resolved by USR.
    var files: Set<String> = []
    /// Definition USR -> call-graph nodes defined there.
    var usrNodes: [String: [FuncInfo]] = [:]
    /// Property or subscript USR -> its accessor and initialiser nodes.
    var ownerNodes: [String: [FuncInfo]] = [:]
    /// USRs of mutable global and static stored properties declared in the sources.
    var mutableVars: Set<String> = []
    var names: [String: QualifiedName] = [:]
    var functionsIndexed = 0
    var occurrencesUnattributed = 0
    /// External-looking USRs that are members of source types: the compiler synthesised them
    /// (`rawValue`, `allCases`, memberwise and Codable members).
    var synthesized: Set<String> = []
}

/// Type-resolved call resolution. Every call and reference occurrence inside a body is attributed to its
/// container by the index (`calledBy` or `containedBy`), then resolved by USR: source callees become
/// nodes (with overriders and conformances), others are looked up in the catalog by qualified name.
extension Solver {
    private enum Use {
        case call
        case property(Access)
    }

    func collectIndexed(_ ix: IndexData) {
        prepareIndex(ix)
        var containers: [String: [FuncInfo]] = indexState.usrNodes
        for (usr, nodes) in indexState.ownerNodes {
            containers[usr, default: []] += nodes.filter { $0.kind == .propertyInit }
        }
        let keys = ix.occurrences.keys.sorted {
            ($0.file, $0.line, $0.column) < ($1.file, $1.line, $1.column)
        }
        nameExternalSymbols(ix, keys)
        for key in keys {
            let occs = ix.occurrences[key] ?? []
            let hasStorageUse = occs.contains { $0.isStorage && !$0.roles.isDisjoint(with: [.read, .write]) }
            for o in occs {
                guard let use = classify(o, hasStorageUse: hasStorageUse) else { continue }
                guard let fs = containers[container(of: o) ?? ""], !fs.isEmpty else {
                    indexState.occurrencesUnattributed += 1
                    continue
                }
                for f in fs where f.hasBody { add(o, use, at: key, in: f, ix) }
            }
        }
        for f in facts.funcs where f.hasBody && indexState.files.contains(f.loc.file) {
            indexState.functionsIndexed += 1
            addConstructionEdge(f)
            collectFunctionValueCalls(f, ix)
        }
    }

    /// The declaration an occurrence sits in, as the index records it.
    private func container(of o: IndexOcc) -> String? {
        let rel =
            o.relations.first { $0.roles.contains(.calledBy) }
            ?? o.relations.first { $0.roles.contains(.containedBy) }
        return rel?.usr
    }

    /// Readable names for the symbols the sources do not define; members the compiler synthesised for
    /// source types (`rawValue`, `allCases`, memberwise and Codable members) are set aside as pure.
    private func nameExternalSymbols(_ ix: IndexData, _ keys: [LocKey]) {
        var external: [String: String] = [:]
        for key in keys {
            for o in ix.occurrences[key] ?? [] where o.name != "" && !o.isDefinition {
                if indexState.usrNodes[o.usr] == nil, ix.definitions[o.usr] == nil {
                    external[o.usr] = o.name
                }
            }
        }
        let typeUSRs = ix.definitions.keys.filter { ix.typeKinds.contains($0) }
        indexState.synthesized = Set(
            external.keys.filter { u in typeUSRs.contains { u != $0 && u.hasPrefix($0) } })
        for u in indexState.synthesized { external[u] = nil }
        indexState.names = QualifiedNames.resolve(external, scratch: ix.scratch)
    }

    // MARK: preparation

    private func prepareIndex(_ ix: IndexData) {
        indexState.files = Set(ix.occurrences.keys.map(\.file))
        for f in facts.funcs where indexState.files.contains(f.loc.file) {
            for o in ix.occurrences[LocKey(f.defLoc ?? f.loc)] ?? []
            where o.isDefinition || o.roles.contains(.declaration) {
                if defines(f, o) { indexState.usrNodes[o.usr, default: []].append(f) }
            }
            if let owner = f.ownerLoc {
                for o in ix.occurrences[LocKey(owner)] ?? [] where o.isDefinition && o.isStorageLike {
                    indexState.ownerNodes[o.usr, default: []].append(f)
                }
            }
        }
        for l in facts.mutableVarLocs {
            for o in ix.occurrences[LocKey(l)] ?? [] where o.isDefinition && o.isStorage {
                indexState.mutableVars.insert(o.usr)
            }
        }
    }

    /// Whether the definition occurrence `o` at the node's location is that node.
    private func defines(_ f: FuncInfo, _ o: IndexOcc) -> Bool {
        switch f.kind {
        case .function, .requirement: return o.isCallable && o.kind != .constructor && o.kind != .destructor
        case .initializer: return o.kind == .constructor
        case .deinitializer: return o.kind == .destructor
        case .getter: return o.subKind == .accessorGetter
        case .setter: return o.subKind == .accessorSetter
        case .observer: return o.subKind == .swiftAccessorWillSet || o.subKind == .swiftAccessorDidSet
        case .propertyInit: return o.isStorageLike
        }
    }

    private func classify(_ o: IndexOcc, hasStorageUse: Bool) -> Use? {
        if o.isDefinition || o.roles.contains(.declaration) { return nil }
        if o.isAccessor { return hasStorageUse || !o.roles.contains(.call) ? nil : .property(.read) }
        if o.isCallable { return o.roles.isDisjoint(with: [.call, .reference]) ? nil : .call }
        if o.isStorageLike, !o.isLocal {
            let w = o.roles.contains(.write)
            let r = o.roles.contains(.read)
            if w || r { return .property(w && r ? .readWrite : (w ? .write : .read)) }
            return o.roles.contains(.reference) ? .property(.read) : nil
        }
        return nil
    }

    // MARK: edges

    private func add(_ o: IndexOcc, _ use: Use, at key: LocKey, in f: FuncInfo, _ ix: IndexData) {
        let loc = SourceLoc(file: key.file, line: key.line, column: key.column)
        let q = indexState.names[o.usr]
        let display = q?.text ?? o.name
        let site = CallSite(
            loc: loc, kind: .member, qualifier: nil, name: o.name, labels: nil, display: display)
        if indexState.mutableVars.contains(o.usr) {
            addIntrinsic(
                f, "mutableGlobal", Witness(site: site, via: nil, leaf: "mutable global '\(o.name)'"))
        }
        var (targets, effects) = dispatch(nodes(for: o, use, in: f, ix))
        if o.kind == .constructor, ix.definitions[o.usr] != nil, targets.isEmpty,
            let t = ix.parentOf[o.usr].flatMap({ ix.names[$0] })
        {
            targets = implicit[t] ?? []
        }
        var unknown = false
        let isSource = ix.definitions[o.usr] != nil || indexState.synthesized.contains(o.usr)
        if !isSource {
            let qn = q ?? QualifiedName(components: [QualifiedNames.baseName(of: o.name)], signature: "")
            if let hit = Catalog.lookup(qualified: qn, extra: extra, usr: o.usr) {
                effects += hit
            } else if targets.isEmpty, effects.isEmpty {
                effects.append("io")
                unknown = true
                unknownCounts[display, default: 0] += 1
            }
        }
        for e in effects {
            addIntrinsic(f, e, Witness(site: site, via: nil, leaf: display, unknown: unknown && e == "io"))
        }
        addEdge(f, site, targets)
    }

    /// Protocol requirements among the candidate nodes. An unannotated requirement stands for its
    /// implementations, and with none known it is dispatch to unknown code (`.io`). An annotated one
    /// bounds every implementation, which is checked against it separately.
    private func dispatch(_ nodes: [FuncInfo]) -> (targets: [FuncInfo], effects: [EffectName]) {
        let reqs = nodes.filter { $0.kind == .requirement }
        if reqs.isEmpty { return (nodes, []) }
        let annotated = reqs.filter { $0.declared != nil }
        let targets = annotated.isEmpty ? nodes.filter { $0.kind != .requirement } : annotated
        return (targets, targets.isEmpty ? ["io"] : [])
    }

    /// Source nodes a callee may run: the symbol's own and those of everything that overrides it or
    /// implements it. Initialisers are not dispatched dynamically.
    private func nodes(for o: IndexOcc, _ use: Use, in f: FuncInfo, _ ix: IndexData) -> [FuncInfo] {
        let family = o.kind == .constructor ? [o.usr] : ix.withOverriders(o.usr)
        var seen: Set<Int> = []
        var out: [FuncInfo] = []
        func take(_ list: [FuncInfo]) {
            for n in list where seen.insert(n.id).inserted { out.append(n) }
        }
        switch use {
        case .call:
            for u in family { take(indexState.usrNodes[u] ?? []) }
        case .property(let access):
            for u in family {
                take((indexState.ownerNodes[u] ?? []).filter { runs($0, for: access) })
            }
            // Swift runs no observers for writes to a property from its own type's initialiser.
            if f.kind == .initializer {
                out.removeAll { $0.kind == .observer && $0.typeName == f.typeName }
            }
        }
        return out
    }

    /// `f()` where `f` is a stored closure, parameter or local function value: no callee is known.
    private func collectFunctionValueCalls(_ f: FuncInfo, _ ix: IndexData) {
        // The index has no symbols for local functions: their bodies are attributed to the enclosing
        // declaration, which is therefore where their unknown calls belong.
        var owner = f
        var local: Set<String> = []
        var cur: FuncInfo? = f
        while let c = cur {
            local.formUnion(c.localFuncs)
            if let p = c.parent { owner = p }
            cur = c.parent
        }
        for site in f.calls where site.labels != nil && site.kind != .op {
            guard let at = site.nameLoc else { continue }
            if site.kind == .bare, local.contains(site.name) { continue }
            let occs = ix.occurrences[LocKey(at)] ?? []
            let resolved = occs.contains {
                ($0.isCallable && $0.roles.contains(.call)) || $0.kind == .enumConstant || $0.isTypeLike
            }
            if resolved { continue }
            // No callee was recorded (the index omits calls of closure parameters), or the callee is a
            // variable: a function value whose body is not known.
            let valueCall =
                occs.isEmpty
                || occs.contains { ($0.kind == .parameter || $0.isStorageLike) && $0.roles.contains(.read) }
            guard valueCall else { continue }
            unknownCounts[site.display, default: 0] += 1
            addIntrinsic(owner, "io", Witness(site: site, via: nil, leaf: site.display, unknown: true))
        }
    }
}

extension IndexOcc {
    /// Variables, properties and subscripts.
    var isStorageLike: Bool { (isStorage || subKind == .swiftSubscript) && !isAccessor }

    var isTypeLike: Bool {
        switch kind {
        case .struct, .class, .enum, .protocol, .typealias, .union, .macro: return true
        default: return false
        }
    }
}

extension LocKey {
    init(_ l: SourceLoc) { self.init(file: l.file, line: l.line, column: l.column) }
}
