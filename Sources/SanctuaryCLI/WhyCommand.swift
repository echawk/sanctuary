import Foundation
import SanctuaryCore

/// `why --summary --effect e`: how many project functions have `e`, by kind and by origin.
func printOriginSummary(_ provenance: Provenance, effect: String) {
    let s = provenance.originSummary(effect: effect)
    let total = s.bySymbol.reduce(0) { $0 + $1.functions }
    print("sanctuary: \(total) project functions have .\(effect)")
    var kinds: [String: Int] = [:]
    for o in s.bySymbol { kinds[String(o.origin.prefix { $0 != ":" }), default: 0] += o.functions }
    let byKind = kinds.sorted { ($1.value, $0.key) < ($0.value, $1.key) }
    print("by kind: " + byKind.map { "\($0.key) \($0.value)" }.joined(separator: ", "))
    let stale = provenance.staleDeclarations(effect: effect)
    print("stale declarations (declared .\(effect), body no longer infers it): \(stale)")
    print("by origin symbol:")
    for o in s.bySymbol.prefix(25) { print("  \(o.functions)\t\(o.origin)") }
    print("by function holding the origin:")
    for o in s.byFunction.prefix(25) { print("  \(o.functions)\t\(o.origin)") }
}

/// `sanctuary why`: the provenance of the inferred effects of one function, or (`--summary`) the origins of one effect
/// across the project. Never returns.
func runWhy(_ args: [String]) -> Never {
    var rest = args
    var function: String?
    if let first = rest.first, !first.hasPrefix("-") {
        function = first
        rest.removeFirst()
    }
    let options = parseOptions(rest)
    if function == nil, !options.summary { fail(usage) }
    if options.summary, options.effect == nil { fail("sanctuary: --summary needs --effect <name>") }
    do {
        let provenance = try analyze(options).provenance
        if options.summary, let effect = options.effect {
            printOriginSummary(provenance, effect: effect)
            exit(0)
        }
        let name = function ?? ""
        let found = provenance.why(function: name)
        if found.isEmpty { fail("sanctuary: no function matches '\(name)'") }
        for (i, f) in found.enumerated() {
            if i > 0 { print("") }
            for line in f.lines(effect: options.effect, showContained: options.showContained) { print(line) }
        }
        exit(0)
    } catch let usageError as DiagnosticOptions.UsageError {
        fail(usageError.description)
    } catch {
        fail("sanctuary: \(error)")
    }
}
