import IndexStoreDB

/// Functions taken out of storage (index mode; design decision 28).
///
/// A function value costs where it is obtained: a closure literal where it is written, a function where it is named,
/// a parameter at the caller. A stored function is obtained where the property is read, so `run(config.clock)` and
/// `let f = config.clock` have the effects of every value that `clock` can hold, or `.unknown`; so does
/// `case .run(let f)` for the payload. A call of a local constant that got its value in one of these ways adds
/// nothing more.
extension Solver {
    // MARK: which storage holds functions

    /// The properties, globals and statics whose type mentions a function, by USR: the mangled name spells the type,
    /// with aliases and inferred types resolved.
    func findFunctionStorage(_ ix: IndexData) {
        var names: [String: String] = [:]
        for occs in ix.occurrences.values {
            for o in occs where isPlainStorage(o) && indexState.names[o.usr] == nil && o.usr.hasPrefix("s:") {
                names[o.usr] = o.name
            }
        }
        let known = indexState.names.merging(
            QualifiedNames.resolve(names, scratch: ix.scratch), uniquingKeysWith: { a, _ in a })
        for (usr, q) in known where names[usr] != nil {
            if Self.typeMentionsFunction(q.detail) { indexState.functionStorage.insert(usr) }
        }
        for (usr, p) in indexState.storedDecl where p.typeText.map(mentionsFunction) ?? false {
            indexState.functionStorage.insert(usr)
        }
    }

    private func isPlainStorage(_ o: IndexOcc) -> Bool {
        o.isStorage && !o.isAccessor && !o.isLocal && o.kind != .parameter
    }

    /// `X.Hook.run : () -> ()`: whether the part after the name has an arrow.
    static func typeMentionsFunction(_ demangled: String) -> Bool {
        guard let at = demangled.range(of: " : ") else { return false }
        return demangled[at.upperBound...].contains("->")
    }

    /// Whether a type as written mentions a function, directly or by an alias.
    func mentionsFunction(_ type: String) -> Bool {
        type.contains("->") || TypeText.names(in: type).contains { facts.funcAliases.contains($0) }
    }

    // MARK: reading one

    /// The effects of taking a function out of the property `o`, unless the mention does something else with it.
    func addFunctionRead(_ o: IndexOcc, at key: LocKey, _ site: CallSite, in f: FuncInfo, _ ix: IndexData) {
        guard indexState.functionStorage.contains(o.usr), ix.definitions[o.usr] != nil else { return }
        let use = facts.storageUses[key] ?? .taken
        // `config.clock()` is a call with a name, which is resolved as a call (`resolveStoredClosureCall`).
        guard use.takes || (use.calls && callSite(at: key, ix) == nil) else { return }
        if use.moves, isStoring(use.movesTo, ix) { return }
        for u in ix.withOverriders(o.usr) {
            // A computed property runs its getter, and a requirement stands for the properties that implement it.
            guard let decl = indexState.functionDecls[u] else { continue }
            if let q = symbolName(u), let a = assumedExternal(q, usr: u) {
                for e in a.effects {
                    addIntrinsic(f, e, Witness(site: site, via: nil, leaf: decl.name, usr: u, assumed: a.key))
                }
            } else if let nodes = indexState.storedClosure[u]?.nodes {
                addEdge(f, site, nodes)
            } else {
                addUnseenFunction("'\(decl.name)' holds a function set elsewhere", decl.name, site, in: f)
            }
        }
    }

    /// A function that a cast finds in an `Any` comes from code that the types do not show.
    func addCastFunctions(_ f: FuncInfo) {
        for c in f.casts where mentionsFunction(c.type) {
            let site = CallSite(
                loc: c.loc, kind: .bare, qualifier: nil, name: "as", labels: nil, display: "as \(c.type)")
            addUnseenFunction("a cast finds a function of unknown origin", c.type, site, in: f)
        }
    }

