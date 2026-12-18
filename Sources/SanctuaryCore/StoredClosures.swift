import IndexStoreDB

/// Calls of a stored closure property (`config.clock()`), index mode only.
///
/// A stored closure's value is set elsewhere, so a call of it is an unknown callee. It is resolved when the
/// analysed sources show every value the property can hold:
///
/// - the property is a stored `let`, or a `private` or `fileprivate` `var` (or one with such a setter), with no
///   accessor, wrapper or `lazy`;
/// - every value is a closure literal, a function reference, `nil`, or a parameter of an initialiser. Values are the
///   initial value, each assignment (the index lists every write, and each must be a plain `x = value`) and, for a
///   struct with no initialiser of its own, each argument of the memberwise initialiser;
/// - a parameter's value is the union of its argument at every call site of that initialiser (or its default),
///   which must all be visible: the initialiser is not `public`/`open`/`package`, or it is in a dependency and every
///   dependency is analysed; it implements no requirement and is never used as a value.
///
/// The effects of the call are the union of the effects of those values. Each value is a node that takes the
/// effects of the sites written inside its source region (the closure body, or the function reference), so the
/// effects reach the caller where the closure is called, not only where it was written. Any other case, an
/// unanalysed writer, a value of another form, an argument that is not visible, stays `.unknown`.
extension Solver {
    // MARK: lookup at edges

    func closureNodes(at l: SourceLoc) -> [FuncInfo] {
        guard !indexState.closureRegions.isEmpty, let list = indexState.closureRegions[l.file] else {
            return []
        }
        return list.filter { $0.region.contains(l) }.map(\.node)
    }

    /// Records an edge or an effect written inside a value's region on the value's node too.
    func mirrorEdge(_ f: FuncInfo, _ site: CallSite, _ targets: [FuncInfo]) {
        for v in closureNodes(at: site.loc) where v.id != f.id {
            edges[v.id, default: []].append((site, targets))
        }
    }

    func mirrorIntrinsic(_ f: FuncInfo, _ effect: EffectName, _ w: Witness) {
        for v in closureNodes(at: w.site.loc) where v.id != f.id {
            intrinsic[v.id, default: []].append((effect, w))
        }
    }

    // MARK: preparation

    /// Resolves every stored closure property that the analysed code calls like a function, before the call graph
    /// is built (the nodes it creates collect the edges written inside their regions).
    func prepareStoredClosures(_ ix: IndexData) {
        let wanted = calledStoredProperties(ix)
        guard !wanted.isEmpty else { return }
        ensureReferences(ix)
        for usr in wanted.sorted() { _ = resolveStoredClosure(usr, ix) }
    }

    /// The stored properties the analysed code calls like functions.
    private func calledStoredProperties(_ ix: IndexData) -> Set<String> {
        var wanted: Set<String> = []
        for f in facts.funcs where f.hasBody && isIndexed(f) {
            for site in f.calls where site.labels != nil && site.kind != .op {
                guard let at = site.nameLoc else { continue }
                for o in ix.occurrences[LocKey(at)] ?? [] where isStoredClosureRead(o) {
                    wanted.insert(o.usr)
                }
            }
        }
        return wanted
    }

    func ensureReferences(_ ix: IndexData) {
        guard !indexState.referencesIndexed else { return }
        indexState.referencesIndexed = true
        indexStoredReferences(ix)
    }

    private func indexStoredReferences(_ ix: IndexData) {
        for p in facts.storedProps
        where p.plain && (p.isLet || p.writesInFile) && indexState.files.contains(p.nameLoc.file) {
            for o in ix.occurrences[LocKey(p.nameLoc)] ?? [] where o.isDefinition && o.isStorageLike {
                indexState.storedDecl[o.usr] = p
            }
        }
        for (key, occs) in ix.occurrences {
            for o in occs where !o.isDefinition && !o.roles.contains(.declaration) {
                guard indexState.storedDecl[o.usr] != nil || o.isCallable else { continue }
                indexState.refsByUSR[o.usr, default: []].append((key, o))
                if o.kind == .constructor { indexState.constructorRefs.append((key, o)) }
            }
        }
        indexInitialiserFacts(ix)
    }

