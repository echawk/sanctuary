/// `for` loops in index mode.
extension Solver {
    /// Whether the index records the iterator a loop uses depends on the toolchain (Swift 6.4 does, 6.1 does not).
    /// Where it does not, the loop runs the iterators its sequence's type may have: those of a type the source
    /// names, none for a standard collection, and otherwise every source implementation (as in syntactic mode).
    func collectLoops(_ f: FuncInfo, _ ix: IndexData) {
        for l in f.loops where !isInactive(l.loc) {
            let recorded = (ix.occurrences[LocKey(l.loc)] ?? []).contains { $0.isCallable }
            if recorded { continue }
            let type = typeText(l.sequence, in: f)
            if let type, !l.isAsync, TypeText.isUnordered(type) || TypeText.element(type) != nil { continue }
            let targets = iterators(of: type, isAsync: l.isAsync, from: f)
            let what = l.isAsync ? "for await (next())" : "for in (makeIterator(), next())"
            let site = CallSite(
                loc: l.loc, kind: .member, qualifier: nil, name: "next", labels: [], display: what)
            addEdge(f, site, targets)
        }
    }

    /// The source functions a loop over a value of `type` may run.
    private func iterators(of type: String?, isAsync: Bool, from f: FuncInfo) -> [FuncInfo] {
        let all = isAsync ? asyncIterators(from: f) : callbackTargets(.iteration, from: f)
        guard let type else { return all }
        let name = TypeText.simpleName(type)
        let standard: Set<String> = ["AsyncStream", "AsyncThrowingStream", "TaskGroup", "ThrowingTaskGroup"]
        if standard.contains(name) { return [] }
        guard facts.typeNames.contains(name), !facts.protocolNames.contains(name),
            !facts.typeParameterNames.contains(name)
        else { return all }
        let own = all.filter { $0.typeName == name }
        guard let maker = own.first(where: { $0.name != "next" }) else { return own.isEmpty ? all : own }
        // The iterator is another type: a source one runs its `next()`, a standard one runs no source code.
        let result = maker.result ?? ""
        let made = TypeText.simpleName(result)
        let hidden = result.isEmpty || result.hasPrefix("some ") || result.hasPrefix("any ")
        if hidden || ["Iterator", "AsyncIterator", "Self"].contains(made) { return all }
        return own + all.filter { $0.name == "next" && $0.typeName == made && made != name }
    }

    private func asyncIterators(from f: FuncInfo) -> [FuncInfo] {
        let made = (byName["makeAsyncIterator"] ?? []).filter {
            $0.hasBody && conforms($0, to: "AsyncSequence")
        }
        let next = (byName["next"] ?? []).filter { $0.hasBody && conforms($0, to: "AsyncIteratorProtocol") }
        return (made + next).filter { $0.package == f.package }
    }
}
