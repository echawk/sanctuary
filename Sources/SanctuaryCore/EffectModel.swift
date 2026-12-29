/// Effect names are plain strings so user-defined effects need no registration
/// beyond an `implies` edge.
public typealias EffectName = String

/// `a implies b` means `a` is a sub-effect of `b`: a declaration of `b` covers
/// `a`, never the other way round. The `io` umbrella is the same relation:
/// fs, net, db, env and log each imply io.
public struct EffectModel: Sendable {
    public static let builtinImplies: [EffectName: [EffectName]] = [
        "io": [],
        "fs": ["io"], "net": ["io"], "db": ["io"], "env": ["io"], "log": ["io"],
        "clock": [], "random": [], "unsafe": [],
        // State behind a reference; a mutable global is the kind every function can reach.
        "sharedState": [], "mutableGlobal": ["sharedState"],
        // Set and Dictionary order, hash values and addresses: they change between runs, as a random draw does.
        "nondeterministic": ["random"],
        // The top effect: `allows` makes it accept every effect, and only a declaration of it accepts it.
        "unknown": [],
    ]

    public private(set) var implies: [EffectName: [EffectName]]

    public init(userEffects: [EffectName: [EffectName]] = [:]) {
        implies = Self.builtinImplies
        for (k, v) in userEffects { implies[k] = v }
    }

    public func isKnown(_ e: EffectName) -> Bool { implies[e] != nil }

    /// `e` plus every effect it implies, transitively.
    public func up(_ e: EffectName) -> Set<EffectName> {
        var out: Set<EffectName> = [e]
        var work = [e]
        while let x = work.popLast() {
            for s in implies[x] ?? [] where out.insert(s).inserted { work.append(s) }
        }
        return out
    }

    /// The effects of `set` with every effect that another member covers dropped, sorted by name: `{fs, io}` is
    /// `[io]`, because `fs` implies `io` and a declaration of `io` covers `fs` (`allows`), never the other way
    /// round. The result is the smallest set whose declaration permits every member of `set`.
    public func minimal(_ set: Set<EffectName>) -> [EffectName] {
        set.filter { e in !set.contains { x in x != e && up(e).contains(x) } }.sorted()
    }

    /// Whether a declaration of `declared` permits performing `e`. `unknown` on the declared side permits
    /// everything; performing `unknown` needs `unknown` on the declared side (fail closed, decision 17).
    public func allows(_ declared: Set<EffectName>, _ e: EffectName) -> Bool {
        if declared.contains("unknown") { return true }
        if e == "unknown" { return false }
        return !up(e).isDisjoint(with: declared)
    }
}