    /// What the parameter flow needs: who implements a requirement, each node's USRs, each initialiser parameter.
    private func indexInitialiserFacts(_ ix: IndexData) {
        for impls in ix.overriders.values { indexState.implementations.formUnion(impls) }
        for (usr, nodes) in indexState.usrNodes {
            for n in nodes { indexState.nodeUSRs[n.id, default: []].append(usr) }
        }
        for f in facts.funcs where f.kind == .initializer || f.kind == .function {
            for (i, p) in f.params.enumerated() {
                if let l = p.nameLoc { indexState.paramAt[LocKey(l)] = (f, i) }
            }
        }
    }

    /// A call of a stored closure that an `assume:` entry or the analysed sources account for.
    func knownStoredClosureCall(
        _ site: CallSite, _ occs: [IndexOcc], owner: FuncInfo, in f: FuncInfo, _ ix: IndexData
    ) -> Bool {
        assumeStoredClosureCall(site, occs, owner: owner)
            || resolveStoredClosureCall(site, occs, owner: owner)
            || knownLiteralParameterCall(site, in: f, owner: owner, ix)
    }

    /// A call of a stored closure property that was resolved: an edge to each value it may hold.
    func resolveStoredClosureCall(_ site: CallSite, _ occs: [IndexOcc], owner: FuncInfo) -> Bool {
        guard let prop = occs.first(where: isStoredClosureRead),
            let nodes = indexState.storedClosure[prop.usr]?.nodes
        else { return false }
        addEdge(owner, site, nodes)
        return true
    }

    func isStoredClosureRead(_ o: IndexOcc) -> Bool {
        o.isStorageLike && !o.isLocal && o.kind != .parameter && o.roles.contains(.read)
    }

    // MARK: the property

    func resolveStoredClosure(_ usr: String, _ ix: IndexData) -> [FuncInfo]? {
        if let r = indexState.storedClosure[usr] { return r.nodes }
        indexState.storedClosure[usr] = StoredResult(nodes: nil)  // a cycle through the property is unknown
        let nodes = computeStoredClosure(usr, ix)
        indexState.storedClosure[usr] = StoredResult(nodes: nodes)
        return nodes
    }

    private func computeStoredClosure(_ usr: String, _ ix: IndexData) -> [FuncInfo]? {
        guard let d = indexState.storedDecl[usr], d.plain, d.isLet || d.writesInFile else { return nil }
        var out: [FuncInfo] = []
        var seen: Set<Int> = []
        func take(_ nodes: [FuncInfo]?) -> Bool {
            guard let nodes else { return false }
            for n in nodes where seen.insert(n.id).inserted { out.append(n) }
            return true
        }
        if let v = d.initializer, !take(classify(v, ix, [])) { return nil }
        for (key, o) in indexState.refsByUSR[usr] ?? [] {
            if o.roles.contains(.write) {
                guard let v = facts.assignments[key], take(classify(v, ix, [])) else { return nil }
            } else if !d.isLet, !o.roles.contains(.read) {
                return nil  // a key path or another use that may write
            }
        }
        if d.inStruct, !d.isStatic, d.initializer == nil || !d.isLet,
            !facts.structsWithInit.contains("\(d.nameLoc.file)#\(d.typePath)")
        {
            guard let nodes = memberwiseValues(of: d, usr, ix), take(nodes) else { return nil }
        }
        return out
    }

    /// The argument of the memberwise initialiser at every call, for the property `d`.
    private func memberwiseValues(of d: StoredProp, _ usr: String, _ ix: IndexData) -> [FuncInfo]? {
        guard let typeUSR = ix.parentOf[usr] else { return nil }
        let typeDefs = ix.definitions[typeUSR] ?? []
        var out: [FuncInfo] = []
        for (key, o) in indexState.constructorRefs
        where o.usr.hasPrefix(typeUSR) && (ix.definitions[o.usr] ?? []).allSatisfy(typeDefs.contains)
            && Self.initLabels(o.name).contains(d.name)
        {
            guard o.roles.contains(.call), let (site, _) = callSite(at: key, ix), let labels = site.labels
            else { return nil }
            if let i = labels.firstIndex(of: d.name), i < site.args.count {
                guard let nodes = classify(site.args[i], ix, []) else { return nil }
                out += nodes
            } else if d.initializer == nil {
                return nil
            }
        }
        return out
    }

    /// `["clock", "sleep"]` for `init(clock:sleep:)`.
    static func initLabels(_ name: String) -> [String] {
        guard name.hasPrefix("init("), name.hasSuffix(")") else { return [] }
        return name.dropFirst(5).dropLast().split(separator: ":").map(String.init)
    }

