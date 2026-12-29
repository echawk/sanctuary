import Foundation

/// The Swift toolchain sanctuary runs with: `xcrun` picks it on macOS, `PATH` elsewhere.
public enum Toolchain {
    private static let xcrun = "/usr/bin/xcrun"

    /// The path of a toolchain program (`swift`, `swiftc`, `swift-demangle`), or an error that names it.
    public static func find(_ tool: String) throws -> String {
        let fm = FileManager.default
        if fm.isExecutableFile(atPath: xcrun) {
            let r = try ToolRunner.run(xcrun, ["--find", tool])
            let path = r.output.trimmingCharacters(in: .whitespacesAndNewlines)
            if r.status == 0, !path.isEmpty { return path }
            throw IndexStoreError(description: "xcrun --find \(tool) failed")
        }
        let path = ProcessInfo.processInfo.environment["PATH"] ?? ""
        var folders = path.split(separator: ":").map(String.init)
        // Some distributions put only `swift` on the PATH, as a link into the toolchain's own folder.
        folders += folders.compactMap { folder in
            let swift = folder + "/swift"
            guard fm.isExecutableFile(atPath: swift) else { return nil }
            return URL(fileURLWithPath: swift).resolvingSymlinksInPath().deletingLastPathComponent().path
        }
        for folder in folders where fm.isExecutableFile(atPath: "\(folder)/\(tool)") {
            return "\(folder)/\(tool)"
        }
        throw IndexStoreError(description: "'\(tool)' not found on the PATH; install a Swift toolchain")
    }

    /// Runs a toolchain program: `run(["swiftc", "-typecheck", file])`.
    static func run(_ command: [String], echo: Bool = false, mergeStderr: Bool = false) throws
        -> ToolRunner.Result
    {
        guard let tool = command.first else { throw IndexStoreError(description: "no tool to run") }
        return try ToolRunner.run(
            try find(tool), Array(command.dropFirst()), echo: echo, mergeStderr: mergeStderr)
    }

    /// The `lib` folder next to the toolchain's `bin`.
    static func libraryFolder() throws -> URL {
        URL(fileURLWithPath: try find("swift")).resolvingSymlinksInPath().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("lib")
    }
}
