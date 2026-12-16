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
///     ignore: ["**/Generated/**"]   # files that are not parsed
///     default_pure: ["Sources/Domain/**"]   # every function there is checked as @Pure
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

    public var effects: [UserEffect]
    public var catalog: [CatalogEntry]
    public var ignore: [String]
    public var defaultPure: [String]
    /// Globs of files whose declarations must carry an effect annotation (warning otherwise).
    public var requireAnnotations: [String]
    /// Diagnostic group names: `werror` turns the warnings of a group into errors, `wwarning` reverts that.
    public var werror: [String]
    public var wwarning: [String]

    enum CodingKeys: String, CodingKey {
        case effects, catalog, ignore, werror, wwarning
        case defaultPure = "default_pure"
        case requireAnnotations = "require_annotations"
    }

    public init(
        effects: [UserEffect] = [], catalog: [CatalogEntry] = [], ignore: [String] = [],
        defaultPure: [String] = [], requireAnnotations: [String] = [], werror: [String] = [],
        wwarning: [String] = []
    ) {
        self.effects = effects
        self.catalog = catalog
        self.ignore = ignore
        self.defaultPure = defaultPure
        self.requireAnnotations = requireAnnotations
        self.werror = werror
        self.wwarning = wwarning
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        effects = try c.decodeIfPresent([UserEffect].self, forKey: .effects) ?? []
        catalog = try c.decodeIfPresent([CatalogEntry].self, forKey: .catalog) ?? []
        ignore = try c.decodeIfPresent([String].self, forKey: .ignore) ?? []
        defaultPure = try c.decodeIfPresent([String].self, forKey: .defaultPure) ?? []
        requireAnnotations = try c.decodeIfPresent([String].self, forKey: .requireAnnotations) ?? []
        werror = try c.decodeIfPresent([String].self, forKey: .werror) ?? []
        wwarning = try c.decodeIfPresent([String].self, forKey: .wwarning) ?? []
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
        return cfg
    }

    public static func load(path: String) throws -> Config {
        guard let text = try? String(contentsOfFile: path, encoding: .utf8) else {
            throw ConfigError(description: "cannot read config \(path)")
        }
        return try parse(yaml: text)
    }

    var catalogMap: [String: [EffectName]] {
        Dictionary(catalog.map { ($0.symbol, $0.effects) }, uniquingKeysWith: { $1 })
    }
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
