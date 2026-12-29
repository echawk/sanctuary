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
    var closureParams: Set<String> = []
    var aliasParams: [String: String] = [:]
    var paramBuilders: Set<String> = []
    var accessor: String?
    var runsOnRead = false
    /// Where the owning property or subscript is declared (accessor nodes only).
    var ownerLoc: SourceLoc?
    /// Declared `static` or `class`.
    var isStatic = false
}

/// A property or subscript whose accessors are collected as nodes.
struct Owner {
    var name: String
    var params: [ParamInfo]
    var paramNames: [String]
    var attrs: AttributeListSyntax
    var runsOnRead: Bool
    var at: SourceLoc
    /// Parameters of a subscript that are functions, as for a function declaration.
    var closureParams: Set<String> = []
    var aliasParams: [String: String] = [:]

    func spec(_ kind: FuncKind, accessor: String, at loc: SourceLoc) -> NodeSpec {
        NodeSpec(
            name: name, kind: kind, loc: loc, hasBody: true, params: params,
            paramNames: paramNames + ["newValue", "oldValue"], attrs: [attrs], closureParams: closureParams,
            aliasParams: aliasParams, accessor: accessor,
            runsOnRead: runsOnRead, ownerLoc: at)
    }
}
/// Syntax helpers shared by the collector. None needs state.
enum Syntactic {
    /// `decode(T.self, ...)` and `decodeIfPresent(T.self, ...)`: the simple name `T` when the first argument is
    /// `T.self` or `Module.T.self`; nil for any other argument (a generic parameter, `[T].self`, a metatype value).
    static func decodedType(_ call: FunctionCallExprSyntax, name: String) -> String? {
        guard name == "decode" || name == "decodeIfPresent",
            let first = call.arguments.first, first.label == nil,
            let m = first.expression.as(MemberAccessExprSyntax.self), m.declName.baseName.text == "self",
            let base = m.base
        else { return nil }
        if let d = base.as(DeclReferenceExprSyntax.self) { return d.baseName.text }
        if let b = base.as(MemberAccessExprSyntax.self), b.base != nil { return b.declName.baseName.text }
        return nil
    }

    /// Operators of the standard library that take no function.
    static let standardOperators = compoundAssignments.union([
        "+", "-", "*", "/", "%", "&+", "&-", "&*", "&", "|", "^", "<<", ">>", "&<<", "&>>", "==", "!=", "===",
        "!==",
        "<", "<=", ">", ">=", "&&", "||", "...", "..<", "~=", "??", "!", "~", "->", "=",
    ])

    static let compoundAssignments: Set<String> = [
        "+=", "-=", "*=", "/=", "%=", "&=", "|=", "^=", "<<=", ">>=", "&+=", "&-=", "&*=", "??=",
    ]

    /// The dotted path as written, without generic arguments: `Foo<T>.Storage` is `Foo.Storage`.
    static func typePath(_ t: some SyntaxProtocol) -> String {
        var depth = 0
        var out = ""
        for ch in t.trimmedDescription where !ch.isWhitespace {
            if ch == "<" { depth += 1 } else if ch == ">" { depth -= 1 } else if depth == 0 { out.append(ch) }
        }
        return out
    }

    static func simpleName(_ t: some SyntaxProtocol) -> String {
        var s = t.trimmedDescription
        if let i = s.firstIndex(of: "<") { s = String(s[..<i]) }
        if let i = s.lastIndex(of: ".") { s = String(s[s.index(after: i)...]) }
        return s
    }

    /// The types an inheritance clause names: `P` and `Q` of `@MainActor P & Q`.
    static func namedTypes(_ t: TypeSyntax) -> [String] {
        if let a = t.as(AttributedTypeSyntax.self) { return namedTypes(a.baseType) }
        if let c = t.as(CompositionTypeSyntax.self) { return c.elements.flatMap { namedTypes($0.type) } }
        return [simpleName(t)]
    }

