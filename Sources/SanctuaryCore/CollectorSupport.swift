import SwiftSyntax

/// What a new call-graph node is built from.
struct NodeSpec {
    var name: String
    var kind: FuncKind
    var loc: SourceLoc
    var hasBody: Bool
    var params: [ParamInfo] = []
    var paramNames: [String] = []
    /// Attribute lists in order of precedence: the last list that names a sanctuary attribute wins.
    var attrs: [AttributeListSyntax] = []
    var accessor: String?
    var runsOnRead = false
    /// Where the owning property or subscript is declared (accessor nodes only).
    var ownerLoc: SourceLoc?
}

/// A property or subscript whose accessors are collected as nodes.
struct Owner {
    var name: String
    var params: [ParamInfo]
    var paramNames: [String]
    var attrs: AttributeListSyntax
    var runsOnRead: Bool
    var at: SourceLoc

    func spec(_ kind: FuncKind, accessor: String, at loc: SourceLoc) -> NodeSpec {
        NodeSpec(
            name: name, kind: kind, loc: loc, hasBody: true, params: params,
            paramNames: paramNames + ["newValue", "oldValue"], attrs: [attrs], accessor: accessor,
            runsOnRead: runsOnRead, ownerLoc: at)
    }
}
/// Syntax helpers shared by the collector. None needs state.
enum Syntactic {
    static let compoundAssignments: Set<String> = [
        "+=", "-=", "*=", "/=", "%=", "&=", "|=", "^=", "<<=", ">>=", "&+=", "&-=", "&*=", "??=",
    ]

    static func simpleName(_ t: some SyntaxProtocol) -> String {
        var s = t.trimmedDescription
        if let i = s.firstIndex(of: "<") { s = String(s[..<i]) }
        if let i = s.lastIndex(of: ".") { s = String(s[s.index(after: i)...]) }
        return s
    }

    /// Operator functions have implicitly unlabeled parameters.
    static func isOperatorName(_ name: String) -> Bool {
        guard let c = name.first else { return false }
        return !(c.isLetter || c == "_")
    }

    static func paramInfos(_ clause: FunctionParameterClauseSyntax, unlabeled: Bool = false) -> [ParamInfo] {
        clause.parameters.map {
            ParamInfo(
                label: unlabeled ? "_" : $0.firstName.text, hasDefault: $0.defaultValue != nil,
                variadic: $0.ellipsis != nil)
        }
    }

    /// Subscript parameters are unlabeled unless a second name follows the first.
    static func subscriptParams(_ clause: FunctionParameterClauseSyntax) -> [ParamInfo] {
        clause.parameters.map {
            ParamInfo(
                label: $0.secondName == nil ? "_" : $0.firstName.text, hasDefault: $0.defaultValue != nil,
                variadic: $0.ellipsis != nil)
        }
    }

    static func paramNames(_ clause: FunctionParameterClauseSyntax) -> [String] {
        clause.parameters.map { ($0.secondName ?? $0.firstName).text }
    }

    static func isCallee(_ n: some ExprSyntaxProtocol) -> Bool {
        if let c = n.parent?.as(FunctionCallExprSyntax.self), c.calledExpression.id == n.id { return true }
        if let g = n.parent?.as(GenericSpecializationExprSyntax.self),
            let c = g.parent?.as(FunctionCallExprSyntax.self), c.calledExpression.id == g.id
        {
            return true
        }
        return false
    }

    /// Whether `n` sits in an attribute argument such as `@Effects(.db)`.
    static func inAttribute(_ n: some SyntaxProtocol) -> Bool {
        var p = n.parent
        while let x = p {
            if x.is(AttributeSyntax.self) { return true }
            if x.is(CodeBlockSyntax.self) || x.is(ClosureExprSyntax.self) || x.is(MemberBlockSyntax.self) {
                return false
            }
            p = x.parent
        }
        return false
    }

    static func qualifierName(_ e: ExprSyntax?) -> String? {
        guard let e else { return nil }
        if let d = e.as(DeclReferenceExprSyntax.self), d.argumentNames == nil { return d.baseName.text }
        if let g = e.as(GenericSpecializationExprSyntax.self) { return qualifierName(g.expression) }
        if let m = e.as(MemberAccessExprSyntax.self), let b = qualifierName(m.base),
            b.first?.isUppercase == true,
            m.declName.baseName.text.first?.isUppercase == true
        {
            return m.declName.baseName.text  // nested type `A.B` -> `B`
        }
        return nil
    }

    static func callLabels(_ n: FunctionCallExprSyntax) -> [String] {
        var labels = n.arguments.map { $0.label?.text ?? "_" }
        if n.trailingClosure != nil { labels.append("*") }
        for _ in n.additionalTrailingClosures { labels.append("*") }
        return labels
    }

    static func signature(_ labels: [String]) -> String {
        "(" + labels.map { $0 == "_" ? "_:" : ($0 == "*" ? "" : "\($0):") }.joined() + ")"
    }

    /// The callee with generic arguments and redundant parentheses removed.
    static func unwrappedCallee(_ n: FunctionCallExprSyntax) -> ExprSyntax {
        var callee = n.calledExpression
        if let g = callee.as(GenericSpecializationExprSyntax.self) { callee = g.expression }
        if let p = callee.as(TupleExprSyntax.self), p.elements.count == 1,
            let e = p.elements.first?.expression
        {
            callee = e
        }
        return callee
    }

    /// The effect declaration `Effect("weather", implies: [.net])`, if `n` is one.
    static func effectDeclaration(_ n: FunctionCallExprSyntax) -> (name: String, implies: [String])? {
        guard let d = n.calledExpression.as(DeclReferenceExprSyntax.self), d.baseName.text == "Effect",
            let first = n.arguments.first?.expression.as(StringLiteralExprSyntax.self)
        else { return nil }
        var implies: [String] = []
        if let arr = n.arguments.first(where: { $0.label?.text == "implies" })?.expression.as(
            ArrayExprSyntax.self)
        {
            implies = arr.elements.compactMap {
                $0.expression.as(MemberAccessExprSyntax.self)?.declName.baseName.text
            }
        }
        return (first.segments.trimmedDescription, implies)
    }
}
