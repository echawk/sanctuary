import Foundation

@testable import SanctuaryCore

/// Builds the two-package fixture under `Fixtures/DepProject` (an `App` package with a local path dependency
/// `FixtureDep`, which has a C target) with SwiftPM, and analyses `App` with the dependency's sources.
///
/// As in `IndexHarness`, the sanctuary attributes are blanked out with spaces before compiling, so the
/// index lines up with the original text, which is what the analyzer reads.
struct DependencyBuild {
    var directory: URL
    var buildRoot: String
    var store: String
    var appFiles: [String]
    /// The text the analyzer reads for each compiled file: the original, with its attributes.
    var originals: [String: String]

    static var available: Bool { IndexHarness.available }

    private static let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("Fixtures/DepProject")
    private static let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent(".build/sanctuary-index-tests")

    /// Copies the fixture, applies `edit` to every Swift file (`relative path`, `text` -> new text), builds
    /// `App` and returns the build. Throws when the fixture does not compile.
    static func make(edit: (String, String) -> String = { $1 }) throws -> DependencyBuild {
        let dir = root.appendingPathComponent("dep-" + UUID().uuidString)
        let fm = FileManager.default
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        Cleanup.register(dir)
        do { return try build(in: dir, edit: edit) } catch {
            Cleanup.remove(dir)
            throw error
        }
    }

    private static func build(in dir: URL, edit: (String, String) -> String) throws -> DependencyBuild {
        let fm = FileManager.default
        var originals: [String: String] = [:]
        var appFiles: [String] = []
        let en = fm.enumerator(atPath: fixtures.path)
        while let rel = en?.nextObject() as? String {
            let src = fixtures.appendingPathComponent(rel)
            let dst = dir.appendingPathComponent(rel)
            var isDir: ObjCBool = false
            fm.fileExists(atPath: src.path, isDirectory: &isDir)
            if isDir.boolValue {
                try fm.createDirectory(at: dst, withIntermediateDirectories: true)
            } else if rel.hasSuffix(".swift"), !rel.hasSuffix("Package.swift") {
                let text = edit(rel, try String(contentsOf: src, encoding: .utf8))
                try IndexHarness.blanked(text).write(to: dst, atomically: true, encoding: .utf8)
                originals[dst.path] = text
                if rel.hasPrefix("App/Sources") { appFiles.append(dst.path) }
            } else {
                try fm.copyItem(at: src, to: dst)
            }
        }
        let scratch = dir.appendingPathComponent("scratch").path
        let r = try ToolRunner.run(
            "/usr/bin/xcrun",
            [
                "swift", "build", "--package-path", dir.appendingPathComponent("App").path,
                "--scratch-path", scratch, "-c", "debug",
            ], mergeStderr: true)
        guard r.status == 0 else {
            throw IndexStoreError(description: "fixture build failed:\n" + r.output.suffix(2000))
        }
        let store =
            fm.fileExists(atPath: scratch + "/out/v5") ? scratch + "/out" : scratch + "/debug/index/store"
        return DependencyBuild(
            directory: dir, buildRoot: scratch, store: store, appFiles: appFiles.sorted(),
            originals: originals)
    }

    /// The report of `App` with dependency selection `selection`.
    func analyze(_ selection: DependencySelection = .all, config: Config = Config()) throws -> Report {
        try analyzeFull(selection, config: config).report
    }

    /// The report, and the solved graph `sanctuary why` reads.
    func analyzeFull(
        _ selection: DependencySelection = .all, config: Config = Config()
    ) throws -> (report: Report, provenance: Provenance) {
        var config = config
        config.dependencies = selection
        let scratch = directory.appendingPathComponent("sanctuary").path
        var inputs = appFiles.map { SourceInput(path: $0, text: originals[$0] ?? "") }
        let handle: IndexHandle
        if selection == .none {
            handle = try IndexHandle.load(storePath: store, files: appFiles, scratch: scratch)
        } else {
            let deps = try DependencySources.load(
                selection: selection, buildRoot: buildRoot, store: store, scratch: scratch,
                projectFiles: appFiles)
            handle = deps.handle
            inputs += deps.inputs.map {
                SourceInput(path: $0.path, text: originals[$0.path] ?? $0.text, package: $0.package)
            }
        }
        let full = Analyzer.analyzeFull(inputs, config: config, index: handle)
        return (full.report, full.provenance)
    }

    func remove() { Cleanup.remove(directory) }
}

/// The `dep-*` build folders of the run, deleted when the test process exits: the suites share their builds in
/// static properties, so there is no per-test teardown, and each folder is about 60 MB. A folder that cannot be
/// deleted is reported on stderr instead of being ignored.
enum Cleanup {
    nonisolated(unsafe) private static var folders: [URL] = []
    private static let lock = NSLock()
    private static let installed: Void = {
        atexit {
            for d in Cleanup.registered() { Cleanup.remove(d) }
        }
    }()

    static func register(_ dir: URL) {
        _ = installed
        lock.lock()
        folders.append(dir)
        lock.unlock()
    }

    fileprivate static func registered() -> [URL] {
        lock.lock()
        defer { lock.unlock() }
        return folders
    }

    static func remove(_ dir: URL) {
        guard FileManager.default.fileExists(atPath: dir.path) else { return }
        do { try FileManager.default.removeItem(at: dir) } catch {
            FileHandle.standardError.write(
                Data("sanctuary tests: cannot delete \(dir.path): \(error)\n".utf8))
        }
    }
}
