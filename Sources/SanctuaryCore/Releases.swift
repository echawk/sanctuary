/// Where the last reference to a value may go: `deinit` runs there, and the source shows no call.
///
/// Making an object charges its `deinit` to the function that makes it (`addConstructionEdge`). A function that is
/// handed a value may still be the one that drops it: it consumes a parameter, or it overwrites or empties a variable
/// the caller owns.
extension Solver {
    func addReleasedValues(_ f: FuncInfo) {
        guard !finalisers.isEmpty else { return }
        for p in f.params {
            let owned = ["consuming ", "__owned ", "inout ", "sending "].contains { p.type.hasPrefix($0) }
            if owned {
                addRelease(of: p.type, name: p.nameLoc.map { _ in "a parameter" } ?? "self", at: f.loc, in: f)
            }
        }
        for ref in f.propRefs where ref.access != .read {
            // An initialiser gives a property its first value: nothing is released.
            if f.kind == .initializer, ref.bare || ref.qualifier == "self" { continue }
            // A local: charged where its value was made or passed in.
            if ref.bare, f.locals.contains(ref.name) { continue }
            let owner = facts.receivers[LocKey(ref.loc)]?.shape.flatMap { typeText($0, in: f) } ?? f.typeName
            guard let owner, let shape = facts.propertyShapes[TypeText.simpleName(owner)]?[ref.name] else {
                continue
            }
            addRelease(of: typeText(shape, in: f), name: "'\(ref.name)'", at: ref.loc, in: f)
        }
        for site in f.calls where site.kind == .member && Self.removers.contains(site.name) {
            guard let shape = facts.receivers[LocKey(site.nameLoc ?? site.loc)]?.shape else { continue }
            if let root = shape.root, f.madeHere.contains(root) { continue }
            addRelease(of: typeText(shape, in: f), name: "a collection", at: site.loc, in: f)
        }
    }

    private static let removers: Set<String> = [
        "removeAll", "removeFirst", "removeLast", "remove", "removeValue", "removeSubrange", "popFirst",
        "popLast",
        "updateValue", "update", "replaceSubrange", "subtract", "formIntersection", "take",
    ]

    private func addRelease(of type: String?, name: String, at loc: SourceLoc, in f: FuncInfo) {
        let site = CallSite(
            loc: loc, kind: .bare, qualifier: nil, name: "deinit", labels: nil,
            display: "deinit of the value \(name) held")
        addEdge(f, site, released(by: type))
    }

    /// The `deinit`s that dropping a value of `type` may run: those of every source type it is made of, and all of them
    /// when the source does not show the type. A type parameter is charged where the caller passes its value.
    private func released(by type: String?) -> [FuncInfo] {
        guard let type else { return finalisers.values.flatMap { $0 } }
        var seen: Set<String> = []
        var work = TypeText.names(in: type)
        var out: [FuncInfo] = []
        while let name = work.popLast() {
            guard seen.insert(name).inserted else { continue }
            if let alias = facts.typeAliases[name] { work += TypeText.names(in: alias) }
            guard facts.typeNames.contains(name) else { continue }
            out += finalisers[name] ?? []
            for case .type(let part) in (facts.propertyShapes[name] ?? [:]).values {
                work += TypeText.names(in: part)
            }
            work += (facts.payloads[name] ?? []).flatMap(TypeText.names)
            // An existential or a base class may hold any conforming type.
            work += facts.conforms.filter { $0.value.contains(name) }.keys.map(TypeText.simpleName)
        }
        return out
    }
}
