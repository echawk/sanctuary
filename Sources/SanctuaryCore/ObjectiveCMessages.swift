import SwiftSyntax

/// `object.perform(#selector(Window.close))`: a message whose name is written in the source (design decision 30).
///
/// The method is the one the selector names, or an override, when the object is known to be of the class that declares
/// it. Any other selector or key is a value like any other, so what the message runs shows only when the program does:
/// `.unknown`.
struct SelectorMessage {
    /// The class written before the method's name; nil for a method of the enclosing class.
    var type: String?
    var name: String
    var labels: [String]?
    /// The object that gets the message; nil for `self`.
    var receiver: ValueShape?
}

extension Collector {
    /// The forms that run the method before they return.
    private static let performing: Set<[String]> = [["_"], ["_", "with"], ["_", "with", "with"]]

    func noteMessage(_ call: FunctionCallExprSyntax) {
        guard Self.performing.contains(Syntactic.callLabels(call)),
            let macro = call.arguments.first?.expression.as(MacroExpansionExprSyntax.self),
            macro.macroName.text == "selector", macro.arguments.count == 1, let arg = macro.arguments.first,
            arg.label == nil
        else { return }
        let callee = Syntactic.unwrappedCallee(call)
        let name = callee.as(MemberAccessExprSyntax.self)?.declName ?? callee.as(DeclReferenceExprSyntax.self)
        guard let name, name.baseName.text == "perform" else { return }
        let base = callee.as(MemberAccessExprSyntax.self)?.base
        var message = SelectorMessage(
            name: "", receiver: base.flatMap { $0.trimmedDescription == "self" ? nil : Syntactic.shape($0) })
        let target: DeclReferenceExprSyntax?
        if let m = arg.expression.as(MemberAccessExprSyntax.self) {
            guard let owner = m.base?.as(DeclReferenceExprSyntax.self)?.baseName.text else { return }
            if owner != "self", owner != "Self" { message.type = owner }
            target = m.declName
        } else {
            target = arg.expression.as(DeclReferenceExprSyntax.self)
        }
        guard let target else { return }
        message.name = target.baseName.text
        message.labels = target.argumentNames.map { $0.arguments.map(\.name.text) }
        facts.messages[LocKey(loc(name))] = message
    }

    /// The names in `#selector(...)`: a method that the index has nothing for there is found by name.
    func noteSelector(_ n: MacroExpansionExprSyntax) {
        guard n.macroName.text == "selector" else { return }
        for a in n.arguments {
            if let m = a.expression.as(MemberAccessExprSyntax.self) {
                facts.selectorNames.insert(LocKey(loc(m.declName)))
            } else if let d = a.expression.as(DeclReferenceExprSyntax.self) {
                facts.selectorNames.insert(LocKey(loc(d)))
            }
        }
    }
}

extension Solver {
    /// The methods that the message sent at `key` may run; nil when the source does not show them.
    func messageTargets(at key: LocKey, in f: FuncInfo) -> [FuncInfo]? {
        guard let m = facts.messages[key], let owner = m.type ?? f.typeName,
            facts.referenceTypes.contains(owner)
        else { return nil }
        // The object is of the class itself: another class may have a method of the same name.
        if let shape = m.receiver {
            guard typeText(shape, in: f).map(TypeText.simpleName) == owner else { return nil }
        } else if owner != f.typeName {
            return nil
        }
        let family = subtypes(of: owner).union([owner])
        let all = (byName[m.name] ?? []).filter {
            $0.kind == .function && family.contains($0.typeName ?? "")
                && (m.labels == nil || $0.labels == m.labels)
        }
        guard all.contains(where: { $0.typeName == owner }), !all.contains(where: \.isOpenMember),
            // A block among the arguments may do anything, and the source may have a `perform` of its own.
            all.allSatisfy(\.closureParams.isEmpty),
            !(byName["perform"] ?? []).contains(where: { $0.params.first?.label == "_" })
        else { return nil }
        return all
    }

    func collectSelectors(_ f: FuncInfo, _ ix: IndexData) {
        for site in f.calls where site.valueRef && facts.selectorNames.contains(LocKey(site.loc)) {
            if ix.occurrences[LocKey(site.loc)] == nil { collectCall(site, in: f) }
        }
    }
}
