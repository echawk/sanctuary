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
    /// Nodes whose definition the index recorded.
    var matched: Set<Int> = []
    /// `#if` clauses with no occurrence in the store: branches the compiler did not build.
    var inactive: [String: [SourceRegion]] = [:]
    /// Nodes the index has no definition for, by qualified name: the twin in another `#if` branch of a node
    /// a call resolved to.
    var twins: [String: [FuncInfo]] = [:]
    /// Property USR -> the property wrappers on its declaration.
    var wrappedUSRs: [String: [WrappedProp]] = [:]
    /// Where `$name` is written: the index records those as the wrapped property.
    var projectedLocs: Set<LocKey> = []
    /// External-looking USRs that are members of source types: the compiler synthesised them
    /// (`rawValue`, `allCases`, memberwise and Codable members).
    var synthesized: Set<String> = []
    /// Qualified names of source symbols an `assume:` entry may be keyed by (AssumeSymbols.swift).
    var sourceNames: [String: QualifiedName] = [:]
    /// Stored closure properties (StoredClosures.swift): the value nodes, by the source region that holds them,
    /// and what each property called as a function may hold (nil nodes: unknown).
    var closureRegions: [String: [(region: SourceRegion, node: FuncInfo)]] = [:]
    var closureNodes: [FuncInfo] = []
    var storedClosure: [String: StoredResult] = [:]
    var storedDecl: [String: StoredProp] = [:]
    var refsByUSR: [String: [(key: LocKey, occ: IndexOcc)]] = [:]
    var constructorRefs: [(key: LocKey, occ: IndexOcc)] = []
    var paramAt: [LocKey: (node: FuncInfo, index: Int)] = [:]
    var implementations: Set<String> = []
    var nodeUSRs: [Int: [String]] = [:]
    var referencesIndexed = false
    var regionsInProgress: Set<String> = []
    /// Closure literals by `file:line:column` of their start, with the call that takes each as an argument.
    var literalArguments: [String: [(site: CallSite, index: Int)]]?
    var callSiteAt: [LocKey: (site: CallSite, node: FuncInfo)]?
    var callsByFile: [String: [(site: CallSite, node: FuncInfo)]]?
    var identsByFile: [String: [(name: String, loc: SourceLoc, node: FuncInfo)]]?
}

struct StoredResult {
    var nodes: [FuncInfo]?
}

/// What a resolved external callee is: unknown, or where its `.unknown` comes from, and its USR.
struct Callee {
    var unknown: Bool
    var origin: String?
    var usr: String
    var assumed: String?
}

