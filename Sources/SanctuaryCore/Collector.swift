import SwiftParser
import SwiftSyntax

/// One pass over a parsed file: declarations, call sites, annotations and
/// mutable-global declarations. No semantic information is available.
final class Collector: SyntaxVisitor {
    let path: String
    let converter: SourceLocationConverter
    var facts: ProgramFacts
    private var nextID: Int
    private var typeStack: [String] = []
    private var funcStack: [FuncInfo] = []
    private var protocolStack: [Bool] = []
    private let defaultPure: Bool
    /// Depth of closures, blocks and accessors: declarations inside are locals, never globals.
    private var nested = 0

    init(path: String, tree: SourceFileSyntax, facts: ProgramFacts, defaultPure: Bool) {
        self.path = path
        self.converter = SourceLocationConverter(fileName: path, tree: tree)
        self.facts = facts
        self.nextID = facts.funcs.count
        self.defaultPure = defaultPure
        super.init(viewMode: .sourceAccurate)
    }

    private func loc(_ node: some SyntaxProtocol) -> SourceLoc {
        let l = converter.location(for: node.positionAfterSkippingLeadingTrivia)
        return SourceLoc(file: path, line: l.line, column: l.column)
    }

    private static func simpleName(_ t: some SyntaxProtocol) -> String {
        var s = t.trimmedDescription
        if let i = s.firstIndex(of: "<") { s = String(s[..<i]) }
        if let i = s.lastIndex(of: ".") { s = String(s[s.index(after: i)...]) }
        return s
    }

    // MARK: types

    private func enter(name: String, inheritance: InheritanceClauseSyntax?, isProtocol: Bool = false, declares: Bool = true) {
        typeStack.append(name)
        protocolStack.append(isProtocol)
        if declares { facts.typeNames.insert(name) }
        for t in inheritance?.inheritedTypes ?? [] {
            facts.conforms[name, default: []].insert(Self.simpleName(t.type))
        }
    }

    private func leave() {
        typeStack.removeLast()
        protocolStack.removeLast()
    }

    override func visit(_ n: StructDeclSyntax) -> SyntaxVisitorContinueKind {
        enter(name: n.name.text, inheritance: n.inheritanceClause); return .visitChildren
    }
    override func visitPost(_ n: StructDeclSyntax) { leave() }
    override func visit(_ n: ClassDeclSyntax) -> SyntaxVisitorContinueKind {
        enter(name: n.name.text, inheritance: n.inheritanceClause); return .visitChildren
    }
    override func visitPost(_ n: ClassDeclSyntax) { leave() }
    override func visit(_ n: ActorDeclSyntax) -> SyntaxVisitorContinueKind {
        enter(name: n.name.text, inheritance: n.inheritanceClause); return .visitChildren
    }
    override func visitPost(_ n: ActorDeclSyntax) { leave() }
    override func visit(_ n: EnumDeclSyntax) -> SyntaxVisitorContinueKind {
        enter(name: n.name.text, inheritance: n.inheritanceClause); return .visitChildren
    }
    override func visitPost(_ n: EnumDeclSyntax) { leave() }
    override func visit(_ n: ProtocolDeclSyntax) -> SyntaxVisitorContinueKind {
        enter(name: n.name.text, inheritance: n.inheritanceClause, isProtocol: true); return .visitChildren
    }
    override func visitPost(_ n: ProtocolDeclSyntax) { leave() }
    override func visit(_ n: ExtensionDeclSyntax) -> SyntaxVisitorContinueKind {
        enter(name: Self.simpleName(n.extendedType), inheritance: n.inheritanceClause, declares: false)
        return .visitChildren
    }
    override func visitPost(_ n: ExtensionDeclSyntax) { leave() }

    override func visit(_ n: EnumCaseElementSyntax) -> SyntaxVisitorContinueKind {
        facts.enumCases.insert(n.name.text); return .skipChildren
    }

    // MARK: functions

    private func params(_ clause: FunctionParameterClauseSyntax) -> [ParamInfo] {
        clause.parameters.map {
            ParamInfo(
                label: $0.firstName.text, hasDefault: $0.defaultValue != nil, variadic: $0.ellipsis != nil)
        }
    }

    private func begin(
        name: String, kind: FuncKind, params: [ParamInfo], attrs: AttributeListSyntax, hasBody: Bool,
        node: some SyntaxProtocol, paramNames: [String]
    ) {
        let isReq = protocolStack.last == true && !hasBody
        let f = FuncInfo(
            id: nextID, name: name, typeName: typeStack.last, kind: isReq ? .requirement : kind,
            params: params, loc: loc(node), hasBody: hasBody)
        nextID += 1
        f.locals.formUnion(paramNames)
        parseAnnotations(attrs, into: f)
        if f.declared == nil, defaultPure, hasBody { f.declared = []; f.pureByConfig = true }
        facts.funcs.append(f)
        funcStack.append(f)
    }

