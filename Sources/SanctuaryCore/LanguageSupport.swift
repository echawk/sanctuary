import SwiftSyntax

/// What the analysis does with each kind of Swift syntax.
///
/// The list is closed: a declaration, statement, expression or pattern whose kind is not here is code the analysis
/// was not written for, and the function around it gets `.unknown` (design decision 24). A newer SwiftSyntax that
/// adds a kind therefore fails closed, and `LanguageSupportTests` names the kind that is missing.
public enum LanguageSupport {
    public enum Treatment: String, Sendable {
        /// The visitor records what the construct runs.
        case modelled
        /// The construct runs nothing of its own; its parts are analysed.
        case transparent
        /// The construct runs nothing and holds nothing that does.
        case inert
    }

    static let modelled: Set<SyntaxKind> = [
        // Expressions
        .arrayExpr, .binaryOperatorExpr, .closureExpr, .declReferenceExpr, .dictionaryExpr, .forceUnwrapExpr,
        .functionCallExpr, .inOutExpr, .infixOperatorExpr, .keyPathExpr, .macroExpansionExpr,
        .memberAccessExpr,
        .postfixOperatorExpr, .prefixOperatorExpr, .sequenceExpr, .stringLiteralExpr, .subscriptCallExpr,
        .integerLiteralExpr, .floatLiteralExpr, .booleanLiteralExpr, .nilLiteralExpr,
        .simpleStringLiteralExpr,
        .regexLiteralExpr,
        // Statements and patterns
        .forStmt, .expressionPattern, .identifierPattern,
        // Declarations
        .accessorDecl, .actorDecl, .associatedTypeDecl, .classDecl, .deinitializerDecl, .enumCaseDecl,
        .enumDecl,
        .extensionDecl, .functionDecl, .ifConfigDecl, .initializerDecl, .macroExpansionDecl, .protocolDecl,
        .structDecl, .subscriptDecl, .typeAliasDecl, .variableDecl,
    ]

    static let transparent: Set<SyntaxKind> = [
        .asExpr, .awaitExpr, .borrowExpr, .consumeExpr, .copyExpr, .genericSpecializationExpr, .ifExpr,
        .isExpr, .optionalChainingExpr, .packElementExpr, .packExpansionExpr, .patternExpr,
        .postfixIfConfigExpr,
        .switchExpr, .ternaryExpr, .tryExpr, .tupleExpr, .unresolvedAsExpr, .unresolvedIsExpr,
        .unresolvedTernaryExpr, .unsafeExpr,
        .deferStmt, .discardStmt, .doStmt, .expressionStmt, .guardStmt, .labeledStmt, .repeatStmt,
        .returnStmt,
        .throwStmt, .whileStmt, .yieldStmt,
        .tuplePattern, .valueBindingPattern, .isTypePattern,
    ]

    static let inert: Set<SyntaxKind> = [
        .arrowExpr, .assignmentExpr, .discardAssignmentExpr, .superExpr, .typeExpr,
        .breakStmt, .continueStmt, .fallThroughStmt, .wildcardPattern,
        .importDecl, .macroDecl, .operatorDecl, .poundSourceLocation, .precedenceGroupDecl,
    ]

    /// The treatment of `kind`; nil for a kind the analysis does not know.
    public static func treatment(of kind: SyntaxKind) -> Treatment? {
        if modelled.contains(kind) { return .modelled }
        if transparent.contains(kind) { return .transparent }
        return inert.contains(kind) ? .inert : nil
    }

    static var allKinds: Set<SyntaxKind> { modelled.union(transparent).union(inert) }

    /// Macros of the toolchain whose expansion runs nothing (`#function`), or only its arguments (`#Predicate`).
    static let pureMacros: Set<String> = [
        "file", "fileID", "filePath", "line", "column", "function", "selector", "keyPath", "available",
        "unavailable", "warning", "error", "externalMacro", "isolation", "Predicate", "Expression", "Preview",
        "expect", "require", "colorLiteral", "imageLiteral", "fileLiteral", "sourceLocation",
    ]
}

extension Collector {
    /// Syntax the visitor has no method for: fine when the analysis knows it runs nothing of its own.
    func noteUnmodelled(_ node: Syntax) {
        guard LanguageSupport.treatment(of: node.kind) == nil, let f = funcStack.last else { return }
        guard
            node.is(ExprSyntax.self) || node.is(StmtSyntax.self) || node.is(DeclSyntax.self)
                || node.is(PatternSyntax.self)
        else { return }
        noteUnknown("syntax '\(node.kind)'", at: node, in: f)
    }

    /// Records code whose effects the sources do not show, so `f` is `.unknown` (never pure by omission).
    func noteUnknown(_ what: String, at node: some SyntaxProtocol, in f: FuncInfo) {
        f.unmodelled.append((what, loc(node)))
    }

    /// `#name(...)`: the expansion is generated code. The macros above are known; any other is an unknown callee.
    func noteMacro(_ name: TokenSyntax, at node: some SyntaxProtocol) {
        guard let f = funcStack.last, !LanguageSupport.pureMacros.contains(name.text) else { return }
        f.macros.append((name.text, loc(name)))
    }
}

extension Solver {
    /// The `.unknown` of every construct in `f` that the analysis does not model, unless the project vouches for it
    /// in its catalog (`symbol: "#name"`).
    func collectUnmodelled(_ f: FuncInfo) {
        for (name, at) in f.macros where !facts.readMacros.contains(LocKey(at)) {
            f.unmodelled.append(("#\(name)", at))
        }
        for (what, at) in f.unmodelled {
            let site = CallSite(
                loc: at, kind: .bare, qualifier: nil, name: what, labels: nil, display: what)
            if let known = extra[what] {
                noteAssumption(what)
                for e in known { addIntrinsic(f, e, Witness(site: site, via: nil, leaf: what)) }
                continue
            }
            countUnknown(what, in: f)
            addIntrinsic(f, "unknown", Witness(site: site, via: nil, leaf: what, unknown: true))
        }
    }
}