    func addUnseenFunction(_ origin: String, _ leaf: String, _ site: CallSite, in f: FuncInfo) {
        addIntrinsic(f, "unknown", Witness(site: site, via: nil, leaf: leaf, origin: origin))
    }

    /// Whether the value goes into another property, whose readers pay for it: an assignment, or an argument of a
    /// memberwise initialiser.
    private func isStoring(_ to: SourceLoc?, _ ix: IndexData) -> Bool {
        guard let to else { return false }
        let occs = ix.occurrences[LocKey(to)] ?? []
        return occs.contains { o in
            guard ix.definitions[o.usr] != nil else { return false }
            if o.kind == .constructor { return indexState.usrNodes[o.usr] == nil }
            return o.isStorageLike && !o.isLocal && o.roles.contains(.write)
        }
    }

    // MARK: payloads

    /// The source enum case that the pattern at `loc` names, and its USR.
    private func enumCase(at loc: SourceLoc, _ ix: IndexData) -> (usr: String, decl: EnumCaseDecl)? {
        for o in ix.occurrences[LocKey(loc)] ?? [] where o.kind == .enumConstant {
            for d in ix.definitions[o.usr] ?? [] {
                if let decl = facts.caseDecls[d] { return (o.usr, decl) }
            }
        }
        return nil
    }

    /// `case .run(let f)` takes a function out of the enum: the payload of every value that the sources make.
    func addPayloadReads(_ f: FuncInfo, _ ix: IndexData) {
        for (name, bindings) in f.valueBindings.sorted(by: { $0.key < $1.key }) {
            for b in bindings {
                guard case .payload(let at, let caseName, let i, let count) = b.origin, !isInactive(at),
                    let (usr, decl) = enumCase(at: at, ix), decl.payload.contains(where: mentionsFunction),
                    count != decl.payload.count || mentionsFunction(decl.payload[i])
                else { continue }
                let site = CallSite(
                    loc: b.loc, kind: .bare, qualifier: nil, name: name, labels: nil, display: ".\(caseName)")
                if count == decl.payload.count, let nodes = payloadValues(usr, decl, i, ix) {
                    addEdge(f, site, nodes)
                } else {
                    let origin = "the case '\(caseName)' holds a function set elsewhere"
                    addUnseenFunction(origin, name, site, in: f)
                }
            }
        }
    }

    func preparePayloads(_ f: FuncInfo, _ ix: IndexData) {
        for b in f.valueBindings.sorted(by: { $0.key < $1.key }).flatMap(\.value) {
            guard case .payload(let at, _, let i, let count) = b.origin,
                let (usr, decl) = enumCase(at: at, ix),
                count == decl.payload.count, mentionsFunction(decl.payload[i])
            else { continue }
            _ = payloadValues(usr, decl, i, ix)
        }
    }

    private func payloadValues(_ usr: String, _ decl: EnumCaseDecl, _ index: Int, _ ix: IndexData)
        -> [FuncInfo]?
    {
        contents(of: "\(usr)#\(index)") { computePayload(usr, decl, index, ix) }
    }

    private func computePayload(_ usr: String, _ decl: EnumCaseDecl, _ index: Int, _ ix: IndexData)
        -> [FuncInfo]?
    {
        var union = ValueUnion()
        var (visible, found) = (!decl.isOpen, false)
        for (at, o) in indexState.refsByUSR[usr] ?? [] where visible && !facts.casePatterns.contains(at) {
            let site = o.roles.contains(.call) ? callSite(at: at, ix)?.site : nil
            guard let site, site.args.count == decl.payload.count,
                union.take(classify(site.args[index], ix, []))
            else {
                visible = false
                continue
            }
            found = true
        }
        return visible && found ? union.nodes : nil
    }

    // MARK: locals