    private func parseAnnotations(_ attrs: AttributeListSyntax, into f: FuncInfo) {
        for case .attribute(let a) in attrs {
            let attrName = a.attributeName.trimmedDescription
            if attrName == "Pure" || attrName == "Sanctuary.Pure" {
                f.declared = (f.declared ?? [])
            } else if attrName == "Effects" || attrName == "Sanctuary.Effects" {
                var set = f.declared ?? []
                if case .argumentList(let args) = a.arguments {
                    for arg in args {
                        if let m = arg.expression.as(MemberAccessExprSyntax.self) {
                            set.insert(m.declName.baseName.text)
                        } else {
                            f.annotationErrors.append((loc(arg), "unsupported @Effects argument '\(arg.expression.trimmedDescription)'; use a leading-dot effect such as .db"))
                        }
                    }
                }
                f.declared = set
            }
        }
    }

    override func visit(_ n: FunctionDeclSyntax) -> SyntaxVisitorContinueKind {
        let ps = n.signature.parameterClause.parameters
        begin(
            name: n.name.text, kind: .function, params: params(n.signature.parameterClause),
            attrs: n.attributes, hasBody: n.body != nil, node: n.name,
            paramNames: ps.map { ($0.secondName ?? $0.firstName).text })
        return .visitChildren
    }
    override func visitPost(_ n: FunctionDeclSyntax) { funcStack.removeLast() }

    override func visit(_ n: InitializerDeclSyntax) -> SyntaxVisitorContinueKind {
        let ps = n.signature.parameterClause.parameters
        begin(
            name: "init", kind: .initializer, params: params(n.signature.parameterClause),
            attrs: n.attributes, hasBody: n.body != nil, node: n.initKeyword,
            paramNames: ps.map { ($0.secondName ?? $0.firstName).text })
        return .visitChildren
    }
    override func visitPost(_ n: InitializerDeclSyntax) { funcStack.removeLast() }

    // MARK: variables and globals

    override func visit(_ n: VariableDeclSyntax) -> SyntaxVisitorContinueKind {
        let isLet = n.bindingSpecifier.tokenKind == .keyword(.let)
        let mods = n.modifiers
        let isStatic = mods.contains { $0.name.text == "static" || $0.name.text == "class" }
        let unsafeIso = mods.contains { $0.name.text == "nonisolated" && $0.detail?.detail.text == "unsafe" }
        if funcStack.isEmpty, nested == 0, isStatic || typeStack.isEmpty {
            for b in n.bindings {
                guard let id = b.pattern.as(IdentifierPatternSyntax.self) else { continue }
                var stored = true
                if let block = b.accessorBlock {
                    switch block.accessors {
                    case .getter: stored = false
                    case .accessors(let list):
                        stored = list.contains { $0.accessorSpecifier.text == "willSet" || $0.accessorSpecifier.text == "didSet" }
                    }
                }
                guard stored, !isLet || unsafeIso else { continue }
                if let t = typeStack.last { facts.staticVars[t, default: []].insert(id.identifier.text) }
                else { facts.globalVars.insert(id.identifier.text) }
            }
        }
        return .visitChildren
    }

    override func visit(_ n: ClosureExprSyntax) -> SyntaxVisitorContinueKind { nested += 1; return .visitChildren }
    override func visitPost(_ n: ClosureExprSyntax) { nested -= 1 }
    override func visit(_ n: CodeBlockSyntax) -> SyntaxVisitorContinueKind { nested += 1; return .visitChildren }
    override func visitPost(_ n: CodeBlockSyntax) { nested -= 1 }
    override func visit(_ n: AccessorDeclSyntax) -> SyntaxVisitorContinueKind { nested += 1; return .visitChildren }
    override func visitPost(_ n: AccessorDeclSyntax) { nested -= 1 }

    override func visit(_ n: IdentifierPatternSyntax) -> SyntaxVisitorContinueKind {
        funcStack.last?.locals.insert(n.identifier.text)
        return .visitChildren
    }
    override func visit(_ n: ClosureParameterSyntax) -> SyntaxVisitorContinueKind {
        funcStack.last?.locals.insert((n.secondName ?? n.firstName).text)
        return .visitChildren
    }
    override func visit(_ n: ClosureShorthandParameterSyntax) -> SyntaxVisitorContinueKind {
        funcStack.last?.locals.insert(n.name.text)
        return .visitChildren
    }

    // MARK: references and calls

