/// Results that differ from run to run on the same input (design decision 26).
///
/// The standard library seeds its hash function per process, so the iteration order of a `Set` or `Dictionary`, a
/// `hashValue` and the result of a `Hasher` change between runs, and an object's address does too. A function that
/// lets one of them out is not a function of its arguments: it has the effect `.nondeterministic`, which `.random`
/// covers. Looking an element up, counting, combining sets and sorting do not depend on the order.
extension Solver {
    static let nondeterministic = "nondeterministic"

    /// Members of `Set`, `Dictionary` and their views whose result does not depend on the order.
    static let orderFree: Set<String> = [
        "init", "contains", "count", "isEmpty", "insert", "remove", "update", "updateValue", "removeValue",
        "removeAll", "union", "formUnion", "intersection", "formIntersection", "subtracting", "subtract",
        "symmetricDifference", "formSymmetricDifference", "isSubset", "isSuperset", "isDisjoint",
        "isStrictSubset", "isStrictSuperset", "merge", "merging", "mapValues", "compactMapValues", "filter",
        "sorted", "min", "max", "allSatisfy", "keys", "values", "subscript", "==", "!=", "hash",
        "reserveCapacity", "capacity", "forEach", "isUniquelyReferenced", "underestimatedCount",
        // Task groups: child tasks finish in any order, and these do not show it.
        "addTask", "addTaskUnlessCancelled", "waitForAll", "cancelAll", "isCancelled", "makeAsyncIterator",
        // Random already says more.
        "randomElement", "shuffled",
    ]

    /// Standard functions and initialisers that read an argument as a sequence, in its order.
    private static let sequenceReaders: Set<String> = [
        "Array", "ContiguousArray", "ArraySlice", "String", "Data", "AnySequence", "AnyCollection", "NSArray",
        "NSOrderedSet", "zip", "append", "insert", "replaceSubrange", "elementsEqual", "starts",
        "lexicographicallyPrecedes", "joined", "encode", "appending",
    ]

    /// USR prefixes of the unordered collections, as the index names a receiver type.
    static func isUnorderedUSR(_ usr: String) -> Bool {
        usr == "s:Sh" || usr == "s:SD" || usr.hasPrefix("s:SD4Keys") || usr.hasPrefix("s:SD6Values")
            || usr.hasPrefix("s:Sh5Index") || usr.hasPrefix("s:SD5Index")
            || usr == "s:ScG" || usr == "s:Scg"  // TaskGroup, ThrowingTaskGroup
    }

    /// Whether a resolved call or property of a set or dictionary shows its order.
    func showsOrder(_ o: IndexOcc, _ qn: QualifiedName, at loc: SourceLoc, in f: FuncInfo) -> Bool {
        let member = QualifiedNames.baseName(of: o.name)
        if isOrderFree(at: loc, in: f) { return false }
        let stateful = facts.statefulCalls.contains(LocKey(loc))
        guard stateful || !Self.orderFree.contains(member) else {
            return member == "subscript" && isPositional(o)
        }
        if o.relations.contains(where: { $0.roles.contains(.receivedBy) && Self.isUnorderedUSR($0.usr) }) {
            return true
        }
        let owners = qn.components.dropLast()
        if owners.last?.hasSuffix("TaskGroup") == true, member != "init" { return true }
        return owners.starts(with: ["Swift", "Set"]) || owners.starts(with: ["Swift", "Dictionary"])
    }

    /// Whether the call at `loc` passes its result where order is lost, or adds up integers.
    private func isOrderFree(at loc: SourceLoc, in f: FuncInfo) -> Bool {
        let key = LocKey(loc)
        if facts.orderFreeUses.contains(key) { return true }
        return facts.sums[key].map { isInteger(.element($0), in: f) } ?? false
    }

    private func isInteger(_ shape: ValueShape, in f: FuncInfo) -> Bool {
        typeText(shape, in: f).map(TypeText.isInteger) ?? false
    }

    /// `set[index]` and `dictionary[index]` take a position; `dictionary[key]` does not.
    private func isPositional(_ o: IndexOcc) -> Bool {
        o.usr.hasPrefix("s:Sh") || o.usr.hasPrefix("s:SDyx3key_q_5valuetSD5Index")
    }

    /// Where a hash value or an address becomes an ordinary value.
    static let seededMembers: Set<String> = ["hashValue", "finalize"]

