import IndexStoreDB

/// What the index mode computed, kept on the solver.
struct IndexState {
    /// Source files that appear in the index store; their functions are resolved by USR.
    var files: Set<String> = []
    /// Definition USR -> call-graph nodes defined there.
    var usrNodes: [String: [FuncInfo]] = [:]
    /// Property or subscript USR -> its accessor and initialiser nodes.
    var ownerNodes: [String: [FuncInfo]] = [:]
    /// Properties whose every access has an effect (`ProgramFacts.stateVars`), by USR.
    var stateVars: [String: [StateVar]] = [:]
    /// USRs of mutable global and static stored properties declared in the sources.
    var mutableVars: Set<String> = []
    var names: [String: QualifiedName] = [:]
    var functionsIndexed = 0
    var occurrencesUnattributed = 0
    /// Nodes whose definition the index recorded.
    var matched: Set<Int> = []
    /// Functions without a symbol of their own, because they are declared inside another function, by file.
    var localMembers: [String: [FuncInfo]] = [:]
    /// Where `super.init` is called, and the type that `T.init(...)` names.
    var superCalls: Set<LocKey> = []
    var selfCalls: Set<LocKey> = []
    var madeTypes: [LocKey: String] = [:]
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
    /// Stored functions (StoredClosures.swift): the value nodes, by the source region that holds them, and what each
    /// property (by USR) and enum payload (`usr#index`) may hold (nil nodes: unknown).
    var closureRegions: [String: [(region: SourceRegion, node: FuncInfo)]] = [:]
    var closureNodes: [FuncInfo] = []
    var storedClosure: [String: StoredResult] = [:]
    var storedDecl: [String: StoredProp] = [:]
    var refsByUSR: [String: [(key: LocKey, occ: IndexOcc)]] = [:]
    var constructorRefs: [(key: LocKey, occ: IndexOcc)] = []
    /// Properties whose type mentions a function, and the stored ones among them (FunctionValues.swift).
    var functionStorage: Set<String> = []
    var functionDecls: [String: StoredProp] = [:]
    /// What a closure literal's parameter may be, by call.
    var literalValues: [LocKey: [FuncInfo]] = [:]
    var namesInProgress: Set<String> = []
    var storageInProgress: Set<String> = []
    var metItself = false
    /// Every value node has been made.
    var valuesPrepared = false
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
    enum Use {
        case call
        case property(Access)
    }

    /// The functions an occurrence counts in.
    private func owners(of o: IndexOcc, at key: LocKey, _ containers: [String: [FuncInfo]]) -> [FuncInfo] {
        var fs = containers[container(of: o) ?? ""] ?? []
        if fs.isEmpty {
            indexState.occurrencesUnattributed += 1
            // The index names no container the sources define: the code still sits in some function's text.
            fs = lexicalOwner(of: key).map { [$0] } ?? []
        }
        // The index has no symbols for the members of a type declared inside a function: their code counts in the
        // enclosing function, and in the member itself.
        return fs + localMembers(at: key).filter { m in !fs.contains { $0 === m } }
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
                for f in owners(of: o, at: key, containers) where f.hasBody {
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
            collectSyntaxOnly(f)
            collectLoops(f, ix)
            addPayloadReads(f, ix)
            collectUnindexed(f, ix)
            collectSelectors(f, ix)
            for site in f.calls where site.sourceOnly && ["appendInterpolation", "~="].contains(site.name) {
                collectCall(site, in: f)
            }
            collectProjected(f)
        }
    }

    private func localMembers(at key: LocKey) -> [FuncInfo] {
        let at = SourceLoc(file: key.file, line: key.line, column: key.column)
        return (indexState.localMembers[key.file] ?? []).filter { $0.region?.contains(at) ?? false }
    }

    /// The innermost function whose source text holds `key`.
    private func lexicalOwner(of key: LocKey) -> FuncInfo? {
        let at = SourceLoc(file: key.file, line: key.line, column: key.column)
        let around = facts.funcs.filter { $0.hasBody && ($0.region?.contains(at) ?? false) }
        return around.max { ($0.loc.line, $0.loc.column) < ($1.loc.line, $1.loc.column) }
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
        let plain = typeUSRs.filter { !facts.macroTypes.contains(ix.names[$0] ?? "") }
        indexState.synthesized = Set(
            external.filter { u, name in
                Self.isSynthesized(name) && plain.contains { u != $0 && u.hasPrefix($0) }
            }.keys)
        for u in indexState.synthesized { external[u] = nil }
        indexState.names = QualifiedNames.resolve(external, scratch: ix.scratch, cModules: ix.cModules)
    }

    /// Members the compiler writes for a source type. Any other member of a source type that no source file defines
    /// comes from a macro's expansion, which the analysis does not read, so it stays an unknown callee.
    private static func isSynthesized(_ name: String) -> Bool {
        let base = QualifiedNames.baseName(of: name)
        let known: Set<String> = [
            "rawValue", "allCases", "hashValue", "hash", "encode", "==", "stringValue", "intValue", "init",
            "unownedExecutor", "deinit", "id", "shared", "access", "withMutation", "wrappedValue",
            "projectedValue",
            "description", "debugDescription",
        ]
        // `__derived_struct_equals`, `__derived_enum_less_than`: the operators of a derived conformance.
        return known.contains(base) || base.hasPrefix("$") || base.hasPrefix("__derived_")
    }

    // MARK: edges

