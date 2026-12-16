import Foundation

/// The one place that starts a child process (the toolchain's `xcrun`, `swift build`, `swift-demangle`).
/// sanctuary is a developer tool run from a terminal or CI, never part of a request path.
enum ToolRunner {
    struct Result {
        var status: Int32
        var output: String
    }

    /// Runs `tool` and waits. `stdin` is a file to feed to it; `echo` forwards its output to stderr
    /// instead of returning it (for long builds). `mergeStderr` returns stderr with stdout (a
    /// build whose diagnostics fill an unread pipe would block).
    static func run(
        _ tool: String, _ args: [String], stdin: FileHandle? = nil, echo: Bool = false,
        mergeStderr: Bool = false
    ) throws -> Result {
        // swiftlint:disable:next process_or_shell
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = args
        let out = Pipe()
        p.standardOutput = echo ? FileHandle.standardError : out
        p.standardError = echo ? FileHandle.standardError : (mergeStderr ? out : Pipe())
        if let stdin { p.standardInput = stdin }
        do { try p.run() } catch { throw IndexStoreError(description: "cannot run \(tool): \(error)") }
        let data = echo ? Data() : out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return Result(status: p.terminationStatus, output: String(bytes: data, encoding: .utf8) ?? "")
    }
}
