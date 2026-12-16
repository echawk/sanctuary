import Foundation
import SanctuaryCore

/// Compiles a Swift snippet with `swiftc -index-store-path` and analyses it in index-store mode.
///
/// The sanctuary attributes (`@Pure`, `@Effects(...)`) are not compiled: they are blanked out with
/// spaces of the same length, so every line and column the analyzer reads from the original text still
/// lines up with the index. A small `Effect` stand-in is appended for sources that declare effects.
enum IndexHarness {
    /// Whether a toolchain with `libIndexStore.dylib` and `swiftc` is present. Tests skip when not.
    static let available: Bool = {
        IndexStoreLocator.isAvailable && (try? run(["--find", "swiftc"])) != nil
    }()

    private static let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent(".build/sanctuary-index-tests")

    private static let prelude = """

        import Foundation
        struct Effect {
            init(_ name: String, implies: [Effect] = []) {}
            static let io = Effect("io"), fs = Effect("fs"), net = Effect("net"), db = Effect("db")
            static let clock = Effect("clock"), random = Effect("random"), env = Effect("env")
            static let log = Effect("log"), mutableGlobal = Effect("mutableGlobal"), unsafe = Effect("unsafe")
        }
        """

    static func run(_ args: [String]) throws -> String {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
        p.arguments = args
        let out = Pipe()
        p.standardOutput = out
        p.standardError = out
        try p.run()
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        guard p.terminationStatus == 0 else {
            throw NSError(
                domain: "IndexHarness", code: Int(p.terminationStatus),
                userInfo: [NSLocalizedDescriptionKey: String(decoding: data, as: UTF8.self)])
        }
        return String(decoding: data, as: UTF8.self)
    }

    /// Same text with the sanctuary attributes replaced by spaces.
    static func blanked(_ source: String) -> String {
        var text = source
        for pattern in ["@Pure\\b", "@Effects\\([^)]*\\)"] {
            let re = try! NSRegularExpression(pattern: pattern)
            let ns = text as NSString
            for m in re.matches(in: text, range: NSRange(location: 0, length: ns.length)).reversed() {
                text = (text as NSString).replacingCharacters(
                    in: m.range, with: String(repeating: " ", count: m.range.length))
            }
        }
        return text
    }

    /// The report of `source` analysed with type facts. Throws when the snippet does not compile.
    static func analyze(_ source: String, config: Config = Config()) throws -> Report {
        let dir = root.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("Snippet.swift")
        try (blanked(source) + prelude).write(to: file, atomically: true, encoding: .utf8)
        let store = dir.appendingPathComponent("store").path
        _ = try run([
            "swiftc", "-typecheck", "-module-name", "Snippet", "-index-store-path", store, file.path,
        ])
        let handle = try IndexHandle.load(
            storePath: store, files: [file.path], scratch: dir.appendingPathComponent("scratch").path)
        return Analyzer.analyze([SourceInput(path: file.path, text: source)], config: config, index: handle)
    }
}
