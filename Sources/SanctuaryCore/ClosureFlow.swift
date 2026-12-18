import IndexStoreDB

/// Closures passed through ordinary functions, index mode (roadmap item 1; design decision 22).
///
/// A parameter of function type is an effect variable. A call of it adds nothing where it is made, because the
/// closure passed in is charged where it is written ("Closure values"). Two places need the variable's value
/// instead, because there the effects must reach a call site that is not the one that wrote the closure:
///
/// - a stored closure whose body calls a closure parameter of its enclosing function (`run = { op() }` in an
///   initialiser taking `op`):
///   the value node of the stored closure takes the arguments of that parameter at every call of the function;
/// - a call of a parameter of a closure literal (`forward { conn, giveBack in giveBack(conn) }`): the parameter is
///   bound where the function that received the literal calls it, so it takes the arguments written at those calls,
///   followed through every function that forwards the closure on.
///
/// Both are fail-closed. A function that is `public`, implements a requirement or is used as a value has unseen
/// callers; a closure that is stored, captured by a nested type, shadowed, called through an optional or passed to a
/// function the sources do not define has an unseen flow. Each of those makes the call `.unknown`. A call chain that
/// returns to a function it started from adds nothing new, so recursion reaches its least fixpoint.
extension Solver {
    /// The values of the closure parameter called by `site`, taken over every call of its function.
    func typedParameterValues(_ site: CallSite, in f: FuncInfo) -> [FuncInfo]? {
        guard let ix = indexData else { return nil }
        var cur: FuncInfo? = f
        while let c = cur {
            if c.closureParams.contains(site.name) {
                guard c.kind == .function || c.kind == .initializer, c.paramNames.count == c.params.count,
                    let i = c.paramNames.firstIndex(of: site.name), !c.shadowing.contains(site.name)
                else { return nil }
                return argumentValues(of: c, i, ix, [])
            }
            if c.locals.contains(site.name) { return nil }
            cur = c.parent
        }
        return nil
    }

    /// A call of a closure literal's parameter whose arguments are all visible: an edge to each of them.
    func knownLiteralParameterCall(_ site: CallSite, in f: FuncInfo, owner: FuncInfo, _ ix: IndexData) -> Bool
    {
        guard let nodes = literalParameterValues(site, in: f, ix) else { return false }
        addEdge(owner, site, nodes)
        return true
    }

    /// The values of the parameter of a closure literal that `site` calls: the arguments written where the receiving
    /// function calls the literal. Nil when any of them is not visible.
    func literalParameterValues(_ site: CallSite, in f: FuncInfo, _ ix: IndexData) -> [FuncInfo]? {
        ensureReferences(ix)
        ensureReferences(ix)
        guard site.kind == .bare, site.qualifier == nil, site.labels != nil else { return nil }
        let name = site.name
        var literal: ClosureLiteral?
        for lit in facts.closureLiterals where lit.region.contains(site.loc) && lit.params.contains(name) {
            if let l = literal,
                (l.region.start.line, l.region.start.column) > (
                    lit.region.start.line, lit.region.start.column
                )
            {
                continue
            }
            literal = lit
        }
        guard let literal, let j = literal.params.firstIndex(of: name) else { return nil }
        var cur: FuncInfo? = f
        while let c = cur {
            let rebound =
                c.shadowing.contains(name) || c.localClosures.contains(name) || c.localFuncs.contains(name)
                || c.localTypes.contains(name) || c.paramNames.contains(name) || c.localFuncRefs[name] != nil
            if rebound { return nil }
            cur = c.parent
        }
        let r = literal.region
        let key = "\(r.file):\(r.start.line):\(r.start.column)"
        guard let takers = literalArgumentSites()[key], takers.count == 1, let (call, at) = takers.first,
            let callees = sourceCallees(of: call, ix)
        else { return nil }
        var out: [FuncInfo] = []
        var ids: Set<Int> = []
        for g in callees {
            guard let labels = call.labels, let i = boundParameter(of: g, labels, argument: at),
                let nodes = parameterUses(g, i, argument: j, ix, [])
            else { return nil }
            for n in nodes where ids.insert(n.id).inserted { out.append(n) }
        }
        return out
    }

