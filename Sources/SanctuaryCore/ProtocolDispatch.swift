/// Dispatch through a protocol requirement (decision 16 of `docs/design.md`).
///
/// An annotated requirement is the bound: it alone is the target. An unannotated requirement of a
/// `public`, `open` or `package` protocol may have conformances in modules we cannot see, so a call
/// through it is `.unknown` (the top effect: other modules may implement it) and the call site gets a
/// warning. An unannotated requirement of an internal, fileprivate or private protocol stands for the
/// conformances found in the analysed files (`.unknown` only when there are none).
extension Solver {
    /// What a call through the requirements among a call's candidates resolves to.
    struct RequirementDispatch {
        /// Targets whose effects are inherited: the bound, or the known implementations.
        var targets: [FuncInfo]
        /// Effects of the call itself.
        var effects: [EffectName]
        /// Why `.unknown` is among `effects`, when it is (see `Witness.origin`).
        var origin: String?
    }

    /// `candidates` are the nodes a call may run: requirements plus implementations. Calls with no
    /// requirement among them are returned unchanged. `site` is where to warn. `nameBased` is set for
    /// syntactic resolution, where same-named functions that do not implement the protocol are also
    /// candidates and must not hide the lack of an implementation.
    func dispatchThroughRequirements(
        _ candidates: [FuncInfo], at site: SourceLoc, nameBased: Bool
    ) -> RequirementDispatch {
        let reqs = candidates.filter { $0.kind.isRequirement }
        if reqs.isEmpty { return dispatchToOverrides(candidates, at: site) }
        let annotated = reqs.filter { $0.declared != nil }
        if !annotated.isEmpty { return RequirementDispatch(targets: annotated, effects: [], origin: nil) }
        let others = candidates.filter { !$0.kind.isRequirement }
        if let open = reqs.first(where: { isOpenProtocol($0.typeName) }) {
            warnOnce(ProtocolDispatch.warning(at: site, requirement: open))
            // The known implementations stay targets: `.unknown` does not cover them, it is the top effect.
            let origin = "unannotated requirement of public protocol '\(open.typeName ?? "?")'"
            return RequirementDispatch(targets: others, effects: ["unknown"], origin: origin)
        }
        let implemented = reqs.contains { isImplemented($0, among: others, nameBased: nameBased) }
        let origin = "unannotated requirement with no conformance in the analysed files"
        return RequirementDispatch(
            targets: others, effects: implemented ? [] : ["unknown"], origin: implemented ? nil : origin)
    }

    /// Whether the analysed files show what a call through `requirement` runs. A property requirement may be met by a
    /// stored property, which is not a node, so a conforming type is enough.
    private func isImplemented(_ requirement: FuncInfo, among others: [FuncInfo], nameBased: Bool) -> Bool {
        if requirement.kind == .propertyRequirement {
            let proto = requirement.typeName ?? ""
            return !others.isEmpty
                || facts.conforms.keys.contains { $0 != proto && conforms(path: $0, to: proto) }
        }
        return nameBased ? others.contains { implements($0, requirement) } : !others.isEmpty
    }

    /// An `open` member may be overridden in a module the analysis cannot see, so an unannotated one is `.unknown`,
    /// like an unannotated requirement of a public protocol. An annotation is the bound every override must keep.
    private func dispatchToOverrides(_ candidates: [FuncInfo], at site: SourceLoc) -> RequirementDispatch {
        guard
            let open = candidates.first(where: {
                $0.isOpenMember && $0.declared == nil && !($0.isDependency && config.dependencies == .all)
            })
        else { return RequirementDispatch(targets: candidates, effects: [], origin: nil) }
        let origin = "unannotated open member of class '\(open.typeName ?? "?")'"
        return RequirementDispatch(targets: candidates, effects: ["unknown"], origin: origin)
    }

    func isOpenProtocol(_ name: String?) -> Bool {
        guard let name else { return false }
        if facts.publicProtocols.contains(name) { return true }
        return config.dependencies != .all && facts.dependencyProtocols.contains(name)
    }

