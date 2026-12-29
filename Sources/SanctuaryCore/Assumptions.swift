extension Catalog {
    /// Every built-in entry, sorted by symbol, for `sanctuary assumptions --all`. Entries of the shipped table
    /// have no reason of their own; the documented ones do.
    public static func builtinListing() -> [Config.CatalogEntry] {
        let documentedSymbols = Set(documented.map(\.symbol))
        let table = entries.keys.filter { !documentedSymbols.contains($0) }.sorted().map {
            Config.CatalogEntry(symbol: $0, effects: entries[$0] ?? [], reason: nil)
        }
        return (documented + table).sorted { $0.symbol < $1.symbol }
    }
}

/// The assumptions a run rests on: `unchecked:` functions, `assume:` entries and project `catalog` entries.
/// Built-in catalog entries are counted in the trust report, not listed (decision 17).
extension Solver {
    /// Every assumption of the run, for the trust report and `sanctuary assumptions`.
    func assumptionList() -> [TrustAssumption] {
        var out: [TrustAssumption] = []
        for f in facts.funcs {
            guard let reason = f.unchecked else { continue }
            out.append(
                TrustAssumption(
                    kind: "unchecked", symbolOrFunction: f.qualifiedName,
                    effects: (f.declared ?? []).sorted(), reason: reason,
                    locOrConfig: "\(f.loc.file):\(inFile(f.loc).line)"))
        }
        for e in config.assume {
            out.append(
                TrustAssumption(
                    kind: "assume", symbolOrFunction: e.symbol, effects: e.effects.sorted(),
                    reason: e.reason, locOrConfig: "config", unused: !usedAssumptions.contains(e.symbol)))
        }
        for e in config.catalog {
            out.append(
                TrustAssumption(
                    kind: "catalog", symbolOrFunction: e.symbol, effects: e.effects.sorted(),
                    reason: e.reason ?? "", locOrConfig: "config"))
        }
        if config.pureTextConversions {
            out.append(
                TrustAssumption(
                    kind: "convention", symbolOrFunction: TextConversions.assumptionName, effects: [],
                    reason: TextConversions.reason, locOrConfig: "config"))
        }
        return out
    }

    /// The project assumption (`assume` first, then `catalog`) that covers `name`: an exact symbol, or a
    /// qualified name ending in `*` whose prefix `name` starts with.
    func assumption(matching name: String, usr: String? = nil) -> (name: String, reason: String)? {
        // The leaf carries the call signature (`CGMP.add(_:_:)`); an entry may omit it, or name the USR.
        let names = [name, QualifiedNames.baseName(of: name)] + (usr.map { [$0] } ?? [])
        for e in config.assume where names.contains(where: { Self.symbolMatches(e.symbol, $0) }) {
            return (e.symbol, e.reason)
        }
        for e in config.catalog where names.contains(where: { Self.symbolMatches(e.symbol, $0) }) {
            return (e.symbol, e.reason ?? "")
        }
        return nil
    }

    static func symbolMatches(_ pattern: String, _ name: String) -> Bool {
        pattern.hasSuffix("*") ? name.hasPrefix(pattern.dropLast()) : pattern == name
    }
}

extension Solver {
    /// `via assumption` notes for the assumptions on an effect path: unchecked callees, and assume or catalog
    /// entries that name the leaf.
    func assumptionNotes(_ f: FuncInfo, _ e: EffectName) -> [Diagnostic.Note] {
        var notes: [Diagnostic.Note] = []
        var cur = f
        var seen: Set<Int> = [f.id]
        var leafLoc = f.loc
        while let w = wit[cur.id]?[e] {
            leafLoc = w.site.loc
            guard let g = w.via else {
                if let key = w.assumed, let a = assumeEntry(key) {
                    notes.append(assumptionNote(a.symbol, a.reason, at: leafLoc))
                } else if let a = assumption(matching: w.leaf, usr: w.usr) {
                    notes.append(assumptionNote(a.name, a.reason, at: leafLoc))
                }
                break
            }
            if let reason = g.unchecked {
                notes.append(assumptionNote(g.qualifiedName, reason, at: w.site.loc))
            } else if let key = assumedNodes[g.id], let a = assumeEntry(key) {
                notes.append(assumptionNote(a.symbol, a.reason, at: w.site.loc))
            }
            if g.declared != nil || !seen.insert(g.id).inserted { break }
            cur = g
        }
        return notes
    }

    func assumptionNote(_ name: String, _ reason: String, at loc: SourceLoc) -> Diagnostic.Note {
        .init(loc: loc, message: "via assumption '\(name)' (reason: \(reason))")
    }

}
