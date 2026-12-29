import Foundation
import IndexStoreDB

/// Position of a token in a source file, as the index records it (1-based line and UTF-8 column).
struct LocKey: Hashable {
    var file: String
    var line: Int
    var column: Int
}

/// One symbol occurrence from the index store, reduced to what the solver needs.
struct IndexOcc {
    var usr: String
    var name: String
    var kind: IndexSymbolKind
    var subKind: IndexSymbolSubKind
    var roles: SymbolRole
    var relations: [(usr: String, roles: SymbolRole)]

    var isDefinition: Bool { roles.contains(.definition) }
}

public struct IndexStoreError: Error, CustomStringConvertible {
    public let description: String
}

/// Facts read from an index store for a set of source files: occurrences by position, and the
/// override and conformance relations among the symbols those files define.
final class IndexData {
    var occurrences: [LocKey: [IndexOcc]] = [:]
    /// Definitions by USR (where the symbol is declared with a body or storage).
    var definitions: [String: [LocKey]] = [:]
    /// Base USR -> USRs of symbols that override it or implement it (direct only).
    var overriders: [String: Set<String>] = [:]
    /// Symbol name as the index spells it, by USR.
    var names: [String: String] = [:]
    /// USR -> the type or protocol that declares it (the `childOf` relation of its definition).
    var parentOf: [String: String] = [:]
    /// USRs of the structs, classes and enums defined in the sources.
    var typeKinds: Set<String> = []
    /// Directory for temporary files of this run.
    var scratch = ""
    /// C symbol USR -> the Clang module that declares it (`Darwin`, `CFixture`), as the index records it.
    var cModules: [String: String] = [:]
    /// Units left out because the file was edited after they were written, and the files they covered.
    var staleUnits = 0
    var staleFiles: [String] = []

    /// Members that a macro wrote and whose code the analysis has not read (MacroReading.swift).
    var unreadMacroSymbols: Set<String> = []

    init(copying o: IndexData) {
        occurrences = o.occurrences
        definitions = o.definitions
        overriders = o.overriders
        names = o.names
        parentOf = o.parentOf
        typeKinds = o.typeKinds
        scratch = o.scratch
        cModules = o.cModules
        staleUnits = o.staleUnits
        staleFiles = o.staleFiles
    }

    /// Canonical form of a path, so source paths and index paths compare equal (`/var` vs `/private/var`).
    static func canonical(_ path: String) -> String {
        URL(fileURLWithPath: path).resolvingSymlinksInPath().path
    }

    init(db: IndexStoreDB, files: [String]) {
        for file in files {
            let canon = Self.canonical(file)
            for occ in db.symbolOccurrences(inFilePath: canon) {
                let key = LocKey(file: file, line: occ.location.line, column: occ.location.utf8Column)
                let rels = occ.relations.map { (usr: $0.symbol.usr, roles: $0.roles) }
                let o = IndexOcc(
                    usr: occ.symbol.usr, name: occ.symbol.name, kind: occ.symbol.kind,
                    subKind: occ.symbol.subKind, roles: occ.roles, relations: rels)
                occurrences[key, default: []].append(o)
                if o.isDefinition || occ.roles.contains(.declaration) {
                    if [.struct, .class, .enum].contains(o.kind) { typeKinds.insert(o.usr) }
                    names[o.usr] = o.name
                    if let p = rels.first(where: { $0.roles.contains(.childOf) }) { parentOf[o.usr] = p.usr }
                    definitions[o.usr, default: []].append(key)
                    for r in rels where r.roles.contains(.overrideOf) {
                        overriders[r.usr, default: []].insert(o.usr)
                    }
                }
            }
        }
    }

    /// `usr` and every symbol that transitively overrides or implements it.
    func withOverriders(_ usr: String) -> [String] {
        var seen: Set<String> = [usr]
        var work = [usr]
        var out = [usr]
        while let x = work.popLast() {
            for y in (overriders[x] ?? []).sorted() where seen.insert(y).inserted {
                work.append(y)
                out.append(y)
            }
        }
        return out
    }
}

/// Finds the toolchain's `libIndexStore` and opens stores.
public enum IndexStoreLocator {
    /// `<toolchain>/usr/lib/libIndexStore.dylib` (`.so` on Linux) of the active toolchain.
    public static func libraryPath() throws -> String {
        if let p = ProcessInfo.processInfo.environment["SANCTUARY_INDEXSTORE_LIB"],
            FileManager.default.fileExists(atPath: p)
        {
            return p
        }
        let folder = try Toolchain.libraryFolder()
        let names = ["libIndexStore.dylib", "libIndexStore.so"]
        for name in names {
            let path = folder.appendingPathComponent(name).path
            if FileManager.default.fileExists(atPath: path) { return path }
        }
        throw IndexStoreError(
            description: "libIndexStore not found in \(folder.path); install an Xcode or Swift toolchain, "
                + "or set SANCTUARY_INDEXSTORE_LIB")
    }

