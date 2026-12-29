/// Names that neither the sources nor the catalog explain: `.unknown`, never pure by omission.
extension Solver {
    /// Members every type has, which run no code.
    private static let builtinMembers: Set<String> = [
        "self", "Type", "Protocol", "init", "allCases", "rawValue",
        // Elements of the tuples the standard library returns.
        "inserted", "memberAfterInsert", "offset", "element", "key", "value", "quotient", "remainder",
        "partialValue", "overflow", "high", "low", "output", "exponent", "significand",
    ]

    /// A property or method the index says nothing about (the toolchain leaves out some symbols, such as
    /// `String.hashValue`) is read by name, as in syntactic mode.
    func collectUnindexed(_ f: FuncInfo, _ ix: IndexData) {
        for site in f.calls where site.kind == .member && site.isReference && !isInactive(site.loc) {
            guard ix.occurrences[LocKey(site.loc)] == nil, isUnexplained(site) else { continue }
            if site.name == "hashValue" {
                addNondeterminism(site.display, at: site.loc, in: f)
            } else if !isKnownReference(site, in: f) {
                addUnknownReference(site, in: f)
            }
        }
    }

    /// Syntactic mode: a member reference whose name no declaration of the sources and no catalog entry has.
    func collectUnknownReferences(_ f: FuncInfo) {
        for site in f.calls where site.kind == .member && site.isReference {
            guard isUnexplained(site) else { continue }
            addDynamicLookup(site, in: f)
            if !isKnownReference(site, in: f) { addUnknownReference(site, in: f) }
        }
    }

    private func isUnexplained(_ site: CallSite) -> Bool {
        !Self.builtinMembers.contains(site.name) && site.name.first?.isNumber != true
            && site.name.first?.isUppercase != true
    }

    private func isKnownReference(_ site: CallSite, in f: FuncInfo) -> Bool {
        let name =
            site.name.hasPrefix("$") || site.name.hasPrefix("_") ? String(site.name.dropFirst()) : site.name
        if facts.memberNames.contains(site.name) || facts.memberNames.contains(name) { return true }
        if site.implicitMember, Catalog.swiftUIImplicitMembers.contains(name) { return true }
        let shape = facts.receivers[LocKey(site.loc)]?.shape
        let type = shape.flatMap { typeText($0, in: f) }.map(TypeText.simpleName)
        if let type, facts.dynamicMemberTypes.contains(type) { return true }
        if config.pureTextConversions, TextConversions.memberNames.contains(site.name) { return true }
        // `FileManager.default.currentDirectoryPath`: the catalog entry for the type is charged at `default`.
        if let root = shape?.root, Catalog.entries["\(root).*"] != nil { return true }
        if byName[site.name] != nil || props[site.name] != nil || facts.enumCases.contains(site.name) {
            return true
        }
        return Catalog.lookup(
            qualifier: site.qualifier, bare: false, name: site.name, labels: site.refLabels, extra: extra,
            hit: noteAssumption) != nil
    }

    /// `value.name` on a type declared `@dynamicMemberLookup` runs its subscript when the type has no such member.
    private func addDynamicLookup(_ site: CallSite, in f: FuncInfo) {
        guard !facts.dynamicMemberTypes.isEmpty else { return }
        let type = facts.receivers[LocKey(site.loc)]?.shape.flatMap { typeText($0, in: f) }.map(
            TypeText.simpleName)
        if let type, !facts.dynamicMemberTypes.contains(type) || facts.propertyShapes[type]?[site.name] != nil
        {
            return
        }
        let lookups = (props["subscript"] ?? []).filter {
            $0.params.first?.label == "dynamicMember" && (type == nil || $0.typeName == type)
        }
        addEdge(f, site, lookups)
    }

    private func addUnknownReference(_ site: CallSite, in f: FuncInfo) {
        countUnknown(site.display, in: f)
        addIntrinsic(f, "unknown", Witness(site: site, via: nil, leaf: site.display, unknown: true))
    }
}
