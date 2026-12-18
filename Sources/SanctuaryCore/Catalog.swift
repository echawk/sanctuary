/// Shipped catalog of well-known APIs.
///
/// Lookup keys, most specific first, for a call `Q.m(l1:l2:)` (Q is the
/// syntactic qualifier, which may be absent):
///   `Q.m(l1:l2:)`, `Q.m`, `Q.*`, `.m(l1:l2:)`, `.m`
/// and for a bare call `m(l1:)`: `m(l1:)`, `m`.
/// Initialisers use the member name `init`, so `Date()` is `Date.init()`.
/// An empty effect list means "known pure". Member-only (`.m`) entries match
/// by name alone, whatever the receiver is: syntax has no type information.
public enum Catalog {
    static let pureTypes = [
        "Int", "Int8", "Int16", "Int32", "Int64", "UInt", "UInt8", "UInt16", "UInt32", "UInt64",
        "Double", "Float", "Bool", "String", "Character", "Substring", "Array", "Set", "Dictionary",
        "ContiguousArray", "ArraySlice", "Optional", "Result", "Range", "ClosedRange", "Decimal",
        "Data", "URL", "URLComponents", "DateComponents", "CharacterSet", "NSNumber", "Date",
        "UUID", "JSONEncoder", "JSONDecoder", "DateFormatter", "NumberFormatter", "Measurement",
        "AnyHashable", "SIMD2", "SIMD3", "SIMD4", "Task", "Duration", "TimeInterval", "CGFloat",
        "Locale", "TimeZone", "Calendar", "IndexPath", "IndexSet", "NSRegularExpression",
        "Regex", "KeyPath", "Mirror", "ObjectIdentifier", "StaticString", "Unicode",
    ]

    static let pureBare = [
        "min", "max", "abs", "zip", "stride", "type", "numericCast", "precondition",
        "preconditionFailure", "assert", "assertionFailure", "fatalError", "round", "floor", "ceil",
        "sqrt", "pow", "exp", "log", "log2", "log10", "sin", "cos", "tan", "atan", "atan2", "trunc",
        "repeatElement", "sequence", "isKnownUniquelyReferenced", "withExtendedLifetime",
        "withTaskGroup", "withThrowingTaskGroup", "withCheckedContinuation",
        "withCheckedThrowingContinuation", "withTaskCancellationHandler", "swap",
        "withUnsafeContinuation", "withUnsafeThrowingContinuation", "withDiscardingTaskGroup",
        "withThrowingDiscardingTaskGroup",
        "withoutActuallyEscaping", "~=", "===", "!==", "&&", "||", "??", "..<", "...", "==", "!=",
    ]

    static let pureMembers = [
        "map", "flatMap", "compactMap", "filter", "reduce", "sorted", "sort", "first", "last",
        "contains", "allSatisfy", "count", "isEmpty", "append", "insert", "remove", "removeAll",
        "removeFirst", "removeLast", "joined", "split", "lowercased", "uppercased", "capitalized",
        "hasPrefix", "hasSuffix", "min", "max", "enumerated", "reversed", "prefix", "suffix",
        "dropFirst", "dropLast", "forEach", "keys", "values", "index", "firstIndex", "lastIndex",
        "trimmingCharacters", "replacingOccurrences", "components", "mapValues", "compactMapValues",
        "merge", "merging", "formUnion", "union", "intersection", "subtracting", "isSubset",
        "isSuperset", "update", "popLast", "popFirst", "reserveCapacity", "sum", "rounded", "squareRoot",
        "advanced", "distance", "isMultiple", "magnitude", "description", "hashValue", "hash",
        "some", "none", "success", "failure", "get", "unwrap", "addTask", "yield",
        "addTaskUnlessCancelled", "finish", "seconds", "milliseconds", "microseconds", "nanoseconds",
        "checkCancellation", "next", "makeIterator", "starts", "elementsEqual", "lexicographicallyPrecedes",
        "swapAt", "partition", "removeSubrange", "replaceSubrange", "appending",
        "addingTimeInterval", "timeIntervalSince", "timeIntervalSince1970", "date", "dateComponents",
        "encode", "decode", "string", "unicodeScalars", "utf8", "utf16", "isNaN", "isFinite", "negate",
        "sorted", "firstIndex", "withCapacity",
        "singleValueContainer", "container", "unkeyedContainer", "nestedContainer", "nestedUnkeyedContainer",
        "superEncoder", "superDecoder", "combine", "finalize", "withValue", "firstMatch", "wholeMatch",
        "prefixMatch", "replacing", "trimmingPrefix",
        "zip", "flatten", "lazy", "indices", "startIndex", "endIndex", "reduce", "min", "max",
        "interpolation", "fraction", "intersects", "contains", "isDisjoint", "symmetricDifference",
        "removeValue", "updateValue", "filter", "split", "adding",
        "multiplied", "dividing", "remainder", "quotientAndRemainder", "addingReportingOverflow",
        "multipliedReportingOverflow", "subtractingReportingOverflow", "pow", "round", "floor", "ceil",
    ]