    /// The values that argument `j` of every call of parameter `index` of `g` takes, following the parameter through
    /// the functions it is forwarded to. Any other use of the parameter is unseen.
    private func parameterUses(
        _ g: FuncInfo, _ index: Int, argument j: Int, _ ix: IndexData, _ visiting: Set<Int>
    ) -> [FuncInfo]? {
        let mark = g.id << 8 | index
        guard g.hasBody, index < g.paramNames.count, index < 256, g.paramNames.count == g.params.count,
            g.kind == .function || g.kind == .initializer, !g.params[index].variadic
        else { return nil }
        if visiting.contains(mark) { return [] }
        let name = g.paramNames[index]
        guard let (family, calls, forwards) = parameterSites(g, name) else { return nil }
        var out: [FuncInfo] = []
        var ids: Set<Int> = []
        func take(_ nodes: [FuncInfo]?) -> Bool {
            guard let nodes else { return false }
            for n in nodes where ids.insert(n.id).inserted { out.append(n) }
            return true
        }
        let seen = visiting.union([mark])
        for f in family {
            for (n, l) in f.identRefs where n == name {
                let key = LocKey(l)
                if let s = calls[key] {
                    guard j < s.args.count, take(classify(s.args[j], ix, [])) else { return nil }
                } else if let (s, k) = forwards[key] {
                    guard take(forwardedUses(s, k, argument: j, ix, seen)) else { return nil }
                } else {
                    return nil
                }
            }
        }
        return out
    }

    /// The values reached through the callees that take the parameter as their argument `k`.
    private func forwardedUses(
        _ site: CallSite, _ k: Int, argument j: Int, _ ix: IndexData, _ visiting: Set<Int>
    ) -> [FuncInfo]? {
        guard let callees = sourceCallees(of: site, ix), let labels = site.labels else { return nil }
        var out: [FuncInfo] = []
        for h in callees {
            guard let i = boundParameter(of: h, labels, argument: k),
                let nodes = parameterUses(h, i, argument: j, ix, visiting)
            else { return nil }
            out += nodes
        }
        return out
    }

    /// The functions that make up the body of `g` (local functions included), the calls of the parameter `name`
    /// and the calls that pass it on as an argument, by position of the name written. Nil when a local binding
    /// hides the name.
    private func parameterSites(_ g: FuncInfo, _ name: String) -> (
        family: [FuncInfo], calls: [LocKey: CallSite], forwards: [LocKey: (site: CallSite, index: Int)]
    )? {
        let family = facts.funcs.filter { f in
            var cur: FuncInfo? = f
            while let c = cur {
                if c.id == g.id { return true }
                cur = c.parent
            }
            return false
        }
        if family.contains(where: { $0.shadowing.contains(name) || $0.localClosures.contains(name) }) {
            return nil
        }
        var calls: [LocKey: CallSite] = [:]
        var forwards: [LocKey: (site: CallSite, index: Int)] = [:]
        for f in family {
            for s in f.calls {
                if s.kind == .bare, s.name == name, s.labels != nil, let at = s.nameLoc {
                    calls[LocKey(at)] = s
                }
                for (k, a) in s.args.enumerated() where a.kind == .name {
                    if let at = a.nameLoc { forwards[LocKey(at)] = (s, k) }
                }
            }
        }
        return (family, calls, forwards)
    }

    /// The parameter of `g` that argument `k` of a call with `labels` binds to, when every way of binding agrees.
    private func boundParameter(of g: FuncInfo, _ labels: [String], argument k: Int) -> Int? {
        var found: Int?
        for i in g.params.indices where Self.bind(g.params, labels, target: i) == .arg(k) {
            if found != nil { return nil }
            found = i
        }
        return found
    }

    /// The functions a call runs, when the index names them and every one is a source function that nothing
    /// overrides or implements.
    private func sourceCallees(of site: CallSite, _ ix: IndexData) -> [FuncInfo]? {
        guard let at = site.nameLoc else { return nil }
        let occs = (ix.occurrences[LocKey(at)] ?? []).filter {
            $0.isCallable && $0.roles.contains(.call) && !$0.isDefinition
        }
        guard !occs.isEmpty else { return nil }
        var out: [FuncInfo] = []
        for o in occs {
            guard ix.definitions[o.usr] != nil, ix.withOverriders(o.usr).count == 1,
                let nodes = indexState.usrNodes[o.usr], !nodes.isEmpty,
                nodes.allSatisfy({ $0.hasBody && ($0.kind == .function || $0.kind == .initializer) })
            else { return nil }
            out += nodes
        }
        return out
    }

    /// The call that takes each closure literal as an argument, and the argument's position.
    private func literalArgumentSites() -> [String: [(site: CallSite, index: Int)]] {
        if let m = indexState.literalArguments { return m }
        var m: [String: [(site: CallSite, index: Int)]] = [:]
        for f in facts.funcs {
            for s in f.calls {
                for (k, a) in s.args.enumerated() where a.kind == .closure {
                    let key = "\(a.region.file):\(a.region.start.line):\(a.region.start.column)"
                    m[key, default: []].append((s, k))
                }
            }
        }
        indexState.literalArguments = m
        return m
    }
}
