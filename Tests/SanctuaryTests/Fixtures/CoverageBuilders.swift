import Foundation

// Result builders: the compiler calls the builder's `build*` methods for a body written with it.

@resultBuilder
struct Lines {
    static func buildBlock(_ parts: String...) -> String { parts.joined() }  // expect: pure
    static func buildExpression(_ s: String) -> String {  // expect: clock
        _ = Date()
        return s
    }
    static func buildOptional(_ s: String?) -> String { s ?? "" }  // expect: pure
    static func buildEither(first: String) -> String { first }  // expect: pure
    static func buildEither(second: String) -> String { second }  // expect: pure
    static func buildArray(_ parts: [String]) -> String { parts.joined() }  // expect: pure
}

@resultBuilder
struct Plain {
    static func buildBlock(_ parts: String...) -> String { parts.joined() }  // expect: pure
}

@Lines func doc() -> String {  // expect: clock
    "a"
    "b"
}

@Plain func plainDoc() -> String {  // expect: pure
    "a"
    "b"
}

func build(@Lines _ content: () -> String) -> String { content() }  // expect: pure
func buildPlain(@Plain _ content: () -> String) -> String { content() }  // expect: pure
func usesBuilderParam() -> String { build { "x" } }  // expect: clock
func usesPlainParam() -> String { buildPlain { "x" } }  // expect: pure

struct Page {
    @Lines var title: String { "t" }  // expect: clock
    @Plain var plainTitle: String { "t" }  // expect: pure
}
