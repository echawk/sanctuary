import IndexStoreDB

/// What index mode works out before it reads the calls: which symbol each node, property and wrapper is.
extension Solver {
    /// Maps property USRs to their wrappers, and the places where `$name` is written.
    func prepareWrappers(_ ix: IndexData) {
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

    func prepareIndex(_ ix: IndexData) {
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
        for f in facts.funcs
        where f.hasBody && f.region != nil && f.parent != nil && !indexState.matched.contains(f.id) {
            indexState.localMembers[f.loc.file, default: []].append(f)
        }
        findInactiveBranches(ix)
        prepareWrappers(ix)
        prepareConstruction()
        for f in facts.funcs
        where f.hasBody && f.parent == nil && indexState.files.contains(f.loc.file)
            && !indexState.matched.contains(f.id)
        {
            indexState.twins[f.qualifiedName, default: []].append(f)
        }
        for v in facts.stateVars {
            for o in ix.occurrences[LocKey(v.loc)] ?? [] where o.isDefinition && o.isStorage {
                indexState.stateVars[o.usr, default: []].append(v)
            }
        }
        for l in facts.mutableVarLocs {
            for o in ix.occurrences[LocKey(l)] ?? [] where o.isDefinition && o.isStorage {
                indexState.mutableVars.insert(o.usr)
            }
        }
    }

    /// Whether the definition occurrence `o` at the node's location is that node.
    func defines(_ f: FuncInfo, _ o: IndexOcc) -> Bool {
        switch f.kind {
        case .function:
            // An enum case has a node when its payload has default values.
            return o.isCallable && o.kind != .constructor && o.kind != .destructor || o.kind == .enumConstant
        case .requirement: return o.isCallable && o.kind != .destructor
        case .initializer: return o.kind == .constructor
        case .deinitializer: return o.kind == .destructor
        case .getter: return o.subKind == .accessorGetter
        case .setter:
            // The index has no kind for an `init` accessor: a method called `init:name`.
            return f.accessorName == "init" ? o.name.hasPrefix("init:") : o.subKind == .accessorSetter
        case .observer: return o.subKind == .swiftAccessorWillSet || o.subKind == .swiftAccessorDidSet
        case .propertyInit, .propertyRequirement: return o.isStorageLike
        case .closureValue: return false
        }
    }

    func classify(_ o: IndexOcc, hasStorageUse: Bool) -> Use? {
        if o.isDefinition || o.roles.contains(.declaration) { return nil }
        if o.isAccessor { return hasStorageUse || !o.roles.contains(.call) ? nil : .property(.read) }
        if o.kind == .enumConstant, indexState.usrNodes[o.usr] != nil, o.roles.contains(.call) {
            return .call
        }
        if o.isCallable { return o.roles.isDisjoint(with: [.call, .reference]) ? nil : .call }
        if o.isStorageLike, !o.isLocal {
            let w = o.roles.contains(.write)
            let r = o.roles.contains(.read)
            if w || r { return .property(w && r ? .readWrite : (w ? .write : .read)) }
            return o.roles.contains(.reference) ? .property(.read) : nil
        }
        return nil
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
    func findInactiveBranches(_ ix: IndexData) {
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
        collectNamedFunctionValues(f, only: isInactive)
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
