import SanctuaryMacros
import SwiftSyntaxMacros
import SwiftSyntaxMacrosTestSupport
import Testing

private let macros: [String: Macro.Type] = ["Pure": PureMacro.self, "Effects": EffectsMacro.self]

@Suite struct MacroTests {
    @Test func pureExpandsToNothing() {
        assertMacroExpansion(
            """
            @Pure
            func f() {}
            """,
            expandedSource: """
                func f() {}
                """,
            macros: macros)
    }

    @Test func effectsExpandsToNothing() {
        assertMacroExpansion(
            """
            @Effects(.db, .clock)
            func f() {}
            """,
            expandedSource: """
                func f() {}
                """,
            macros: macros)
    }
}