    static let entries: [String: [EffectName]] = {
        var d: [String: [EffectName]] = [:]
        for t in pureTypes { d["\(t).init"] = [] }
        for b in pureBare { d[b] = [] }
        for m in pureMembers { d[".\(m)"] = [] }
        for t in swiftUIViews { d["\(t).init"] = [] }
        for m in swiftUIModifiers { d[".\(m)"] = [] }

        // The standard library is pure except for the entries below (printing, randomness, clocks,
        // process state and unsafe memory); effectful members match first.
        d["Swift.*"] = []
        // Concurrency types are pure apart from `Task.sleep` (listed under clock). The closure bodies they
        // run are part of the enclosing function, so only the spawning itself is judged here.
        for t in [
            "Task", "MainActor", "AsyncStream", "AsyncThrowingStream", "TaskGroup", "ThrowingTaskGroup",
            "CheckedContinuation", "UnsafeContinuation",
        ] { d["\(t).*"] = [] }
        for m in ["resume(returning:)", "resume(throwing:)", "resume(with:)"] { d[".\(m)"] = [] }
        d["readLine"] = ["io"]
        d["SystemRandomNumberGenerator.*"] = ["random"]

        // clock
        d["Date.init()"] = ["clock"]
        d["Date.init(timeIntervalSinceNow:)"] = ["clock"]
        d["Date.now"] = ["clock"]
        d["Date.timeIntervalSinceReferenceDate"] = ["clock"]
        for m in ["now", "timeIntervalSinceNow", "sleep"] { d[".\(m)"] = ["clock"] }
        d["Task.sleep"] = ["clock"]
        d["Thread.sleep"] = ["clock"]
        d["sleep"] = ["clock"]
        d["usleep"] = ["clock"]
        d["DispatchTime.*"] = ["clock"]
        d["DispatchWallTime.*"] = ["clock"]
        d["ContinuousClock.init"] = []
        d["SuspendingClock.init"] = []
        d["ProcessInfo.systemUptime"] = ["clock"]

        // random
        d["UUID.init()"] = ["random"]
        d["SystemRandomNumberGenerator.init"] = ["random"]
        for m in ["random", "randomElement", "shuffled", "shuffle"] { d[".\(m)"] = ["random"] }
        for m in ["random(in:using:)", "randomElement(using:)", "shuffled(using:)", "shuffle(using:)"] {
            d[".\(m)"] = []
        }

        // fs
        d["FileManager.*"] = ["fs"]
        d["FileHandle.*"] = ["fs"]
        d["Data.init(contentsOf:)"] = ["fs"]
        d["Data.init(contentsOf:options:)"] = ["fs"]
        d["String.init(contentsOf:)"] = ["fs"]
        d["String.init(contentsOfFile:)"] = ["fs"]
        d["String.init(contentsOf:encoding:)"] = ["fs"]
        d["String.init(contentsOfFile:encoding:)"] = ["fs"]
        d["InputStream.*"] = ["fs"]
        d["OutputStream.*"] = ["fs"]
        for m in [
            "removeItem", "createDirectory", "contentsOfDirectory", "fileExists", "copyItem", "moveItem",
            "createFile", "write(to:)", "write(toFile:)", "write(to:options:)",
            "write(to:atomically:encoding:)",
        ] { d[".\(m)"] = ["fs"] }
        for t in ["fopen", "fread", "fwrite", "fclose", "unlink"] {
            d[t] = ["fs"]
        }

        // net
        d["URLSession.*"] = ["net"]
        d["URLConnection.*"] = ["net"]
        for m in ["data(from:)", "data(for:)", "dataTask", "upload", "download"] { d[".\(m)"] = ["net"] }

        // env
        d["ProcessInfo.*"] = ["env"]
        d["CommandLine.*"] = ["env"]
        d["Calendar.current"] = ["env"]
        d["TimeZone.current"] = ["env"]
        d["Locale.current"] = ["env"]
        d["TimeZone.autoupdatingCurrent"] = ["env"]
        d["Process.*"] = ["io"]
        d["getenv"] = ["env"]
        d["exit"] = ["env"]

        // log
        for b in ["print", "debugPrint", "dump", "NSLog", "os_log"] { d[b] = ["log"] }
        for m in ["trace", "debug", "info", "notice", "warning", "critical"] { d[".\(m)"] = ["log"] }
        d["FileHandle.standardError"] = ["log"]

        // unsafe
        for t in [
            "UnsafePointer", "UnsafeMutablePointer", "UnsafeRawPointer", "UnsafeMutableRawPointer",
            "UnsafeBufferPointer", "UnsafeMutableBufferPointer", "UnsafeRawBufferPointer",
            "UnsafeMutableRawBufferPointer", "Unmanaged", "OpaquePointer",
            "AutoreleasingUnsafeMutablePointer",
        ] { d["\(t).*"] = ["unsafe"] }
        for b in [
            "unsafeBitCast", "unsafeDowncast", "withUnsafePointer", "withUnsafeMutablePointer",
            "withUnsafeBytes", "withUnsafeMutableBytes", "dlopen", "dlsym", "malloc", "free", "memcpy",
        ] { d[b] = ["unsafe"] }
        for m in [
            "withUnsafeBytes", "withUnsafeMutableBytes", "withUnsafeBufferPointer",
            "withUnsafeMutableBufferPointer", "withUnsafeMutablePointer", "withUnsafePointer",
            "assumingMemoryBound", "bindMemory", "unsafeAddress", "unsafelyUnwrapped", "initialize",
            "deinitialize",
            "deallocate", "withMemoryRebound", "storeBytes", "copyMemory", "moveInitialize",
        ] { d[".\(m)"] = ["unsafe"] }
        for (k, v) in documentedMap where d[k] == nil { d[k] = v }
        return d
    }()

