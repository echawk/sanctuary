import Foundation

/// Readable, type-qualified names for symbols that the sources do not define, derived from USRs.
///
/// Swift USRs (`s:` plus a mangled name) are demangled with the toolchain's `swift-demangle`, in one
/// batch. Clang USRs (`c:objc(cs)NSFileManager(im)currentDirectoryPath`, `c:@F@getenv`) are parsed
/// directly. The result is a list of components, `["Foundation", "FileManager", "currentDirectoryPath"]`
/// for an API; the member name last, and the call signature kept separately.
struct QualifiedName: Hashable {
    var components: [String]
    /// `(label:)` for functions, empty for properties.
    var signature: String
    /// The demangled symbol as the toolchain printed it (Swift symbols only), for facts the path drops.
    var detail = ""

    /// `Swift.==` on two metatypes (`T.self == UInt8.self`): it compares types and runs no `==` of a source type.
    var comparesMetatypes: Bool {
        components.count == 2 && components[0] == "Swift" && ["==", "!="].contains(components[1])
            && detail.contains(".Type?")
    }

    var text: String { components.joined(separator: ".") + signature }
    var member: String { components.last ?? "" }
}

enum QualifiedNames {
    /// Qualified names for `usrs` (USR -> (name as the index spells it)). `cModules` names the Clang module of a
    /// C function, which its USR does not carry.
    static func resolve(
        _ symbols: [String: String], scratch: String, cModules: [String: String] = [:]
    ) -> [String: QualifiedName] {
        var out: [String: QualifiedName] = [:]
        var swiftUSRs: [(usr: String, name: String)] = []
        for (usr, name) in symbols.sorted(by: { $0.key < $1.key }) {
            if usr.hasPrefix("s:") {
                swiftUSRs.append((usr, name))
            } else if var q = clang(usr: usr, name: name) {
                if let m = cModules[usr] { q.components.insert(m, at: 0) }
                out[usr] = q
            }
        }
        let demangled = demangle(swiftUSRs.map { "$s" + $0.usr.dropFirst(2) }, scratch: scratch)
        for (i, s) in swiftUSRs.enumerated() {
            let sig = signature(of: s.name)
            if i < demangled.count, let comps = components(fromDemangled: demangled[i]) {
                out[s.usr] = QualifiedName(components: comps, signature: sig, detail: demangled[i])
            } else {
                out[s.usr] = QualifiedName(components: [baseName(of: s.name)], signature: sig)
            }
        }
        return out
    }

    static func signature(of name: String) -> String {
        guard let i = name.firstIndex(of: "("), name.last == ")" else { return "" }
        return String(name[i...])
    }

    static func baseName(of name: String) -> String {
        guard let i = name.firstIndex(of: "("), name.last == ")" else { return name }
        return String(name[..<i])
    }

    /// Splits `Foundation.Date.timeIntervalSince1970.getter : Swift.Double` into its path components.
    static func components(fromDemangled text: String) -> [String]? {
        var s = text.trimmingCharacters(in: .whitespaces)
        for prefix in ["static ", "class "] where s.hasPrefix(prefix) { s.removeFirst(prefix.count) }
        if s.hasPrefix("(extension in "), let close = s.range(of: "):") {
            s = String(s[close.upperBound...])
        }
        // Cut the path at the first signature, generic list or type annotation.
        var path = ""
        var depth = 0
        var prev: Character = " "
        for ch in s {
            if ch == "(" && depth == 0 && !path.hasSuffix(".") { break }
            if ch == " " && depth == 0 { break }
            if ch == "<", prev.isLetter || prev.isNumber || prev == "_" { depth += 1 }
            if depth == 0 { path.append(ch) }
            if ch == ">" && depth > 0 { depth -= 1 }
            prev = ch
        }
        var parts = splitPath(path)
        let accessors: Set<String> = [
            "getter", "setter", "modify", "read", "unsafeAddressor", "unsafeMutableAddressor",
        ]
        while parts.count > 1, accessors.contains(parts[parts.count - 1]) { parts.removeLast() }
        return parts.isEmpty ? nil : parts
    }

    /// Splits at dots that separate names. Operators (`Swift.Int...`) keep their dots.
    private static func splitPath(_ path: String) -> [String] {
        var parts: [String] = []
        var cur = ""
        for ch in path {
            if ch == ".", !cur.isEmpty,
                cur.last?.isLetter == true || cur.last?.isNumber == true || cur.last == "_" || cur.last == ")"
            {
                parts.append(cur)
                cur = ""
            } else {
                cur.append(ch)
            }
        }
        if !cur.isEmpty { parts.append(cur) }
        return parts
    }

    /// Objective-C Foundation classes by their Swift names: `NSFileManager` is `Foundation.FileManager`.
    static func foundationOwner(_ cls: String) -> [String] {
        // swiftlint:disable:next process_or_shell
        if cls == "NSTask" { return ["Foundation", "Process"] }  // a catalog name, not a process start
        if cls.hasPrefix("NS"), cls.count > 2, cls.dropFirst(2).first?.isUppercase == true {
            return ["Foundation", String(cls.dropFirst(2))]
        }
        return [cls]
    }

    /// `c:objc(cs)NSFileManager(im)currentDirectoryPath` -> `NSFileManager.currentDirectoryPath`;
    /// `c:@F@getenv` -> `getenv`.
    static func clang(usr: String, name: String) -> QualifiedName? {
        let sig = signature(of: name)
        let base = baseName(of: name)
        if usr.hasPrefix("c:objc(") {
            guard let close = usr.firstIndex(of: ")") else { return nil }
            let rest = usr[usr.index(after: close)...]
            let owner = rest.prefix { $0 != "(" }
            guard !owner.isEmpty else { return nil }
            return QualifiedName(components: foundationOwner(String(owner)) + [base], signature: sig)
        }
        if usr.hasPrefix("c:@F@") {
            let fn = usr.dropFirst(5).prefix { $0 != "#" }
            return QualifiedName(components: [String(fn)], signature: sig)
        }
        if usr.hasPrefix("c:@") {
            return QualifiedName(components: [base], signature: sig)
        }
        return nil
    }

    /// Runs `swift-demangle --compact` over `symbols`, one per line. Missing tool: nothing resolves.
    static func demangle(_ symbols: [String], scratch: String) -> [String] {
        guard !symbols.isEmpty,
            let swift = try? IndexStoreLocator.run("/usr/bin/xcrun", ["--find", "swift-demangle"])
        else { return [] }
        let dir = scratch + "/demangle-\(getpid())-\(UUID().uuidString)"
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: dir) }
        let input = dir + "/in.txt"
        try? Data(symbols.joined(separator: "\n").utf8).write(to: URL(fileURLWithPath: input))
        guard let handle = FileHandle(forReadingAtPath: input) else { return [] }
        guard let r = try? ToolRunner.run(swift, ["--compact"], stdin: handle), r.status == 0 else {
            return []
        }
        let lines = r.output.split(separator: "\n", omittingEmptySubsequences: false)
        return lines.prefix(symbols.count).map(String.init)
    }
}
