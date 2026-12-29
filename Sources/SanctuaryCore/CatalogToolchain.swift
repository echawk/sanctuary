/// Members of the standard library and Foundation that look like computations on their arguments and are not.
///
/// The list comes from reading every public symbol of the toolchain's modules (`swift symbolgraph-extract`, about
/// 25,000) that the rest of the catalog calls pure. `CatalogToolchainTests` pins the ones listed here.
extension Catalog {
    private static func members(_ names: [String], _ effects: [EffectName], _ reason: String)
        -> [Config.CatalogEntry]
    {
        names.map { Config.CatalogEntry(symbol: $0, effects: effects, reason: reason) }
    }

    /// Entries that win over the bare pure names and the pure owners.
    static let toolchainDocumented: [Config.CatalogEntry] = [
        locale, clocks, files, keys, memory, state,
        members(["ExecutorJob.runSynchronously"], ["unknown"], "runs a task the caller cannot see"),
    ].flatMap { $0 }

    private static let locale: [Config.CatalogEntry] =
        members(
            [
                ".localizedUppercase", ".localizedLowercase", ".localizedCapitalized", ".localizedCompare",
                ".localizedCaseInsensitiveCompare", ".localizedCaseInsensitiveContains",
                ".localizedStandardCompare", ".localizedStandardContains", ".localizedStandardRange",
                ".localizedStringWithFormat", ".localizedString(from:dateStyle:timeStyle:)",
                ".localizedString(from:number:)", ".setLocalizedDateFormatFromTemplate", ".formatted",
                "String.init(localized:)", "String.init(localized:defaultValue:table:bundle:locale:comment:)",
                "String.init(localized:table:bundle:locale:comment:)", "NSLocalizedString",
            ], ["env"], "uses the current locale or time zone")
        + members(
            [
                "Locale.autoupdatingCurrent", "Locale.preferredLanguages", "Calendar.autoupdatingCurrent",
                "TimeZone.default", "TimeZone.system",
            ], ["env"], "a setting of the machine or user")
        + members(
            [
                "Calendar.init(identifier:)", "DateFormatter.init", "NumberFormatter.init",
                "MeasurementFormatter.init", "DateComponentsFormatter.init", "DateIntervalFormatter.init",
                "RelativeDateTimeFormatter.init", "ByteCountFormatter.init", "ListFormatter.init",
                "PersonNameComponentsFormatter.init",
            ], ["env"], "starts with the current locale and time zone")

    /// Settings that replace what an initialiser took from the machine: with all of them assigned, the value no
    /// longer depends on it (`var c = Calendar(identifier: .gregorian); c.timeZone = utc`).
    static let machineSettings: [String: Set<String>] = [
        "Calendar": ["timeZone"], "DateFormatter": ["locale", "timeZone"], "NumberFormatter": ["locale"],
        "MeasurementFormatter": ["locale"],
    ]

    private static let clocks: [Config.CatalogEntry] =
        members(
            [".isDateInToday", ".isDateInTomorrow", ".isDateInYesterday"], ["clock", "env"],
            "compares with the current date")
        + members(
            ["ContinuousClock.measure", "SuspendingClock.measure", "Clock.measure"], ["clock"],
            "reads the clock before and after its closure")

    private static let files: [Config.CatalogEntry] =
        members(
            [
                "URL.init(fileURLWithPath:)", "URL.init(fileURLWithPath:relativeTo:)",
                "URL.appendingPathComponent(_:)", "URL.appendPathComponent(_:)",
                "URL.checkResourceIsReachable",
                "URL.checkPromisedItemIsReachable", "URL.resourceValues", "URL.setResourceValues",
                "URL.resolveSymlinksInPath", "URL.resolvingSymlinksInPath", "URL.standardizedFileURL",
                "URL.bookmarkData", "URL.init(resolvingBookmarkData:options:relativeTo:bookmarkDataIsStale:)",
                "URL.init(resolvingAliasFileAt:options:)", "URL.init(fileReferenceLiteralResourceName:)",
                "URL.startAccessingSecurityScopedResource", "URL.stopAccessingSecurityScopedResource",
                ".resolvingSymlinksInPath", ".standardizingPath", ".expandingTildeInPath", ".completePath",
                "NSString.init(contentsOf:encoding:)", "NSString.init(contentsOf:usedEncoding:)",
                "NSString.init(contentsOfFile:encoding:)", "NSString.init(contentsOfFile:usedEncoding:)",
                "String.init(contentsOf:usedEncoding:)", "String.init(contentsOfFile:usedEncoding:)",
                "NSArray.init(contentsOf:)", "NSArray.init(contentsOf:error:)",
                "NSArray.init(contentsOfFile:)",
                "NSDictionary.init(contentsOf:)", "NSDictionary.init(contentsOf:error:)",
                "NSDictionary.init(contentsOfFile:)", "CharacterSet.init(contentsOfFile:)",
                "NSCharacterSet.init(contentsOfFile:)", ".write(to:atomically:)",
                ".write(toFile:atomically:)",
                ".write(toFile:atomically:encoding:)",
            ], ["fs"], "reads or writes the file system")
        + members(
            [
                "URL.currentDirectory", "URL.homeDirectory", "URL.temporaryDirectory",
                "URL.documentsDirectory",
                "URL.cachesDirectory", "URL.applicationSupportDirectory", "URL.downloadsDirectory",
                "URL.libraryDirectory", "URL.desktopDirectory", "NSHomeDirectory", "NSHomeDirectoryForUser",
                "NSTemporaryDirectory", "NSUserName", "NSFullUserName", "NSSearchPathForDirectoriesInDomains",
                "UserDefaults.*",
            ], ["env"], "depends on the user or the process")