    /// Effects of a known API, or nil when the catalog has no entry. `hit` is told the key of the project entry
    /// (`extra`) that answered, so unused `assume:` entries can be reported.
    static func lookup(
        qualifier: String?, bare: Bool, name: String, labels: [String]?, extra: [String: [EffectName]],
        hit: ((String) -> Void)? = nil
    ) -> [EffectName]? {
        // A reference to `T.init` without arguments may be any initialiser of `T`: take the union of their effects.
        if name == "init", labels == nil, let q = qualifier {
            let all = (extra.merging(entries) { a, _ in a }).filter { $0.key.hasPrefix("\(q).init(") }
            let effects = Set(all.values.flatMap { $0 })
            if !effects.isEmpty {
                markHits(Array(all.keys), extra: extra, hit: hit)
                return effects.sorted()
            }
        }
        var keys: [String] = []
        let sig = labels.map { "(" + $0.map { $0 == "_" ? "_:" : "\($0):" }.joined() + ")" }
        let stdlibQualifier = qualifier == "Swift" || qualifier == "Foundation"
        if let q = qualifier, !stdlibQualifier {
            if let sig { keys.append("\(q).\(name)\(sig)") }
            keys.append("\(q).\(name)")
            keys.append("\(q).*")
        }
        if (bare && qualifier == nil) || stdlibQualifier {
            if let sig { keys.append("\(name)\(sig)") }
            keys.append(name)
        }
        if let sig { keys.append(".\(name)\(sig)") }
        keys.append(".\(name)")
        for k in keys {
            if let v = extra[k] {
                hit?(k)
                return v
            }
            if let v = entries[k] { return v }
        }
        let dotted = (qualifier.map { [$0] } ?? []) + [name]
        return prefixAssumption(dotted.joined(separator: "."), extra: extra, hit: hit)
    }

    /// Tells `hit` which of `keys` are project entries.
    private static func markHits(_ keys: [String], extra: [String: [EffectName]], hit: ((String) -> Void)?) {
        for k in keys where extra[k] != nil { hit?(k) }
    }

    /// The effects of the first `assume` entry whose `Prefix*` pattern covers `name` (a qualified name).
    static func prefixAssumption(
        _ name: String, extra: [String: [EffectName]], hit: ((String) -> Void)? = nil
    ) -> [EffectName]? {
        for (pattern, effects) in extra.sorted(by: { $0.key < $1.key })
        where pattern.hasSuffix("*") && !pattern.hasSuffix(".*") {
            if name.hasPrefix(pattern.dropLast()) {
                hit?(pattern)
                return effects
            }
        }
        return nil
    }
}

