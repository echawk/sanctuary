/// Framework code that calls back into source: `sorted()` calls a source `<`, `Set.insert` its `hash(into:)`
/// and `==`, `JSONEncoder.encode` a source `encode(to:)`, a `for` loop a source iterator, string
/// interpolation a source `description`. The call is to the framework, so the source implementation
/// is invisible unless the framework API is mapped to the conformances it uses.
///
/// Neither mode knows the receiver's element type (the index records the generic call, not its
/// arguments), so a trigger adds every source implementation of the protocol's requirement, found by the
/// conformances the sources declare. That is sound and, as with `for await`, imprecise.
enum CallbackKind: CaseIterable {
    case ordering, equality, hashing, encoding, decoding, iteration, description

    /// Protocols whose conformance implies the requirement is used by the framework.
    var protocols: Set<String> {
        switch self {
        case .ordering: return ["Comparable"]
        case .equality: return ["Equatable", "Hashable", "Comparable"]
        case .hashing: return ["Hashable"]
        case .encoding: return ["Encodable", "Codable"]
        case .decoding: return ["Decodable", "Codable"]
        case .iteration:
            return [
                "Sequence", "IteratorProtocol", "Collection", "BidirectionalCollection",
                "RandomAccessCollection", "MutableCollection", "RangeReplaceableCollection",
            ]
        case .description:
            return ["CustomStringConvertible", "CustomDebugStringConvertible", "LosslessStringConvertible"]
        }
    }
}

enum FrameworkCallbacks {
    /// Triggers by member or function name. A name here is only a trigger: it adds source
    /// implementations of the protocol, and does nothing when there are none.
    static let names: [CallbackKind: Set<String>] = [
        .ordering: [
            "sorted", "sort", "min", "max", "contains", "lexicographicallyPrecedes", "clamped", ">", "<=",
            ">=", "...", "..<", "binarySearch", "partitioningIndex",
        ],
        .equality: [
            "contains", "firstIndex", "lastIndex", "index", "starts", "elementsEqual", "split", "!=", "==",
            "removeAll", "difference", "lastRange", "ranges", "firstRange", "trimmingPrefix", "replacing",
        ],
        .hashing: [
            "insert", "remove", "update", "updateValue", "removeValue", "formUnion", "union", "intersection",
            "subtracting", "symmetricDifference", "formIntersection", "subtract", "isSubset", "isSuperset",
            "isDisjoint", "isStrictSubset", "isStrictSuperset", "merge", "merging", "Set", "Dictionary",
            "subscript", "contains", "grouping", "uniqueKeysWithValues", "uniquingKeysWith",
        ],
        .encoding: ["encode", "encodeIfPresent", "encodeConditional"],
        .decoding: ["decode", "decodeIfPresent"],
        .iteration: [
            "map", "flatMap", "compactMap", "filter", "reduce", "forEach", "allSatisfy", "first",
            "enumerated",
            "joined", "Array", "Set", "Dictionary", "contains", "prefix", "dropFirst", "sorted", "min",
            "max", "reversed", "lazy", "makeIterator", "+", "+=", "append", "zip",
        ],
        .description: ["print", "debugPrint", "dump", "describing", "reflecting", "appendInterpolation"],
    ]

    static func kinds(named name: String, labels: [String]?) -> [CallbackKind] {
        var out: [CallbackKind] = []
        for (k, set) in names where set.contains(name) {
            if k == .description, name == "describing" || name == "reflecting" { continue }
            out.append(k)
        }
        if let labels, labels.contains("describing") || labels.contains("reflecting") {
            out.append(.description)
        }
        return out.sorted { "\($0)" < "\($1)" }
    }
}