    // MARK: values

    /// The nodes a value expression may be: nil when it is not known.
    func classify(_ v: ValueExpr, _ ix: IndexData, _ visiting: Set<Int>) -> [FuncInfo]? {
        switch v.kind {
        case .nilLiteral: return []
        case .other: return nil
        case .closure: return closureNode(v.region).map { [$0] }
        case .name:
            guard let at = v.nameLoc, let occs = ix.occurrences[LocKey(at)] else { return nil }
            if occs.contains(where: {
                $0.isCallable && !$0.isDefinition && !$0.roles.isDisjoint(with: [.reference, .call])
            }) {
                return closureNode(v.region).map { [$0] }
            }
            if let p = occs.first(where: { $0.kind == .parameter && $0.roles.contains(.read) }) {
                return parameterValues(p.usr, ix, visiting)
            }
            // A stored property or global read as a value: it holds whatever it can be shown to hold.
            if let p = occs.first(where: isStoredClosureRead) { return resolveStoredClosure(p.usr, ix) }
            return nil
        }
    }

    /// What an initialiser's parameter holds: the union over its arguments at every call, when all are visible.
    func parameterValues(_ usr: String, _ ix: IndexData, _ visiting: Set<Int>) -> [FuncInfo]? {
        guard let def = ix.definitions[usr]?.first, let (g, index) = indexState.paramAt[def]
        else { return nil }
        return argumentValues(of: g, index, ix, visiting)
    }

    /// The values the parameter `index` of `g` takes over every call of `g`. A call that reaches `g` again through
    /// its own parameter adds nothing (the least fixpoint of the flow), so recursion terminates.
    func argumentValues(of g: FuncInfo, _ index: Int, _ ix: IndexData, _ visiting: Set<Int>) -> [FuncInfo]? {
        ensureReferences(ix)
        guard g.kind == .initializer || g.kind == .function, index < g.params.count,
            !g.params[index].variadic,
            !g.isOpenInit || (g.isDependency && config.dependencies == .all),
            let usrs = indexState.nodeUSRs[g.id], !usrs.isEmpty
        else { return nil }
        var seen = visiting
        guard seen.insert(g.id).inserted else { return [] }
        var out: [FuncInfo] = []
        var ids: Set<Int> = []
        func take(_ nodes: [FuncInfo]?) -> Bool {
            guard let nodes else { return false }
            for n in nodes where ids.insert(n.id).inserted { out.append(n) }
            return true
        }
        for u in usrs {
            if indexState.implementations.contains(u) { return nil }
            for (key, o) in indexState.refsByUSR[u] ?? [] {
                guard o.roles.contains(.call), let (site, _) = callSite(at: key, ix),
                    let labels = site.labels,
                    let outcome = Self.bind(g.params, labels, target: index)
                else { return nil }
                switch outcome {
                case .arg(let i):
                    guard i < site.args.count, take(classify(site.args[i], ix, seen)) else { return nil }
                case .defaulted:
                    guard let d = g.params[index].defaultValue, take(classify(d, ix, seen)) else {
                        return nil
                    }
                }
            }
        }
        return out
    }

    enum Binding: Hashable {
        case arg(Int)
        case defaulted
    }

    /// What the call's arguments bind `params[target]` to, when every way of binding them agrees.
    static func bind(_ params: [ParamInfo], _ call: [String], target: Int) -> Binding? {
        var outcomes: Set<Binding> = []
        func go(_ ci: Int, _ pi: Int, _ bound: Binding?) {
            if ci == call.count {
                guard params[min(pi, params.count)...].allSatisfy({ $0.hasDefault || $0.variadic }) else {
                    return
                }
                outcomes.insert(bound ?? .defaulted)
                return
            }
            guard pi < params.count else { return }
            let p = params[pi]
            if call[ci] == p.label || call[ci] == "*" {
                go(ci + 1, pi + 1, pi == target ? .arg(ci) : bound)
                if p.variadic { go(ci + 1, pi, bound) }
            }
            if p.hasDefault { go(ci, pi + 1, pi == target ? .defaulted : bound) }
        }
        go(0, 0, nil)
        return outcomes.count == 1 ? outcomes.first : nil
    }

    // MARK: nodes

