import Foundation

/// `swift build` of a package, then discovery of the index store that the build wrote, for
/// `sanctuary check --build`.
///
/// Debug builds always write an index store; where depends on the SwiftPM build system, so the build
/// is run with the package's normal flags (no flag changes, no rebuild of an up-to-date package) and
/// the store is found afterwards.
public enum IndexBuild {
    /// Builds `package` (optionally one `target`), streaming compiler output to stderr, and returns the
    /// store the build wrote.
    public static func build(package: String, target: String?, configuration: String = "debug") throws
        -> String
    {
        var args = ["swift", "build", "--package-path", package, "-c", configuration]
        if let target { args += ["--target", target] }
        let r = try ToolRunner.run("/usr/bin/xcrun", args, echo: true)
        guard r.status == 0 else {
            throw IndexStoreError(description: "swift build failed (exit \(r.status)) in \(package)")
        }
        return try locateStore(package: package, configuration: configuration)
    }

    /// The most recently written index store under `<package>/.build`.
    public static func locateStore(package: String, configuration: String = "debug") throws -> String {
        let build = URL(fileURLWithPath: package).standardizedFileURL.appendingPathComponent(".build")
        let fm = FileManager.default
        var candidates = [
            build.appendingPathComponent("out"),
            build.appendingPathComponent("\(configuration)/index/store"),
        ]
        let triples = (try? fm.contentsOfDirectory(atPath: build.path)) ?? []
        for t in triples.sorted() {
            candidates.append(build.appendingPathComponent("\(t)/\(configuration)/index/store"))
        }
        let found: [(path: String, date: Date)] = candidates.compactMap { c in
            let v5 = c.appendingPathComponent("v5").path
            guard let date = try? fm.attributesOfItem(atPath: v5)[.modificationDate] as? Date else {
                return nil
            }
            return (c.path, date)
        }
        guard let best = found.max(by: { $0.date < $1.date }) else {
            throw IndexStoreError(
                description: "no index store under \(build.path); build the package in debug first")
        }
        return best.path
    }
}