    /// Operator functions have implicitly unlabeled parameters.
    static func isOperatorName(_ name: String) -> Bool {
        guard let c = name.first else { return false }
        return !(c.isLetter || c == "_" || c == "$" || c == "`")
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
        if e.is(SuperExprSyntax.self) { return "super" }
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
        if let o = callee.as(OptionalChainingExprSyntax.self) { callee = o.expression }
        if let o = callee.as(ForceUnwrapExprSyntax.self) { callee = o.expression }
        if let g = callee.as(GenericSpecializationExprSyntax.self) { callee = g.expression }
        if let p = callee.as(TupleExprSyntax.self), p.elements.count == 1,
            let e = p.elements.first?.expression
        {
            callee = e
        }
        return callee
    }

    /// `f?()` and `x.first!()`: what is called is the value inside an optional.
    static func callsValue(_ n: FunctionCallExprSyntax) -> Bool {
        n.calledExpression.is(OptionalChainingExprSyntax.self)
            || n.calledExpression.is(ForceUnwrapExprSyntax.self)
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

extension Syntactic {
    /// Whether a key path is only read where it is written: `map(\.name)`, `sorted(by: \.name)` and `x[keyPath: \.a]`
    /// as a value. Anywhere else it may be a `WritableKeyPath` that something writes through later.
    static func readsOnly(_ n: KeyPathExprSyntax) -> Bool {
        guard let arg = n.parent?.as(LabeledExprSyntax.self), let list = arg.parent else { return false }
        if let call = list.parent?.as(FunctionCallExprSyntax.self) {
            guard let m = unwrappedCallee(call).as(MemberAccessExprSyntax.self) else { return false }
            return Catalog.pureMembers.contains(m.declName.baseName.text)
        }
        guard let sub = list.parent?.as(SubscriptCallExprSyntax.self) else { return false }
        if sub.parent?.is(InOutExprSyntax.self) == true { return false }
        guard let seq = enclosingSequence(sub) else { return true }
        let items = Array(seq.elements)
        guard let i = items.firstIndex(where: { $0.id == sub.id }), i + 1 < items.count else { return true }
        if items[i + 1].is(AssignmentExprSyntax.self) { return false }
        return !compoundAssignments.contains(items[i + 1].trimmedDescription)
    }
}

/// Function-typed values: parameters, aliases and local bindings that name a closure or function.
extension Syntactic {
    /// The type with attributes (`@escaping`, `@Sendable`), optionals and redundant parentheses removed.
    static func stripped(_ t: TypeSyntax) -> TypeSyntax {
        if let a = t.as(AttributedTypeSyntax.self) { return stripped(a.baseType) }
        if let o = t.as(OptionalTypeSyntax.self) { return stripped(o.wrappedType) }
        if let o = t.as(ImplicitlyUnwrappedOptionalTypeSyntax.self) { return stripped(o.wrappedType) }
        if let p = t.as(TupleTypeSyntax.self), p.elements.count == 1, let e = p.elements.first,
            e.secondName == nil
        {
            return stripped(e.type)
        }
        return t
    }

    static func isFunctionType(_ t: TypeSyntax) -> Bool { stripped(t).is(FunctionTypeSyntax.self) }

    /// `Handler` in `_ h: Handler`: a type name that may be a function-type alias.
    static func aliasCandidate(_ t: TypeSyntax) -> String? {
        stripped(t).as(IdentifierTypeSyntax.self).map { $0.name.text }
    }

    /// Parameters with a function type (by internal name), and those typed with a possible alias.
    static func closureParams(_ clause: FunctionParameterClauseSyntax) -> (Set<String>, [String: String]) {
        var direct: Set<String> = []
        var aliased: [String: String] = [:]
        for p in clause.parameters {
            let name = (p.secondName ?? p.firstName).text
            if isFunctionType(p.type) {
                direct.insert(name)
            } else if let alias = aliasCandidate(p.type) {
                aliased[name] = alias
            }
        }
        return (direct, aliased)
    }

    /// A closure literal or a reference to a function: an expression whose effects are charged where
    /// it is written, so a binding to it can be called without an unknown callee.
    static func isFunctionValue(_ e: ExprSyntax) -> Bool {
        var x = e
        if let t = x.as(TryExprSyntax.self) { x = t.expression }
        return x.is(ClosureExprSyntax.self) || x.is(DeclReferenceExprSyntax.self)
            || x.is(MemberAccessExprSyntax.self) || x.is(KeyPathExprSyntax.self)
    }

    /// The operator sequence `n` is an operand of (`a = n`, `n ?? b`).
    static func enclosingSequence(_ n: some ExprSyntaxProtocol) -> SequenceExprSyntax? {
        n.parent?.as(ExprListSyntax.self)?.parent?.as(SequenceExprSyntax.self)
    }

    /// Whether `n` is an operand whose value flows somewhere: an argument, an initialiser, a returned or
    /// assigned value, an array element or a branch of `?:`. Only there is a bare name a function value.
    static func isValuePosition(_ n: some ExprSyntaxProtocol) -> Bool {
        guard let p = n.parent else { return false }
        // The value of a body or branch (`{ noisy }`), of a conversion or of an unfolded `?:`.
        if p.is(CodeBlockItemSyntax.self) || p.is(UnresolvedTernaryExprSyntax.self)
            || p.is(TryExprSyntax.self)
            || p.is(AwaitExprSyntax.self) || p.is(AsExprSyntax.self) || p.is(YieldStmtSyntax.self)
        {
            return true
        }
        if p.is(LabeledExprSyntax.self) || p.is(InitializerClauseSyntax.self) || p.is(ReturnStmtSyntax.self)
            || p.is(ArrayElementSyntax.self) || p.is(DictionaryElementSyntax.self)
        {
            return true
        }
        if let t = p.as(TernaryExprSyntax.self) { return t.condition.id != n.id }
        if let s = enclosingSequence(n) {
            let items = Array(s.elements)
            guard let i = items.firstIndex(where: { $0.id == n.id }) else { return false }
            if items.contains(where: { $0.is(UnresolvedAsExprSyntax.self) }) { return true }
            // A function can be the operand of an operator the sources declare (`load >>> parse`).
            let around = [i - 1, i + 1].filter { items.indices.contains($0) }.map { items[$0] }
            let operators = around.compactMap { $0.as(BinaryOperatorExprSyntax.self)?.operator.text }
            if operators.contains(where: { !standardOperators.contains($0) }) { return true }
            guard i > 0 else { return false }
            return items[i - 1].is(AssignmentExprSyntax.self) || items[i - 1].is(TernaryExprSyntax.self)
                || items[i - 1].as(BinaryOperatorExprSyntax.self)?.operator.text == "??"
        }
        return false
    }
}

extension Syntactic {
    /// Simple names of the attributes in a list (`@Foo.Bar(1)` gives `Bar`).
    static func attributeNames(_ attrs: AttributeListSyntax) -> [String] {
        attrs.compactMap { $0.as(AttributeSyntax.self).map { simpleName($0.attributeName) } }
    }

    /// Attributes on a parameter's type, such as `@ViewBuilder` in `content: @ViewBuilder () -> V`.
    static func typeAttributeNames(_ t: TypeSyntax) -> [String] {
        guard let a = t.as(AttributedTypeSyntax.self) else { return [] }
        return attributeNames(a.attributes) + typeAttributeNames(a.baseType)
    }

    static func builderParams(_ clause: FunctionParameterClauseSyntax) -> Set<String> {
        Set(clause.parameters.flatMap { typeAttributeNames($0.type) + attributeNames($0.attributes) })
    }
}

extension Syntactic {
    /// Whether `n` is part of an `#if` condition (`canImport(Darwin)`, `os(Linux)`, `DEBUG`), which is
    /// evaluated by the compiler and runs nothing.
    static func inIfConfigCondition(_ n: some SyntaxProtocol) -> Bool {
        var child: Syntax = Syntax(n)
        while let p = child.parent {
            if let clause = p.as(IfConfigClauseSyntax.self) { return clause.condition?.id == child.id }
            child = p
        }
        return false
    }
}
