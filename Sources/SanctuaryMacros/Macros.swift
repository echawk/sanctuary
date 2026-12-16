import SwiftCompilerPlugin
import SwiftSyntax
import SwiftSyntaxMacros

/// Marker macros. They expand to nothing: the `sanctuary` checker reads the
/// attributes from source, swiftc only validates that the spelling resolves.
public struct PureMacro: PeerMacro {
    public static func expansion(
        of node: AttributeSyntax,
        providingPeersOf declaration: some DeclSyntaxProtocol,
        in context: some MacroExpansionContext
    ) throws -> [DeclSyntax] { [] }
}

public struct EffectsMacro: PeerMacro {
    public static func expansion(
        of node: AttributeSyntax,
        providingPeersOf declaration: some DeclSyntaxProtocol,
        in context: some MacroExpansionContext
    ) throws -> [DeclSyntax] { [] }
}

@main
struct SanctuaryMacrosPlugin: CompilerPlugin {
    let providingMacros: [Macro.Type] = [PureMacro.self, EffectsMacro.self]
}
