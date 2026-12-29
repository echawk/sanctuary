@_spi(ExperimentalLanguageFeatures) import SwiftParser
import SwiftSyntax

/// The one way sanctuary parses Swift.
///
/// The parser release in use reads key paths to methods (`\.advanced(by: 1)`) and the coroutine accessors only when
/// asked to. They are part of the language, so they are always on: a file that uses them is analysed, not refused.
enum SourceParser {
    static let features: Parser.ExperimentalFeatures = [
        .keypathWithMethodMembers, .coroutineAccessors, .borrowAndMutateAccessors,
    ]

    static func parse(_ text: String) -> SourceFileSyntax {
        var parser = Parser(text, experimentalFeatures: features)
        return SourceFileSyntax.parse(from: &parser)
    }
}
