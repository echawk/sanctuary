/// State reached through a reference (design decision 25).
///
/// A `var` of a class or an actor belongs to every holder of the object, so reading or writing one is
/// `.sharedState`: two calls with the same arguments may see different values, and a write is visible outside.
/// Three uses are not: an initialiser or `deinit` of the type touching its own object, any use of an object the
/// function has just made and not given away (`let b = Box(); b.v = 1`), and a `var` captured by a closure that
/// runs before the call returns.
extension Solver {
    static let sharedState = "sharedState"
    /// State of the receiver only. A caller that made the receiver itself sees nothing; any other caller sees
    /// `.sharedState`. Internal: reported as `sharedState`.
    static let ownState = "sharedState/own"

    /// Whose state a member access touches.
    enum Holder { case own, fresh, other }

    func holder(at loc: SourceLoc, in f: FuncInfo) -> Holder {
        guard let r = facts.receivers[LocKey(loc)] else { return .other }
        guard let shape = r.shape else {
            // A bare name inside a type is a member of `self`.
            return f.typeName == nil ? .other : .own
        }
        return holder(shape, depth: r.depth, in: f)
    }

    func holder(_ shape: ValueShape, depth: Int, in f: FuncInfo) -> Holder {
        guard case .name(let name) = shape else { return .other }
        if name == "self" || name == "super" { return .own }
        guard depth == 0, let shapes = f.bindings[name], shapes.count == 1, case .type(let t) = shapes[0],
            f.madeHere.contains(name), !facts.typeAliases.keys.contains(t)
        else { return .other }
        return .fresh
    }

    /// The effect of touching a state variable from `f`, or nil when nothing outside the call can tell.
    func stateEffect(of effect: EffectName, at loc: SourceLoc, in f: FuncInfo) -> EffectName? {
        guard effect == Self.sharedState else { return effect }
        switch holder(at: loc, in: f) {
        case .fresh: return nil
        case .other: return Self.sharedState
        case .own:
            let building = f.kind == .initializer || f.kind == .deinitializer || f.kind == .propertyInit
            return building ? nil : Self.ownState
        }
    }

    /// What the callee's own-state effect is for the caller `f`.
    func ownStateSeen(by f: FuncInfo, at site: CallSite) -> EffectName? {
        stateEffect(of: Self.sharedState, at: site.nameLoc ?? site.loc, in: f)
    }

    /// Whether a catalog effect of a call ends in `f`: the state of an object `f` has just made, or a setting taken
    /// from the machine that `f` replaces (`Catalog.machineSettings`).
    func isContained(_ effect: EffectName, of site: CallSite, in f: FuncInfo) -> Bool {
        let at = site.nameLoc ?? site.loc
        if effect == Self.sharedState { return holder(at: at, in: f) == .fresh }
        guard effect == "env", let name = f.madeAt[LocKey(at)], let shape = f.bindings[name]?.first,
            f.bindings[name]?.count == 1, case .type(let t) = shape,
            let needed = Catalog.machineSettings[TypeText.simpleName(t)]
        else { return false }
        let set = f.propRefs.filter {
            $0.access == .write && facts.receivers[LocKey($0.loc)]?.shape == .name(name)
        }
        return needed.isSubset(of: set.map(\.name))
    }

    func addState(_ effect: EffectName, _ name: String, at loc: SourceLoc, in f: FuncInfo) {
        let site = CallSite(
            loc: loc, kind: .member, qualifier: nil, name: name, labels: nil, display: name)
        let what = effect == "unsafe" ? "unowned(unsafe) reference" : "shared mutable state"
        addIntrinsic(
            f, effect, Witness(site: site, via: nil, leaf: "\(what) '\(name)'", access: true))
    }

    // MARK: found in the syntax, in both modes

    /// Captured variables that outlive the call, and writes through a name that cannot be assigned to.
    func collectSyntacticState(_ f: FuncInfo) {
        for c in f.capturedVars where escapes(c.destination, from: f) {
            addState(Self.sharedState, c.name, at: c.loc, in: f)
        }
        let capturing = capturingNames(f)
        for v in f.localValueUses where capturing.contains(v.name) && escapes(v.destination, from: f) {
            addState(Self.sharedState, v.name, at: v.loc, in: f)
        }
        for w in f.referenceWrites {
            guard case .member(let base, _) = w.target else {
                noteElementWrite(w.target, text: w.text, at: w.loc, in: f)
                continue
            }
            if holder(base, depth: w.depth, in: f) == .other {
                addState(Self.sharedState, w.text, at: w.loc, in: f)
            } else if f.typeName.map({ !facts.referenceTypes.contains($0) }) ?? false,
                base != .name("self"), holder(base, depth: w.depth, in: f) == .own
            {
                addState(Self.sharedState, w.text, at: w.loc, in: f)
            }
        }
    }

