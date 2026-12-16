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

/// Finds the toolchain's `libIndexStore.dylib` and opens stores.
public enum IndexStoreLocator {
    /// `<toolchain>/usr/lib/libIndexStore.dylib` for the active toolchain (`xcrun --find swift`).
    public static func libraryPath() throws -> String {
        if let p = ProcessInfo.processInfo.environment["SANCTUARY_INDEXSTORE_LIB"],
            FileManager.default.fileExists(atPath: p)
        {
            return p
        }
        let swift = try run("/usr/bin/xcrun", ["--find", "swift"])
        let lib = URL(fileURLWithPath: swift).deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("lib/libIndexStore.dylib").path
        guard FileManager.default.fileExists(atPath: lib) else {
            throw IndexStoreError(
                description:
                    "libIndexStore.dylib not found at \(lib); install an Xcode or Swift toolchain, "
                    + "or set SANCTUARY_INDEXSTORE_LIB")
        }
        return lib
    }

    /// Whether this machine can read index stores (tests skip when it cannot).
    public static var isAvailable: Bool { (try? libraryPath()) != nil }

    /// Output of a tool that must succeed.
    static func run(_ tool: String, _ args: [String]) throws -> String {
        let r = try ToolRunner.run(tool, args)
        guard r.status == 0 else {
            throw IndexStoreError(description: "\(tool) \(args.joined(separator: " ")) failed")
        }
        return r.output.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Loads the occurrences of `files` from the store at `storePath`. `scratch` holds the on-disk
    /// IndexStoreDB database, which is rebuilt on every run.
    static func load(storePath: String, files: [String], scratch: String) throws -> IndexData {
        try FileManager.default.createDirectory(atPath: scratch, withIntermediateDirectories: true)
        let lib = try IndexStoreLibrary(dylibPath: try libraryPath())
        let dbPath = scratch + "/indexdb-\(getpid())-\(UUID().uuidString.prefix(8))"
        try? FileManager.default.removeItem(atPath: dbPath)
        defer { try? FileManager.default.removeItem(atPath: dbPath) }
        let db: IndexStoreDB
        do {
            db = try IndexStoreDB(
                storePath: storePath, databasePath: dbPath, library: lib,
                waitUntilDoneInitializing: true, listenToUnitEvents: false)
        } catch {
            throw IndexStoreError(description: "cannot open index store \(storePath): \(error)")
        }
        db.pollForUnitChangesAndWait(isInitialScan: true)
        let data = IndexData(db: db, files: files)
        data.readCModules(db)
        data.scratch = scratch
        return data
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
