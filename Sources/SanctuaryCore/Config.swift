import Foundation
import Yams

/// `.sanctuary.yml`:
///
///     effects:                      # user-defined effects
///       - name: weather
///         implies: [net]
///     catalog:                      # extra known APIs; every entry needs a reason
///       - symbol: WeatherClient.forecast
///         effects: [weather]         # [] means pure
///         reason: "wraps a weather REST API"
///     assume:                       # trusted symbols, C/FFI included; every entry needs a reason
///       - symbol: CGMP.__gmpz_*     # qualified name, USR, or a qualified name ending in `*`
///         effects: []
///         reason: "GMP arithmetic on values only"
///     ignore: ["**/Generated/**"]   # files that are not parsed
///     default_pure: ["Sources/Domain/**"]   # every function there is checked as @Pure
///     require_annotations: ["Sources/Domain/**"]  # every declaration there needs an annotation
///     werror: [UnknownCallee]       # warnings of these groups fail the run
///     wwarning: [MissingEffectAnnotation]         # keep these groups' warnings as warnings
///     strict_effects: targeted      # minimal | targeted | complete; the CLI flag wins
///     dependencies: none            # none | all | [package names]: infer effects from dependency sources
///     pure_text_conversions: true   # false: text conversions (description, interpolation) fail closed again
///     contain_unsafe: none          # none | dependencies: dependency `unsafe` stays behind its API (decision 20)
///
/// `include` is not implemented yet (decision 18 of `docs/design.md`).
public struct Config: Sendable, Codable {
    public struct UserEffect: Sendable, Codable, Equatable {
        public var name: String
        public var implies: [String]?
    }

    public struct CatalogEntry: Sendable, Codable, Equatable {
        public var symbol: String
        public var effects: [String]
        public var reason: String?
    }

    /// An `assume:` entry: a symbol the user vouches for. The reason is required.
    public struct AssumeEntry: Sendable, Codable, Equatable {
        public var symbol: String
        public var effects: [String]
        public var reason: String

        public init(symbol: String, effects: [String], reason: String) {
            self.symbol = symbol
            self.effects = effects
            self.reason = reason
        }
    }

    public var effects: [UserEffect]
    public var catalog: [CatalogEntry]
    public var assume: [AssumeEntry]
    public var ignore: [String]
    public var defaultPure: [String]
    /// Globs of files whose declarations must carry an effect annotation (warning otherwise).
    public var requireAnnotations: [String]
    /// Diagnostic group names: `werror` turns the warnings of a group into errors, `wwarning` reverts that.
    public var werror: [String]
    public var wwarning: [String]
    /// The strict level: `minimal`, `targeted` (default) or `complete`. See `StrictEffects`.
    public var strictEffects: StrictEffects
    /// Which dependency packages are analysed from source (index mode only).
    public var dependencies: DependencySelection
    /// The convention that text conversions are pure (`TextConversions.swift`). `false` restores fail-closed.
    public var pureTextConversions: Bool
    /// Whether `unsafe` that originates in a dependency package reaches callers outside it (decision 20).
    public var containUnsafe: UnsafeContainment

    enum CodingKeys: String, CodingKey {
        case effects, catalog, assume, ignore, werror, wwarning, dependencies
        case containUnsafe = "contain_unsafe"
        case pureTextConversions = "pure_text_conversions"
        case defaultPure = "default_pure"
        case requireAnnotations = "require_annotations"
        case strictEffects = "strict_effects"
    }

    public init(
        effects: [UserEffect] = [], catalog: [CatalogEntry] = [], assume: [AssumeEntry] = [],
        ignore: [String] = [], defaultPure: [String] = [], requireAnnotations: [String] = [],
        werror: [String] = [], wwarning: [String] = [], strictEffects: StrictEffects = .targeted,
        dependencies: DependencySelection = .none, pureTextConversions: Bool = true,
        containUnsafe: UnsafeContainment = .none
    ) {
        self.pureTextConversions = pureTextConversions
        self.containUnsafe = containUnsafe
        self.dependencies = dependencies
        self.effects = effects
        self.catalog = catalog
        self.assume = assume
        self.ignore = ignore
        self.defaultPure = defaultPure
        self.requireAnnotations = requireAnnotations
        self.werror = werror
        self.wwarning = wwarning
        self.strictEffects = strictEffects
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        effects = try c.decodeIfPresent([UserEffect].self, forKey: .effects) ?? []
        catalog = try c.decodeIfPresent([CatalogEntry].self, forKey: .catalog) ?? []
        assume = try c.decodeIfPresent([AssumeEntry].self, forKey: .assume) ?? []
        ignore = try c.decodeIfPresent([String].self, forKey: .ignore) ?? []
        defaultPure = try c.decodeIfPresent([String].self, forKey: .defaultPure) ?? []
        requireAnnotations = try c.decodeIfPresent([String].self, forKey: .requireAnnotations) ?? []
        werror = try c.decodeIfPresent([String].self, forKey: .werror) ?? []
        wwarning = try c.decodeIfPresent([String].self, forKey: .wwarning) ?? []
        strictEffects = try c.decodeIfPresent(StrictEffects.self, forKey: .strictEffects) ?? .targeted
        dependencies = try c.decodeIfPresent(DependencySelection.self, forKey: .dependencies) ?? .none
        pureTextConversions = try c.decodeIfPresent(Bool.self, forKey: .pureTextConversions) ?? true
        containUnsafe = try c.decodeIfPresent(UnsafeContainment.self, forKey: .containUnsafe) ?? .none
    }