    /// `x[i] = v` through a constant `x`: a pointer, or an object with a subscript.
    private func noteElementWrite(_ target: ValueShape, text: String, at loc: SourceLoc, in f: FuncInfo) {
        guard case .element(let base) = target else { return }
        let pointer = typeText(base, in: f).map(TypeText.isPointer) ?? false
        if pointer || base.root != "self" {
            addState(pointer ? "unsafe" : Self.sharedState, text, at: loc, in: f)
        }
    }

    /// Local functions and closures that use a `var` of the body around them, and every local constant that names one.
    private func capturingNames(_ f: FuncInfo) -> Set<String> {
        var out = f.capturingLocals
        for c in f.capturedVars { if case .local(let name) = c.destination { out.insert(name) } }
        var grown = true
        while grown {
            grown = false
            for v in f.localValueUses where out.contains(v.name) {
                if case .local(let name) = v.destination, out.insert(name).inserted { grown = true }
            }
        }
        return out
    }

    /// Calls whose closure argument runs after they return, or on another thread.
    private static let escapingCalls: Set<String> = [
        "Task", "detached", "addTask", "addTaskUnlessCancelled", "async", "asyncAfter", "sink", "assign",
        "sequence", "AnyIterator", "AnySequence", "AnyAsyncSequence",
        "Thread", "Timer", "scheduledTimer", "addOperation", "BlockOperation", "addObserver", "notify",
        "setEventHandler", "UnfoldSequence",
    ]

    private func escapes(_ to: CapturedVar.Destination, from f: FuncInfo) -> Bool {
        if case .local = to { return false }
        guard case .argument(let callee, let label, let index) = to else { return true }
        if Self.escapingCalls.contains(callee) || label == "unfolding" || label == "onCancel" { return true }
        let own = callee == "init" || callee.first?.isUppercase == true
        let candidates = (byName[own ? "init" : callee] ?? []).filter { !own || $0.typeName == callee }
        return candidates.contains { g in
            let params = g.params.enumerated().filter { i, p in
                if let label { return p.label == label }
                return i >= index || label == nil && i == g.params.count - 1
            }
            return params.contains { _, p in
                p.type.contains("@escaping") || p.type.contains("->") && p.type.hasSuffix("?")
                    || !p.type.contains("->") && !facts.funcAliases.isDisjoint(with: [TypeText.core(p.type)])
            }
        }
    }

    // MARK: by name (syntactic mode)

    /// Reads and writes of a `var` of a class or actor, matched by name and, where the source shows it, by type.
    func collectNamedState(_ f: FuncInfo) {
        collectCalledState(f)
        for ref in f.propRefs where stateVarsByName[ref.name] != nil {
            for v in stateVarsByName[ref.name] ?? [] where names(ref, v, in: f) {
                guard let e = stateEffect(of: v.effect, at: ref.loc, in: f) else { continue }
                addState(e, ref.name, at: ref.loc, in: f)
            }
        }
    }

    /// `handler()` and `store.handler()` read the stored closure they call.
    private func collectCalledState(_ f: FuncInfo) {
        for site in f.calls where site.labels != nil && stateVarsByName[site.name] != nil {
            let at = site.nameLoc ?? site.loc
            let ref = PropRef(
                loc: at, name: site.name, qualifier: site.qualifier, access: .read, display: site.name,
                labels: nil, bare: site.kind == .bare)
            guard site.kind != .op, byName[site.name] == nil else { continue }
            for v in stateVarsByName[site.name] ?? [] where names(ref, v, in: f) {
                if let e = stateEffect(of: v.effect, at: at, in: f) { addState(e, site.name, at: at, in: f) }
            }
        }
    }

    private func names(_ ref: PropRef, _ v: StateVar, in f: FuncInfo) -> Bool {
        if ref.bare {
            return f.typeName == v.owner && !isLocalName(ref.name, in: f)
        }
        guard let shape = facts.receivers[LocKey(ref.loc)]?.shape, let t = typeText(shape, in: f) else {
            return true
        }
        let owner = TypeText.simpleName(t)
        // A type the sources declare is that type or, for a class, one of its superclasses.
        guard facts.typeNames.contains(owner) else { return !Self.valueTypes.contains(owner) }
        return owner == v.owner || conforms(path: owner, to: v.owner) || conforms(path: v.owner, to: owner)
            || facts.typeParameterNames.contains(owner)
    }

    func isLocalName(_ name: String, in f: FuncInfo) -> Bool {
        var cur: FuncInfo? = f
        while let c = cur {
            if c.locals.contains(name) { return true }
            cur = c.parent
        }
        return false
    }

    private static let valueTypes: Set<String> = Set(Catalog.pureTypes)
}