    /// Whether this machine can read index stores (tests skip when it cannot).
    public static var isAvailable: Bool { (try? libraryPath()) != nil }

    /// Loads the occurrences of `files` from the store at `storePath`. `scratch` holds the on-disk
    /// IndexStoreDB database, which is rebuilt on every run.
    ///
    /// A store keeps the units of every earlier build (another configuration, another branch) next to the
    /// current ones, and IndexStoreDB unions the occurrences of all units of a file. A unit written before the
    /// file was last edited describes lines that no longer exist, so its symbols sit at wrong positions: calls
    /// resolve to the wrong callee, and functions are not found at all. Those units are left out: the store is
    /// opened a second time through a copy of its unit folder without them, and a file left with no fresh unit is
    /// analysed by name (`IndexData.staleFiles`).
    static func load(storePath: String, files: [String], scratch: String) throws -> IndexData {
        let fm = FileManager.default
        try fm.createDirectory(atPath: scratch, withIntermediateDirectories: true)
        let lib = try IndexStoreLibrary(dylibPath: try libraryPath())
        var cleanup: [String] = []
        defer { for p in cleanup { try? fm.removeItem(atPath: p) } }
        func open(_ store: String) throws -> IndexStoreDB {
            let dbPath = scratch + "/indexdb-\(getpid())-\(UUID().uuidString.prefix(8))"
            try? fm.removeItem(atPath: dbPath)
            cleanup.append(dbPath)
            let db: IndexStoreDB
            do {
                db = try IndexStoreDB(
                    storePath: store, databasePath: dbPath, library: lib,
                    waitUntilDoneInitializing: true, listenToUnitEvents: false)
            } catch {
                throw IndexStoreError(description: "cannot open index store \(store): \(error)")
            }
            db.pollForUnitChangesAndWait(isInitialScan: true)
            return db
        }
        var db = try open(storePath)
        let stale = staleUnits(in: db, storePath: storePath, files: files)
        if !stale.units.isEmpty {
            let pruned = scratch + "/pruned-store-\(getpid())-\(UUID().uuidString.prefix(8))"
            cleanup.append(pruned)
            try prune(storePath: storePath, excluding: stale.units, into: pruned)
            db = try open(pruned)
        }
        let data = IndexData(db: db, files: files)
        data.staleUnits = stale.units.count
        data.staleFiles = stale.files.sorted()
        data.readCModules(db)
        data.scratch = scratch
        return data
    }

    /// The units of `files` that were written before the file's last edit. A unit belongs to a file when its name
    /// starts with the file's stem (`Identifiers.o-1O3L...`, `Identifiers.swift.o-...`): other units merely listing
    /// the file are not judged, so an edit never costs the index of its neighbours.
    static func staleUnits(in db: IndexStoreDB, storePath: String, files: [String]) -> (
        units: Set<String>, files: Set<String>
    ) {
        let fm = FileManager.default
        var unitDates: [String: Date?] = [:]
        var units: Set<String> = []
        var staleFiles: Set<String> = []
        for file in files {
            let canon = IndexData.canonical(file)
            guard let edited = (try? fm.attributesOfItem(atPath: canon))?[.modificationDate] as? Date
            else { continue }
            let stem = URL(fileURLWithPath: canon).deletingPathExtension().lastPathComponent + "."
            for unit in db.unitNamesContainingFile(path: canon) where unit.hasPrefix(stem) {
                if unitDates[unit] == nil {
                    let attrs = try? fm.attributesOfItem(atPath: storePath + "/v5/units/" + unit)
                    let written = attrs?[.modificationDate] as? Date
                    unitDates[unit] = .some(written)
                }
                let found: Date? = unitDates[unit] ?? nil
                if let written = found, written < edited {
                    units.insert(unit)
                    staleFiles.insert(file)
                }
            }
        }
        return (units, staleFiles)
    }

