import Foundation

/// Known violations, recorded so a legacy module can adopt the checker and fail only on new ones.
/// Entries are keyed by function signature and effect (never line numbers) so that unrelated edits
/// do not invalidate them. A count per key lets a second violation in the same function still fail.
public struct Baseline: Codable, Equatable, Sendable {
    public struct Entry: Codable, Equatable, Sendable {
        public var function: String
        public var effect: String
        public var count: Int

        public init(function: String, effect: String, count: Int) {
            self.function = function
            self.effect = effect
            self.count = count
        }
    }

    public struct Comparison: Sendable {
        /// Violations beyond what the baseline allows.
        public var new: [Violation]
        public var suppressed: Int
        /// Baseline entries that no longer occur (fixed code): safe to drop with `--update-baseline`.
        public var stale: [Entry]
    }

    public static let currentVersion = 1

    public var version: Int
    public var entries: [Entry]

    public init(report: Report) {
        var tally: [String: Entry] = [:]
        for f in report.functions {
            for v in f.violations {
                let key = Self.key(f.name, v.effect)
                tally[key, default: Entry(function: f.name, effect: v.effect, count: 0)].count += 1
            }
        }
        version = Self.currentVersion
        entries = tally.values.sorted { ($0.function, $0.effect) < ($1.function, $1.effect) }
    }

    public init(json: Data) throws {
        let b = try JSONDecoder().decode(Baseline.self, from: json)
        guard b.version == Self.currentVersion else {
            throw Config.ConfigError(description: "unsupported baseline version \(b.version)")
        }
        self = b
    }

    public func json() throws -> Data {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try enc.encode(self) + Data("\n".utf8)
    }

    public func compare(_ report: Report) -> Comparison {
        var allowed: [String: Int] = [:]
        for e in entries { allowed[Self.key(e.function, e.effect), default: 0] += e.count }
        var new: [Violation] = []
        var suppressed = 0
        for f in report.functions {
            for v in f.violations {
                let key = Self.key(f.name, v.effect)
                if let left = allowed[key], left > 0 {
                    allowed[key] = left - 1
                    suppressed += 1
                } else {
                    new.append(v)
                }
            }
        }
        let stale = entries.compactMap { e -> Entry? in
            let left = allowed[Self.key(e.function, e.effect)] ?? 0
            return left > 0 ? Entry(function: e.function, effect: e.effect, count: left) : nil
        }
        return Comparison(new: new, suppressed: suppressed, stale: stale)
    }

    private static func key(_ function: String, _ effect: String) -> String { "\(function)\u{0}\(effect)" }
}
