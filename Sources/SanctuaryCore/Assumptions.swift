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
                    locOrConfig: "\(f.loc.file):\(f.loc.line)"))
        }
        for e in config.assume {
            out.append(
                TrustAssumption(
                    kind: "assume", symbolOrFunction: e.symbol, effects: e.effects.sorted(),
                    reason: e.reason, locOrConfig: "config"))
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