    override func visit(_ n: DeclReferenceExprSyntax) -> SyntaxVisitorContinueKind {
        if let m = n.parent?.as(MemberAccessExprSyntax.self), m.declName.id == n.id { return .visitChildren }
        funcStack.last?.identRefs.append((n.baseName.text, loc(n)))
        return .visitChildren
    }

    private func isCallee(_ n: MemberAccessExprSyntax) -> Bool {
        if let c = n.parent?.as(FunctionCallExprSyntax.self), c.calledExpression.id == n.id { return true }
        if let g = n.parent?.as(GenericSpecializationExprSyntax.self),
            let c = g.parent?.as(FunctionCallExprSyntax.self), c.calledExpression.id == g.id { return true }
        return false
    }

    private func qualifierName(_ e: ExprSyntax?) -> String? {
        guard let e else { return nil }
        if let d = e.as(DeclReferenceExprSyntax.self), d.argumentNames == nil { return d.baseName.text }
        if let g = e.as(GenericSpecializationExprSyntax.self) { return qualifierName(g.expression) }
        if let m = e.as(MemberAccessExprSyntax.self), let b = qualifierName(m.base), b.first?.isUppercase == true,
            m.declName.baseName.text.first?.isUppercase == true {
            return m.declName.baseName.text  // nested type `A.B` -> `B`
        }
        return nil
    }

    override func visit(_ n: MemberAccessExprSyntax) -> SyntaxVisitorContinueKind {
        guard let f = funcStack.last else { return .visitChildren }
        let name = n.declName.baseName.text
        let q = qualifierName(n.base)
        if let q { f.memberRefs.append((q, name, loc(n.declName))) }
        if !isCallee(n) {
            // Plain property reference, e.g. `Date.now`: only the catalog can say anything.
            f.calls.append(
                CallSite(
                    loc: loc(n.declName), kind: .member, qualifier: q, name: name, labels: nil,
                    display: q.map { "\($0).\(name)" } ?? ".\(name)"))
        }
        return .visitChildren
    }

    override func visit(_ n: FunctionCallExprSyntax) -> SyntaxVisitorContinueKind {
        // Effect declarations: `Effect("weather", implies: [.net])`.
        if let d = n.calledExpression.as(DeclReferenceExprSyntax.self), d.baseName.text == "Effect",
            let first = n.arguments.first?.expression.as(StringLiteralExprSyntax.self),
            funcStack.isEmpty
        {
            let name = first.segments.trimmedDescription
            var implies: [String] = []
            if let arr = n.arguments.first(where: { $0.label?.text == "implies" })?.expression.as(ArrayExprSyntax.self) {
                implies = arr.elements.compactMap { $0.expression.as(MemberAccessExprSyntax.self)?.declName.baseName.text }
            }
            facts.userEffects[name] = implies
            facts.effectDeclLocs[name] = loc(n)
            return .visitChildren
        }
        guard let f = funcStack.last else { return .visitChildren }

        var labels = n.arguments.map { $0.label?.text ?? "_" }
        if n.trailingClosure != nil { labels.append("*") }
        for _ in n.additionalTrailingClosures { labels.append("*") }

        var callee = n.calledExpression
        if let g = callee.as(GenericSpecializationExprSyntax.self) { callee = g.expression }
        if let p = callee.as(TupleExprSyntax.self), p.elements.count == 1, let e = p.elements.first?.expression {
            callee = e
        }
        func sig() -> String {
            "(" + labels.map { $0 == "_" || $0 == "*" ? ($0 == "_" ? "_:" : "") : "\($0):" }.joined() + ")"
        }
        let here = loc(n.calledExpression)
        if let d = callee.as(DeclReferenceExprSyntax.self) {
            f.calls.append(
                CallSite(loc: here, kind: .bare, qualifier: nil, name: d.baseName.text, labels: labels,
                         display: d.baseName.text + sig()))
        } else if let m = callee.as(MemberAccessExprSyntax.self) {
            let q = qualifierName(m.base)
            let name = m.declName.baseName.text
            f.calls.append(
                CallSite(loc: here, kind: .member, qualifier: q, name: name, labels: labels,
                         display: (q.map { "\($0).\(name)" } ?? ".\(name)") + sig()))
        } else if callee.is(ArrayExprSyntax.self) || callee.is(DictionaryExprSyntax.self)
            || callee.is(ClosureExprSyntax.self)
        {
            // `[Int]()`, `[K: V]()`: pure constructors. Immediately-applied closures are
            // analysed in place because the visitor descends into their bodies.
        } else {
            f.calls.append(
                CallSite(loc: here, kind: .bare, qualifier: nil, name: "<expression>", labels: labels,
                         display: "(\(callee.trimmedDescription.prefix(30)))" + sig()))
        }
        return .visitChildren
    }
}