    /// A store at `dir` whose records are those of `storePath` and whose units are all but `excluding`.
    static func prune(storePath: String, excluding: Set<String>, into dir: String) throws {
        let fm = FileManager.default
        let source = IndexData.canonical(storePath) + "/v5"
        try fm.createDirectory(atPath: dir + "/v5/units", withIntermediateDirectories: true)
        try fm.createSymbolicLink(atPath: dir + "/v5/records", withDestinationPath: source + "/records")
        for name in try fm.contentsOfDirectory(atPath: source + "/units") where !excluding.contains(name) {
            try fm.createSymbolicLink(
                atPath: dir + "/v5/units/" + name, withDestinationPath: source + "/units/" + name)
        }
    }
}

extension IndexStoreLocator {
    /// Debug listing of every occurrence in `files`, for `sanctuary dump-index`.
    public static func dump(storePath: String, files: [String], scratch: String) throws -> String {
        let data = try load(storePath: storePath, files: files, scratch: scratch)
        var lines: [String] = []
        for (k, occs) in data.occurrences.sorted(by: {
            ($0.key.file, $0.key.line, $0.key.column) < ($1.key.file, $1.key.line, $1.key.column)
        }) {
            for o in occs {
                let rel = o.relations.map { "\($0.roles) \($0.usr)" }.joined(separator: "; ")
                lines.append(
                    "\(k.line):\(k.column) \(o.name) \(o.kind)/\(o.subKind) \(o.roles) \(o.usr) [\(rel)]")
            }
        }
        return lines.joined(separator: "\n")
    }
}

extension IndexOcc {
    var isAccessor: Bool {
        switch subKind {
        case .accessorGetter, .accessorSetter, .swiftAccessorWillSet, .swiftAccessorDidSet,
            .swiftAccessorAddressor, .swiftAccessorMutableAddressor:
            return true
        default: return false
        }
    }

    var isCallable: Bool {
        switch kind {
        case .function, .instanceMethod, .classMethod, .staticMethod, .constructor, .destructor,
            .conversionFunction:
            return !isAccessor
        default: return false
        }
    }

    var isStorage: Bool {
        switch kind {
        case .variable, .field, .instanceProperty, .classProperty, .staticProperty: return true
        default: return false
        }
    }

    /// A local variable or capture: its USR carries a local-context marker.
    var isLocal: Bool { usr.contains("L_") }
}

/// An opened index store, ready to be passed to `Analyzer.analyze`.
public final class IndexHandle {
    let data: IndexData

    /// The files that have at least one occurrence in the store.
    public var filesWithOccurrences: Set<String> { Set(data.occurrences.keys.map(\.file)) }

    private init(data: IndexData) { self.data = data }

    /// Reads the occurrences of `files` (the paths later given to the analyzer) from `storePath`.
    /// `scratch` is a writable directory for temporary files; it is created when missing.
    public static func load(storePath: String, files: [String], scratch: String) throws -> IndexHandle {
        try FileManager.default.createDirectory(atPath: scratch, withIntermediateDirectories: true)
        return IndexHandle(
            data: try IndexStoreLocator.load(storePath: storePath, files: files, scratch: scratch))
    }
}

/// How much of a run the index resolved.
public struct IndexSummary: Sendable, Codable {
    public var functionsIndexed: Int
    public var functionsSyntactic: Int
    public var occurrencesUnattributed: Int
    /// Functions with a body in dependency packages.
    public var dependencyFunctions: Int = 0
    /// Of those, the ones the build did not compile (another platform or `#if` branch), read by name.
    public var dependencyFunctionsSyntactic: Int = 0
    /// Index units left out because the source file was edited after they were written (rebuild to index it).
    public var staleIndexUnits: Int = 0
    /// The files those units covered; their functions are analysed by name.
    public var staleIndexFiles: [String] = []
    /// Project functions whose file is in the index but whose definition was not found there.
    public var functionsUnmatched: Int = 0
}

extension IndexData {
    /// The Clang module of every C function the files reference. A C USR (`c:@F@fixture_add`) carries no
    /// module, but the index records where the declaration is, with its module name; `assume:` entries name a
    /// C symbol as `Module.symbol`.
    func readCModules(_ db: IndexStoreDB) {
        var usrs: Set<String> = []
        for occs in occurrences.values {
            for o in occs where o.usr.hasPrefix("c:@F@") && !o.isDefinition { usrs.insert(o.usr) }
        }
        for usr in usrs.sorted() {
            for d in db.occurrences(ofUSR: usr, roles: [.declaration, .definition]) {
                let m = d.location.moduleName
                if !m.isEmpty {
                    cModules[usr] = String(m.split(separator: ".").first ?? "")
                    break
                }
            }
        }
    }
}