// MARK: qualified lookup (index-store mode)

extension Catalog {
    /// Owner types and protocols whose members are all pure in the standard library and Foundation.
    /// Effectful members are listed by an exact or member-overlay entry, which wins over these.
    static let pureOwners: Set<String> = Set(
        pureTypes + [
            "Sequence", "Collection", "BidirectionalCollection", "RandomAccessCollection",
            "RangeReplaceableCollection", "MutableCollection", "LazySequenceProtocol", "StringProtocol",
            "Equatable", "Hashable", "Comparable", "Numeric", "BinaryInteger", "FixedWidthInteger",
            "SignedInteger", "UnsignedInteger", "BinaryFloatingPoint", "FloatingPoint", "Strideable",
            "AdditiveArithmetic", "SignedNumeric", "RawRepresentable", "Identifiable",
            "CustomStringConvertible",
            "Error", "Codable", "Encodable", "Decodable", "Encoder", "Decoder", "KeyedEncodingContainer",
            "KeyedDecodingContainer", "UnkeyedEncodingContainer", "UnkeyedDecodingContainer",
            "SingleValueEncodingContainer", "SingleValueDecodingContainer", "CodingKey", "CodingUserInfoKey",
            "EncodingError", "DecodingError", "Optional", "Void", "Never", "Any", "AnyObject", "Sendable",
            "ArraySlice", "ReversedCollection", "EnumeratedSequence", "Zip2Sequence", "LazyMapSequence",
            "LazyFilterSequence", "LazySequence", "LazyCollection", "FlattenSequence", "PartialRangeFrom",
            "PartialRangeUpTo", "PartialRangeThrough", "UnboundedRange", "StrideTo", "StrideThrough",
            "IteratorProtocol", "IndexingIterator", "AnyIterator", "AnySequence", "AnyCollection",
            "Unicode.Scalar", "Scalar", "UnicodeScalarView", "UTF8View", "UTF16View", "Index", "Element",
            "Slice", "KeyValuePairs", "Mirror", "OptionSet", "SetAlgebra", "ExpressibleByStringLiteral",
            "ExpressibleByArrayLiteral", "ExpressibleByDictionaryLiteral", "ExpressibleByIntegerLiteral",
            "ExpressibleByFloatLiteral", "ExpressibleByBooleanLiteral", "ExpressibleByNilLiteral",
            "TextOutputStream", "TextOutputStreamable", "LosslessStringConvertible", "Regex",
            "AnyRegexOutput",
            "Substring", "RegexComponent", "Duration", "Comparison", "ISO8601DateFormatter",
            "MeasurementFormatter",
            "PropertyListEncoder", "PropertyListDecoder", "AttributedString", "PersonNameComponents",
            "URLRequest", "HTTPURLResponse", "URLResponse", "URLQueryItem", "CocoaError",
            "URLError", "POSIXError", "Calendar", "Locale", "TimeZone", "Date", "DateInterval",
        ])

    /// The keys a qualified name is looked up under, most specific first.
    struct Keys {
        var exact: [String] = []
        var overlay: [String] = []
        var wild: [String] = []
    }

    static func keys(for q: QualifiedName, extra: [String: [EffectName]]) -> Keys {
        let member = q.member
        let owners = Array(q.components.dropLast())
        var k = Keys()
        for start in 0..<max(owners.count, 1) {
            let base = (owners[start...] + [member]).joined(separator: ".")
            if !q.signature.isEmpty { k.exact.append(base + q.signature) }
            k.exact.append(base)
        }
        if owners.count == 1 {
            // `Swift.print`: a free function qualified by its module.
            if !q.signature.isEmpty { k.exact.append(member + q.signature) }
            k.exact.append(member)
        }
        k.overlay = [".\(member)\(q.signature)", ".\(member)"].filter {
            !(extra[$0] ?? entries[$0] ?? []).isEmpty
        }
        k.wild = (0..<owners.count).map { owners[$0...].joined(separator: ".") + ".*" }
        // A nested type is covered by an entry for any enclosing type: `A.B.*` matches `A.B.C.member`.
        if owners.count > 1 {
            for end in stride(from: owners.count - 1, through: 1, by: -1) {
                k.wild.append(owners[0..<end].joined(separator: ".") + ".*")
            }
        }
        return k
    }