    /// What a bare name that the index has no symbol for may hold: a parameter, over every call of its function, or a
    /// local constant, over every binding of the name in the function.
    func lexicalValues(_ name: String, in f: FuncInfo, _ ix: IndexData, _ visiting: Set<Int>) -> [FuncInfo]? {
        var cur: FuncInfo? = f
        while let c = cur {
            let bindings = c.valueBindings[name] ?? []
            let parameter = c.paramNames.firstIndex(of: name)
            if bindings.isEmpty, parameter == nil {
                if c.locals.contains(name) { return nil }
                cur = c.parent
                continue
            }
            var union = ValueUnion()
            if let i = parameter {
                guard c.paramNames.count == c.params.count, union.take(argumentValues(of: c, i, ix, visiting))
                else { return nil }
            }
            return boundValues(name, bindings, of: c, hasOther: parameter != nil, &union, ix, visiting)
                ? union.nodes : nil
        }
        return nil
    }

    private func boundValues(
        _ name: String, _ bindings: [ValueBinding], of f: FuncInfo, hasOther: Bool, _ union: inout ValueUnion,
        _ ix: IndexData, _ visiting: Set<Int>
    ) -> Bool {
        let key = "\(f.id):\(name)"
        // A name bound to itself (`if let f`) adds nothing to its other bindings: the least fixpoint.
        guard indexState.namesInProgress.insert(key).inserted else { return true }
        defer { indexState.namesInProgress.remove(key) }
        var sources = hasOther ? 1 : 0
        for b in bindings {
            switch b.origin {
            case .unseen: return false
            case .payload(let at, _, let i, let count):
                guard let (usr, decl) = enumCase(at: at, ix), count == decl.payload.count,
                    union.take(payloadValues(usr, decl, i, ix))
                else { return false }
                sources += 1
            case .value(let v):
                guard union.take(classify(v, ix, visiting)) else { return false }
                sources += 1
            case .unwrapped(let v):
                if b.isOutside(self, ix) {
                    guard union.take(classify(v, ix, visiting)) else { return false }
                    sources += 1
                } else if let outer = f.parent, !hasOther, bindings.count == 1 {
                    guard union.take(lexicalValues(name, in: outer, ix, visiting)) else { return false }
                    sources += 1
                }
            }
        }
        return sources > 0
    }

    // MARK: calls that are paid for already

    /// A call of a value whose origin has paid: a local constant that got a function out of storage, from a
    /// parameter or from an enum's payload, or an expression such as `(a ?? b)()`.
    func callsPaidValue(_ site: CallSite, in f: FuncInfo, _ ix: IndexData) -> Bool {
        if let v = site.callee { return isPaid(v, ix, []) }
        guard site.kind == .bare, site.qualifier == nil else { return false }
        if isPaidLocal(site.name, in: f, ix, []) { return true }
        return isLentElement(site, in: f, ix)
    }

    private func isPaid(_ v: ValueExpr, _ ix: IndexData, _ seen: Set<String>) -> Bool {
        switch v.kind {
        case .closure, .nilLiteral: return true
        case .either: return !v.parts.isEmpty && v.parts.allSatisfy { isPaid($0, ix, seen) }
        case .element: return v.parts.allSatisfy { isPaid($0, ix, seen) }
        case .other: return false
        case .name:
            guard let at = v.nameLoc else { return false }
            let occs = symbols(at: at, ix)
            if occs.contains(where: {
                indexState.functionStorage.contains($0.usr) && ix.definitions[$0.usr] != nil
            }) {
                return true
            }
            if !occs.isEmpty { return !v.parts.isEmpty && v.parts.allSatisfy { isPaid($0, ix, seen) } }
            guard case .name(let name) = v.shape, let i = v.scope, i < facts.funcs.count else { return false }
            return isPaidLocal(name, in: facts.funcs[i], ix, seen)
        }
    }

