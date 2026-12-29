/// Members the compiler writes for a type: `==`, `<`, `hash(into:)`, `encode(to:)` and `init(from:)`.
///
/// The compiler's version does the same to every stored property and enum payload, so it runs whatever the types of
/// those declare. The sources show the types, and the parts of those types in turn.
extension Solver {
    /// The source functions behind the derived `member` of `type`.
    func derived(_ member: String, of type: String) -> [FuncInfo] {
        let name = QualifiedNames.baseName(of: member)
        let base: String
        switch name {
        case "==", "__derived_struct_equals", "__derived_enum_equals": base = "=="
        case "<", "__derived_enum_less_than": base = "<"
        case "hash", "hashValue": base = "hash"
        case "encode": base = "encode"
        case "init" where member.hasPrefix("init(from:"): base = "init"
        default: return []
        }
        let all = (byName[base] ?? []).filter { $0.hasBody && (base != "init" || $0.labels == ["from"]) }
        guard !all.isEmpty, let parts = parts(of: type) else { return all }
        return all.filter { $0.typeName.map(parts.contains) ?? true }
    }

    /// The source types a value of `type` holds, at any depth; nil when a property's type is not written down.
    private func parts(of type: String) -> Set<String>? {
        var seen: Set<String> = []
        var work = [type]
        while let name = work.popLast() {
            guard seen.insert(name).inserted else { continue }
            if let alias = facts.typeAliases[name] { work += TypeText.names(in: alias) }
            for shape in (facts.propertyShapes[name] ?? [:]).values {
                guard case .type(let text) = shape else { return nil }
                work += TypeText.names(in: text)
            }
            work += (facts.payloads[name] ?? []).flatMap(TypeText.names)
        }
        return seen
    }
}
