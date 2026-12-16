import Foundation

/// swiftc-style severity flags. The config keys `werror` and `wwarning` are applied first, then the
/// command-line flags in order. For each group the last step that names it wins, and
/// `-warnings-as-errors` makes every warning an error from that point on.
public struct DiagnosticOptions: Sendable, Equatable {
    public enum Step: Sendable, Equatable {
        case werror(DiagnosticGroup)
        case wwarning(DiagnosticGroup)
        case warningsAsErrors
        case suppressWarnings
    }

    public struct UsageError: Error, Equatable, CustomStringConvertible {
        public let description: String

        public init(description: String) {
            self.description = description
        }
    }

    public var steps: [Step]
    /// The strict level, which sets the severity of the groups before any step (decision 17).
    public var strict: StrictEffects

    public init(steps: [Step] = [], strict: StrictEffects = .targeted) {
        self.steps = steps
        self.strict = strict
    }

    /// The steps of a run. `flags` are the diagnostic flags as typed on the command line:
    /// `-Werror <group>`, `-Wwarning <group>`, `-warnings-as-errors` and `-suppress-warnings`.
    /// The strict level comes from `config.strictEffects`; the caller sets it from the command line first.
    public static func make(config: Config, flags: [String]) throws -> DiagnosticOptions {
        let strict = config.strictEffects
        var steps: [Step] = []
        for name in config.werror { steps.append(try step("-Werror", name, strict)) }
        for name in config.wwarning { steps.append(try step("-Wwarning", name, strict)) }
        var i = 0
        while i < flags.count {
            let flag = flags[i]
            switch flag {
            case "-warnings-as-errors":
                steps.append(.warningsAsErrors)
                i += 1
            case "-suppress-warnings":
                steps.append(.suppressWarnings)
                i += 1
            case "-Werror", "-Wwarning":
                guard i + 1 < flags.count else {
                    throw UsageError(description: "error: \(flag) needs a diagnostic group")
                }
                steps.append(try step(flag, flags[i + 1], strict))
                i += 2
            default:
                throw UsageError(description: "error: unknown diagnostic flag '\(flag)'")
            }
        }
        let options = DiagnosticOptions(steps: steps, strict: strict)
        try options.checkConflicts()
        return options
    }

    /// The severity of `group` before any flag, under the strict level. `minimal` makes the unknown-effect
    /// groups warnings; `complete` makes a missing annotation an error.
    public static func baseSeverity(of group: DiagnosticGroup, strict: StrictEffects) -> Diagnostic.Severity {
        switch group {
        case .unknownCallee, .unknownEffect: return strict == .minimal ? .warning : .error
        case .missingEffectAnnotation: return strict == .complete ? .error : .warning
        default: return group.defaultSeverity
        }
    }

    /// The severity of diagnostics of `group` after every step.
    public func severity(of group: DiagnosticGroup) -> Diagnostic.Severity {
        steps.reduce(Self.baseSeverity(of: group, strict: strict)) { state, step in
            switch step {
            case .warningsAsErrors: return .error
            case .werror(let g): return g == group ? .error : state
            case .wwarning(let g): return g == group ? .warning : state
            case .suppressWarnings: return state
            }
        }
    }

    /// Maps the severities of `diagnostics` and drops the warnings that `-suppress-warnings` hides.
    public static func apply(_ options: DiagnosticOptions, to diagnostics: [Diagnostic]) -> [Diagnostic] {
        let suppress = options.steps.contains(.suppressWarnings)
        return diagnostics.compactMap { d in
            var mapped = d
            mapped.severity = options.severity(of: d.group)
            if mapped.severity == .warning && suppress { return nil }
            return mapped
        }
    }

    private static func step(_ flag: String, _ name: String, _ strict: StrictEffects) throws -> Step {
        guard let group = DiagnosticGroup(rawValue: name) else {
            let valid = DiagnosticGroup.allCases.map(\.rawValue).joined(separator: ", ")
            let message = "error: unknown diagnostic group '\(name)' for \(flag); valid groups: \(valid)"
            throw UsageError(description: message)
        }
        if flag == "-Werror" { return .werror(group) }
        guard baseSeverity(of: group, strict: strict) == .warning else {
            let message = "error: \(flag) \(name): '\(name)' is an error by default and cannot be downgraded"
            throw UsageError(description: message)
        }
        return .wwarning(group)
    }

    private func checkConflicts() throws {
        guard steps.contains(.suppressWarnings) else { return }
        if steps.contains(.warningsAsErrors) {
            let message = "error: conflicting options '-suppress-warnings' and '-warnings-as-errors'"
            throw UsageError(description: message)
        }
        for case .werror(let group) in steps {
            let message = "error: conflicting options '-suppress-warnings' and '-Werror \(group.rawValue)'"
            throw UsageError(description: message)
        }
    }
}

extension DiagnosticGroup {
    /// One line per group for `sanctuary print-diagnostic-groups`: name, default severity, meaning.
    public static func listing() -> [String] {
        allCases.map { group in
            let name = group.rawValue.padding(toLength: 32, withPad: " ", startingAt: 0)
            let severity = group.defaultSeverity.rawValue.padding(toLength: 9, withPad: " ", startingAt: 0)
            return name + severity + group.summary
        }
    }
}