/// What a call resolved to so far: the source nodes it runs, its own effects and what the callee is.
struct ExternalState {
    var targets: [FuncInfo]
    var effects: [EffectName]
    var callee: Callee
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
        nameSourceSymbols(ix)
        applyAssumptions(ix)
        prepareStoredClosures(ix)
        for key in keys {
            let occs = ix.occurrences[key] ?? []
            let hasStorageUse = occs.contains { $0.isStorage && !$0.roles.isDisjoint(with: [.read, .write]) }
            for o in occs {
                guard let use = classify(o, hasStorageUse: hasStorageUse) else { continue }
                guard let fs = containers[container(of: o) ?? ""], !fs.isEmpty else {
                    indexState.occurrencesUnattributed += 1
                    continue
                }
                for f in fs where f.hasBody {
                    enter(f)
                    add(o, use, at: key, in: f, ix)
                }
            }
        }
        for f in facts.funcs where f.hasBody && isIndexed(f) {
            enter(f)
            if !f.isDependency { indexState.functionsIndexed += 1 }
            addConstructionEdge(f)
            collectFunctionValueCalls(f, ix)
            collectInactive(f)
            collectProjected(f)
        }
    }

    /// The declaration an occurrence sits in, as the index records it.
    func container(of o: IndexOcc) -> String? {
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
        indexState.names = QualifiedNames.resolve(external, scratch: ix.scratch, cModules: ix.cModules)
    }

    // MARK: preparation

    /// Maps property USRs to their wrappers, and the places where `$name` is written.
    private func prepareWrappers(_ ix: IndexData) {
        for f in facts.funcs {
            for r in f.propRefs where r.name.hasPrefix("$") {
                // The index records the name after the `$`.
                indexState.projectedLocs.insert(LocKey(r.loc))
                indexState.projectedLocs.insert(
                    LocKey(file: r.loc.file, line: r.loc.line, column: r.loc.column + 1))
            }
        }
        for w in facts.wrappedProps where indexState.files.contains(w.loc.file) {
            for o in ix.occurrences[LocKey(w.loc)] ?? [] where o.isDefinition && o.isStorageLike {
                indexState.wrappedUSRs[o.usr, default: []].append(w)
            }
        }
    }

    private func prepareIndex(_ ix: IndexData) {
        indexState.files = Set(ix.occurrences.keys.map(\.file))
        for f in facts.funcs where indexState.files.contains(f.loc.file) {
            for o in ix.occurrences[LocKey(f.defLoc ?? f.loc)] ?? []
            where o.isDefinition || o.roles.contains(.declaration) {
                if defines(f, o) {
                    indexState.usrNodes[o.usr, default: []].append(f)
                    indexState.matched.insert(f.id)
                }
            }
            if let owner = f.ownerLoc {
                for o in ix.occurrences[LocKey(owner)] ?? [] where o.isDefinition && o.isStorageLike {
                    indexState.ownerNodes[o.usr, default: []].append(f)
                    indexState.matched.insert(f.id)
                }
            }
        }
        findInactiveBranches(ix)
        prepareWrappers(ix)
        for f in facts.funcs
        where f.hasBody && f.parent == nil && indexState.files.contains(f.loc.file)
            && !indexState.matched.contains(f.id)
        {
            indexState.twins[f.qualifiedName, default: []].append(f)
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
        case .closureValue: return false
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
                f, "mutableGlobal",
                Witness(site: site, via: nil, leaf: "mutable global '\(o.name)'", access: true))
        }
        if case .property = use, let wrapped = indexState.wrappedUSRs[o.usr] {
            addUnknownWrapper(unknownWrapperAttributes(wrapped), name: o.name, at: loc, in: f)
        }
        let projected = indexState.projectedLocs.contains(key)
        let dispatched = dispatchThroughRequirements(
            nodes(for: o, use, in: f, ix, projected: projected), at: loc, nameBased: false)
        var (targets, effects) = (dispatched.targets, dispatched.effects)
        targets += twins(of: targets)
        targets += sourceIteratorNexts(for: o, at: key, ix, from: f)
        if o.kind == .constructor, ix.definitions[o.usr] != nil, targets.isEmpty,
            let t = ix.parentOf[o.usr].flatMap({ ix.names[$0] })
        {
            targets = implicit[t] ?? []
        }
        var state = ExternalState(
            targets: targets, effects: effects,
            callee: Callee(unknown: false, origin: dispatched.origin, usr: o.usr))
        if !(ix.definitions[o.usr] != nil || indexState.synthesized.contains(o.usr)) {
            let qn = q ?? QualifiedName(components: [QualifiedNames.baseName(of: o.name)], signature: "")
            external(o, qn, display: display, in: f, &state)
            state.targets += callbackTargets(external: qn, kindOfSymbol: o, from: f, at: loc)
        }
        addCallEffects(state.effects, site, callee: state.callee, in: f)
        addEdge(f, site, state.targets)
    }

    /// The effects of a callee the sources do not define: an `assume:` entry (for a requirement it is the bound, so
    /// the conformances stand for nothing here; the project's own are checked against it, see `applyAssumptions`),
    /// else the catalog, else `.unknown`.
    private func external(
        _ o: IndexOcc, _ qn: QualifiedName, display: String, in f: FuncInfo, _ s: inout ExternalState
    ) {
        if let a = assumedExternal(qn, usr: o.usr) {
            s.effects += a.effects
            s.callee.assumed = a.key
            if indexData?.overriders[o.usr] != nil { s.targets = [] }
        } else if let hit = Catalog.lookup(qualified: qn, extra: extra, usr: o.usr, hit: noteAssumption) {
            s.effects += hit
        } else if o.kind == .staticProperty, o.usr.hasPrefix("c:@"), !o.usr.hasPrefix("c:@F@") {
            // A C string constant the importer exposes as a static property of a Swift type
            // (`FileAttributeKey.modificationDate` is `NSFileModificationDate`): a constant, reading it runs no code.
        } else if s.targets.isEmpty, s.effects.isEmpty {
            s.effects.append("unknown")
            s.callee.unknown = true
            countUnknown(display, in: f)
        }
    }

    /// Records the intrinsic effects of one resolved callee. A `.unknown` is an unknown callee only when
    /// `unknown` is set; otherwise it carries the origin the dispatch gave.
    private func addCallEffects(
        _ effects: [EffectName], _ site: CallSite, callee: Callee, in f: FuncInfo
    ) {
        for e in effects {
            let w = Witness(
                site: site, via: nil, leaf: site.display, unknown: callee.unknown && e == "unknown",
                origin: callee.unknown ? nil : callee.origin, usr: callee.usr, assumed: callee.assumed)
            addIntrinsic(f, e, w)
        }
    }

    /// Source nodes a callee may run: the symbol's own and those of everything that overrides it or
    /// implements it. Initialisers are not dispatched dynamically.
    private func nodes(
        for o: IndexOcc, _ use: Use, in f: FuncInfo, _ ix: IndexData, projected: Bool
    ) -> [FuncInfo] {
        let family = o.kind == .constructor ? [o.usr] : ix.withOverriders(o.usr)
        // A requirement the analysed sources do not declare (`Equatable.==`, `CustomStringConvertible.description`)
        // is implemented by types in every package. Only the caller's own package is searched, as for callbacks
        // (`callbackTargets(_:from:)`).
        let external = ix.definitions[o.usr] == nil
        var seen: Set<Int> = []
        var out: [FuncInfo] = []
        func take(_ list: [FuncInfo]) {
            for n in list where (!external || n.package == f.package) && seen.insert(n.id).inserted {
                out.append(n)
            }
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
            // `$name` is recorded as the property itself; its accessors are the projected value's, found by name.
            for u in family where !projected {
                take(wrapperAccessors(of: indexState.wrappedUSRs[u] ?? [], projected: false, access: access))
            }
        }
        return out
    }

    /// Whether the index recorded a callee for `site`. `type(of:)` is a compiler builtin: the index has no symbol for
    /// it, and it runs no code.
    private func hasResolvedCallee(_ site: CallSite, _ occs: [IndexOcc]) -> Bool {
        let builtin =
            occs.isEmpty && site.name == "type" && site.labels == ["of"]
            && (site.qualifier == nil || site.qualifier == "Swift")
        return builtin
            || occs.contains {
                ($0.isCallable && $0.roles.contains(.call)) || $0.kind == .enumConstant || $0.isTypeLike
            }
    }

    /// `f()` where `f` is a stored closure, parameter or local function value: no callee is known.
    private func collectFunctionValueCalls(_ f: FuncInfo, _ ix: IndexData) {
        // The index has no symbols for local functions: their bodies are attributed to the enclosing
        // declaration, which is therefore where their unknown calls belong.
        var owner = f
        var local: Set<String> = []
        var localTypes: Set<String> = []
        var cur: FuncInfo? = f
        while let c = cur {
            local.formUnion(c.localFuncs)
            localTypes.formUnion(c.localTypes)
            if let p = c.parent { owner = p }
            cur = c.parent
        }
        for site in f.calls where site.labels != nil && site.kind != .op {
            guard let at = site.nameLoc else { continue }
            if isInactive(site.loc) { continue }  // read by name in collectInactive
            if site.kind == .bare, local.contains(site.name) || localTypes.contains(site.name) { continue }
            if callsClosureValue(site, in: f) { continue }
            // `callAsFunction` is recorded at the opening parenthesis, other callees at their name.
            let paren = SourceLoc(file: at.file, line: at.line, column: at.column + site.name.utf8.count)
            let occs = (ix.occurrences[LocKey(at)] ?? []) + (ix.occurrences[LocKey(paren)] ?? [])
            // A member of a type declared inside a function has no symbol: its body is already counted here.
            if site.kind == .member, occs.isEmpty, local.contains(site.name) { continue }
            if hasResolvedCallee(site, occs) { continue }
            // No callee was recorded (the index omits calls of closure parameters), or the callee is a
            // variable: a function value whose body is not known.
            let valueCall =
                occs.isEmpty
                || occs.contains { ($0.kind == .parameter || $0.isStorageLike) && $0.roles.contains(.read) }
            guard valueCall, !knownStoredClosureCall(site, occs, owner: owner, in: f, ix) else { continue }
            countUnknown(site.display, in: owner)
            addIntrinsic(owner, "unknown", Witness(site: site, via: nil, leaf: site.display, unknown: true))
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

/// Conditional compilation: the index describes the one branch of each `#if` that the build compiled.
extension Solver {
    /// `#if` clauses with no occurrence at all in the store were not compiled (or hold nothing the index
    /// records, which a syntactic read treats the same way).
    fileprivate func findInactiveBranches(_ ix: IndexData) {
        var byFile: [String: [Int]] = [:]
        for k in ix.occurrences.keys { byFile[k.file, default: []].append(k.line * 100_000 + k.column) }
        for r in facts.conditionalRegions where indexState.files.contains(r.file) {
            let lo = r.start.line * 100_000 + r.start.column
            let hi = r.end.line * 100_000 + r.end.column
            if !(byFile[r.file] ?? []).contains(where: { $0 >= lo && $0 <= hi }) {
                indexState.inactive[r.file, default: []].append(r)
            }
        }
    }

    func isInactive(_ l: SourceLoc) -> Bool {
        indexState.inactive[l.file]?.contains { $0.contains(l) } ?? false
    }

    /// Sites in a branch the compiler did not build are resolved by name, as in syntactic mode.
    func collectInactive(_ f: FuncInfo) {
        guard !indexState.inactive.isEmpty else { return }
        for site in f.calls where isInactive(site.loc) { collectCall(site, in: f) }
        for ref in f.propRefs where isInactive(ref.loc) { collectProperty(ref, in: f) }
    }

    /// The twins, in another `#if` branch of the same file, of the nodes a call resolved to.
    func twins(of targets: [FuncInfo]) -> [FuncInfo] {
        guard !indexState.twins.isEmpty else { return [] }
        // A `#if` branch lives in the same file as the branch the compiler built: a node of the same name in
        // another file or package (`Iterator.next()` of ten sequences) is a different function.
        return targets.flatMap { t in
            (indexState.twins[t.qualifiedName] ?? []).filter { $0.loc.file == t.loc.file }
        }
    }
}

extension Solver {
    /// `$name` reads the wrapper's `projectedValue`; the index records it as the wrapped property itself.
    func collectProjected(_ f: FuncInfo) {
        for ref in f.propRefs where ref.name.hasPrefix("$") { collectProperty(ref, in: f) }
    }
}