    /// The node for the closure or function reference written in `region`, when what is written there runs only
    /// what the sites inside it show.
    private func closureNode(_ region: SourceRegion) -> FuncInfo? {
        let key = "\(region.file):\(region.start.line):\(region.start.column)"
        if let n = indexState.closureRegions[region.file]?.first(where: {
            $0.region.start == region.start && $0.region.end == region.end
        }) {
            return n.node
        }
        // A value that, through the parameters it calls, depends on itself is not resolved.
        guard indexState.regionsInProgress.insert(key).inserted else { return nil }
        defer { indexState.regionsInProgress.remove(key) }
        guard let flows = regionFlows(region) else { return nil }
        let at = SourceLoc(file: region.file, line: region.start.line, column: region.start.column)
        let node = FuncInfo(
            id: facts.funcs.count + indexState.closureNodes.count, name: "closure written at " + key,
            typeName: nil, kind: .closureValue, params: [], loc: at, hasBody: false)
        node.package = indexState.callsByFile?[region.file]?.first?.node.package
        indexState.closureNodes.append(node)
        indexState.closureRegions[region.file, default: []].append((region, node))
        for (site, targets) in flows { edges[node.id, default: []].append((site, targets)) }
        return node
    }

    /// What the sites in `region` do not show: the values of each closure parameter of the enclosing function that
    /// the region calls, taken over every call of that function (the effect variable of the parameter, replaced by
    /// its arguments). Nil when the effects of what is written there are not all recorded at sites inside it: a
    /// call of a local closure or function value, a local function or a local type's member (their bodies count in
    /// the enclosing declaration), a closure parameter that is used for more than a call, or one whose arguments
    /// are not all visible.
    private func regionFlows(_ region: SourceRegion) -> [(CallSite, [FuncInfo])]? {
        loadFileIndexes()
        var flows: [(CallSite, [FuncInfo])] = []
        var called: Set<LocKey> = []
        for (site, f) in indexState.callsByFile?[region.file] ?? [] where region.contains(site.loc) {
            enter(f)
            if site.labels != nil, callsClosureValue(site, in: f) {
                guard let at = site.nameLoc, let nodes = typedParameterValues(site, in: f) else { return nil }
                called.insert(LocKey(at))
                flows.append((site, nodes))
                continue
            }
            if site.kind != .op, localNames(f).contains(site.name) { return nil }
        }
        for (name, l, f) in indexState.identsByFile?[region.file] ?? [] where region.contains(l) {
            if bindsFunctionValue(name, in: f), !called.contains(LocKey(l)) { return nil }
        }
        return flows
    }

    private func localNames(_ f: FuncInfo) -> Set<String> {
        var out: Set<String> = []
        var cur: FuncInfo? = f
        while let c = cur {
            out.formUnion(c.localFuncs)
            out.formUnion(c.localTypes)
            cur = c.parent
        }
        return out
    }

    private func bindsFunctionValue(_ name: String, in f: FuncInfo) -> Bool {
        var cur: FuncInfo? = f
        while let c = cur {
            if c.closureParams.contains(name) || c.localClosures.contains(name)
                || c.localFuncRefs[name] != nil
                || c.localFuncs.contains(name)
            {
                return true
            }
            if let alias = c.aliasParams[name], facts.funcAliases.contains(alias) { return true }
            cur = c.parent
        }
        return false
    }

    private func loadFileIndexes() {
        guard indexState.callsByFile == nil else { return }
        var calls: [String: [(site: CallSite, node: FuncInfo)]] = [:]
        var idents: [String: [(name: String, loc: SourceLoc, node: FuncInfo)]] = [:]
        for f in facts.funcs {
            for s in f.calls { calls[s.loc.file, default: []].append((s, f)) }
            for r in f.identRefs { idents[r.loc.file, default: []].append((r.name, r.loc, f)) }
        }
        indexState.callsByFile = calls
        indexState.identsByFile = idents
    }

    /// The call site whose callee name token is at `key`.
    private func callSite(at key: LocKey, _ ix: IndexData) -> (site: CallSite, node: FuncInfo)? {
        if indexState.callSiteAt == nil {
            loadFileIndexes()
            var map: [LocKey: (site: CallSite, node: FuncInfo)] = [:]
            for list in (indexState.callsByFile ?? [:]).values {
                for (s, f) in list { if let l = s.nameLoc { map[LocKey(l)] = (s, f) } }
            }
            indexState.callSiteAt = map
        }
        return indexState.callSiteAt?[key]
    }
}
