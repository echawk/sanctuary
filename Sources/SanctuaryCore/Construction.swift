import IndexStoreDB

/// What making an object runs besides the initialiser that is written.
///
/// `Van(wheels: 3)` names the type it makes. `b.init(size: 1)`, `B(size: 1)` for a type parameter and `self.init()`
/// in a class do not: the value may be of any type that conforms or inherits, so the initialiser is dispatched like a
/// method. An inherited initialiser also sets the stored properties of the subclass, and its `deinit` runs later.
extension Solver {
    /// The initialisers and construction nodes behind a constructor occurrence that the sources define or implement.
    func construction(_ o: IndexOcc, at key: LocKey, _ ix: IndexData) -> (usrs: [String], parts: [FuncInfo]) {
        let owner =
            ix.parentOf[o.usr].flatMap { ix.names[$0] } ?? indexState.names[o.usr]?.components.last ?? ""
        if indexState.superCalls.contains(key) { return ([o.usr], []) }
        guard !indexState.selfCalls.contains(key), let made = typeWritten(at: key, ix) else {
            let below = subtypes(of: owner)
            return (ix.withOverriders(o.usr), below.sorted().flatMap { implicit[$0] ?? [] })
        }
        guard made != owner else { return ([o.usr], []) }
        let above = supertypes(of: made).filter { facts.typeNames.contains($0) }
        return ([o.usr], ([made] + above.sorted()).flatMap { implicit[$0] ?? [] })
    }

    /// Finds the calls whose callee is `T.init` or `super.init`, for `typeWritten(at:)`.
    func prepareConstruction() {
        for f in facts.funcs {
            for site in f.calls where site.name == "Self" && site.labels != nil {
                indexState.selfCalls.insert(LocKey(site.nameLoc ?? site.loc))
            }
            for site in f.calls where site.name == "init" && site.labels != nil {
                guard let at = site.nameLoc, let q = site.qualifier else { continue }
                if q == "super" { indexState.superCalls.insert(LocKey(at)) }
                if facts.typeNames.contains(q), !facts.typeParameterNames.contains(q) {
                    indexState.madeTypes[LocKey(at)] = q
                }
            }
        }
    }

    /// The type a constructor call names, or nil when it is made through a type parameter, a metatype or an alias.
    private func typeWritten(at key: LocKey, _ ix: IndexData) -> String? {
        if let name = indexState.madeTypes[key] { return name }
        return ix.occurrences[key]?.first { [.class, .struct, .enum].contains($0.kind) }?.name
    }

    /// The initialisers that `type(labels)` may run (syntactic mode): its own, or the one it inherits together with
    /// what the subclass adds.
    func initialisers(of type: String, accepting labels: [String]) -> [FuncInfo] {
        let all = (byName["init"] ?? []).filter { $0.accepts(labels) }
        let own = all.filter { $0.typeName == type }
        guard own.isEmpty, facts.referenceTypes.contains(type) else { return own }
        let above = supertypes(of: type)
        let inherited = all.filter { above.contains($0.typeName ?? "") && !$0.kind.isRequirement }
        return inherited.isEmpty ? [] : inherited + (implicit[type] ?? [])
    }

    /// Every type of the sources that inherits from or conforms to `name`.
    func subtypes(of name: String) -> Set<String> {
        if let hit = subtypeCache[name] { return hit }
        var out: Set<String> = []
        var work = [name]
        while let next = work.popLast() {
            for (path, bases) in facts.conforms where bases.contains(where: { denotes($0, next) }) {
                let sub = TypeText.simpleName(path)
                if out.insert(sub).inserted { work.append(sub) }
            }
        }
        subtypeCache[name] = out
        return out
    }

    private func supertypes(of name: String) -> Set<String> {
        var out: Set<String> = []
        var work = [name]
        while let next = work.popLast() {
            for base in directConformances(of: next) where out.insert(base).inserted { work.append(base) }
        }
        return out
    }

    /// Whether the written type `text` is `name`, or an alias of a type or composition that has `name` in it.
    private func denotes(_ text: String, _ name: String) -> Bool {
        text == name || facts.typeAliases[text].map { TypeText.names(in: $0).contains(name) } ?? false
    }
}
