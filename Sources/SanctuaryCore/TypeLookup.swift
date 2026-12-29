/// Types of expressions from the declarations the analysed sources show. No compiler facts are used, so the
/// answer is nil whenever a step is not written down (an inferred closure parameter, a framework call).
extension Solver {
    /// The type of `shape` inside `f`, as written.
    func typeText(_ shape: ValueShape, in f: FuncInfo, depth: Int = 0) -> String? {
        guard depth < 12 else { return nil }
        switch shape {
        case .unknown: return nil
        case .type(let t): return resolvedAlias(t)
        case .name(let n): return nameType(n, in: f, depth: depth)
        case .element(let base):
            guard let t = typeText(base, in: f, depth: depth + 1) else { return nil }
            return TypeText.element(t)
        case .member(let base, let name):
            if name == "self" { return typeText(base, in: f, depth: depth + 1) }
            guard let t = typeText(base, in: f, depth: depth + 1) else { return nil }
            if let known = Self.standardMember(name, of: t) { return known }
            return propertyType(name, of: TypeText.simpleName(t), in: f, depth: depth + 1)
        case .call(let base, let name):
            guard let base else {
                return returnType(name, of: f.typeName, in: f) ?? returnType(name, of: nil, in: f)
            }
            guard let t = typeText(base, in: f, depth: depth + 1) else { return nil }
            return Self.standardMember(name, of: t) ?? returnType(name, of: TypeText.simpleName(t), in: f)
        }
    }

    private func resolvedAlias(_ text: String) -> String {
        facts.typeAliases[TypeText.core(text)] ?? text
    }

    private func nameType(_ name: String, in f: FuncInfo, depth: Int) -> String? {
        if name == "self" || name == "Self" { return f.typeName }
        var cur: FuncInfo? = f
        while let c = cur {
            if let shapes = c.bindings[name] {
                let types = shapes.map { typeText($0, in: c, depth: depth + 1) }
                // A name bound twice in different scopes has a type only when the bindings agree.
                return types.dropFirst().allSatisfy { $0 == types[0] } ? types[0] : nil
            }
            cur = c.parent
        }
        if let t = f.typeName, let own = propertyType(name, of: t, in: f, depth: depth + 1) { return own }
        if facts.typeNames.contains(name) { return name }
        return propertyType(name, of: "", in: f, depth: depth + 1)
    }

    private func propertyType(_ name: String, of type: String, in f: FuncInfo, depth: Int) -> String? {
        guard let shape = facts.propertyShapes[type]?[name] else { return nil }
        if case .type(let t) = shape { return resolvedAlias(t) }
        return depth < 12 ? typeText(shape, in: f, depth: depth + 1) : nil
    }

    /// The declared result of the one function of that name and owner; nil when overloads differ.
    private func returnType(_ name: String, of type: String?, in f: FuncInfo) -> String? {
        let results = Set((byName[name] ?? []).filter { $0.typeName == type }.map { $0.result ?? "Void" })
        return results.count == 1 ? results.first.map(resolvedAlias) : nil
    }

    /// The type a standard collection's member has, when it matters for iteration order.
    private static func standardMember(_ name: String, of type: String) -> String? {
        let ordered: Set<String> = [
            "map", "compactMap", "flatMap", "sorted", "reversed", "enumerated", "prefix", "suffix",
            "dropFirst",
            "dropLast", "indices", "split", "shuffled", "zip",
        ]
        let same: Set<String> = [
            "filter", "union", "intersection", "subtracting", "symmetricDifference", "merging", "mapValues",
            "compactMapValues", "lazy",
        ]
        if TypeText.isUnordered(type) {
            if same.contains(name) { return type }
            if name == "keys" || name == "values" { return TypeText.view(name, of: type) }
            // What they return is a list; that its order varies is charged to the call itself.
            return ordered.contains(name) ? "[_]" : nil
        }
        guard TypeText.element(type) != nil || TypeText.core(type) == "[_]" else { return nil }
        if name == "element", let e = TypeText.element(type) { return e }
        if ["first", "last", "randomElement", "min", "max"].contains(name) { return TypeText.element(type) }
        if ["filter", "sorted", "reversed", "prefix", "suffix", "dropFirst", "dropLast"].contains(name) {
            return type
        }
        return ordered.contains(name) ? "[_]" : nil
    }
}
