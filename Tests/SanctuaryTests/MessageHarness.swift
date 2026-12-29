import Foundation

@testable import SanctuaryCore

/// Compiles a snippet that sends Objective-C messages. Where the platform has no `ObjectiveC` module, a small one with
/// the declarations the snippets use takes its place: the snippet is type-checked and indexed, never run.
enum MessageHarness {
    private static let module = """
        public struct Selector { public init(_ name: String) {} }
        public func NSSelectorFromString(_ name: String) -> Selector { Selector(name) }
        open class NSObject {
            public init() {}
            @discardableResult public func perform(_ s: Selector!) -> AnyObject! { nil }
            @discardableResult public func perform(_ s: Selector!, with o: Any!) -> AnyObject! { nil }
            public func perform(_ s: Selector, with o: Any?, afterDelay d: Double) {}
            public func value(forKey k: String) -> Any? { nil }
            public func setValue(_ v: Any?, forKey k: String) {}
        }
        """

    private static let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent(
            ".build/sanctuary-objc-tests")

    static func analyze(_ source: String) throws -> Report {
        let dir = root.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { Cleanup.remove(dir) }
        let file = dir.appendingPathComponent("Snippet.swift")
        try source.write(to: file, atomically: true, encoding: .utf8)
        var flags: [String] = []
        #if !canImport(ObjectiveC)
            flags = [
                "-Xfrontend", "-enable-objc-interop", "-Xfrontend",
                "-disable-objc-attr-requires-foundation-module",
            ]
            let stub = dir.appendingPathComponent("ObjectiveC.swift")
            try module.write(to: stub, atomically: true, encoding: .utf8)
            _ = try IndexHarness.run(
                ["swiftc"] + flags + [
                    "-parse-as-library", "-emit-module", "-module-name", "ObjectiveC", "-emit-module-path",
                    dir.path + "/ObjectiveC.swiftmodule", stub.path,
                ])
            flags += ["-I", dir.path]
        #endif
        _ = try IndexHarness.run(
            ["swiftc"] + flags + [
                "-typecheck", "-module-name", "Snippet", "-index-store-path", dir.path + "/store", file.path,
            ])
        let index = try IndexHandle.load(
            storePath: dir.path + "/store", files: [file.path], scratch: dir.path + "/scratch")
        return Analyzer.analyzeWithSites([SourceInput(path: file.path, text: source)], index: index).0
    }
}