    private func isPaidLocal(_ name: String, in f: FuncInfo, _ ix: IndexData, _ seen: Set<String>) -> Bool {
        var cur: FuncInfo? = f
        while let c = cur {
            let bindings = c.valueBindings[name] ?? []
            var paid = false
            if let i = c.paramNames.firstIndex(of: name), i < c.params.count {
                guard mentionsFunction(c.params[i].type) else { return false }
                paid = true
            }
            if bindings.isEmpty {
                if paid || c.locals.contains(name) { return paid }
                cur = c.parent
                continue
            }
            let key = "\(c.id):\(name)"
            if seen.contains(key) { return true }
            let outer = paid ? nil : c.parent
            return bindings.allSatisfy {
                isPaid($0, of: name, outer: outer, known: paid, ix, seen.union([key]))
            }
                && (paid
                    || bindings.contains { !Self.isUnwrapped($0) || $0.isOutside(self, ix) || outer != nil })
        }
        return false
    }

    private static func isUnwrapped(_ b: ValueBinding) -> Bool {
        if case .unwrapped = b.origin { return true }
        return false
    }

    private func isPaid(
        _ b: ValueBinding, of name: String, outer: FuncInfo?, known: Bool, _ ix: IndexData,
        _ seen: Set<String>
    ) -> Bool {
        switch b.origin {
        case .unseen: return false
        case .value(let v): return isPaid(v, ix, seen)
        case .payload(let at, _, let i, let count):
            guard let (_, decl) = enumCase(at: at, ix), count == decl.payload.count else { return false }
            return mentionsFunction(decl.payload[i])
        case .unwrapped(let v):
            if b.isOutside(self, ix) { return isPaid(v, ix, seen) }
            return known || outer.map { isPaidLocal(name, in: $0, ix, seen) } ?? true
        }
    }

    /// `handlers.forEach { $0() }`: the closure's parameter is an element of a container that has paid.
    private func isLentElement(_ site: CallSite, in f: FuncInfo, _ ix: IndexData) -> Bool {
        guard let start = lendingLiteral(around: site.loc, named: site.name),
            let container = facts.lentContainers[start]
        else { return false }
        return isPaid(container, ix, [])
    }

    /// Where the closure literal starts whose first parameter `name` is at `loc`.
    private func lendingLiteral(around loc: SourceLoc, named name: String) -> LocKey? {
        let around = facts.closureLiterals.filter {
            $0.region.contains(loc) && $0.anonymous == name.hasPrefix("$")
        }
        guard let inner = around.max(by: { $0.region.start < $1.region.start }),
            inner.anonymous ? name == "$0" : inner.params.first == name
        else { return nil }
        let s = inner.region.start
        return LocKey(file: inner.region.file, line: s.line, column: s.column)
    }

    /// Whether the closure in `region`, which runs later, uses the function value `name` of the code around it: what
    /// that value does is not written in the region.
    func capturesPaidValue(
        _ name: String, at loc: SourceLoc, in f: FuncInfo, region: SourceRegion, _ ix: IndexData
    ) -> Bool {
        if let start = lendingLiteral(around: loc, named: name), facts.lentContainers[start] != nil {
            return !region.contains(SourceLoc(file: start.file, line: start.line, column: start.column))
        }
        var cur: FuncInfo? = f
        while let c = cur {
            let bindings = c.valueBindings[name] ?? []
            if !bindings.isEmpty || c.paramNames.contains(name) {
                let inside = !bindings.isEmpty && bindings.allSatisfy { region.contains($0.loc) }
                return !inside && isPaidLocal(name, in: c, ix, [])
            }
            cur = c.parent
        }
        return false
    }
}

extension ValueBinding {
    /// `if let f` where the outer `f` is a property, which the index names there.
    fileprivate func isOutside(_ solver: Solver, _ ix: IndexData) -> Bool {
        guard case .unwrapped(let v) = origin, let at = v.nameLoc else { return false }
        return !solver.symbols(at: at, ix).isEmpty
    }
}

/// The nodes of several values, each once; a value that is not known spoils the union.
struct ValueUnion {
    private(set) var nodes: [FuncInfo] = []
    private var seen: Set<Int> = []

    mutating func take(_ more: [FuncInfo]?) -> Bool {
        guard let more else { return false }
        for n in more where seen.insert(n.id).inserted { nodes.append(n) }
        return true
    }
}