extension Solver {
    /// Source implementations that the standard library or Foundation may call for `kind`, from code in the
    /// package of `f`.
    /// The project reaches the project's implementations and a dependency function those of its own package.
    /// Without this, every `==`, `hash(into:)`, `description` and `encode(to:)` of every analysed dependency would be
    /// a callee of every `Set.insert` and string interpolation, and the effects of all of them would reach all code
    /// (`docs/design.md`). The cost: a project call that makes the library call a dependency type's
    /// implementation is not seen.
    func callbackTargets(_ kind: CallbackKind, from f: FuncInfo) -> [FuncInfo] {
        // Text conversions are pure by convention: a dispatch through their requirements takes the bound.
        if kind == .description, config.pureTextConversions { return [] }
        if let cached = callbackCache[kind]?[f.package] { return cached }
        let nodes: [FuncInfo]
        switch kind {
        case .ordering: nodes = implementations(named: "<", labels: ["_", "_"], kind: kind)
        case .equality: nodes = implementations(named: "==", labels: ["_", "_"], kind: kind)
        case .hashing:
            nodes =
                implementations(named: "hash", labels: ["into"], kind: kind)
                + implementations(named: "==", labels: ["_", "_"], kind: .equality)
        case .encoding: nodes = implementations(named: "encode", labels: ["to"], kind: kind)
        case .decoding: nodes = implementations(named: "init", labels: ["from"], kind: kind)
        case .iteration:
            nodes =
                implementations(named: "makeIterator", labels: [], kind: kind)
                + implementations(named: "next", labels: [], kind: kind)
        case .description:
            nodes =
                (props["description"] ?? []).filter { $0.kind == .getter && conformsFor($0, kind) }
                + (props["debugDescription"] ?? []).filter { $0.kind == .getter && conformsFor($0, kind) }
        }
        let scoped = nodes.filter { $0.package == f.package }
        callbackCache[kind, default: [:]][f.package] = scoped
        return scoped
    }

    private func implementations(named name: String, labels: [String], kind: CallbackKind) -> [FuncInfo] {
        (byName[name] ?? []).filter {
            ($0.kind == .function || $0.kind == .initializer) && $0.hasBody && $0.labels == labels
                && conformsFor($0, kind)
        }
    }

    /// A free function (an operator written outside the type) may implement any conformance.
    private func conformsFor(_ f: FuncInfo, _ kind: CallbackKind) -> Bool {
        guard let t = f.typeName else { return true }
        return kind.protocols.contains { t == $0 || conforms(f, to: $0) }
    }

    /// Callbacks triggered by a call or reference named `name`.
    func callbackTargets(
        named name: String, labels: [String]?, from f: FuncInfo, decodes: String? = nil,
        qualifier: String? = nil
    ) -> [FuncInfo] {
        var seen: Set<Int> = []
        var out: [FuncInfo] = []
        // `Int.max`, `UInt32.max`: a static member of a scalar type runs no source comparison or iterator.
        let scalar =
            qualifier.map { Self.scalarOwners.contains($0) && !facts.typeNames.contains($0) } ?? false
        for k in FrameworkCallbacks.kinds(named: name, labels: labels)
        where !(scalar && [.equality, .ordering, .hashing, .iteration].contains(k)) {
            for n in narrowed(callbackTargets(k, from: f), kind: k, decodes: decodes)
            where seen.insert(n.id).inserted { out.append(n) }
        }
        recordCallbacks(out, from: f)
        return out
    }
}

extension Solver {
    /// Remembers which call edges a framework callback produced, so `sanctuary why` can name them.
    func recordCallbacks(_ nodes: [FuncInfo], from f: FuncInfo) {
        for n in nodes { callbackPairs.insert(f.id << 32 | n.id) }
    }
}

extension Solver {
    /// Callbacks triggered by an external symbol the index recorded (index mode).
    func callbackTargets(
        external qn: QualifiedName, kindOfSymbol o: IndexOcc, from f: FuncInfo, at loc: SourceLoc
    ) -> [FuncInfo] {
        // `decode(T.self)`: the type the syntax of this call names (see `narrowed`).
        let decodes = o.name.hasPrefix("decode") ? f.calls.first { $0.nameLoc == loc }?.decodes : nil
        let base = QualifiedNames.baseName(of: o.name)
        let sig = QualifiedNames.signature(of: o.name)
        let labels =
            sig.isEmpty ? [] : String(sig.dropFirst().dropLast()).split(separator: ":").map(String.init)
        let owner = qn.components.count >= 2 ? qn.components[qn.components.count - 2] : ""
        let name = base == "init" ? owner : base
        let standard = ["Swift", "Foundation", "FoundationEssentials", "_StringProcessing", "_Concurrency"]
        let inStandard = standard.contains(qn.components.first ?? "")
        var kinds = FrameworkCallbacks.kinds(named: name, labels: labels)
        // A generic toolchain function that takes any sequence runs the iterator of a source one, whatever its name
        // (`Array(source)`, `[0] + source`).
        if inStandard, !kinds.contains(.iteration), FrameworkCallbacks.takesSequence(qn.detail) {
            kinds.append(.iteration)
        }
        var seen: Set<Int> = []
        var out: [FuncInfo] = []
        for k in kinds
        where (inStandard || k == .encoding || k == .decoding)
            && indexTriggers(k, name: name, owner: owner, qualified: qn)
            && !(k == .iteration && iteratesStandardCollection(o))
        {
            for n in narrowed(callbackTargets(k, from: f), kind: k, decodes: decodes)
            where seen.insert(n.id).inserted { out.append(n) }
        }
        recordCallbacks(out, from: f)
        return out
    }
}

