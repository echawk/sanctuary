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
        "withoutActuallyEscaping",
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
        "init", "some", "none", "success", "failure", "get", "unwrap", "addTask", "yield",
        "checkCancellation", "next", "makeIterator", "starts", "elementsEqual", "lexicographicallyPrecedes",
        "swapAt", "partition", "removeSubrange", "replaceSubrange", "appending",
        "addingTimeInterval", "timeIntervalSince", "timeIntervalSince1970", "date", "dateComponents",
        "encode", "decode", "string", "unicodeScalars", "utf8", "utf16", "isNaN", "isFinite", "negate",
        "sorted", "firstIndex", "withCapacity",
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
        d["HTTPClient.*"] = ["net"]
        d["ClientBootstrap.*"] = ["net"]
        d["ServerBootstrap.*"] = ["net"]
        d["URLConnection.*"] = ["net"]
        for m in ["data(from:)", "data(for:)", "dataTask", "upload", "download"] { d[".\(m)"] = ["net"] }

        // db
        for t in [
            "PostgresConnection", "PostgresClient", "SQLiteConnection", "SQLDatabase", "SQLiteDatabase",
        ] {
            d["\(t).*"] = ["db"]
        }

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
        d["Logger.*"] = ["log"]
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
            "assumingMemoryBound", "bindMemory", "unsafeAddress", "unsafelyUnwrapped",
        ] { d[".\(m)"] = ["unsafe"] }
        return d
    }()

    /// Effects of a known API, or nil when the catalog has no entry.
    static func lookup(
        qualifier: String?, bare: Bool, name: String, labels: [String]?, extra: [String: [EffectName]]
    ) -> [EffectName]? {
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
            if let v = extra[k] { return v }
            if let v = entries[k] { return v }
        }
        return nil
    }
}