    func add(_ o: IndexOcc, _ use: Use, at key: LocKey, in f: FuncInfo, _ ix: IndexData) {
        let loc = SourceLoc(file: key.file, line: key.line, column: key.column)
        let q = indexState.names[o.usr]
        let display = q?.text ?? o.name
        let site = CallSite(
            loc: loc, kind: .member, qualifier: nil, name: o.name, labels: nil, display: display)
        if ix.definitions[o.usr] == nil, let targets = messageTargets(at: key, in: f) {
            addEdge(f, site, targets)
            return
        }
        if indexState.mutableVars.contains(o.usr) {
            let leaf = "mutable global '\(o.name)'"
            addIntrinsic(f, "mutableGlobal", Witness(site: site, via: nil, leaf: leaf, access: true))
        }
        addStateAccess(o, use, at: loc, in: f, ix)
        if case .property = use {
            addFunctionRead(o, at: key, site, in: f, ix)
            let wrapped = indexState.wrappedUSRs[o.usr].map(unknownWrapperAttributes) ?? []
            addUnknownWrapper(wrapped, name: o.name, at: loc, in: f)
        }
        if ix.withOverriders(o.usr).contains(where: ix.unreadMacroSymbols.contains) {
            addUnseenFunction("code that a macro wrote", display, site, in: f)
        }
        let projected = indexState.projectedLocs.contains(key)
        let dispatched = dispatchThroughRequirements(
            nodes(for: o, use, at: key, in: f, ix, projected: projected), at: loc, nameBased: false)
        var (targets, effects) = (dispatched.targets, dispatched.effects)
        targets += twins(of: targets)
        targets += sourceIteratorNexts(for: o, at: key, ix, from: f)
        if targets.isEmpty { targets = unwritten(o, ix) }
        if indexState.synthesized.contains(o.usr), o.name == "hashValue" {
            addNondeterminism(display, at: loc, in: f)
        }
        let callee = Callee(unknown: false, origin: dispatched.origin, usr: o.usr)
        var state = ExternalState(targets: targets, effects: effects, callee: callee)
        if !(ix.definitions[o.usr] != nil || indexState.synthesized.contains(o.usr)) {
            let qn = q ?? QualifiedName(components: [QualifiedNames.baseName(of: o.name)], signature: "")
            external(o, qn, display: display, in: f, &state)
            state.targets += callbackTargets(external: qn, kindOfSymbol: o, from: f, at: loc)
            if showsOrder(o, qn, at: loc, in: f) || readsSeed(o, qn) {
                addNondeterminism(display, at: loc, in: f)
            }
        }
        addCallEffects(state.effects, site, callee: state.callee, in: f)
        addEdge(f, site, state.targets)
    }

    /// What runs in a member the compiler wrote: a memberwise initialiser, or one of a derived conformance.
    private func unwritten(_ o: IndexOcc, _ ix: IndexData) -> [FuncInfo] {
        if o.kind == .constructor, ix.definitions[o.usr] != nil {
            return ix.parentOf[o.usr].flatMap { ix.names[$0] }.flatMap { implicit[$0] } ?? []
        }
        guard indexState.synthesized.contains(o.usr) else { return [] }
        let owners = ix.typeKinds.filter { o.usr.hasPrefix($0) }
        guard let owner = owners.max(by: { $0.count < $1.count }).flatMap({ ix.names[$0] }) else { return [] }
        return derived(o.name, of: owner)
    }

    /// The effects of touching a state variable, or any property that implements the one named.
    private func addStateAccess(_ o: IndexOcc, _ use: Use, at loc: SourceLoc, in f: FuncInfo, _ ix: IndexData)
    {
        guard case .property = use, !indexState.stateVars.isEmpty else { return }
        for u in ix.withOverriders(o.usr) {
            for v in indexState.stateVars[u] ?? [] {
                if let e = stateEffect(of: v.effect, at: loc, in: f) { addState(e, o.name, at: loc, in: f) }
            }
        }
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
        for e in effects where !isContained(e, of: site, in: f) {
            let w = Witness(
                site: site, via: nil, leaf: site.display, unknown: callee.unknown && e == "unknown",
                origin: callee.unknown ? nil : callee.origin, usr: callee.usr, assumed: callee.assumed)
            addIntrinsic(f, e, w)
        }
    }

    /// Source nodes a callee may run: the symbol's own and those of everything that overrides it or
    /// implements it. An initialiser is dispatched only when the call does not name the type (`construction`).
    private func nodes(
        for o: IndexOcc, _ use: Use, at key: LocKey, in f: FuncInfo, _ ix: IndexData, projected: Bool
    ) -> [FuncInfo] {
        let made = o.kind == .constructor ? construction(o, at: key, ix) : nil
        let family = made?.usrs ?? ix.withOverriders(o.usr)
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
            take(made?.parts ?? [])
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
            // `fs[0]()` and `(a ?? b)()` have no name: only a call recorded at the parenthesis says what runs.
            let isExpression = site.name == "<expression>"
            let occs =
                (ix.occurrences[LocKey(at)] ?? []) + (isExpression ? [] : ix.occurrences[LocKey(paren)] ?? [])
            // A member of a type declared inside a function has no symbol: its body is already counted here.
            if site.kind == .member, occs.isEmpty, local.contains(site.name) { continue }
            if hasResolvedCallee(site, occs) { continue }
            // No callee was recorded (the index omits calls of closure parameters), or the callee is a
            // variable: a function value whose body is not known.
            let valueCall =
                occs.isEmpty
                || occs.contains { ($0.kind == .parameter || $0.isStorageLike) && $0.roles.contains(.read) }
            let called = valueCall ? calledAsFunction(site, in: f) : []
            if !called.isEmpty {
                addEdge(owner, site, called)
                continue
            }
            guard valueCall, !knownStoredClosureCall(site, occs, owner: owner, in: f, ix) else { continue }
            countUnknown(site.display, in: owner)
            addIntrinsic(owner, "unknown", Witness(site: site, via: nil, leaf: site.display, unknown: true))
        }
    }
}
