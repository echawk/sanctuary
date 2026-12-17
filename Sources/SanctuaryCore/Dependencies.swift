import Foundation

/// Which dependency packages the index-mode analysis reads the sources of (`--dependencies`, or
/// `dependencies:` in `.sanctuary.yml`).
public enum DependencySelection: Sendable, Equatable, Codable {
    case none
    case all
    case packages([String])

    public init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if let list = try? c.decode([String].self) {
            self = .packages(list)
            return
        }
        let word = try c.decode(String.self)
        switch word {
        case "all": self = .all
        case "none": self = .none
        default: self = .packages([word])
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .none: try c.encode("none")
        case .all: try c.encode("all")
        case .packages(let p): try c.encode(p)
        }
    }

    /// The command-line spelling: `all`, `none`, or package names separated by commas.
    public init(flag: String) {
        switch flag {
        case "all": self = .all
        case "none": self = .none
        default:
            self = .packages(
                flag.split(separator: ",").map { String($0).trimmingCharacters(in: .whitespaces) })
        }
    }

    /// Whether the package called `name` (checkout folder name or identity, case-insensitive) is selected.
    func includes(_ name: String) -> Bool {
        switch self {
        case .none: return false
        case .all: return true
        case .packages(let list): return list.contains { $0.lowercased() == name.lowercased() }
        }
    }
}

/// A dependency package of the analysed project, as SwiftPM resolved it.
public struct DependencyPackage: Sendable, Equatable {
    public var name: String
    public var directory: String
    /// The resolved git revision; empty for a package at a local path.
    public var revision: String
    /// `remote` for a checkout, `path` for a package used in place.
    public var kind: String
}

/// Finds the sources of the dependency packages that a SwiftPM build compiled. SwiftPM builds
/// dependencies from source, so their symbols are in the same index store as the project's own.
public enum DependencySources {
    /// The SwiftPM scratch folder that belongs to an index store: the nearest ancestor of `store` that holds
    /// `workspace-state.json` (`<package>/.build` by default, or whatever `--scratch-path` was).
    public static func buildRoot(forStore store: String) -> String? {
        var url = URL(fileURLWithPath: store).standardizedFileURL
        let fm = FileManager.default
        while url.path != "/" {
            if fm.fileExists(atPath: url.appendingPathComponent("workspace-state.json").path) {
                return url.path
            }
            url.deleteLastPathComponent()
        }
        return nil
    }

    /// Every dependency package that SwiftPM resolved into `buildRoot`, from its `workspace-state.json`.
    public static func packages(buildRoot: String) throws -> [DependencyPackage] {
        let url = URL(fileURLWithPath: buildRoot).appendingPathComponent("workspace-state.json")
        guard let data = try? Data(contentsOf: url) else {
            throw IndexStoreError(
                description: "no workspace-state.json in \(buildRoot); build the package first")
        }
        let state: WorkspaceState
        do { state = try JSONDecoder().decode(WorkspaceState.self, from: data) } catch {
            throw IndexStoreError(description: "cannot read \(url.path): \(error)")
        }
        var out: [DependencyPackage] = []
        for d in state.object.dependencies {
            let name = d.packageRef.name ?? d.packageRef.identity
            if let rev = d.state.checkoutState?.revision {
                let dir = URL(fileURLWithPath: buildRoot).appendingPathComponent("checkouts/\(d.subpath)")
                    .path
                out.append(DependencyPackage(name: name, directory: dir, revision: rev, kind: "remote"))
            } else if d.state.name == "fileSystem" {
                let dir = d.state.path ?? d.packageRef.location
                out.append(DependencyPackage(name: name, directory: dir, revision: "", kind: "path"))
            }
        }
        return out.sorted { $0.name < $1.name }
    }

    /// The packages `selection` names. A requested name that matches nothing is an error, so a typo does not
    /// silently turn the analysis off.
    public static func selected(_ selection: DependencySelection, buildRoot: String) throws
        -> [DependencyPackage]
    {
        let all = try packages(buildRoot: buildRoot)
        if case .packages(let names) = selection {
            for n in names where !all.contains(where: { $0.name.lowercased() == n.lowercased() }) {
                throw IndexStoreError(
                    description:
                        "dependency '\(n)' is not in \(buildRoot)/workspace-state.json "
                        + "(known: \(all.map(\.name).joined(separator: ", ")))")
            }
        }
        return all.filter { selection.includes($0.name) }
    }

    /// `<package>/Sources/<Target>` for a file inside a SwiftPM target directory.
    static func targetRoot(_ file: String) -> String? {
        let parts = file.split(separator: "/", omittingEmptySubsequences: false)
        guard let i = parts.lastIndex(of: "Sources"), i + 2 < parts.count else { return nil }
        return parts[...(i + 1)].joined(separator: "/")
    }

    /// The `.swift` files of `package`, in a stable order. Tests, examples and the like are not excluded here:
    /// only files the index store knows are analysed (`IndexHandle.indexed`).
    public static func candidateFiles(_ package: DependencyPackage) -> [String] {
        (try? FileWalker.swiftFiles(under: [package.directory], ignore: [])) ?? []
    }

}

/// The inputs of a dependency-aware run: the index with the dependencies' files loaded, and their sources.
public struct DependencyInputs {
    public var handle: IndexHandle
    public var inputs: [SourceInput]
    public var packages: [DependencyPackage]
}

extension DependencySources {
    /// Opens the store with the project's files and every candidate file of the selected packages, and keeps
    /// the dependency files that the build compiled (the others, such as tests and platform-specific files
    /// the build skipped, are not analysed). `projectFiles` are analysed as the project's own.
    public static func load(
        selection: DependencySelection, buildRoot: String, store: String, scratch: String,
        projectFiles: [String]
    ) throws -> DependencyInputs {
        let chosen = try selected(selection, buildRoot: buildRoot)
        let own = Set(projectFiles)
        var candidates: [(DependencyPackage, [String])] = []
        for p in chosen { candidates.append((p, candidateFiles(p).filter { !own.contains($0) })) }
        let handle = try IndexHandle.load(
            storePath: store, files: projectFiles + candidates.flatMap(\.1), scratch: scratch)
        let indexed = handle.filesWithOccurrences
        var inputs: [SourceInput] = []
        for (p, files) in candidates {
            // A file of a compiled target that the build skipped (another platform) is read by name: the project
            // may be built for that platform, and a call from a branch read by name into it must find the callee.
            let compiledTargets = Set(indexed.filter { $0.hasPrefix(p.directory) }.compactMap(targetRoot))
            for f in files where indexed.contains(f) || targetRoot(f).map(compiledTargets.contains) == true {
                guard let text = try? String(contentsOfFile: f, encoding: .utf8) else { continue }
                inputs.append(SourceInput(path: f, text: text, package: p.name))
            }
        }
        return DependencyInputs(handle: handle, inputs: inputs, packages: chosen)
    }
}

/// The part of SwiftPM's `workspace-state.json` that sanctuary reads.
private struct WorkspaceState: Decodable {
    struct Object: Decodable { var dependencies: [WorkspaceDependency] }
    var object: Object
}

private struct WorkspaceDependency: Decodable {
    var packageRef: WorkspaceRef
    var state: WorkspaceDependencyState
    var subpath: String
}

private struct WorkspaceRef: Decodable {
    var identity: String
    var name: String?
    var location: String
}

private struct WorkspaceDependencyState: Decodable {
    struct Checkout: Decodable {
        var revision: String?
    }
    var name: String
    var checkoutState: Checkout?
    var path: String?
}