extension FrameworkCallbacks {
    /// Whether the demangled signature has a parameter constrained to a sequence.
    static func takesSequence(_ demangled: String) -> Bool {
        ["Sequence", "Collection", "IteratorProtocol"].contains { demangled.contains(": Swift.\($0)") }
    }
}

extension Solver {
    /// The receiver is one of the standard library's own collections, whose iterators run no source code.
    private func iteratesStandardCollection(_ o: IndexOcc) -> Bool {
        o.relations.contains { r in
            r.roles.contains(.receivedBy)
                && (["s:Sa", "s:Sh", "s:SD", "s:SS", "s:Ss", "s:SN", "s:Sn"].contains(r.usr)
                    || Self.isUnorderedUSR(r.usr))
        }
    }

    /// Types of the toolchain whose `init(from:)` is known not to call back into source.
    static let toolchainDecodables: Set<String> = [
        "String", "Bool", "Int", "Int8", "Int16", "Int32", "Int64", "UInt", "UInt8", "UInt16", "UInt32",
        "UInt64", "Double", "Float", "UUID", "Date", "Data", "URL", "Decimal",
    ]

    /// `decode(T.self)` calls `T.init(from:)` and no other, so a call that spells `T` reaches that one implementation
    /// instead of every `init(from:)` of the package. Only a name that is certain is narrowed: a source type with an
    /// `init(from:)` of its own (the synthesised one decodes its stored properties, whose types may be any source
    /// type, so it keeps the union), or a toolchain type. A generic parameter, an alias, an associated type or a
    /// name no analysed source declares may stand for any type, and keeps the union.
    func narrowed(_ nodes: [FuncInfo], kind: CallbackKind, decodes: String?) -> [FuncInfo] {
        guard kind == .decoding, let t = decodes, !facts.typeParameterNames.contains(t) else { return nodes }
        if facts.typeNames.contains(t) {
            let own = nodes.filter { $0.typeName == t }
            return own.isEmpty ? nodes : own
        }
        return Self.toolchainDecodables.contains(t) ? [] : nodes
    }
}

extension Solver {
    /// The index shows which iterator a `for` loop uses, so only the standard library's generic `Sequence`
    /// algorithms (a source sequence's own `map`, `filter` are the Sequence extension methods) need the union.
    fileprivate func indexTriggers(
        _ k: CallbackKind, name: String, owner: String, qualified qn: QualifiedName
    ) -> Bool {
        switch k {
        case .iteration:
            return (owner == "Sequence" && name != "makeIterator")
                || FrameworkCallbacks.takesSequence(qn.detail)
        case .equality, .ordering, .hashing:
            if qn.comparesMetatypes { return false }
            if Self.scalarOwners.contains(qn.components.dropFirst().first ?? "") { return false }
            return name != "subscript" || owner == "Dictionary"
        default: return true
        }
    }

    /// Concrete standard-library types whose `==`, `<`, `hash(into:)` and algorithms compare their own scalars:
    /// no source implementation runs. Containers and protocols (`Array.==`, `Equatable.!=`) are not listed, they
    /// compare elements of any type.
    static let scalarOwners: Set<String> = [
        "Int", "Int8", "Int16", "Int32", "Int64", "UInt", "UInt8", "UInt16", "UInt32", "UInt64", "Double",
        "Float", "Float16", "Float80", "Bool", "Character", "String", "Substring", "Unicode", "StaticString",
        "Date", "UUID", "URL", "Decimal", "Duration",
    ]
}
