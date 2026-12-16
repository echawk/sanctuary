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
        "clock": [], "random": [], "mutableGlobal": [], "unsafe": [],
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

    /// Whether a declaration of `declared` permits performing `e`.
    public func allows(_ declared: Set<EffectName>, _ e: EffectName) -> Bool {
        !up(e).isDisjoint(with: declared)
    }
}
