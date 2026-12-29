/// An effect a function may perform. Built-ins are listed below; declare your
/// own in an extension so they stay visible and greppable:
///
///     extension Effect {
///         static let weather = Effect("weather", implies: [.net])
///     }
///
/// `implies` makes the new effect a sub-effect: `@Effects(.net)` covers a
/// `.weather` call, but not the other way round.
public struct Effect: Sendable, Hashable {
    public let name: String
    public let implies: [Effect]

    public init(_ name: String, implies: [Effect] = []) {
        self.name = name
        self.implies = implies
    }

    public static let fs = Effect("fs", implies: [.io])
    public static let net = Effect("net", implies: [.io])
    public static let db = Effect("db", implies: [.io])
    public static let env = Effect("env", implies: [.io])
    public static let log = Effect("log", implies: [.io])
    public static let clock = Effect("clock")
    public static let random = Effect("random")
    /// A result that changes between runs on the same input: the order of a `Set` or `Dictionary`, a hash value.
    public static let nondeterministic = Effect("nondeterministic", implies: [.random])
    /// State behind a reference that other code can also reach: a `var` of a class or actor, an atomic, a captured variable.
    public static let sharedState = Effect("sharedState")
    /// A global or static `var`, the shared state every function can reach.
    public static let mutableGlobal = Effect("mutableGlobal", implies: [.sharedState])
    public static let unsafe = Effect("unsafe")
    /// Umbrella: fs, net, db, env and log each imply it, so `@Effects(.io)` permits them all.
    public static let io = Effect("io")
    /// The top effect: sanctuary could not determine the effects; implies every effect; only
    /// `@Effects(.unknown)` accepts it.
    public static let unknown = Effect("unknown")
}

/// The function performs no effects at all.
@attached(peer)
public macro Pure() = #externalMacro(module: "SanctuaryMacros", type: "PureMacro")

/// The function is not checked: its body is skipped and callers see the empty set. `reason` is required.
@attached(peer)
public macro Pure(unchecked reason: String) = #externalMacro(module: "SanctuaryMacros", type: "PureMacro")

/// The function performs at most the listed effects (transitively).
@attached(peer)
public macro Effects(_ effects: Effect...) = #externalMacro(module: "SanctuaryMacros", type: "EffectsMacro")

/// The function is not checked: its body is skipped and callers see exactly the listed effects. `reason` is required.
@attached(peer)
public macro Effects(_ effects: Effect..., unchecked reason: String) =
    #externalMacro(module: "SanctuaryMacros", type: "EffectsMacro")