    /// Whether `f` is a conformance's method or a protocol-extension default of `requirement`'s protocol.
    private func implements(_ f: FuncInfo, _ requirement: FuncInfo) -> Bool {
        guard let owner = f.typeName, let proto = requirement.typeName, f.labels == requirement.labels else {
            return false
        }
        return owner == proto || conforms(f, to: proto)
    }

    /// Whether the type declared at `typePath` (`Parent.Storage`) conforms to, or inherits from, `proto`.
    /// Keyed by the nested path, so two `Storage` types in different parents are two types.
    func conforms(path: String, to proto: String, seen: Set<String> = []) -> Bool {
        guard !seen.contains(path) else { return false }
        let direct = directConformances(of: path)
        return direct.contains(proto)
            || direct.contains { conforms(path: $0, to: proto, seen: seen.union([path])) }
    }

    /// Whether `f`'s owning type conforms to `proto`.
    func conforms(_ f: FuncInfo, to proto: String) -> Bool {
        guard let p = f.typePath else { return false }
        return conforms(path: p, to: proto)
    }

    /// The names a type path inherits directly. A key matches when it is the path itself, or when one of the
    /// two spells more qualifiers than the other (`extension Module.Parent.Storage` against the declaration
    /// `Parent.Storage`): a declaration-key is always complete, an extension may be written shorter or longer,
    /// and a missed conformance would be unsound, so the match errs towards joining.
    func directConformances(of path: String) -> Set<String> {
        if let hit = conformanceCache[path] { return hit }
        if conformKeysByLast == nil {
            var idx: [Substring: [String]] = [:]
            for k in facts.conforms.keys {
                idx[k.split(separator: ".").last ?? Substring(k), default: []].append(k)
            }
            conformKeysByLast = idx
        }
        var out: Set<String> = []
        // An alias stands for the types it names: `typealias Both = Named & Sized`.
        defer { for a in out { out.formUnion(facts.typeAliases[a].map { TypeText.names(in: $0) } ?? []) } }
        let last = path.split(separator: ".").last ?? Substring(path)
        for k in conformKeysByLast?[last] ?? []
        where k == path || k.hasSuffix("." + path) || path.hasSuffix("." + k) {
            out.formUnion(facts.conforms[k] ?? [])
        }
        conformanceCache[path] = out
        return out
    }

    private func warnOnce(_ d: Diagnostic) {
        if dispatchWarnings.insert("\(d.loc.file):\(d.loc.line):\(d.loc.column):\(d.message)").inserted {
            diagnostics.append(d)
        }
    }
}

enum ProtocolDispatch {
    static func warning(at loc: SourceLoc, requirement r: FuncInfo) -> Diagnostic {
        let message =
            "call to '\(r.qualifiedName)' dispatches through unannotated requirement of public protocol "
            + "'\(r.typeName ?? "?")'; assuming '.unknown'"
        return Diagnostic(
            loc: loc, severity: .warning, message: message, group: .unannotatedProtocolRequirement,
            notes: [.init(loc: r.loc, message: "annotate the requirement with @Pure or @Effects(...)")])
    }
}

/// `for await` over a source `AsyncSequence` (index mode).
extension Solver {
    /// The index records `for await` as an implicit reference to the standard library's default
    /// `AsyncIteratorProtocol.next(isolation:)`, which calls the iterator's own `next()`, and nothing links
    /// the two. When the same `for await` also calls a source `makeAsyncIterator()`, the iterator is a
    /// source type, so every source `next()` of an `AsyncIteratorProtocol` conformance is a possible callee.
    func sourceIteratorNexts(for o: IndexOcc, at key: LocKey, _ ix: IndexData, from f: FuncInfo) -> [FuncInfo]
    {
        guard o.name == "next(isolation:)",
            indexState.names[o.usr]?.components.contains("AsyncIteratorProtocol") == true
        else { return [] }
        let overSource = (ix.occurrences[key] ?? []).contains {
            $0.name == "makeAsyncIterator()" && indexState.usrNodes[$0.usr] != nil
        }
        guard overSource else { return [] }
        return facts.funcs.filter {
            $0.package == f.package && $0.kind == .function && $0.name == "next" && $0.params.isEmpty
                && $0.hasBody
                && conforms($0, to: "AsyncIteratorProtocol")
        }
    }
}
