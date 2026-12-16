import Foundation

public enum FileWalker {
    /// All `.swift` files under `paths` (files or directories), minus ignored globs.
    public static func swiftFiles(under paths: [String], ignore: [String]) throws -> [String] {
        var out: [String] = []
        let fm = FileManager.default
        for p in paths {
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: p, isDirectory: &isDir) else {
                throw Config.ConfigError(description: "no such path: \(p)")
            }
            if !isDir.boolValue {
                out.append(p)
                continue
            }
            guard let en = fm.enumerator(atPath: p) else { continue }
            for case let rel as String in en {
                let comps = rel.split(separator: "/")
                if comps.contains(where: { $0 == ".build" || $0.hasPrefix(".") }) { continue }
                if rel.hasSuffix(".swift") { out.append(p.hasSuffix("/") ? p + rel : p + "/" + rel) }
            }
        }
        let filtered = out.filter { path in !ignore.contains { globMatches($0, path) } }
        return Array(Set(filtered)).sorted()
    }
}