    /// Effects of a symbol with qualified name `q`, or nil when the catalog has no entry.
    ///
    /// Keys, most specific first: `Module.Type.member(sig)`, the same without the signature, then with
    /// leading components dropped (`Type.member`). Order of the passes: the project's exact entries and
    /// wildcards, the built-in exact entries, member overlays that add effects to any receiver
    /// (`.random`, `.now`), built-in `Owner.*` wildcards, and finally the pure owners.
    static func lookup(
        qualified q: QualifiedName, extra: [String: [EffectName]], usr: String, hit: ((String) -> Void)? = nil
    ) -> [EffectName]? {
        if let v = lookupSpelling(q, extra: extra, usr: usr, hit: hit) { return v }
        // An Objective-C class is named without its `NS` prefix (`Foundation.Number`), but Swift keeps it for
        // most of them (`NSNumber`, `NSObject`), and the catalog spells the Swift name. The class is the same.
        if usr.hasPrefix("c:objc("), q.components.count >= 2, q.components[0] == "Foundation",
            !q.components[1].hasPrefix("NS")
        {
            var alt = q
            alt.components[1] = "NS" + q.components[1]
            return lookupSpelling(alt, extra: extra, usr: usr, hit: hit)
        }
        return nil
    }

    private static func lookupSpelling(
        _ q: QualifiedName, extra: [String: [EffectName]], usr: String, hit: ((String) -> Void)?
    ) -> [EffectName]? {
        if let v = extra[usr] {
            hit?(usr)
            return v
        }
        guard !q.components.isEmpty else { return nil }
        let k = keys(for: q, extra: extra)
        if let v = projectOrBuiltin(q, k, extra: extra, hit: hit) { return v }
        if isCValue(usr: usr, qualified: q) { return [] }
        return q.components.dropLast().contains(where: pureOwners.contains) ? [] : nil
    }

    /// The passes of `lookup(qualified:)` before the pure-owner fallback, in order: the project's exact and
    /// wildcard entries, its `Prefix*` assumptions, the built-in exact entries, the overlays and the built-in
    /// wildcards.
    private static func projectOrBuiltin(
        _ q: QualifiedName, _ k: Keys, extra: [String: [EffectName]], hit: ((String) -> Void)?
    ) -> [EffectName]? {
        for key in k.exact + k.wild {
            if let v = extra[key] {
                hit?(key)
                return v
            }
        }
        if let v = prefixAssumption(q.components.joined(separator: "."), extra: extra, hit: hit) { return v }
        for key in k.exact { if let v = entries[key] { return v } }
        for key in k.overlay {
            if let v = extra[key] {
                hit?(key)
                return v
            }
            if let v = entries[key] { return v }
        }
        for key in k.wild { if let v = entries[key] { return v } }
        return nil
    }
}

// MARK: documented qualified entries

extension Catalog {
    /// Built-in entries keyed by qualified name, each with the reason it is trusted. They are merged into
    /// `entries` and listed by `sanctuary check --json` next to the project's own catalog.
    public static let documented: [Config.CatalogEntry] =
        documentedCore + libcDocumented + foundationDecimal + swiftUIDocumented

