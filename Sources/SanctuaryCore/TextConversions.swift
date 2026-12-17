/// The convention that text conversions are pure (owner decision, 2026-12-16).
///
/// A text conversion (`String(describing:)`, `"\(x)"`, `x.description`, `print`-style formatting) on an
/// existential or a generic value dispatches to every conformer. Without the convention that is `.unknown`
/// (fail closed), and most application code that formats values stays unannotated. With it:
///
/// 1. The requirements in `requirements` are treated as annotated `@Pure`. A dispatch through them takes
///    the bound and does not fan out to the conformers (`callbackTargets(_:from:)`).
/// 2. A conformance in analysed project source is checked against that bound, as an annotated requirement
///    is: a `description` that calls `Date()` is `UndeclaredEffect` `.clock` at the conformance. Dependency
///    conformances are trusted.
/// 3. It is a documented assumption (`sanctuary assumptions`, the trust report). `pure_text_conversions: false`
///    turns it off, and the requirements are fail closed again.
enum TextConversions {
    /// The name of the assumption in the trust report and in `sanctuary assumptions`.
    static let assumptionName = "convention: text conversions are pure"

    /// The requirements the convention covers: protocol and members. Members are the names a conformance
    /// implements; a conformance to the protocol (or a protocol extension of it) is what is checked.
    static let requirements: [(proto: String, members: [String])] = [
        ("CustomStringConvertible", ["description"]),
        ("CustomDebugStringConvertible", ["debugDescription"]),
        ("LosslessStringConvertible", ["description"]),
        ("LocalizedError", ["errorDescription", "failureReason", "recoverySuggestion", "helpAnchor"]),
        ("Error", ["localizedDescription"]),
    ]

    static let memberNames: Set<String> = Set(requirements.flatMap(\.members))

    /// The entry points that reach those requirements, for the reason text.
    static let entryPoints = "string interpolation, String(describing:), String(reflecting:), print, dump"

    static var reason: String {
        let list = requirements.map { r in r.members.map { "\(r.proto).\($0)" } }.flatMap { $0 }
        return "\(list.joined(separator: ", ")) are treated as @Pure; reached through \(entryPoints)"
    }
}

extension TextConversions {
    /// The note on a violation of the convention's bound: it names the convention and its switch.
    static func notes(for label: String, at loc: SourceLoc) -> [Diagnostic.Note] {
        guard label == assumptionName else { return [] }
        return [
            .init(
                loc: loc,
                message: "text conversions are pure by convention (pure_text_conversions: false turns it off)"
            )
        ]
    }
}

extension Solver {
    /// Whether `f` implements a requirement the text-conversion convention covers, in analysed project source.
    func isTextConversion(_ f: FuncInfo) -> Bool {
        guard config.pureTextConversions, !f.isDependency, f.kind == .function || f.kind == .getter,
            let t = f.typeName, TextConversions.memberNames.contains(f.name)
        else { return false }
        return TextConversions.requirements.contains { r in
            r.members.contains(f.name) && (t == r.proto || conforms(t, to: r.proto, seen: []))
        }
    }
}
