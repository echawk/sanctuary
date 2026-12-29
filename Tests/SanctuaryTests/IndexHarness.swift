import Foundation

@testable import SanctuaryCore

/// Compiles a Swift snippet with `swiftc -index-store-path` and analyses it in index-store mode.
///
/// The sanctuary attributes (`@Pure`, `@Effects(...)`) are not compiled: they are blanked out with
/// spaces of the same length, so every line and column the analyzer reads from the original text still
/// lines up with the index. A small `Effect` stand-in is appended for sources that declare effects.
enum IndexHarness {
    /// Whether a toolchain with `libIndexStore` and `swiftc` is present. Tests skip when not.
    static let available: Bool = {
        guard IndexStoreLocator.isAvailable else { return skipped("libIndexStore not found") }
        do { _ = try Toolchain.find("swiftc") } catch {
            return skipped("\(error)")
        }
        return true
    }()

    /// The index suites are skipped when the toolchain is missing; say so, so a broken environment is not a green run.
    private static func skipped(_ why: String) -> Bool {
        FileHandle.standardError.write(Data("sanctuary tests: index suites skipped (\(why))\n".utf8))
        return false
    }

    private static let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent(".build/sanctuary-index-tests")

    private static let prelude = """

        import Foundation
        struct Effect {
            init(_ name: String, implies: [Effect] = []) {}
            static let io = Effect("io"), fs = Effect("fs"), net = Effect("net"), db = Effect("db")
            static let clock = Effect("clock"), random = Effect("random"), env = Effect("env")
            static let sharedState = Effect("sharedState"), nondeterministic = Effect("nondeterministic")
            static let log = Effect("log"), mutableGlobal = Effect("mutableGlobal"), unsafe = Effect("unsafe")
        }
        """

    static func run(_ args: [String]) throws -> String {
        let r = try Toolchain.run(args)
        guard r.status == 0 else {
            throw NSError(
                domain: "IndexHarness", code: Int(r.status), userInfo: [NSLocalizedDescriptionKey: r.output])
        }
        return r.output
    }

    /// Same text with the sanctuary attributes replaced by spaces.
    static func blanked(_ source: String) -> String {
        var text = source
        for re in [/@Pure\b/, /@Effects\([^)]*\)/] {
            for m in text.matches(of: re).reversed() {
                let width = text.distance(from: m.range.lowerBound, to: m.range.upperBound)
                text.replaceSubrange(m.range, with: String(repeating: " ", count: width))
            }
        }
        return text
    }

    /// The report of `source` analysed with type facts. Throws when the snippet does not compile.
    static func analyze(_ source: String, config: Config = Config()) throws -> Report {
        try analysis(source, config: config).report
    }

    /// The report and the annotation sites of `source`, analysed with type facts (`sanctuary annotate`).
    static func analysis(_ source: String, config: Config = Config()) throws -> (
        report: Report, sites: [AnnotationSite], file: String
    ) {
        let dir = root.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { Cleanup.remove(dir) }
        let file = dir.appendingPathComponent("Snippet.swift")
        try (blanked(source) + prelude).write(to: file, atomically: true, encoding: .utf8)
        let store = dir.appendingPathComponent("store").path
        _ = try run([
            "swiftc", "-typecheck", "-module-name", "Snippet", "-index-store-path", store, file.path,
        ])
        let handle = try IndexHandle.load(
            storePath: store, files: [file.path], scratch: dir.appendingPathComponent("scratch").path)
        let (report, sites) = Analyzer.analyzeWithSites(
            [SourceInput(path: file.path, text: source)], config: config, index: handle)
        return (report, sites, file.path)
    }
}