    private static let documentedCore: [Config.CatalogEntry] = [
        .init(
            symbol: "CryptoKit.*", effects: [],
            reason:
                "Apple's CryptoKit has no source: hashing, HMAC, signing and key conversion are computations on values "
                + "(swift-crypto's `Crypto` is a re-export of it on Darwin); the random initialisers are listed apart"
        ),
        .init(
            symbol: "CryptoKit.SymmetricKey.init(size:)", effects: ["random"],
            reason: "generates a random key"),
        .init(
            symbol: "CryptoKit.AES.GCM.Nonce.init()", effects: ["random"], reason: "generates a random nonce"),
        .init(
            symbol: "CryptoKit.ChaChaPoly.Nonce.init()", effects: ["random"],
            reason: "generates a random nonce"),
        .init(
            symbol: "Foundation.DecimalNumber.*", effects: [], reason: "Decimal arithmetic on values"),
        .init(
            symbol: "os.Logger.*", effects: ["log"],
            reason:
                "os.Logger writes to the unified log (toolchain); swift-log's Logger is analysed from source"),
        .init(
            symbol: "Swift.Task.sleep", effects: ["clock"],
            reason: "suspends for a duration or until a deadline: it waits on a clock"),
        .init(
            symbol: "Swift.Task.*", effects: [],
            reason:
                "creating, awaiting, cancelling and yielding a task is scheduling; its body counts for the caller"
        ),
        .init(
            symbol: "Swift.MainActor.*", effects: [],
            reason: "hopping to the main actor is not an effect; the closure body counts for the caller"),
        .init(
            symbol: "Swift.TaskGroup.*", effects: [],
            reason: "adding and awaiting child tasks is scheduling; the bodies count for the caller"),
        .init(
            symbol: "Swift.ThrowingTaskGroup.*", effects: [],
            reason: "adding and awaiting child tasks is scheduling; the bodies count for the caller"),
        .init(
            symbol: "Swift.AsyncStream.*", effects: [],
            reason: "a buffered in-memory sequence; yield and finish pass values to the consumer"),
        .init(
            symbol: "Swift.AsyncThrowingStream.*", effects: [],
            reason: "a buffered in-memory sequence; yield and finish pass values to the consumer"),
        .init(
            symbol: "Swift.CheckedContinuation.*", effects: [],
            reason: "resuming a suspended task hands it a value"),
        .init(
            symbol: "Swift.UnsafeContinuation.*", effects: [],
            reason: "resuming a suspended task hands it a value"),
        .init(
            symbol: "_Concurrency.*", effects: [],
            reason: "free functions such as withTaskGroup and withCheckedContinuation only run their closure"),
        .init(
            symbol: "Synchronization.Mutex.*", effects: [],
            reason: "locking is synchronisation, not an observable effect"),
        .init(
            symbol: "Foundation.JSONSerialization.*", effects: [],
            reason: "in-memory JSON (de)serialisation of values; no I/O"),
        .init(
            symbol: "NSDecimal.*", effects: [],
            reason: "Decimal arithmetic and string conversion on values"),
        .init(
            symbol: "Foundation.NSDecimalNumber.*", effects: [], reason: "Decimal arithmetic on values"),
        .init(
            symbol: "Foundation.NSNumber.*", effects: [], reason: "boxed number conversions on values"),
        .init(
            symbol: "Foundation.NSRegularExpression.*", effects: [],
            reason: "regular-expression matching on in-memory strings"),
        .init(
            symbol: "Foundation.ISO8601DateFormatter.*", effects: [],
            reason: "date formatting and parsing on values (the current date comes from Date())"),
        .init(
            symbol: "Foundation.DateFormatter.*", effects: [],
            reason: "date formatting on values; reads no clock"),
        .init(
            symbol: "Foundation.NumberFormatter.*", effects: [], reason: "number formatting on values"),
        .init(
            symbol: "Foundation.Data.*", effects: [],
            reason: "in-memory bytes; the file initialisers are listed separately as .fs"),
        .init(
            symbol: "Foundation.URLComponents.*", effects: [], reason: "URL parsing and building on values"),
        .init(
            symbol: "Foundation.NSString.*", effects: [], reason: "string operations on values"),
        .init(
            symbol: "Foundation.NSArray.*", effects: [], reason: "collection operations on values"),
        .init(
            symbol: "Foundation.NSDictionary.*", effects: [], reason: "collection operations on values"),
        .init(
            symbol: "Foundation.NSCharacterSet.*", effects: [], reason: "character-set queries on values"),
        .init(
            symbol: "Foundation.CharacterSet.*", effects: [], reason: "character-set queries on values"),
        .init(
            symbol: "Foundation.NSError.*", effects: [], reason: "error values carry data only"),
        .init(
            symbol: "Foundation.NSLock.*", effects: [],
            reason: "locking is synchronisation, not an observable effect"),
        .init(
            symbol: "Foundation.NSRecursiveLock.*", effects: [],
            reason: "locking is synchronisation, not an observable effect"),
        .init(
            symbol: "Foundation.NSMutableString.*", effects: [], reason: "string operations on values"),
        .init(
            symbol: "Foundation.Bundle.*", effects: ["fs"],
            reason: "locates and reads resources from disk"),
        .init(
            symbol: "Foundation.NSUUID.*", effects: ["random"],
            reason: "creates random identifiers"),
        .init(
            symbol: "Foundation.NSDate.*", effects: ["clock"],
            reason: "the Objective-C Date reads the clock for its default initialiser"),
        .init(
            symbol: "Foundation.NSTimeZone.*", effects: ["env"],
            reason: "the system time zone is process environment"),
        .init(
            symbol: "Foundation.NSLocale.*", effects: ["env"],
            reason: "the current locale is process environment"),
    ]

    static let documentedMap: [String: [EffectName]] = Dictionary(
        documented.map { ($0.symbol, $0.effects) }, uniquingKeysWith: { $1 })
}