    public struct ConfigError: Error, CustomStringConvertible {
        public let description: String
    }

    public static func parse(yaml: String) throws -> Config {
        let cfg: Config
        do {
            cfg = try YAMLDecoder().decode(Config.self, from: yaml)
        } catch {
            throw ConfigError(description: "invalid config: \(error)")
        }
        for e in cfg.catalog where (e.reason ?? "").trimmingCharacters(in: .whitespaces).isEmpty {
            throw ConfigError(description: "catalog entry '\(e.symbol)' needs a reason")
        }
        for e in cfg.assume {
            if e.symbol.trimmingCharacters(in: .whitespaces).isEmpty {
                throw ConfigError(description: "assume entry needs a symbol")
            }
            if e.reason.trimmingCharacters(in: .whitespaces).isEmpty {
                throw ConfigError(description: "assume entry '\(e.symbol)' needs a reason")
            }
        }
        return cfg
    }

    public static func load(path: String) throws -> Config {
        guard let text = try? String(contentsOfFile: path, encoding: .utf8) else {
            throw ConfigError(description: "cannot read config \(path)")
        }
        return try parse(yaml: text)
    }

    /// The project's assumptions as symbol -> effects: `catalog` entries first, then `assume` entries, so an
    /// `assume` entry wins over a catalog entry for the same symbol. Both are looked up before the built-in catalog.
    var catalogMap: [String: [EffectName]] {
        Dictionary(
            catalog.map { ($0.symbol, $0.effects) } + assume.map { ($0.symbol, $0.effects) },
            uniquingKeysWith: { $1 })
    }

    /// The globs that require annotations: `["**"]` for every analysed file under `complete`.
    var effectiveRequireAnnotations: [String] {
        strictEffects == .complete ? ["**"] : requireAnnotations
    }
}

/// How strict the checker is about unknown effects and annotations (decision 17).
/// - `minimal`: UnknownCallee and UnknownEffect violations are warnings.
/// - `targeted` (default): they are errors in annotated functions.
/// - `complete`: `targeted`, plus `require_annotations` applies to every analysed file and
///   MissingEffectAnnotation is an error.
public enum StrictEffects: String, Sendable, Codable, CaseIterable {
    case minimal, targeted, complete
}

/// Minimal glob: `*` and `**` both match any run of characters (including `/`),
/// `?` matches one character. Patterns are also tried against a path suffix so
/// `Sources/Foo/**` matches `/abs/checkout/Sources/Foo/A.swift`.
func globMatches(_ pattern: String, _ path: String) -> Bool {
    func match(_ p: ArraySlice<Character>, _ s: ArraySlice<Character>) -> Bool {
        guard let pc = p.first else { return s.isEmpty }
        if pc == "*" {
            var rest = p.dropFirst()
            while rest.first == "*" { rest = rest.dropFirst() }
            if rest.isEmpty { return true }
            var t = s
            while true {
                if match(rest, t) { return true }
                if t.isEmpty { return false }
                t = t.dropFirst()
            }
        }
        guard let sc = s.first else { return false }
        if pc == "?" || pc == sc { return match(p.dropFirst(), s.dropFirst()) }
        return false
    }
    let pat = Array(pattern)
    return match(pat[...], Array(path)[...]) || match(Array("*/" + pattern)[...], Array(path)[...])
}

/// Whether `unsafe` that a dependency package performs internally is visible to code outside that package.
/// - `none` (default): it propagates like every other effect.
/// - `dependencies`: it stays behind the package's API. `unsafe` that originates in the project's own code, and
///   every other effect, is unaffected. See decision 20 in `docs/design.md`.
public enum UnsafeContainment: String, Sendable, Codable, CaseIterable {
    case none, dependencies
}
