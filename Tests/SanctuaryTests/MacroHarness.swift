import Foundation

@testable import SanctuaryCore

/// Compiles a snippet that uses macros, with a debug build's saved expansions, and analyses it.
///
/// The macros come from one plugin that writes what its argument says: `#write("loud(1)")` expands to `loud(1)`, and
/// `@Body("{ print(1) }")` replaces the body. An attribute with several roles names each: `@Both(body: "...",
/// peer: "...")`. So every test shows the code its macro writes.
enum MacroHarness {
    static let macros = """

        @freestanding(expression) macro write<T>(_ code: String) -> T = #externalMacro(module: "Pen", type: "Write")
        @freestanding(expression) macro again<T>(_ code: String) -> T = #externalMacro(module: "Pen", type: "Write")
        @freestanding(declaration, names: named(made), named(In)) macro declare(_ code: String) =
            #externalMacro(module: "Pen", type: "Write")
        @attached(body) macro Body(_ code: String) = #externalMacro(module: "Pen", type: "Write")
        @attached(peer, names: named(twin)) macro Peer(_ code: String) = #externalMacro(module: "Pen", type: "Write")
        @attached(accessor) macro Accessor(_ code: String) = #externalMacro(module: "Pen", type: "Write")
        @attached(member, names: arbitrary) macro Member(_ code: String) = #externalMacro(module: "Pen", type: "Write")
        @attached(memberAttribute) macro Mark(_ code: String) = #externalMacro(module: "Pen", type: "Write")
        @attached(extension, conformances: Greets, names: arbitrary) macro Extend(_ code: String) =
            #externalMacro(module: "Pen", type: "Write")
        @attached(body) @attached(peer, names: named(twin)) macro Both(body: String, peer: String) =
            #externalMacro(module: "Pen", type: "Write")
        protocol Greets { func greet() -> Int }
        func loud(_ x: Int) -> Int { print(x); return x }
        """

    /// Speaks the compiler's plugin protocol: messages in JSON, each after its length in eight bytes.
    private static let plugin = ##"""
        import Foundation
        func read(_ n: Int) -> Data? {
            var d = Data()
            while d.count < n {
                let more = FileHandle.standardInput.readData(ofLength: n - d.count)
                if more.isEmpty { return nil }
                d += more
            }
            return d
        }
        func answer(_ o: [String: Any]) {
            let d = try! JSONSerialization.data(withJSONObject: o)
            let n = withUnsafeBytes(of: UInt64(d.count).littleEndian) { Data($0) }
            FileHandle.standardOutput.write(n + d)
        }
        /// The string literals of `text`, each with the label in front of it.
        func literals(_ text: String) -> [(label: String, code: String)] {
            var out: [(String, String)] = []
            let parts = text.components(separatedBy: "\"\"\"")
            if parts.count > 1 {
                for i in stride(from: 1, to: parts.count, by: 2) { out.append((label(parts[i - 1]), parts[i])) }
                return out
            }
            var (code, before, inside, escaped) = ("", "", false, false)
            for c in text {
                if escaped { code.append(c == "n" ? "\n" : c); escaped = false }
                else if inside && c == "\\" { escaped = true }
                else if c == "\"" {
                    if inside { out.append((label(before), code)); code = ""; before = "" }
                    inside.toggle()
                } else if inside { code.append(c) } else { before.append(c) }
            }
            return out
        }
        func label(_ s: String) -> String {
            let words = s.split { !$0.isLetter }
            return s.contains(":") ? String(words.last ?? "") : ""
        }
        while let head = read(8) {
            let n = head.withUnsafeBytes { Int(UInt64(littleEndian: $0.loadUnaligned(as: UInt64.self))) }
            guard let body = read(n), let m = try! JSONSerialization.jsonObject(with: body) as? [String: Any]
            else { break }
            if m["getCapability"] != nil {
                answer(["getCapabilityResult": ["capability": ["protocolVersion": 7]]])
                continue
            }
            let free = m["expandFreestandingMacro"] as? [String: Any]
            let attached = m["expandAttachedMacro"] as? [String: Any]
            let syntax = (free?["syntax"] ?? attached?["attributeSyntax"]) as? [String: Any]
            let all = literals(syntax?["source"] as? String ?? "")
            let role = attached?["macroRole"] as? String ?? ""
            let code = all.first { $0.label == role }?.code ?? all.first?.code ?? ""
            answer(["expandMacroResult": ["expandedSource": code, "diagnostics": [Any]()]])
        }
        """##

    private static let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent(
            ".build/sanctuary-macro-tests")

    /// The compiled plugin, built once for the run; nil when it cannot be.
    private static let pen: String? = {
        do {
            let dir = folder.appendingPathComponent("pen-\(ProcessInfo.processInfo.processIdentifier)")
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let source = dir.appendingPathComponent("main.swift")
            try plugin.write(to: source, atomically: true, encoding: .utf8)
            _ = try IndexHarness.run(["swiftc", "-o", dir.path + "/pen", source.path])
            return dir.path + "/pen"
        } catch {
            FileHandle.standardError.write(Data("sanctuary tests: no macro plugin (\(error))\n".utf8))
            return nil
        }
    }()

    static var available: Bool { IndexHarness.available && pen != nil }

    struct Run {
        var report: Report
        var provenance: Provenance
        var sites: [AnnotationSite]

        /// The effects of the function called `name`.
        func inferred(_ name: String) -> [String] {
            report.functions.first { $0.name.hasPrefix(name + "(") || $0.name.contains("." + name) }?.inferred
                ?? ["<missing>"]
        }
        func line(_ name: String) -> Int? {
            report.functions.first { $0.name.hasPrefix(name + "(") || $0.name.contains("." + name) }?.loc.line
        }
    }

    /// `edit` changes the folder of saved expansions, or the source file, after the build.
    static func analyze(
        _ source: String, config: Config = Config(), indexed: Bool = true, saved: Bool = true,
        edit: (URL, URL) throws -> Void = { _, _ in }
    ) throws -> Run {
        let dir = folder.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { Cleanup.remove(dir) }
        let file = dir.appendingPathComponent("Snippet.swift")
        let text = source + macros
        try text.write(to: file, atomically: true, encoding: .utf8)
        let r = try ToolRunner.run(
            "/usr/bin/env",
            [
                "TMPDIR=" + dir.path, try Toolchain.find("swiftc"), "-g", "-c", "-module-name", "Snippet",
                "-load-plugin-executable", (pen ?? "") + "#Pen", "-index-store-path", dir.path + "/store",
                "-o", dir.path + "/out.o", file.path,
            ], mergeStderr: true)
        guard r.status == 0 else { throw IndexStoreError(description: r.output) }
        let folder = dir.appendingPathComponent("swift-generated-sources")
        try edit(folder, file)
        let index = try IndexHandle.load(
            storePath: dir.path + "/store", files: [file.path], scratch: dir.path + "/scratch")
        let expansions = MacroExpansions.load(folder: folder.path, files: [file.path])
        let (report, sites, provenance) = Analyzer.analyzeFull(
            [SourceInput(path: file.path, text: text)], config: config, index: indexed ? index : nil,
            expansions: saved ? expansions : MacroExpansions())
        return Run(report: report, provenance: provenance, sites: sites)
    }
}
