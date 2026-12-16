import Foundation

/// `swift build` of a package with an index store, for `sanctuary check --build`.
public enum IndexBuild {
    /// Where the store of `package` goes: inside the package's own `.build`, so that nothing else in the
    /// package is touched and a clean removes it.
    public static func storePath(package: String) -> String {
        URL(fileURLWithPath: package).standardizedFileURL.path + "/.build/sanctuary-index/store"
    }

    /// Builds `package` (optionally one `target`) in debug with `-index-store-path`, streaming the
    /// compiler output to stderr. Returns the store path.
    public static func build(package: String, target: String?, configuration: String = "debug") throws -> String {
        let store = storePath(package: package)
        try FileManager.default.createDirectory(atPath: store, withIntermediateDirectories: true)
        var args = ["swift", "build", "--package-path", package, "-c", configuration]
        if let target { args += ["--target", target] }
        args += ["-Xswiftc", "-index-store-path", "-Xswiftc", store]
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
        p.arguments = args
        p.standardOutput = FileHandle.standardError
        do { try p.run() } catch { throw IndexStoreError(description: "cannot run swift build: \(error)") }
        p.waitUntilExit()
        guard p.terminationStatus == 0 else {
            throw IndexStoreError(description: "swift build failed (exit \(p.terminationStatus)) in \(package)")
        }
        return store
    }
}
