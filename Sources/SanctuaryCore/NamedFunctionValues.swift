/// Functions taken out of storage, by name (syntactic mode; design decision 28): a value set elsewhere is not
/// followed, so taking one is `.unknown`.
extension Solver {
    /// Stored properties of function type and enum cases with a function in their payload, by name.
    struct NamedStorage {
        var owners: [String: Set<String>] = [:]
        var cases: [String: [EnumCaseDecl]] = [:]
    }

    func findNamedStorage() -> NamedStorage {
        var out = NamedStorage()
        for p in facts.storedProps {
            let written = p.typeText.map(mentionsFunction) ?? (p.initializer?.kind == .closure)
            // The closure of a constant global or static is charged where it is read, as its initial value.
            let constant = p.isLet && (p.isStatic || p.typePath.isEmpty) && p.initializer?.kind == .closure
            if written, !constant {
                out.owners[p.name, default: []].insert(TypeText.simpleName(p.typePath))
            }
        }
        for c in facts.caseDecls.values where c.payload.contains(where: mentionsFunction) {
            out.cases[c.name, default: []].append(c)
        }
        return out
    }

    /// `only` limits the pass to a part of the body, the `#if` branches that an index says nothing about.
    func collectNamedFunctionValues(_ f: FuncInfo, only: (SourceLoc) -> Bool = { _ in true }) {
        for ref in f.propRefs where only(ref.loc) {
            guard let owners = namedStorage.owners[ref.name], !isLocalName(ref, in: f),
                takesFunction(ref), isMember(ref, of: owners, in: f)
            else { continue }
            let site = CallSite(
                loc: ref.loc, kind: .member, qualifier: ref.qualifier, name: ref.name, labels: nil,
                display: ref.display)
            addUnseenFunction("'\(ref.name)' holds a function set elsewhere", ref.name, site, in: f)
        }
        for (name, bindings) in f.valueBindings.sorted(by: { $0.key < $1.key }) {
            for b in bindings where only(b.loc) {
                guard case .payload(_, let caseName, let i, let count) = b.origin,
                    (namedStorage.cases[caseName] ?? []).contains(where: { c in
                        count != c.payload.count || mentionsFunction(c.payload[i])
                    })
                else { continue }
                let site = CallSite(
                    loc: b.loc, kind: .bare, qualifier: nil, name: name, labels: nil, display: ".\(caseName)")
                addUnseenFunction("the case '\(caseName)' holds a function set elsewhere", name, site, in: f)
            }
        }
    }

    private func isLocalName(_ ref: PropRef, in f: FuncInfo) -> Bool {
        guard ref.bare else { return false }
        var cur: FuncInfo? = f
        while let c = cur {
            if c.locals.contains(ref.name) {
                // `if let handler` reads the property of that name.
                let outside = c.valueBindings[ref.name]?.contains { b in
                    if case .unwrapped = b.origin { return b.loc == ref.loc }
                    return false
                }
                return outside != true
            }
            cur = c.parent
        }
        return false
    }

    private func takesFunction(_ ref: PropRef) -> Bool {
        let use = facts.storageUses[LocKey(ref.loc)] ?? .taken
        guard use.takes else { return false }
        guard use.moves, let to = use.movesTo else { return true }
        if facts.storageUses[LocKey(to)]?.adds.isEmpty == false { return false }
        // `Config(clock: clock)` only stores it when the struct has no initialiser of its own.
        guard let type = facts.madeNames[LocKey(to)], facts.typeNames.contains(type) else { return true }
        return (byName["init"] ?? []).contains { $0.typeName == type }
    }

    /// Whether the receiver may be one of `owners`: its type is not shown, or is one of them.
    private func isMember(_ ref: PropRef, of owners: Set<String>, in f: FuncInfo) -> Bool {
        if ref.bare { return owners.contains("") || f.typeName.map(owners.contains) ?? false }
        guard let shape = facts.receivers[LocKey(ref.loc)]?.shape, let type = typeText(shape, in: f) else {
            return true
        }
        let name = TypeText.simpleName(type)
        return !facts.typeNames.contains(name) || owners.contains(name) || facts.protocolNames.contains(name)
            || facts.referenceTypes.contains(name)
    }
}