    func readsSeed(_ o: IndexOcc, _ qn: QualifiedName) -> Bool {
        let member = QualifiedNames.baseName(of: o.name)
        if Self.seededMembers.contains(member) {
            return member == "hashValue" || qn.components.contains("Hasher")
        }
        if qn.detail.contains("ObjectIdentifier") {
            return member == "<" || member == "debugDescription"
                || (member == "init" && qn.signature == "(bitPattern:)")
        }
        return false
    }

    func addNondeterminism(_ what: String, at loc: SourceLoc, in f: FuncInfo) {
        let site = CallSite(loc: loc, kind: .member, qualifier: nil, name: what, labels: nil, display: what)
        addIntrinsic(f, Self.nondeterministic, Witness(site: site, via: nil, leaf: what))
    }

    // MARK: found in the syntax

    /// A loop over a set or dictionary, and one passed to code that reads it as a sequence.
    func collectUnorderedValues(_ f: FuncInfo) {
        let makesGroup = f.calls.contains { $0.name.hasPrefix("with") && $0.name.hasSuffix("TaskGroup") }
        for l in f.loops where !(l.orderFree && l.sums.allSatisfy { isInteger($0, in: f) }) {
            if isUnordered(l.sequence, in: f) {
                let what =
                    l.isAsync ? "the order in which child tasks finish" : "the order of a Set or Dictionary"
                addNondeterminism(what, at: l.loc, in: f)
            } else if l.isAsync, makesGroup, typeText(l.sequence, in: f) == nil {
                addNondeterminism("the order in which child tasks may finish", at: l.loc, in: f)
            }
        }
        for site in f.calls where site.labels != nil && site.kind != .op {
            if isOrderFree(at: site.nameLoc ?? site.loc, in: f) { continue }
            for (i, arg) in site.args.enumerated()
            where arg.shape != .unknown && isUnordered(arg.shape, in: f) {
                if takesSequence(site, argument: i, in: f) {
                    addNondeterminism("the order of a Set or Dictionary", at: site.loc, in: f)
                }
            }
        }
        for (shape, loc) in f.orderedUses where isUnordered(shape, in: f) {
            addNondeterminism("the order of a Set or Dictionary", at: loc, in: f)
        }
    }

    func isUnordered(_ shape: ValueShape, in f: FuncInfo) -> Bool {
        typeText(shape, in: f).map(TypeText.isUnordered) ?? false
    }

    /// Whether the callee sees the argument as a sequence of elements rather than as a set or dictionary.
    private func takesSequence(_ site: CallSite, argument i: Int, in f: FuncInfo) -> Bool {
        let own = site.kind == .bare && site.name.first?.isUppercase == true
        let sources = (byName[own ? "init" : site.name] ?? []).filter {
            (!own || $0.typeName == site.name) && $0.accepts(site.labels ?? [])
        }
        let label = site.labels?[i] ?? "_"
        let params = sources.flatMap(\.params).filter { $0.label == label }
        if !params.isEmpty {
            return params.contains { !TypeText.isUnordered(resolved($0.type)) && !keepsValue($0.type) }
        }
        guard sources.isEmpty, !facts.typeNames.contains(site.name) else { return false }
        // `insert(set)` stores the set; `insert(contentsOf: set, at: 0)` copies its elements in order.
        if ["append", "insert", "appending"].contains(site.name) { return label == "contentsOf" }
        return Self.sequenceReaders.contains(site.name)
    }

    private func resolved(_ type: String) -> String { facts.typeAliases[TypeText.core(type)] ?? type }

    /// A parameter of a type that keeps the collection whole (`some Hashable`, a generic with no sequence bound).
    private func keepsValue(_ type: String) -> Bool {
        !["Sequence", "Collection", "Iterator", "Any"].contains { type.contains($0) }
            && !facts.typeParameterNames.contains(TypeText.core(type))
    }

    /// Members of a set or dictionary, by name (syntactic mode).
    func collectNamedOrder(_ f: FuncInfo) {
        for site in f.calls where site.kind == .member && !site.sourceOnly && site.callback == nil {
            let at = site.nameLoc ?? site.loc
            if site.name == "hashValue" || (site.name == "finalize" && site.labels == []) {
                addNondeterminism(site.display, at: site.loc, in: f)
            }
            let stateful = facts.statefulCalls.contains(LocKey(at))
            guard stateful || !Self.orderFree.contains(site.name), !isOrderFree(at: at, in: f),
                let shape = facts.receivers[LocKey(at)]?.shape,
                isUnordered(shape, in: f)
            else { continue }
            addNondeterminism(site.display, at: site.loc, in: f)
        }
    }
}