    private static let keys: [Config.CatalogEntry] =
        members(
            [
                "FileAttributeKey.*", "FileAttributeType.*", "URLResourceKey.*", "Notification.Name.*",
                "NSNotification.Name.*", "NSAttributedString.Key.*", "RunLoop.Mode.*",
            ], [], "a string constant")

    private static let memory: [Config.CatalogEntry] =
        members(
            [
                "ManagedBuffer.*", "ManagedBufferPointer.*", "withVaList", "withUnsafeTemporaryAllocation",
                "withUnsafeCurrentTask", "UnsafeCurrentTask.*", ".pointee", ".withMemoryRebound",
            ], ["unsafe"], "hands out memory the compiler does not check")

    private static let state: [Config.CatalogEntry] =
        members(
            [
                "Mutex.withLock", "Mutex.withLockIfAvailable", "OSAllocatedUnfairLock.withLock",
                "OSAllocatedUnfairLock.withLockIfAvailable", "OSAllocatedUnfairLock.withLockUnchecked",
                "Atomic.load", "Atomic.store", "Atomic.exchange", "Atomic.compareExchange",
                "Atomic.weakCompareExchange", "Atomic.add", "Atomic.subtract", "Atomic.wrappingAdd",
                "Atomic.wrappingSubtract", "Atomic.max", "Atomic.min", "Atomic.bitwiseAnd",
                "Atomic.bitwiseOr",
                "Atomic.bitwiseXor", "Atomic.logicalAnd", "Atomic.logicalOr", "Atomic.logicalXor",
            ], ["sharedState"], "reads or changes a value that other tasks share")
        + members(["isKnownUniquelyReferenced"], ["sharedState"], "asks who else holds the object")
        + members(
            [
                "Task.isCancelled", "Task.checkCancellation", "Task.cancel", "TaskGroup.isCancelled",
                "TaskGroup.cancelAll", "ThrowingTaskGroup.isCancelled", "ThrowingTaskGroup.cancelAll",
                "DiscardingTaskGroup.isCancelled", "DiscardingTaskGroup.cancelAll",
                "ThrowingDiscardingTaskGroup.isCancelled", "ThrowingDiscardingTaskGroup.cancelAll",
            ], ["sharedState"], "another task can cancel at any time")
        + members(
            [
                "Task.currentPriority", "Task.basePriority", "NSLock.try", "NSRecursiveLock.try",
                "NSLock.lock(before:)",
                "NSRecursiveLock.lock(before:)", "DispatchSemaphore.wait", "DispatchSemaphore.signal",
                "DispatchGroup.wait",
            ],
            ["sharedState"], "the answer depends on what runs at the same time")
        + members(
            ["TaskGroup.next", "ThrowingTaskGroup.next", "ThrowingTaskGroup.nextResult"],
            ["nondeterministic"],
            "child tasks finish in any order")
        + members(["Atomic.init"], [], "a new atomic is not shared yet")
        + members(
            [
                "NSMutableString.*", "NSMutableArray.*", "NSMutableDictionary.*", "NSMutableSet.*",
                "NSMutableData.*", "NSMutableOrderedSet.*", "NSMutableAttributedString.*",
                "NSMutableIndexSet.*",
                "NSMutableCharacterSet.*", "NSCountedSet.*", "NSCache.*", "NSMutableURLRequest.*",
                "NSMapTable.*",
                "NSHashTable.*", "NSPointerArray.*",
            ], ["sharedState"], "an object that every holder can change")
        + members(
            [
                "NSMutableString.init", "NSMutableArray.init", "NSMutableDictionary.init",
                "NSMutableSet.init",
                "NSMutableData.init", "NSMutableOrderedSet.init", "NSMutableAttributedString.init",
                "NSCountedSet.init", "NSCache.init", "NSMutableURLRequest.init",
            ], [], "a new object is not shared yet")
        + members(
            ["Mirror.init(reflecting:)"], ["sharedState"],
            "reflection reads the state of the objects inside its subject")

    /// Whether a toolchain symbol's own signature hands out or takes an unchecked pointer. The `stop` flag of the
    /// Foundation enumeration methods is the one pointer that is not raw memory.
    static func takesPointer(_ demangled: String) -> Bool {
        let text = demangled.replacingAll("Swift.UnsafeMutablePointer<ObjectiveC.ObjCBool>", with: "")
            .replacingAll("Swift.UnsafeMutablePointer<Foundation.ObjCBool>", with: "")
        return [
            "Unsafe", "Swift.Unmanaged<", "Swift.OpaquePointer", "Swift.CVaListPointer",
        ].contains { text.contains($0) } && (text.contains("Pointer") || text.contains("Unmanaged<"))
    }
}

extension String {
    func replacingAll(_ part: String, with other: String) -> String {
        split(separator: part, omittingEmptySubsequences: false).joined(separator: other)
    }
}
