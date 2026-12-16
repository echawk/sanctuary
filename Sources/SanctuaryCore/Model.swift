public struct SourceLoc: Sendable, Hashable, Codable {
    public var file: String
    public var line: Int
    public var column: Int
}

enum CallKind { case bare, member, op }

enum Access { case read, write, readWrite }

/// A syntactic read or write of a name that may be a computed property, subscript or stored property
/// with an initialiser or observers.
struct PropRef {
    var loc: SourceLoc
    var name: String
    /// Receiver: a type name, `self`/`Self`, or another simple identifier. nil for a bare name.
    var qualifier: String?
    var access: Access
    var display: String
    /// Argument labels for subscripts (`"_"` unlabeled, `"*"` trailing closure); nil for properties.
    var labels: [String]?
    /// A plain identifier with no receiver.
    var bare = false
}

struct CallSite {
    var loc: SourceLoc
    var kind: CallKind
    /// Simple identifier receiver (`Date` in `Date.now`), when there is one.
    var qualifier: String?
    var name: String
    /// nil for plain references such as `Date.now`; `"_"` for unlabeled arguments,
    /// `"*"` for trailing closures (which match any parameter label).
    var labels: [String]?
    /// Source text used in diagnostics, e.g. `Date()`.
    var display: String
    /// Calls that are certainly pure and need no lookup (array literals, closures).
    var alwaysPure = false
    /// A call the syntax implies (`for await` runs `makeAsyncIterator()` and `next()`): resolved to
    /// source candidates only, never to an unknown callee.
    var sourceOnly = false
    /// Position of the callee name token (where the index records the occurrence); calls only.
    var nameLoc: SourceLoc?
    var isReference: Bool { labels == nil }
}

struct ParamInfo {
    var label: String
    var hasDefault: Bool
    var variadic: Bool
}

enum FuncKind {
    case function, initializer, requirement
    /// Accessors, stored-property initialisers and `deinit` are call-graph nodes too.
    case getter, setter, observer, propertyInit, deinitializer

    var isAccessor: Bool { self == .getter || self == .setter || self == .observer || self == .propertyInit }
}

final class FuncInfo {
    let id: Int
    var name: String
    var typeName: String?
    var kind: FuncKind
    var params: [ParamInfo]
    var loc: SourceLoc
    var declared: Set<EffectName>?
    /// Spelling errors in annotations, reported as diagnostics.
    var annotationErrors: [(SourceLoc, String)] = []
    var calls: [CallSite] = []
    var identRefs: [(name: String, loc: SourceLoc)] = []
    var memberRefs: [(qualifier: String, name: String, loc: SourceLoc)] = []
    var propRefs: [PropRef] = []
    var locals: Set<String> = []
    var hasBody: Bool
    var pureByConfig = false
    /// `get`, `set`, `willSet`, `didSet` for accessor nodes.
    var accessorName: String?
    /// Static, class or global stored property: its initialiser runs on first read, not at construction.
    var runsOnRead = false
    /// Where the owning property or subscript is declared (accessor and property-initialiser nodes).
    var ownerLoc: SourceLoc?
    /// Where the index records the definition, when that differs from `loc`.
    var defLoc: SourceLoc?
    /// The function whose body declares this one (local functions); nil for members and globals.
    var parent: FuncInfo?
    /// Names of the local functions declared directly in this body.
    var localFuncs: Set<String> = []

    init(
        id: Int, name: String, typeName: String?, kind: FuncKind, params: [ParamInfo],
        loc: SourceLoc, hasBody: Bool
    ) {
        self.id = id
        self.name = name
        self.typeName = typeName
        self.kind = kind
        self.params = params
        self.loc = loc
        self.hasBody = hasBody
    }

    var labels: [String] { params.map(\.label) }

    var qualifiedName: String {
        let base = typeName.map { "\($0).\(name)" } ?? name
        let sig = "(" + params.map { $0.label == "_" ? "_:" : "\($0.label):" }.joined() + ")"
        switch kind {
        case .getter, .setter, .observer:
            return base + (name == "subscript" ? sig : "") + " { \(accessorName ?? "get") }"
        case .propertyInit: return base + " { init }"
        case .deinitializer: return base
        default: return base + sig
        }
    }

    /// Whether a call with `labels` can bind to this declaration.
    func accepts(_ call: [String]) -> Bool {
        func go(_ ci: Int, _ pi: Int) -> Bool {
            if ci == call.count {
                return params[pi...].allSatisfy { $0.hasDefault || $0.variadic }
            }
            guard pi < params.count else { return false }
            let p = params[pi]
            let l = call[ci]
            if l == p.label || l == "*" {
                if go(ci + 1, pi + 1) { return true }
                if p.variadic, go(ci + 1, pi) { return true }
            }
            if p.hasDefault, go(ci, pi + 1) { return true }
            return false
        }
        return go(0, 0)
    }
}

struct ProgramFacts {
    var funcs: [FuncInfo] = []
    var typeNames: Set<String> = []
    var enumCases: Set<String> = []
    var conforms: [String: Set<String>] = [:]
    var userEffects: [EffectName: [EffectName]] = [:]
    var globalVars: Set<String> = []
    var staticVars: [String: Set<String>] = [:]
    var effectDeclLocs: [EffectName: SourceLoc] = [:]
    /// Declarations of mutable global and static stored properties (the name token).
    var mutableVarLocs: [SourceLoc] = []
    /// Protocols declared `public`, `open` or `package`: conformances outside the analysed files may exist.
    var publicProtocols: Set<String> = []
}
