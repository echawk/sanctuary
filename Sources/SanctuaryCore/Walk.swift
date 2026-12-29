import Foundation

public enum FileWalker {
    /// All `.swift` files under `paths` (files or directories), minus ignored globs. A directory that holds none is
    /// an error: a mistyped path must not look like a clean run.
    public static func swiftFiles(under paths: [String], ignore: [String]) throws -> [String] {
        var out: [String] = []
        for p in paths {
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: p, isDirectory: &isDirectory) else {
                throw Config.ConfigError(description: "no such path: \(p)")
            }
            if !isDirectory.boolValue {
                out.append(p)
                continue
            }
            var seen: Set<String> = []
            let found = files(in: p.hasSuffix("/") ? String(p.dropLast()) : p, seen: &seen)
            if found.isEmpty { throw Config.ConfigError(description: "no Swift files under \(p)") }
            out += found
        }
        let filtered = out.filter { path in !ignore.contains { globMatches($0, path) } }
        return Array(Set(filtered)).sorted()
    }

    /// The Swift files of a directory. Links to directories are followed, because the build compiles what they hold;
    /// `seen` ends a cycle of links.
    private static func files(in directory: String, seen: inout Set<String>) -> [String] {
        let fm = FileManager.default
        let real = URL(fileURLWithPath: directory).resolvingSymlinksInPath().path
        guard seen.insert(real).inserted, let en = fm.enumerator(atPath: real) else { return [] }
        var out: [String] = []
        for case let relative as String in en {
            if relative.split(separator: "/").contains(where: { $0.hasPrefix(".") }) { continue }
            let path = directory + "/" + relative
            var isDirectory: ObjCBool = false
            guard fm.fileExists(atPath: path, isDirectory: &isDirectory) else { continue }
            if !isDirectory.boolValue {
                if relative.hasSuffix(".swift") { out.append(path) }
            } else if (try? fm.destinationOfSymbolicLink(atPath: path)) != nil {
                out += files(in: path, seen: &seen)
            }
        }
        return out
    }
}
